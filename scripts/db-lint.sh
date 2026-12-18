#!/usr/bin/env bash
# Lint de la base con la Supabase CLI (requiere la base ya migrada).
set -euo pipefail
supabase db lint --db-url "$DB_URL" --level warning
