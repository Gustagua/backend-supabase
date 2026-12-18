#!/usr/bin/env bash
# Check del repo: tests Deno de las Edge Functions + Postgres de Supabase desde cero + migraciones + pgTAP; hace `down -v` antes y después.
# Desde la raíz: bash bin/check.sh   (con la cola de la PC: docker-slot.sh backend-supabase -- bash bin/check.sh)
#
# Modo CI (CI_SIN_COMPOSE=1, lo fija .forgejo/workflows/ci.yml): el job ya corre dentro de un contenedor con psql, pg_prove y deno,
# y la base (imagen de Supabase) es un servicio del job alcanzable por $PGHOST; no hay Docker anidado ni compose.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${CI_SIN_COMPOSE:-}" = "1" ]; then
  bash scripts/db-migrate.sh
  bash scripts/db-test.sh
  deno test --allow-env supabase/functions/
  exit 0
fi
C="docker compose -f compose.dev.yml"
trap '$C down -v --remove-orphans >/dev/null 2>&1 || true' EXIT
$C down -v --remove-orphans >/dev/null 2>&1 || true
$C run --rm cli bash scripts/db-migrate.sh
$C run --rm cli bash scripts/db-test.sh
$C run --rm deno test --allow-env supabase/functions/
