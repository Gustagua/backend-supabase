#!/usr/bin/env bash
# Carga los secrets de FCM (push) con `supabase secrets set`. Reemplaza a setup-fcm-secrets.ps1.
#
# Uso:  bash scripts/setup-fcm-secrets.sh <ruta al service-account.json> [<project id de Firebase>]
#   o:  FCM_SERVICE_ACCOUNT_PATH=<ruta> FCM_PROJECT_ID=<id> bash scripts/setup-fcm-secrets.sh
#
# OJO: `supabase secrets set` escribe en el proyecto de Supabase LINKEADO (`supabase link`), no en el local. Para el local, los
# mismos nombres van en supabase/.env.local (ignorado por git) y se usan con `supabase functions serve --env-file`.
# El archivo del service account es un secreto: no va al repo, ni a un issue, ni a un comentario.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/local-lib.sh"

SA_PATH="${1:-${FCM_SERVICE_ACCOUNT_PATH:-}}"
PROJECT_ID="${2:-${FCM_PROJECT_ID:-gustagua-gpg}}"
case "$SA_PATH" in -h | --ayuda | --help) sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;; esac

command -v supabase >/dev/null 2>&1 || die "Falta la Supabase CLI."
[ -n "$SA_PATH" ] || die "Falta la ruta al service-account.json (primer argumento o FCM_SERVICE_ACCOUNT_PATH)."
[ -f "$SA_PATH" ] || die "No existe el archivo: $SA_PATH"
grep -q '"private_key"' "$SA_PATH" || die "$SA_PATH no parece un service account de Firebase (no tiene private_key)."

echo "=== SETUP FCM SECRETS ==="
# Por archivo temporal (0600) y no por línea de comandos: así el secreto no se ve en `ps`.
TMP_ENV="$(umask 077; mktemp)"
trap 'rm -f "$TMP_ENV"' EXIT
{
  printf 'FCM_PROJECT_ID=%s\n' "$PROJECT_ID"
  printf 'FCM_SERVICE_ACCOUNT=%s\n' "$(base64 < "$SA_PATH" | tr -d '\n')"
} > "$TMP_ENV"
(cd "$LOCAL_REPO_DIR" && supabase secrets set --env-file "$TMP_ENV")
echo "OK: FCM_PROJECT_ID y FCM_SERVICE_ACCOUNT"
echo "Redeployá o reiniciá las Edge Functions para que los tomen (local: supabase functions serve --env-file supabase/.env.local)."
