#!/usr/bin/env bash
# Regla de lifecycle de la papelera del histórico de fotos (backend-supabase#27, R2-08). POR DEFECTO SOLO INFORMA.
#
# Lo que el archivado elimina del histórico se copia primero a `_papelera/<clave>` en el mismo bucket (Edge Function
# `archivar-fotos-historico`). R2 no tiene papelera ni versionado: la «papelera» es esta regla, que borra lo que está bajo ese
# prefijo a los PAPELERA_DIAS días de su copia (decisión de Cristian, 18/12/2026, «Papelera»: 7 días; la auditoría proponía 30).
# Es la única regla de lifecycle que encaja con el bucket: el resto del bucket NO se borra por edad (las fotos del histórico que se
# conservan y las recientes se quedan).
#
# Uso:   R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh              # informe: reglas actuales y qué agregaría
#        R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh --aplicar    # agrega la regla (con wrangler, ya autenticado)
# Env:   R2_BUCKET        bucket de las fotos (obligatorio)
#        PAPELERA_DIAS    días en la papelera (default 7)
#        PAPELERA_REGLA   nombre de la regla (default papelera-historico)
#        WRANGLER         comando de wrangler (default «npx wrangler»; Cloudflare ya autenticado con un token que pueda editar el bucket)
# Nunca usa `lifecycle set` ni `replace`: pisan TODAS las reglas del bucket. Solo `list` y `add` (agrega una regla sin tocar las otras).
# Si la regla ya está, no hace nada. Aplicarla en el bucket real lo hace Cristian (o infra con su OK): ver docs/archivado-historico.md.
set -euo pipefail
export LC_ALL=C

APLICAR=0
for a in "$@"; do
  case "$a" in
    --aplicar) APLICAR=1 ;;
    *) echo "opción desconocida: $a" >&2; exit 2 ;;
  esac
done
BUCKET="${R2_BUCKET:-}"
DIAS="${PAPELERA_DIAS:-7}"
REGLA="${PAPELERA_REGLA:-papelera-historico}"
PREFIJO="_papelera/"
[ -n "$BUCKET" ] || { echo "falta R2_BUCKET (el bucket de las fotos)" >&2; exit 2; }
case "$BUCKET" in *[!a-z0-9-]*) echo "R2_BUCKET no es un nombre de bucket válido" >&2; exit 2 ;; esac
case "$DIAS" in ''|*[!0-9]*) echo "PAPELERA_DIAS tiene que ser un número entero" >&2; exit 2 ;; esac
[ "$DIAS" -ge 1 ] && [ "$DIAS" -le 365 ] || { echo "PAPELERA_DIAS tiene que estar entre 1 y 365" >&2; exit 2; }
case "$REGLA" in ''|*[!a-zA-Z0-9_-]*) echo "PAPELERA_REGLA solo puede llevar letras, números, - y _" >&2; exit 2 ;; esac
read -r -a W <<< "${WRANGLER:-npx wrangler}"

echo "bucket: $BUCKET"
echo "regla: $REGLA — borra lo que está bajo $PREFIJO a los $DIAS días"
ACTUAL="$("${W[@]}" r2 bucket lifecycle list "$BUCKET" 2>&1)" || { echo "no pude leer las reglas del bucket (¿wrangler autenticado?):" >&2; echo "$ACTUAL" >&2; exit 1; }
echo "--- reglas actuales ---"
echo "$ACTUAL"
echo "-----------------------"
if printf '%s\n' "$ACTUAL" | grep -qF -- "$REGLA"; then
  echo "la regla $REGLA ya está en el bucket: no hago nada. Revisá arriba que diga el prefijo $PREFIJO y $DIAS días."
  exit 0
fi
CMD=("${W[@]}" r2 bucket lifecycle add "$BUCKET" --name "$REGLA" --prefix "$PREFIJO" --expire-days "$DIAS")
if [ "$APLICAR" = 0 ]; then
  echo "MODO INFORME: no se cambió nada. Para agregar la regla:"
  echo "  R2_BUCKET=$BUCKET bash scripts/r2/lifecycle-papelera.sh --aplicar"
  echo "  (equivale a: ${CMD[*]})"
  exit 0
fi
"${CMD[@]}"
DESPUES="$("${W[@]}" r2 bucket lifecycle list "$BUCKET" 2>&1)" || { echo "agregué la regla pero no pude volver a leerla:" >&2; echo "$DESPUES" >&2; exit 1; }
if printf '%s\n' "$DESPUES" | grep -qF -- "$REGLA"; then
  echo "regla $REGLA aplicada: lo que está bajo $PREFIJO se borra a los $DIAS días."
else
  echo "agregué la regla pero no aparece en la lista: revisala a mano en el panel de Cloudflare" >&2
  exit 1
fi
