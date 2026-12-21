#!/usr/bin/env bash
# Reset completo del Supabase local (el de `supabase start`). Reemplaza a reset-supabase.ps1.
#
# Pasos: 1) `supabase db reset` (migraciones) · 2) usuario de debug con todos los roles · 3) seeds de supabase/seed/ ·
#        4) verificación · 5) `supabase functions serve` en segundo plano.
#
# Uso:
#   bash scripts/reset-supabase.sh                          # reset completo
#   bash scripts/reset-supabase.sh --solo-seeds             # sin reset de la base: usuario de debug + seeds
#   bash scripts/reset-supabase.sh --sin-seeds              # sin seeds
#   bash scripts/reset-supabase.sh --sin-usuario-debug      # sin usuario de debug
#   bash scripts/reset-supabase.sh --sin-funciones          # sin Edge Functions
#   bash scripts/reset-supabase.sh --probar-seeds           # corre los seeds dentro de una transacción y la deshace (no ensucia la base)
#
# Requisitos: Supabase CLI y `supabase start` (las URLs y claves salen de `supabase status`, nada está escrito acá).
# Con `--solo-seeds` alcanza una base alcanzable por DB_URL o $PG* (por ejemplo la del contenedor `cli`).
# Solo corre contra el entorno local.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/local-lib.sh"

# Seeds adicionales, en orden, relativos a supabase/seed/. La CLI solo corre supabase/seed.sql sola; estos los corremos acá.
# El de debug_user.sql lo corre scripts/create-debug-user.sh. RESET_SEEDS="a.sql /ruta/b.sql" reemplaza la lista (para probar).
SEED_FILES=(test_mediciones.sql)
# shellcheck disable=SC2206
[ -z "${RESET_SEEDS:-}" ] || SEED_FILES=($RESET_SEEDS)

SEEDS_FALLIDOS=(); NO_SEED=0; NO_DEBUG_USER=0; NO_FUNCTIONS=0; SEED_ONLY=0; PROBAR_SEEDS=0
uso() { sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
for a in "$@"; do
  case "$a" in
    --sin-seeds) NO_SEED=1 ;;
    --sin-usuario-debug) NO_DEBUG_USER=1 ;;
    --sin-funciones) NO_FUNCTIONS=1 ;;
    --solo-seeds) SEED_ONLY=1 ;;
    --probar-seeds) PROBAR_SEEDS=1; SEED_ONLY=1; NO_DEBUG_USER=1; NO_FUNCTIONS=1 ;;
    -h | --ayuda | --help) uso; exit 0 ;;
    *) uso >&2; die "Opción desconocida: $a" ;;
  esac
done

resolver_entorno
exigir_local

paso() { echo; echo "[$1] $2"; }

# Seed por stdin (así sirve también con `docker exec` y conserva el UTF-8).
correr_seed() {
  local archivo="$1"
  if [ "$PROBAR_SEEDS" = 1 ]; then
    { echo 'BEGIN;'; cat "$archivo"; echo; echo 'ROLLBACK;'; } | psql_local
  else
    psql_local < "$archivo"
  fi
}

echo "============================================================"
echo "          RESET SUPABASE - LOCAL"
echo "============================================================"

paso "0/5" "Verificando el entorno..."
if [ "$SEED_ONLY" = 1 ]; then
  if [ -n "${DB_URL:-}" ]; then info "Base: DB_URL"; elif [ -n "${PGHOST:-}" ]; then info "Base: \$PG* (host $PGHOST)"; else info "Base: contenedor $DB_CONTAINER"; fi
else
  command -v supabase >/dev/null 2>&1 || die "Falta la Supabase CLI (https://supabase.com/docs/guides/local-development/cli/getting-started)."
  ESPERA_INTENTOS="${SUPABASE_ESPERA_INTENTOS:-24}"; ESPERA_SEGUNDOS="${SUPABASE_ESPERA_SEGUNDOS:-5}"
  for i in $(seq 1 "$ESPERA_INTENTOS"); do
    api_disponible && break
    [ "$i" -lt "$ESPERA_INTENTOS" ] || die "Supabase no está corriendo en ${API_URL:-<sin API_URL>}. Iniciala: cd $LOCAL_REPO_DIR && supabase start"
    info "Esperando la salud de Auth ($i/$ESPERA_INTENTOS)..."; sleep "$ESPERA_SEGUNDOS"
    resolver_entorno
  done
  info "Supabase corriendo en $API_URL"
fi

if [ "$SEED_ONLY" = 0 ]; then
  paso "1/5" "Reseteando la base de datos (supabase db reset)..."
  ok=0
  for intento in 1 2; do
    if (cd "$LOCAL_REPO_DIR" && supabase db reset --no-seed); then ok=1; break; fi
    [ "$intento" = 2 ] || { info "Falló el intento $intento/2: reintento tras esperar la salud de los servicios..."; sleep 5; }
  done
  [ "$ok" = 1 ] || die "Falló supabase db reset."
  info "Base reseteada y migraciones aplicadas."
else
  paso "1/5" "Reset omitido (--solo-seeds)"
fi

if [ "$NO_DEBUG_USER" = 0 ]; then
  paso "2/5" "Creando el usuario de debug y asignando todos los roles..."
  bash "$LOCAL_LIB_DIR/create-debug-user.sh" --todos-los-roles
else
  paso "2/5" "Usuario de debug omitido (--sin-usuario-debug)"
fi

if [ "$NO_SEED" = 0 ]; then
  paso "3/5" "Ejecutando los seeds..."
  SEEDS_FALLIDOS=()
  for f in "${SEED_FILES[@]}"; do
    case "$f" in /*) ruta="$f" ;; *) ruta="$LOCAL_REPO_DIR/supabase/seed/$f" ;; esac
    [ -f "$ruta" ] || die "No está el seed $f."
    info "-> $f"
    # Un seed que falla no frena a los demás (como el script de PowerShell original), pero el reset termina con error.
    correr_seed "$ruta" || { echo "  [ERROR] Falló el seed $f" >&2; SEEDS_FALLIDOS+=("$f"); }
  done
  if [ "$PROBAR_SEEDS" = 1 ]; then info "Seeds probados dentro de una transacción deshecha: no quedó nada."; else info "Seeds corridos."; fi
else
  paso "3/5" "Seeds omitidos (--sin-seeds)"
fi

paso "4/5" "Verificación final..."
[ "$(psql_valor -c 'SELECT 1')" = 1 ] || die "La base no responde."
info "Base de datos respondiendo."

if [ "$NO_FUNCTIONS" = 0 ]; then
  paso "5/5" "Iniciando las Edge Functions..."
  LOG="${TMPDIR:-/tmp}/gustagua-functions-serve.log"
  ENV_FILE="$LOCAL_REPO_DIR/supabase/.env.local"
  if [ -f "$ENV_FILE" ]; then
    info "Secrets de supabase/.env.local"
    (cd "$LOCAL_REPO_DIR" && nohup supabase functions serve --env-file supabase/.env.local >"$LOG" 2>&1 &)
  else
    info "AVISO: no hay supabase/.env.local, las funciones arrancan sin secrets (FCM, etc.)."
    (cd "$LOCAL_REPO_DIR" && nohup supabase functions serve >"$LOG" 2>&1 &)
  fi
  info "Funciones en segundo plano (log: $LOG): $API_URL/functions/v1/<función>"
else
  paso "5/5" "Edge Functions omitidas (--sin-funciones)"
fi

echo
echo "============================================================"
echo "  RESET COMPLETADO"
echo "============================================================"
[ -z "${API_URL:-}" ] || echo "  API: $API_URL"
[ "$NO_DEBUG_USER" = 1 ] || echo "  Usuario de debug: debug@debug.com / debug"
if [ "${#SEEDS_FALLIDOS[@]}" -gt 0 ]; then
  echo "  [ERROR] Seeds que fallaron: ${SEEDS_FALLIDOS[*]}" >&2
  exit 1
fi
