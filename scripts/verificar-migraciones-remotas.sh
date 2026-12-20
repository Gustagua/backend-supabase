#!/usr/bin/env bash
# Compara el historial de migraciones de un proyecto de Supabase (staging o producción) con supabase/migrations/ del repo.
# Solo lee: un SELECT sobre supabase_migrations.schema_migrations. Sale con 0 si coinciden, 1 si difieren y 2 si no pudo leer.
#
#   DATABASE_URL='postgresql://…' bash scripts/verificar-migraciones-remotas.sh    # proyecto remoto
#   bash scripts/verificar-migraciones-remotas.sh                                  # sin DATABASE_URL usa PGHOST/PGUSER/… (base local)
#
# DATABASE_URL lleva la contraseña: viene del entorno de quien lo corre (Cristian o infra) y nunca se escribe en el repo, un issue ni un
# log. Si la URL no dice nada de TLS se fuerza sslmode=require. Ver docs/deploy.md.
set -euo pipefail
cd "$(dirname "$0")/.."

DIR="${MIGRACIONES_DIR:-supabase/migrations}"
CONSULTA='select version from supabase_migrations.schema_migrations order by version'

conexion=()
if [ -n "${DATABASE_URL:-}" ]; then
  url="$DATABASE_URL"
  case "$url" in postgres://*|postgresql://*) ;; *) echo "DATABASE_URL tiene que ser una URL postgresql://…" >&2; exit 2 ;;
  esac
  case "$url" in
    *sslmode=*) ;;
    *\?*) url="$url&sslmode=require" ;;
    *) url="$url?sslmode=require" ;;
  esac
  conexion=("$url")
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! psql "${conexion[@]}" -v ON_ERROR_STOP=1 -Atq -c "$CONSULTA" > "$tmp/remoto.txt" 2> "$tmp/err.txt"; then
  echo "no pude leer supabase_migrations.schema_migrations (¿la URL y la contraseña son del proyecto? ¿la integración ya aplicó migraciones?):" >&2
  # El mensaje de psql no incluye la contraseña; se muestra solo la primera línea.
  head -n 1 "$tmp/err.txt" >&2
  exit 2
fi
sort -o "$tmp/remoto.txt" "$tmp/remoto.txt"

find "$DIR" -maxdepth 1 -name '*.sql' -printf '%f\n' | sed -E 's/^([0-9]+)_.*/\1/' | sort > "$tmp/repo.txt"

solo_repo="$(comm -23 "$tmp/repo.txt" "$tmp/remoto.txt")"
solo_remoto="$(comm -13 "$tmp/repo.txt" "$tmp/remoto.txt")"

if [ -z "$solo_repo" ] && [ -z "$solo_remoto" ]; then
  echo "historial de migraciones: coincide ($(wc -l < "$tmp/repo.txt") migraciones, la última $(tail -n 1 "$tmp/repo.txt"))"
  exit 0
fi
if [ -n "$solo_repo" ]; then
  echo "En el repo y NO aplicadas en el remoto:" >&2
  printf '  %s\n' $solo_repo >&2
fi
if [ -n "$solo_remoto" ]; then
  echo "Aplicadas en el remoto y NO en el repo (alguien las aplicó a mano o el repo está atrasado):" >&2
  printf '  %s\n' $solo_remoto >&2
fi
exit 1
