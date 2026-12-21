#!/usr/bin/env bash
# Funciones comunes de los scripts de entorno local (create-debug-user.sh, reset-supabase.sh, send-test-notification.sh,
# create-user.sh). Se usa con `source`; no se ejecuta solo.
#
# Dónde corre: dentro del contenedor `cli` (`docker compose -f compose.dev.yml run --rm cli bash scripts/<script>.sh`) o en
# un host con la Supabase CLI y `supabase start` (ahí las claves salen de `supabase status`). Ninguna clave va escrita en el repo.
#
# De dónde salen las URLs y claves (en este orden, la primera que exista):
#   1. variables de entorno: SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, DB_URL
#   2. `supabase status -o env` (API_URL, SERVICE_ROLE_KEY, DB_URL), si la CLI está y el stack local corre
#   3. la base de $PG* (la del contenedor `cli`); sin URL ni clave de la API, los scripts que solo necesitan la base siguen andando.

LOCAL_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_REPO_DIR="$(cd "$LOCAL_LIB_DIR/.." && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "  $*"; }

# json_esc "<texto>": escapa un texto para meterlo entre comillas en un JSON (rechaza caracteres de control).
json_esc() {
  case "$1" in *[[:cntrl:]]*) die "El valor tiene caracteres de control (saltos de línea o tabulaciones): $(printf '%q' "$1")" ;; esac
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# rechazar_control VAR...: corta si alguna de las variables nombradas tiene saltos de línea u otros caracteres de control
# (se valida de entrada, en el shell principal, para no armar un JSON roto a mitad de camino).
rechazar_control() {
  local v
  for v in "$@"; do
    case "${!v:-}" in *[[:cntrl:]]*) die "El valor de $v tiene caracteres de control (saltos de línea o tabulaciones)." ;; esac
  done
}

# json_array "a,b,c": lista separada por comas -> ["a","b","c"] (vacío -> [])
json_array() {
  local lista="$1" out="" item rest="$1,"
  [ -n "$lista" ] || { printf '[]'; return; }
  while [ -n "$rest" ]; do
    item="${rest%%,*}"; rest="${rest#*,}"
    [ -n "$item" ] || continue
    out="${out:+$out,}\"$(json_esc "$item")\""
  done
  printf '[%s]' "$out"
}

# primer_id: lee JSON por stdin y devuelve el primer "id" con forma de UUID.
primer_id() { sed -n 's/.*"id" *: *"\([0-9a-fA-F]\{8\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{4\}-[0-9a-fA-F]\{12\}\)".*/\1/p' | head -n 1; }

# es_uuid "<texto>"
es_uuid() { [[ "$1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; }

# host_de_url "<url>": el host de una URL http(s) o postgresql (sin usuario, puerto ni ruta).
host_de_url() {
  printf '%s' "$1" | sed -e 's#^[a-zA-Z0-9+.-]*://##' -e 's#^[^@/]*@##' -e 's#[/?].*$##' -e 's#:[0-9]*$##'
}

# es_host_local "<host>": solo la máquina propia o el servicio `db` de compose. Los scripts de debug crean usuarios con
# contraseña conocida: jamás contra un proyecto en la nube.
es_host_local() {
  case "$1" in localhost | 127.0.0.1 | ::1 | db | host.docker.internal | "") return 0 ;; *) return 1 ;; esac
}

# resolver_entorno: completa API_URL, SERVICE_ROLE_KEY y DB_URL (vacías si no hay de dónde sacarlas).
resolver_entorno() {
  API_URL="${SUPABASE_URL:-}"
  SERVICE_ROLE_KEY="${SUPABASE_SERVICE_ROLE_KEY:-}"
  DB_URL="${DB_URL:-}"
  if { [ -z "$API_URL" ] || [ -z "$SERVICE_ROLE_KEY" ] || [ -z "$DB_URL" ]; } && command -v supabase >/dev/null 2>&1; then
    local st
    st="$(cd "$LOCAL_REPO_DIR" && supabase status -o env 2>/dev/null || true)"
    if [ -n "$st" ]; then
      _status_valor() { printf '%s\n' "$st" | sed -n "s/^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" | head -n 1; }
      [ -n "$API_URL" ] || API_URL="$(_status_valor API_URL)"
      [ -n "$SERVICE_ROLE_KEY" ] || SERVICE_ROLE_KEY="$(_status_valor SERVICE_ROLE_KEY)"
      [ -n "$DB_URL" ] || DB_URL="$(_status_valor DB_URL)"
    fi
  fi
  API_URL="${API_URL%/}"
  DB_CONTAINER="${DB_CONTAINER:-supabase_db_$(sed -n 's/^project_id *= *"\([^"]*\)".*/\1/p' "$LOCAL_REPO_DIR/supabase/config.toml" 2>/dev/null | head -n 1)}"
}

# api_disponible: la API (Auth) local responde.
api_disponible() {
  [ -n "${API_URL:-}" ] && [ -n "${SERVICE_ROLE_KEY:-}" ] || return 1
  curl -fsS --max-time 5 -o /dev/null -H "apikey: $SERVICE_ROLE_KEY" "$API_URL/auth/v1/health" 2>/dev/null
}

# exigir_local: corta si la API o la base apuntan fuera de la máquina.
exigir_local() {
  local h
  if [ -n "${API_URL:-}" ]; then
    h="$(host_de_url "$API_URL")"
    es_host_local "$h" || die "Este script solo corre contra el entorno local: API_URL apunta a '$h'."
  fi
  if [ -n "${DB_URL:-}" ]; then
    h="$(host_de_url "$DB_URL")"
    es_host_local "$h" || die "Este script solo corre contra el entorno local: DB_URL apunta a '$h'."
  elif [ -n "${PGHOST:-}" ]; then
    es_host_local "$PGHOST" || die "Este script solo corre contra el entorno local: PGHOST es '$PGHOST'."
  fi
}

# psql_local [args de psql]: corre psql contra la base local; el SQL va por stdin. Usa DB_URL, o $PG*, o el contenedor de
# la base de `supabase start` (docker exec) si no hay psql en el host.
psql_local() {
  if command -v psql >/dev/null 2>&1 && { [ -n "${DB_URL:-}" ] || [ -n "${PGHOST:-}" ]; }; then
    if [ -n "${DB_URL:-}" ]; then PGCLIENTENCODING=UTF8 psql "$DB_URL" -v ON_ERROR_STOP=1 -q "$@"
    else PGCLIENTENCODING=UTF8 psql -v ON_ERROR_STOP=1 -q "$@"; fi
  elif command -v docker >/dev/null 2>&1; then
    docker exec -i -e PGCLIENTENCODING=UTF8 "$DB_CONTAINER" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -q "$@"
  else
    die "No hay cómo hablar con la base: falta psql (o Docker) y no hay DB_URL ni \$PGHOST."
  fi
}

# Valores simples de la base (una sola columna/fila), sin cabeceras.
psql_valor() { psql_local -t -A "$@" | sed -e 's/[[:space:]]*$//' | head -n 1; }

# api_llamar <método> <url> [<cuerpo json>] [<cabecera extra>...]
# Deja el cuerpo en $API_CUERPO y el código HTTP en $API_CODIGO (0 si no hubo conexión). Usa SERVICE_ROLE_KEY.
api_llamar() {
  local metodo="$1" url="$2" cuerpo="$3"; shift 3
  local tmp args=(-sS --max-time 30 -w '%{http_code}' -X "$metodo"
    -H "Authorization: Bearer $SERVICE_ROLE_KEY" -H "apikey: $SERVICE_ROLE_KEY" -H 'Content-Type: application/json')
  local h; for h in "$@"; do args+=(-H "$h"); done
  tmp="$(mktemp)"
  args+=(-o "$tmp")
  [ -z "$cuerpo" ] || args+=(--data-binary "$cuerpo")
  API_CODIGO="$(curl "${args[@]}" "$url" 2>"$tmp.err")" || API_CODIGO=0
  API_CUERPO="$(cat "$tmp" 2>/dev/null)"
  [ "$API_CODIGO" != 0 ] || API_CUERPO="$(cat "$tmp.err" 2>/dev/null)"
  rm -f "$tmp" "$tmp.err"
}

# leer_password "<variable de entorno>" "<aviso>": toma la contraseña de la variable de entorno o la pide sin eco.
# Nunca va por línea de comandos (se vería en `ps`).
leer_password() {
  local var="$1" etiqueta="$2" p1 p2
  if [ -n "${!var:-}" ]; then printf '%s' "${!var}"; return; fi
  [ -t 0 ] || die "Falta la contraseña ($etiqueta): definí la variable de entorno $var o corré el script en una terminal."
  while :; do
    read -rsp "  $etiqueta (mínimo 6 caracteres): " p1 >&2; echo >&2
    read -rsp "  Confirmar: " p2 >&2; echo >&2
    [ "$p1" = "$p2" ] || { echo "  * No coinciden." >&2; continue; }
    [ "${#p1}" -ge 6 ] || { echo "  * Mínimo 6 caracteres." >&2; continue; }
    printf '%s' "$p1"; return
  done
}
