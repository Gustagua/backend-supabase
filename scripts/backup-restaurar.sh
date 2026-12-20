#!/usr/bin/env bash
# Restaura una copia (scripts/backup.sh) en una base cuyo esquema YA está creado (proyecto nuevo con las migraciones aplicadas).
# VACÍA las tablas respaldadas del destino y carga los datos, todo en una sola transacción (si algo falla, no queda a medias).
#
#   docker compose -f compose.dev.yml run --rm --no-deps --env-from-file <archivo> backup \
#     bash scripts/backup-restaurar.sh --confirmo-vaciar-destino <copia.tar.enc | r2:<clave>>
#
# Variables: RESTAURAR_DB_URL (base DESTINO; a propósito distinta de BACKUP_DB_URL para no pisar producción sin querer),
#            BACKUP_CLAVE_ARCHIVO, y las de R2 si la copia viene de ahí (r2:semanal/gustagua-db-AAAAMMDD-HHMMSS.tar.enc).
# Con --estricto el script falla si los conteos de la base restaurada difieren de los de la copia (úsalo con una base sin uso).
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/backup-lib.sh
. scripts/backup-lib.sh

CONFIRMO=0; ESTRICTO=0; ORIGEN=""
for a in "$@"; do
  case "$a" in
    --confirmo-vaciar-destino) CONFIRMO=1 ;;
    --estricto) ESTRICTO=1 ;;
    -*) bkp_die "opción desconocida: $a" ;;
    *) ORIGEN="$a" ;;
  esac
done
[ -n "$ORIGEN" ] || bkp_die "uso: backup-restaurar.sh --confirmo-vaciar-destino [--estricto] <copia.tar.enc | r2:<clave>>"
bkp_requerir RESTAURAR_DB_URL BACKUP_CLAVE_ARCHIVO
RESTAURAR_DB_URL="$(bkp_url_segura "$RESTAURAR_DB_URL")"
DESTINO_DESC="$(psql "$RESTAURAR_DB_URL" -Atqc "select current_database() || ' en ' || coalesce(inet_server_addr()::text, 'socket')")" || bkp_die "no conecto a RESTAURAR_DB_URL"
[ "$CONFIRMO" = 1 ] || bkp_die "esto VACÍA las tablas de negocio, auth y storage de: $DESTINO_DESC. Repetí con --confirmo-vaciar-destino si es la base que querés reconstruir."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
case "$ORIGEN" in
  r2:*) BKP_DESTINO=r2; bkp_destino_validar; bkp_dest_get "${ORIGEN#r2:}" "$TMP/copia.tar.enc" ;;
  *) [ -f "$ORIGEN" ] || bkp_die "no existe $ORIGEN"; cp "$ORIGEN" "$TMP/copia.tar.enc" ;;
esac
bkp_descifrar "$TMP/copia.tar.enc" "$TMP/copia.tar" 2>/dev/null || bkp_die "no pude descifrar la copia (¿frase equivocada o archivo dañado?)"
tar -C "$TMP" -xf "$TMP/copia.tar"
D="$(find "$TMP" -mindepth 1 -maxdepth 1 -type d | head -n1)"
(cd "$D" && sha256sum --quiet -c SHA256SUMS) || bkp_die "la suma de verificación de la copia no coincide: copia dañada"
bkp_log "copia $(basename "$D") verificada; restaurando en $DESTINO_DESC"

bkp_cliente_compatible "$RESTAURAR_DB_URL" || bkp_die "pg_restore/psql más viejos que el servidor destino (usá el contenedor backup)"
# Primero se genera la carga completa; si pg_restore falla se aborta ANTES de tocar el destino. Después va todo en una transacción:
# COMMIT solo si psql llegó hasta el final (con ON_ERROR_STOP un error corta el script y la transacción se revierte).
pg_restore --data-only --no-owner --file="$TMP/carga.sql" "$D/datos.dump" || bkp_die "pg_restore no pudo leer los datos de la copia; no toqué el destino"
{
  echo "BEGIN;"
  # Sin disparadores ni FK durante la carga (los datos ya son consistentes): no se re-ejecutan triggers sobre filas restauradas.
  echo "SET LOCAL session_replication_role = replica;"
  echo "TRUNCATE $(bkp_tablas "$RESTAURAR_DB_URL" | paste -sd, -) CASCADE;"
  cat "$TMP/carga.sql"
  # El registro de cambios de catálogos (sync_changes) y su marca de retención llevan ids de transacción del cluster de origen: no se
  # restauran (ni los de una copia vieja que los traiga). Se vacía el registro y todo cursor anterior a esta restauración (más bajo,
  # o más alto que el contador del destino) pasa a «bajá todo» una sola vez; los cursores que se entreguen desde ahora siguen bien.
  echo "TRUNCATE pileteria.sync_changes;"
  echo "UPDATE pileteria.sync_retencion SET purgado_hasta = pg_snapshot_xmin(pg_current_snapshot()), purgado_en = now();"
  echo "COMMIT;"
} > "$TMP/restaurar.sql"
psql "$RESTAURAR_DB_URL" -v ON_ERROR_STOP=1 -q -f "$TMP/restaurar.sql" >/dev/null || bkp_die "falló la carga; la transacción se revirtió (el destino quedó como estaba)"

bkp_conteos "$RESTAURAR_DB_URL" > "$TMP/conteos.restaurado.tsv"
bkp_secuencias "$RESTAURAR_DB_URL" > "$TMP/secuencias.restaurado.tsv"
RC=0
diff -u "$D/conteos.tsv" "$TMP/conteos.restaurado.tsv" > "$TMP/dif.txt" || RC=1
diff -u "$D/secuencias.tsv" "$TMP/secuencias.restaurado.tsv" >> "$TMP/dif.txt" || RC=1
if [ "$RC" = 0 ]; then
  bkp_log "restaurado: $(wc -l < "$D/conteos.tsv") tablas, $(awk -F'\t' '{s+=$2} END {print s+0}' "$D/conteos.tsv") filas; conteos y secuencias iguales a los de la copia"
else
  bkp_log "los conteos o secuencias difieren de los de la copia:"
  cat "$TMP/dif.txt" >&2
  [ "$ESTRICTO" = 1 ] && exit 1
  bkp_log "(la copia se tomó con la base en uso: unas pocas filas de diferencia son normales; muchas, no)"
fi
