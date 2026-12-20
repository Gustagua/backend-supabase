#!/usr/bin/env bash
# Prueba de la copia de seguridad contra la base local del check (contenedor `backup`, base `db`):
#   1. copia real de una base con datos, restaurada en una base vaciada, con conteos y secuencias iguales;
#   2. la copia se rechaza con otra frase, y la restauración exige confirmación;
#   3. rotación de 4 semanales y 3 mensuales.
# Escribe datos de prueba y vacía/restaura las tablas respaldadas EN LA BASE `postgres` migrada: va al final de bin/check.sh, que la
# tira con `down -v`. No se puede repetir sobre la misma base (usá bin/check.sh o `down -v`).
# Si el cliente Postgres es más viejo que el servidor (CI, hoy) se omite.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/backup-lib.sh
. scripts/backup-lib.sh

BASE_URL="postgresql://${PGUSER:-postgres}:${PGPASSWORD:-postgres}@${PGHOST:-db}:${PGPORT:-5432}"
if ! bkp_cliente_compatible "$BASE_URL/postgres?sslmode=disable"; then
  bkp_log "prueba de copias OMITIDA: el pg_dump de este entorno es más viejo que el servidor (hace falta el cliente 17)"
  exit 0
fi

URL="$BASE_URL/postgres?sslmode=disable"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fallo() { echo "[prueba backup] FALLÓ: $*" >&2; exit 1; }
ok() { echo "[prueba backup] ok: $*"; }

# --- Datos de prueba: un piletero con cuenta, piscina, reporte y medición; un bucket y un objeto de Storage; un usuario con correo.
psql "$URL" -v ON_ERROR_STOP=1 -q >/dev/null <<'SQL' || fallo "no pude cargar los datos de prueba (¿la base ya tenía una corrida? usá bin/check.sh)"
INSERT INTO auth.users (id, email) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'admin@prueba.test'), ('00000000-0000-0000-0000-0000000000b2', 'piletero@prueba.test');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin ñandú'), ('00000000-0000-0000-0000-0000000000b2', 'Piletero');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-00000000000a', 'Cuenta A');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a');
INSERT INTO pileteria.piscinas (cuenta_id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Pisc 1'), ('10000000-0000-0000-0000-00000000000a', 'Pisc 2');
INSERT INTO pileteria.reportes (piscina_id, piletero_id)
  SELECT id, '00000000-0000-0000-0000-0000000000b2' FROM pileteria.piscinas;
INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
  SELECT r.id, t.id, 7.2 FROM pileteria.reportes r, pileteria.medicion_tipos t WHERE t.codigo = 'ph';
INSERT INTO storage.buckets (id, name) VALUES ('prueba-bkp', 'prueba-bkp');
INSERT INTO storage.objects (bucket_id, name) VALUES ('prueba-bkp', 'a/b.jpg');
SQL
# Como en producción tras meses de uso: el registro de cambios de catálogos guarda ids de transacción muy por encima del contador de un proyecto nuevo.
psql "$URL" -v ON_ERROR_STOP=1 -q >/dev/null <<'SQL' || fallo "no pude simular el registro de cambios de producción"
UPDATE pileteria.sync_retencion SET purgado_hasta = '50000000';
UPDATE pileteria.sync_changes SET xmin_w = '60000000';
SQL
ANTES="$TMP/antes.tsv"; { bkp_conteos "$URL"; bkp_secuencias "$URL" | sed 's/^/seq:/'; } > "$ANTES"
FILAS="$(awk -F'\t' '!/^seq:/ {s+=$2} END {print s+0}' "$ANTES")"
[ "$(awk -F'\t' '$1=="pileteria.reportes" {print $2}' "$ANTES")" = 2 ] || fallo "los datos de prueba no quedaron cargados"
[ "$FILAS" -gt 20 ] || fallo "muy pocas filas de prueba ($FILAS)"

echo "frase de prueba, no es un secreto" > "$TMP/clave"
echo "otra frase" > "$TMP/clave-mala"
export BACKUP_CLAVE_ARCHIVO="$TMP/clave" BACKUP_DB_URL="$URL" BACKUP_DESTINO="dir:$TMP/destino"

# --- 1. Copia y restauración
BACKUP_AHORA=20261218-030000 bash scripts/backup.sh 2>"$TMP/backup.log" || { cat "$TMP/backup.log" >&2; fallo "backup.sh"; }
COPIA="$TMP/destino/semanal/gustagua-db-20261218-030000.tar.enc"
[ -s "$COPIA" ] || fallo "no apareció la copia en el destino"
[ -s "$TMP/destino/mensual/gustagua-db-20261218-030000.tar.enc" ] || fallo "la primera copia del mes no quedó como mensual"
grep -aq 'Admin' "$COPIA" && fallo "la copia contiene texto plano (no está cifrada)"
ok "copia cifrada creada ($(wc -c < "$COPIA") bytes, $FILAS filas)"

# Desastre simulado: se pierden todos los datos respaldados (el esquema queda, como en un proyecto nuevo con las migraciones).
psql "$URL" -v ON_ERROR_STOP=1 -q >/dev/null <<SQL
SET session_replication_role = replica;
TRUNCATE $(bkp_tablas "$URL" | paste -sd, -) CASCADE;
SQL
[ "$(bkp_conteos "$URL" | awk -F'\t' '{s+=$2} END {print s+0}')" = 0 ] || fallo "el vaciado simulado no vació"

# La restauración exige confirmación y la frase correcta.
RESTAURAR_DB_URL="$URL" bash scripts/backup-restaurar.sh "$COPIA" 2>/dev/null && fallo "restauró sin --confirmo-vaciar-destino"
BACKUP_CLAVE_ARCHIVO="$TMP/clave-mala" RESTAURAR_DB_URL="$URL" bash scripts/backup-restaurar.sh --confirmo-vaciar-destino "$COPIA" 2>/dev/null \
  && fallo "restauró con otra frase"
[ "$(bkp_conteos "$URL" | awk -F'\t' '{s+=$2} END {print s+0}')" = 0 ] || fallo "un intento rechazado modificó la base"
ok "sin confirmación o con otra frase no restaura, y no toca la base"

RESTAURAR_DB_URL="$URL" bash scripts/backup-restaurar.sh --confirmo-vaciar-destino --estricto "$COPIA" 2>"$TMP/restaurar.log" \
  || { cat "$TMP/restaurar.log" >&2; fallo "backup-restaurar.sh"; }
DESPUES="$TMP/despues.tsv"; { bkp_conteos "$URL"; bkp_secuencias "$URL" | sed 's/^/seq:/'; } > "$DESPUES"
diff "$ANTES" "$DESPUES" || fallo "los conteos o secuencias restaurados no coinciden con los originales"
psql "$URL" -Atqc "select count(*) from auth.users where email = 'piletero@prueba.test'" | grep -qx 1 || fallo "no volvió el usuario de auth"
psql "$URL" -Atqc "select nombre from worker.profiles where id = '00000000-0000-0000-0000-0000000000a1'" | grep -qx 'Admin ñandú' || fallo "no volvió el perfil (o se rompió la codificación)"
# El registro de cambios de catálogos no viaja: tras restaurar, ningún cursor queda en bucle de «bajá todo» (un cursor viejo, del futuro o del pasado, baja todo UNA vez).
[ "$(psql "$URL" -Atqc "select count(*) from pileteria.sync_changes")" = 0 ] || fallo "quedó el registro de cambios del origen en sync_changes"
psql "$URL" -v ON_ERROR_STOP=1 -q >/dev/null <<'SQL' || fallo "después de restaurar, un cursor de catálogos queda en bucle de bajar_todo o no baja todo la primera vez"
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
DO $$
DECLARE r jsonb; c text;
BEGIN
  IF (SELECT purgado_hasta FROM pileteria.sync_retencion) >= pg_snapshot_xmin(pg_current_snapshot()) THEN
    RAISE EXCEPTION 'purgado_hasta quedó por encima del contador del destino';
  END IF;
  FOREACH c IN ARRAY ARRAY['60000000:1', '5:0'] LOOP
    r := pileteria.get_catalog_changes(c);
    IF NOT (r->>'bajar_todo')::boolean THEN RAISE EXCEPTION 'el cursor % de otro cluster no bajó todo', c; END IF;
    r := pileteria.get_catalog_changes(r->>'cursor');
    IF (r->>'bajar_todo')::boolean THEN RAISE EXCEPTION 'bucle de bajar_todo con el cursor devuelto por %', c; END IF;
  END LOOP;
END $$;
ROLLBACK;
SQL
ok "el registro de cambios de catálogos no viaja y los cursores viejos bajan todo una sola vez"
ok "restaurada: $FILAS filas en $(grep -vc '^seq:' "$ANTES") tablas, conteos y secuencias iguales"

# Si pg_restore falla, el destino queda intacto (antes se commiteaba el TRUNCATE y salía con 0): un pg_restore falso que siempre falla.
mkdir -p "$TMP/falso" && printf '#!/bin/sh\necho "pg_restore falso: error" >&2\nexit 1\n' > "$TMP/falso/pg_restore" && chmod +x "$TMP/falso/pg_restore"
PATH="$TMP/falso:$PATH" RESTAURAR_DB_URL="$URL" bash scripts/backup-restaurar.sh --confirmo-vaciar-destino "$COPIA" 2>/dev/null \
  && fallo "restaurar.sh salió con 0 aunque pg_restore falló"
{ bkp_conteos "$URL"; bkp_secuencias "$URL" | sed 's/^/seq:/'; } | diff "$ANTES" - >/dev/null || fallo "una restauración fallida modificó la base"
ok "si pg_restore falla, no toca la base y sale con error"

# TLS: una URL sin sslmode se fuerza a require; una con sslmode se respeta.
[ "$(bkp_url_segura 'postgresql://u:p@h:5432/postgres')" = 'postgresql://u:p@h:5432/postgres?sslmode=require' ] || fallo "bkp_url_segura sin consulta"
[ "$(bkp_url_segura 'postgresql://u:p@h/postgres?application_name=x')" = 'postgresql://u:p@h/postgres?application_name=x&sslmode=require' ] || fallo "bkp_url_segura con consulta"
[ "$(bkp_url_segura 'postgresql://u:p@h/postgres?sslmode=disable')" = 'postgresql://u:p@h/postgres?sslmode=disable' ] || fallo "bkp_url_segura respeta sslmode"
ok "las conexiones sin sslmode se fuerzan a TLS (require)"

# --- 2. Prueba del destino
bash scripts/backup.sh --probar-destino 2>/dev/null || fallo "--probar-destino"
ok "destino: subir, listar, bajar y borrar"

# --- 3. Rotación: 7 corridas en 5 meses (ago a dic): quedan 4 semanales y 3 mensuales
rm -rf "$TMP/destino"
for f in 20260803-030000 20260907-030000 20261005-030000 20261102-030000 20261207-030000 20261214-030000 20261221-030000; do
  BACKUP_AHORA="$f" bash scripts/backup.sh 2>"$TMP/backup.log" || { cat "$TMP/backup.log" >&2; fallo "backup.sh $f"; }
done
SEM="$(cd "$TMP/destino" && find semanal -type f | LC_ALL=C sort | sed -E 's#.*db-([0-9]{8}).*#\1#' | paste -sd' ')"
MEN="$(cd "$TMP/destino" && find mensual -type f | LC_ALL=C sort | sed -E 's#.*db-([0-9]{8}).*#\1#' | paste -sd' ')"
[ "$SEM" = "20261102 20261207 20261214 20261221" ] || fallo "semanales inesperadas: $SEM"
[ "$MEN" = "20261005 20261102 20261207" ] || fallo "mensuales inesperadas: $MEN"
ok "rotación: semanales [$SEM], mensuales [$MEN]"
echo "[prueba backup] TODO OK"
