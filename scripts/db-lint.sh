#!/usr/bin/env bash
# Lint de la base con la Supabase CLI (requiere la base ya migrada; dentro del contenedor `cli`).
# Dos pasos, los dos en un workdir vacío (el config.toml del repo usa `[inbucket]`, que la CLI 3.x ya
# no acepta, y con `--db-url` no hace falta la config del proyecto):
#  1. `db lint` (plpgsql_check): errores de tipos y de compilación del PL/pgSQL, solo de los schemas de
#     negocio. Es informativo: ya traía avisos y errores que no son de este check.
#  2. `db advisors --type security` (linter de Supabase): FALLA si aparece `function_search_path_mutable`
#     (función sin search_path fijo). Es el criterio del issue #9; 00_esquema.sql lo exige también.
set -euo pipefail
: "${DB_URL:=postgresql://${PGUSER:-postgres}:${PGPASSWORD:-postgres}@${PGHOST:-db}:${PGPORT:-5432}/${PGDATABASE:-postgres}?sslmode=disable}"
workdir="$(mktemp -d)"
informe="$(mktemp)"
advisors="$(mktemp)"
trap 'rm -rf "$workdir" "$informe" "$advisors"' EXIT

supabase db lint --workdir "$workdir" --db-url "$DB_URL" --level warning --fail-on none \
  --schema audit,clients,notifications,pileteria,public,stock,trabajos,worker >"$informe"
echo "db-lint: $(grep -c '"level": "warning"' "$informe" || true) avisos y $(grep -c '"level": "error"' "$informe" || true) errores de plpgsql_check (preexistentes, no bloquean)"

supabase db advisors --workdir "$workdir" --db-url "$DB_URL" --type security --level warn \
  --output-format json >"$advisors"
n="$({ grep -o '"name":"function_search_path_mutable"' "$advisors" || true; } | wc -l)"
if [ "$n" -gt 0 ]; then
  echo "db-lint: FALLÓ, $n funciones con function_search_path_mutable:" >&2
  grep -o 'Function `[^`]*`' "$advisors" >&2 || true
  exit 1
fi
echo "db-lint: sin avisos function_search_path_mutable"
