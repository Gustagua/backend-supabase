#!/usr/bin/env bash
# Lint de la base con la Supabase CLI (requiere la base ya migrada; dentro del contenedor `cli`).
# - Corre en un workdir vacío: el config.toml del repo usa `[inbucket]`, que la CLI 3.x ya no acepta,
#   y `db lint --db-url` no necesita la config del proyecto.
# - Solo los schemas de negocio (no el pgTAP de `extensions`, que ya trae errores propios).
# - No falla por los avisos y errores de plpgsql_check que ya existían (se listan en el informe);
#   sí falla si aparece cualquier aviso de search_path (`function_search_path_mutable`): ese
#   invariante lo exige además 00_esquema.sql.
set -euo pipefail
: "${DB_URL:=postgresql://${PGUSER:-postgres}:${PGPASSWORD:-postgres}@${PGHOST:-db}:${PGPORT:-5432}/${PGDATABASE:-postgres}?sslmode=disable}"
workdir="$(mktemp -d)"
informe="$(mktemp)"
trap 'rm -rf "$workdir" "$informe"' EXIT
supabase db lint --workdir "$workdir" --db-url "$DB_URL" --level warning --fail-on none \
  --schema audit,clients,notifications,pileteria,public,stock,trabajos,worker >"$informe"
echo "db-lint: $(grep -c '"level": "warning"' "$informe" || true) avisos y $(grep -c '"level": "error"' "$informe" || true) errores de plpgsql_check (preexistentes, no bloquean)"
if grep -qi 'search_path' "$informe"; then
  echo "db-lint: FALLÓ, hay avisos de search_path (function_search_path_mutable):" >&2
  grep -i 'search_path' "$informe" >&2
  exit 1
fi
