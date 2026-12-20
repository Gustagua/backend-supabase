#!/usr/bin/env bash
# Corre los tests pgTAP de supabase/tests/*.sql contra la base de $PG*.
set -euo pipefail
cd "$(dirname "$0")/.."
pg_prove -v supabase/tests/*.sql
