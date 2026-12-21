#!/usr/bin/env bash
# Carril de contrato (ya NO corre en el CI: Cristian sacó el job el 21/12/2026, backend-supabase#74; el carril se corre en local con
# `bash bin/contrato.sh` del mobile). Este script quedó como la variante sin Docker anidado de ese carril: la cola de reportes REAL del mobile
# (test/contrato/ de front-pileteria-pileteros-mobile) contra el backend DE ESTE PR.
#
#   CONTRATO_MOBILE_DIR=/ruta/al/mobile bash scripts/contrato-ci.sh
#
# Es el equivalente, sin Docker, de `bash bin/contrato.sh` del mobile (el job del CI corre DENTRO de un contenedor y no tiene
# Docker anidado): usa la misma carpeta de pruebas, los mismos datos (fixtures.sql, config-servidor.sql) y la misma versión de
# PostgREST, pero en el contenedor del job. La base es la de $PG* (servicio `db` del job, imagen de Supabase).
#
# Sin credenciales: el secreto JWT y la clave del rol `authenticator` se generan en cada corrida y no salen del job.
# Variables opcionales:
#   POSTGREST_BIN   binario de PostgREST ya descargado (para probar el script sin red); si no, se baja y se verifica el sha256.
#   CONTRATO_PRUEBAS  qué corre flutter test (por defecto test/contrato).
set -euo pipefail
cd "$(dirname "$0")/.."
BACKEND="$PWD"
# Sin CONTRATO_MOBILE_DIR (el job no pudo leer el mobile) solo hace la prueba de humo: migraciones del PR + PostgREST arriba.
MOBILE="${CONTRATO_MOBILE_DIR:-}"
HUMO=0
if [ -z "$MOBILE" ]; then
  HUMO=1
elif [ ! -f "$MOBILE/test/contrato/fixtures.sql" ]; then
  echo "No encuentro test/contrato/ en $MOBILE" >&2; exit 1
fi

POSTGREST_VERSION="v12.2.12"
POSTGREST_SHA256="5de4092f1719da3353c40bf96c8dec6913f2254a7cd0b61cc05f233153b557d5"
POSTGREST_URL="https://github.com/PostgREST/postgrest/releases/download/${POSTGREST_VERSION}/postgrest-${POSTGREST_VERSION}-linux-static-x86-64.tar.xz"
PUERTO=3000

T="$(mktemp -d)"
PID=""
trap '[ -z "$PID" ] || kill "$PID" 2>/dev/null || true; rm -rf "$T"' EXIT

JWT_SECRET="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
AUTH_PW="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"

echo "contrato: migraciones del PR ($(git -C "$BACKEND" rev-parse --short HEAD 2>/dev/null || echo 'sin git'))"
bash scripts/db-migrate.sh
if [ "$HUMO" = 1 ]; then
  PGUSER=supabase_admin psql -v ON_ERROR_STOP=1 -q -c "ALTER ROLE authenticator WITH PASSWORD '$AUTH_PW'"
else
  psql -v ON_ERROR_STOP=1 -q -f "$MOBILE/test/contrato/fixtures.sql"
  # `postgres` no puede fijar parámetros app.*: va como supabase_admin (igual que en el carril local).
  PGUSER=supabase_admin psql -v ON_ERROR_STOP=1 -q -v "pw=$AUTH_PW" -f "$MOBILE/test/contrato/config-servidor.sql"
fi

# PostgREST: el mismo que usa el carril local (postgrest/postgrest:v12.2.12), como binario estático del release oficial.
if [ -n "${POSTGREST_BIN:-}" ]; then
  BIN="$POSTGREST_BIN"
else
  curl -fsSL --retry 3 -o "$T/postgrest.tar.xz" "$POSTGREST_URL"
  echo "$POSTGREST_SHA256  $T/postgrest.tar.xz" | sha256sum -c - >/dev/null || { echo "El sha256 de PostgREST no coincide" >&2; exit 1; }
  tar -xJf "$T/postgrest.tar.xz" -C "$T"
  BIN="$T/postgrest"
fi

PGRST_DB_URI="postgres://authenticator:${AUTH_PW}@${PGHOST:?}:${PGPORT:-5432}/${PGDATABASE:-postgres}?sslmode=disable" \
PGRST_DB_SCHEMAS="public,pileteria" \
PGRST_DB_ANON_ROLE="anon" \
PGRST_JWT_SECRET="$JWT_SECRET" \
PGRST_SERVER_HOST="127.0.0.1" \
PGRST_SERVER_PORT="$PUERTO" \
  "$BIN" >"$T/postgrest.log" 2>&1 &
PID=$!

listo=0
for _ in $(seq 1 40); do
  if ! kill -0 "$PID" 2>/dev/null; then break; fi
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PUERTO/" || true)"
  if [ "$code" != "000" ]; then listo=1; break; fi
  sleep 0.5
done
if [ "$listo" != 1 ]; then
  echo "PostgREST no levantó:" >&2
  sed 's/^/  /' "$T/postgrest.log" >&2
  exit 1
fi
echo "contrato: PostgREST ${POSTGREST_VERSION} arriba en 127.0.0.1:$PUERTO"

if [ "$HUMO" = 1 ]; then
  # Que PostgREST arranque (cargó el schema `pileteria` de las migraciones del PR) y responda es toda la prueba.
  echo "::warning::Prueba de humo solamente (migraciones del PR + PostgREST). El test de contrato del mobile NO corrió."
  exit 0
fi

cd "$MOBILE"
export CONTRATO_REST_URL="http://127.0.0.1:$PUERTO" CONTRATO_JWT_SECRET="$JWT_SECRET"
flutter pub get >/dev/null
# shellcheck disable=SC2086
flutter test --reporter expanded ${CONTRATO_PRUEBAS:-test/contrato}
