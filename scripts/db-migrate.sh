#!/usr/bin/env bash
# Aplica supabase/migrations/*.sql en orden sobre la base de $PG* (dentro del contenedor `cli`).
# Se invoca con `bash scripts/db-migrate.sh` (git en Windows no preserva el bit +x).
set -euo pipefail
cd "$(dirname "$0")/.."
# Stubs de Storage solo para la base de pruebas local (ver scripts/db-bootstrap.sql).
PGUSER=supabase_admin psql -v ON_ERROR_STOP=1 -q -f scripts/db-bootstrap.sql >/dev/null
for f in supabase/migrations/*.sql; do
  psql -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null || { echo "FALLÓ la migración $f" >&2; exit 1; }
done
echo "migraciones aplicadas: $(ls supabase/migrations/*.sql | wc -l)"
