#!/usr/bin/env bash
# Corre las consultas SQL de solo lectura de scripts/r2/sql/ (01 a 12) contra la base y muestra los resultados agregados.
# La sesión se abre en modo SOLO LECTURA (default_transaction_read_only): aunque una consulta escribiera, Postgres la rechaza.
#
# Uso:   R2_DB_URL='postgresql://…' bash scripts/r2/consultas.sh
# Env:   R2_DB_URL   cadena de conexión (de Supabase: Project Settings → Database). Nunca va en un archivo del repo ni en un comentario:
#                    se lee solo de esta variable de entorno y no se imprime. (psql la recibe como argumento: mientras corre, se ve en la lista
#                    de procesos de tu usuario; en una PC compartida usá el SQL Editor de Supabase.)
#        SALIDA      si está definida, además guarda el resultado en $SALIDA/consultas.txt
# Sin acceso a la base, pegá cada archivo de sql/ en el SQL Editor de Supabase (son SELECT de una sola sentencia).
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${R2_DB_URL:?falta R2_DB_URL (cadena de conexión; ver scripts/r2/README.md)}"
command -v psql >/dev/null || { echo "falta psql (cliente de Postgres)" >&2; exit 2; }
export PGOPTIONS="-c default_transaction_read_only=on ${PGOPTIONS:-}"
correr() {
  local f titulo
  for f in scripts/r2/sql/[01]?_*.sql; do
    titulo="$(head -1 "$f" | sed 's/^-- *//')"
    echo "== $(basename "$f" .sql | sed 's/_/ /g'): $titulo =="
    psql -X -q -v ON_ERROR_STOP=1 -P pager=off -P footer=off -f "$f" "$R2_DB_URL"
    echo
  done
}
if [ -n "${SALIDA:-}" ]; then mkdir -p "$SALIDA"; correr | tee "$SALIDA/consultas.txt"; else correr; fi
