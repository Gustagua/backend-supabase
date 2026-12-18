#!/usr/bin/env bash
# Copia de seguridad de la base de Supabase, FUERA de Supabase: volcado de datos (negocio + auth + storage) cifrado y subido a un
# bucket de R2 aparte, con rotación de 4 semanales y 3 mensuales. Corre en el contenedor `backup` (cliente Postgres 17 + openssl + curl):
#
#   docker compose -f compose.dev.yml run --rm --no-deps --env-from-file <archivo> backup bash scripts/backup.sh
#   ... bash scripts/backup.sh --probar-destino     # sube, lista y borra un archivo chico: valida el bucket y el token antes de la 1.ª corrida
#
# Variables (docs/backups.md; los valores NUNCA van al repo):
#   BACKUP_DB_URL          conexión a la base (rol postgres; cadena del Session pooler si no hay IPv6)        [obligatoria]
#   BACKUP_CLAVE_ARCHIVO   ruta del archivo con la frase de cifrado                                           [obligatoria]
#   BACKUP_DESTINO         `r2` (por defecto) o `dir:<ruta>` (carpeta; solo pruebas)
#   R2_ACCOUNT_ID, R2_BUCKET, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY    con BACKUP_DESTINO=r2 (token propio del bucket de copias)
#   BACKUP_RETENER_SEMANALES (4)  BACKUP_RETENER_MENSUALES (3)  BACKUP_INCLUIR_STORAGE_OBJECTS (1)  BACKUP_AHORA (AAAAMMDD-HHMMSS, pruebas)
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/backup-lib.sh
. scripts/backup-lib.sh

bkp_destino_validar
bkp_requerir BACKUP_CLAVE_ARCHIVO
[ -s "$BACKUP_CLAVE_ARCHIVO" ] || bkp_die "BACKUP_CLAVE_ARCHIVO no existe o está vacío"
SEMANALES="${BACKUP_RETENER_SEMANALES:-4}"
MENSUALES="${BACKUP_RETENER_MENSUALES:-3}"
AHORA="${BACKUP_AHORA:-$(date -u +%Y%m%d-%H%M%S)}"
case "$AHORA" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) bkp_die "BACKUP_AHORA inválido: $AHORA" ;; esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [ "${1:-}" = "--probar-destino" ]; then
  clave="prueba/destino-$AHORA.txt"
  echo "prueba de destino $AHORA" > "$TMP/prueba.txt"
  bkp_dest_put "$TMP/prueba.txt" "$clave"
  bkp_dest_list "prueba/" | grep -qx "$clave" || bkp_die "subí $clave pero no aparece en el listado"
  bkp_dest_get "$clave" "$TMP/vuelta.txt"
  cmp -s "$TMP/prueba.txt" "$TMP/vuelta.txt" || bkp_die "el archivo que bajé no coincide con el que subí"
  bkp_dest_del "$clave"
  bkp_dest_list "prueba/" | grep -qx "$clave" && bkp_die "borré $clave pero sigue en el listado"
  bkp_log "destino OK (subir, listar, bajar y borrar)"
  exit 0
fi

bkp_requerir BACKUP_DB_URL
BACKUP_DB_URL="$(bkp_url_segura "$BACKUP_DB_URL")"
bkp_cliente_compatible "$BACKUP_DB_URL" || bkp_die "no puedo conectar a la base o pg_dump es más viejo que el servidor (hace falta el cliente 17: usá el contenedor backup)"

N="gustagua-db-$AHORA"
D="$TMP/$N"
mkdir -p "$D"

# Datos de los esquemas de negocio, auth y storage (el esquema sale de las migraciones; abajo va además una copia de referencia).
args=(--format=custom --data-only --no-owner --no-privileges)
for e in $BKP_ESQUEMAS; do args+=(--schema="$e"); done
for t in $BKP_EXCLUIDAS; do args+=(--exclude-table="$t"); done
bkp_log "volcando datos ($BKP_ESQUEMAS)"
pg_dump "${args[@]}" --file="$D/datos.dump" "$BACKUP_DB_URL"
# Referencia: definición de las tablas de negocio (para comparar con las migraciones si algo se cambió a mano en el panel).
sargs=(--schema-only --no-owner)
for e in $BKP_ESQUEMAS_NEGOCIO; do sargs+=(--schema="$e"); done
pg_dump "${sargs[@]}" --file="$D/esquema.sql" "$BACKUP_DB_URL"
bkp_conteos "$BACKUP_DB_URL" > "$D/conteos.tsv"
bkp_secuencias "$BACKUP_DB_URL" > "$D/secuencias.tsv"
cat > "$D/MANIFIESTO.txt" <<M
copia: $N
fecha_utc: $AHORA
pg_dump: $(pg_dump --version)
servidor: $(psql "$BACKUP_DB_URL" -Atqc 'show server_version')
esquemas: $BKP_ESQUEMAS
excluidas: $BKP_EXCLUIDAS
tablas: $(wc -l < "$D/conteos.tsv")
filas_total: $(awk -F'\t' '{s+=$2} END {print s+0}' "$D/conteos.tsv")
nota: los conteos se toman después del volcado; en una base en uso pueden diferir en unas pocas filas (docs/backups.md).
M
(cd "$D" && sha256sum datos.dump esquema.sql conteos.tsv secuencias.tsv MANIFIESTO.txt > SHA256SUMS)
tar -C "$TMP" -cf "$TMP/$N.tar" "$N"
bkp_cifrar "$TMP/$N.tar" "$TMP/$N.tar.enc"
bkp_log "copia $N: $(wc -c < "$TMP/$N.tar.enc") bytes cifrados, $(sed -n 's/^filas_total: //p' "$D/MANIFIESTO.txt") filas en $(sed -n 's/^tablas: //p' "$D/MANIFIESTO.txt") tablas"

# Subir y recién después rotar: si la subida falla no se borra nada.
bkp_dest_put "$TMP/$N.tar.enc" "semanal/$N.tar.enc"
bkp_dest_list "semanal/" | grep -qx "semanal/$N.tar.enc" || bkp_die "subí semanal/$N.tar.enc pero no aparece en el destino"
# La primera copia de cada mes se guarda además como mensual.
MES="${AHORA:0:6}"
if ! bkp_dest_list "mensual/" | grep -q "^mensual/gustagua-db-$MES"; then
  bkp_dest_put "$TMP/$N.tar.enc" "mensual/$N.tar.enc"
  bkp_log "primera copia de $MES: guardada también como mensual"
fi
for par in "semanal/:$SEMANALES" "mensual/:$MENSUALES"; do
  bkp_dest_list "${par%%:*}" | bkp_sobrantes "${par##*:}" | while read -r vieja; do
    [ -n "$vieja" ] || continue
    bkp_log "rotación: borro $vieja"
    bkp_dest_del "$vieja"
  done
done
bkp_log "listo: $N"
