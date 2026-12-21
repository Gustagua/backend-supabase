#!/usr/bin/env bash
# Manda una notificación de prueba a un usuario llamando a la Edge Function `notify` del entorno LOCAL (con la service role).
# Reemplaza a send-test-notification.ps1. La clave sale de `supabase status` (o de SUPABASE_SERVICE_ROLE_KEY), no está escrita acá.
#
# Uso:
#   bash scripts/send-test-notification.sh                                   # al usuario debug@debug.com
#   bash scripts/send-test-notification.sh --user-id <uuid> --channels inapp,push --priority high
#   bash scripts/send-test-notification.sh --interactivo                      # elige usuario, canales, prioridad, título y cuerpo
#   bash scripts/send-test-notification.sh --simular                          # muestra la llamada y NO la manda
#
# Opciones: --user-id <uuid> · --title <t> · --body <b> · --priority low|normal|high|critical · --category <c> ·
#           --channels inapp,push · --interactivo · --simular
# Requisitos: `supabase start` y `supabase functions serve --env-file supabase/.env.local` (en otra terminal o con reset-supabase.sh).
# Solo corre contra el entorno local.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/local-lib.sh"

USER_ID=""; TITLE="Notificación de prueba"; BODY="Esta es una notificación de prueba"
PRIORITY="normal"; CATEGORY="system"; CHANNELS="inapp"; INTERACTIVO=0; SIMULAR=0

uso() { sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --user-id) USER_ID="${2:?falta el valor de --user-id}"; shift 2 ;;
    --title) TITLE="${2:?falta el valor de --title}"; shift 2 ;;
    --body) BODY="${2:?falta el valor de --body}"; shift 2 ;;
    --priority) PRIORITY="${2:?falta el valor de --priority}"; shift 2 ;;
    --category) CATEGORY="${2:?falta el valor de --category}"; shift 2 ;;
    --channels) CHANNELS="${2:?falta el valor de --channels}"; shift 2 ;;
    --interactivo) INTERACTIVO=1; shift ;;
    --simular) SIMULAR=1; shift ;;
    -h | --ayuda | --help) uso; exit 0 ;;
    *) uso >&2; die "Opción desconocida: $1" ;;
  esac
done
case "$PRIORITY" in low | normal | high | critical) ;; *) die "--priority tiene que ser low, normal, high o critical (vino '$PRIORITY')." ;; esac

rechazar_control TITLE BODY CATEGORY CHANNELS USER_ID
resolver_entorno
exigir_local

if [ "$INTERACTIVO" = 1 ]; then
  [ -t 0 ] || die "--interactivo necesita una terminal."
  echo "--- Modo interactivo ---"
  mapfile -t filas < <(psql_local -t -A -F '|' -c "SELECT id, nombre, email FROM worker.profiles ORDER BY nombre LIMIT 10")
  [ "${#filas[@]}" -gt 0 ] || die "No hay usuarios en worker.profiles."
  echo "Usuarios disponibles:"
  for i in "${!filas[@]}"; do IFS='|' read -r _ nombre email <<<"${filas[$i]}"; echo "  [$((i + 1))] $nombre ($email)"; done
  read -rp "Selecciona usuario (1-${#filas[@]}): " sel
  [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#filas[@]}" ] || die "Selección inválida."
  USER_ID="${filas[$((sel - 1))]%%|*}"
  echo "Canales: [1] inapp  [2] push  [3] inapp + push"
  read -rp "Selecciona canal(es) (1-3, default 1): " sel
  case "$sel" in 2) CHANNELS="push" ;; 3) CHANNELS="inapp,push" ;; *) CHANNELS="inapp" ;; esac
  echo "Prioridades: [1] low  [2] normal  [3] high  [4] critical"
  read -rp "Selecciona prioridad (1-4, default 2): " sel
  case "$sel" in 1) PRIORITY="low" ;; 3) PRIORITY="high" ;; 4) PRIORITY="critical" ;; *) PRIORITY="normal" ;; esac
  read -rp "Título (Enter para el default): " t; [ -z "$t" ] || TITLE="$t"
  read -rp "Cuerpo (Enter para el default): " b; [ -z "$b" ] || BODY="$b"
fi

if [ -z "$USER_ID" ]; then
  echo "Buscando el usuario debug..."
  USER_ID="$(psql_valor -c "SELECT id FROM worker.profiles WHERE email = 'debug@debug.com'")"
  [ -n "$USER_ID" ] || die "No se encontró debug@debug.com: corré scripts/create-debug-user.sh o usá --interactivo / --user-id."
fi
es_uuid "$USER_ID" || die "El user-id no es un UUID válido: $USER_ID"

PAYLOAD="{\"recipient_id\":\"$USER_ID\",\"title\":\"$(json_esc "$TITLE")\",\"body\":\"$(json_esc "$BODY")\",\"priority\":\"$PRIORITY\",\"category\":\"$(json_esc "$CATEGORY")\",\"channels\":$(json_array "$CHANNELS"),\"source\":\"manual\",\"source_ref\":\"test-script\"}"

echo "Enviando notificación:"
echo "  Destinatario: $USER_ID"
echo "  Título: $TITLE"
echo "  Cuerpo: $BODY"
echo "  Prioridad: $PRIORITY"
echo "  Canales: $CHANNELS"

if [ "$SIMULAR" = 1 ]; then
  echo "POST ${API_URL:-<API_URL>}/functions/v1/notify"
  echo "$PAYLOAD"
  exit 0
fi

[ -n "$API_URL" ] && [ -n "$SERVICE_ROLE_KEY" ] || die "Faltan la URL y la clave de la API: corré con \`supabase start\` (leo \`supabase status\`) o definí SUPABASE_URL y SUPABASE_SERVICE_ROLE_KEY."
api_llamar POST "$API_URL/functions/v1/notify" "$PAYLOAD" 'Prefer: return=representation'
case "$API_CODIGO" in
  0) die "No hay conexión con $API_URL. ¿Corren las Edge Functions? Ejecutá: supabase functions serve --env-file supabase/.env.local" ;;
  2??) echo "Notificación enviada (HTTP $API_CODIGO):"; echo "$API_CUERPO" ;;
  *) die "La función notify respondió HTTP $API_CODIGO: $API_CUERPO" ;;
esac
