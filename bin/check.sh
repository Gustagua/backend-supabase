#!/usr/bin/env bash
# Check del repo: tests Deno de las Edge Functions + Postgres de Supabase desde cero + migraciones + pgTAP; hace `down -v` antes y después.
# Desde la raíz: bash bin/check.sh   (con la cola de la PC: docker-slot.sh backend-supabase -- bash bin/check.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
C="docker compose -f compose.dev.yml"
trap '$C down -v --remove-orphans >/dev/null 2>&1 || true' EXIT
$C down -v --remove-orphans >/dev/null 2>&1 || true
$C run --rm cli bash scripts/db-migrate.sh
$C run --rm cli bash scripts/db-test.sh
$C run --rm deno test --allow-env supabase/functions/
