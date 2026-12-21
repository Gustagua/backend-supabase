#!/usr/bin/env bash
# Limpieza de objetos huérfanos de R2 (backend-supabase#26, R2-09). POR DEFECTO SOLO INFORMA: arma el plan y no escribe nada en el bucket ni en la base.
#
# Qué es un huérfano (el plan nunca incluye otra cosa):
#   sin-registro          objeto de R2 sin fila en reporte_imagenes (por clave ni por URL) y sin subida registrada en fotos_subidas, con
#                         MÁS de R2_DIAS_RECIENTE días (default 7; el piso es 7: antes puede estar en vuelo entre el PUT y el reporte).
#   subida-sin-vincular   objeto de una subida registrada (firmada o subida) que pileteria.fotos_subidas_huerfanas lista como huérfana
#                         (más de R2_DIAS_SUBIDAS días sin reporte; default 3, decisión de Cristian del 21/12/2026) y cuyo objeto
#                         también tiene esa edad en R2. Nunca si ya existe un reporte con su clave.
#   Nunca entran: objetos con fila en la base, objetos de menos de la edad mínima, ni lo de R2_IGNORAR_PREFIJOS (default «_papelera/»).
#
# Uso:   bash scripts/r2/limpiar-huerfanos.sh [inventario.csv] [claves-db.txt] [subidas-huerfanas.txt]        # informe
#        R2_BUCKET=… R2_DB_URL=… R2_CONFIRMO_BORRAR=<n> bash scripts/r2/limpiar-huerfanos.sh --borrar --respaldo <carpeta>   # borra
#   inventario.csv         el de inventario.sh (default $SALIDA/r2-inventario.csv)
#   claves-db.txt          resultado de sql/90_claves_db.sql (o R2_DB_URL para consultar la base, en una sesión de solo lectura)
#   subidas-huerfanas.txt  resultado de sql/91_subidas_huerfanas.sql con dias=R2_DIAS_SUBIDAS (o R2_DB_URL). Sin él, solo se informa «sin-registro».
# Env:   R2_HOSTS, R2_PREFIJO_URL, R2_DIAS_RECIENTE, R2_IGNORAR_PREFIJOS, R2_AHORA, SALIDA: como en reconciliar.sh
#        R2_DIAS_SUBIDAS     plazo de las subidas sin vincular (default 3; piso 3)
# Borrado (--borrar) — todo esto es obligatorio, y NUNCA se hace sin que alguien lo pida con el flag:
#   --respaldo <carpeta>    antes de borrar cada objeto se copia ahí y se verifica su tamaño; si el respaldo falla, ese objeto no se borra
#   R2_BUCKET, R2_DB_URL    el borrado vuelve a medir el bucket y a consultar la base en el momento (no usa listas viejas)
#   R2_CONFIRMO_BORRAR=<n>  la cantidad de objetos del plan que se acaba de mostrar (si no coincide, no borra)
#   R2_BORRAR_TOPE          tope de objetos por corrida (default 200): si el plan lo supera, no borra nada
#   cruce por URL           si hay fotos que solo tienen URL (GMG) y R2_HOSTS no está definido, o alguna no encuentra su objeto (la URL no coincide con la clave), no borra nada (código 5)
#   R2_REMOTO               remoto de rclone CON permiso de escritura (default r2; el de las medidas es de solo lectura)
# Registro de lo borrado: $SALIDA/limpieza-huerfanos.log (fecha;resultado;clase;ruta;bytes;fecha-del-objeto). Lleva ids de usuarios: no se pega en un issue ni en un chat.
# Activar el borrado en producción lo confirma Cristian (y hace falta el respaldo). Ver scripts/r2/README.md.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
SALIDA="${SALIDA:-./r2-salida}"
BORRAR=0; RESPALDO=""; POS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --borrar) BORRAR=1 ;;
    --respaldo) shift; RESPALDO="${1:-}" ;;
    --*) echo "opción desconocida: $1" >&2; exit 2 ;;
    *) POS+=("$1") ;;
  esac
  shift || true
done
DIAS="${R2_DIAS_RECIENTE:-7}"; DIAS_SUB="${R2_DIAS_SUBIDAS:-3}"; TOPE="${R2_BORRAR_TOPE:-200}"
for v in "$DIAS" "$DIAS_SUB" "$TOPE"; do case "$v" in ''|*[!0-9]*) echo "los plazos y el tope tienen que ser números enteros" >&2; exit 2 ;; esac; done
[ "$DIAS" -ge 7 ] || { echo "R2_DIAS_RECIENTE no puede ser menor que 7: un objeto más nuevo puede estar en vuelo" >&2; exit 2; }
[ "$DIAS_SUB" -ge 3 ] || { echo "R2_DIAS_SUBIDAS no puede ser menor que 3 (plazo decidido por Cristian)" >&2; exit 2; }
mkdir -p "$SALIDA"
export R2_DIAS_RECIENTE="$DIAS"

if [ "$BORRAR" = 1 ]; then
  [ "${#POS[@]}" = 0 ] || { echo "con --borrar no se pasan listas: se mide el bucket y se consulta la base en el momento" >&2; exit 2; }
  [ -n "$RESPALDO" ] || { echo "--borrar exige --respaldo <carpeta>: sin respaldo no se borra" >&2; exit 2; }
  : "${R2_BUCKET:?--borrar necesita R2_BUCKET}"
  : "${R2_DB_URL:?--borrar necesita R2_DB_URL (consulta la base en el momento, en solo lectura)}"
fi
if [ "${R2_AHORA:-}" ]; then AHORA="$R2_AHORA"; else AHORA="$(date -u '+%Y-%m-%d %H:%M:%S')"; fi
CORTE_SUB="$(date -u -d "$AHORA UTC -$DIAS_SUB days" '+%Y-%m-%d %H:%M:%S')"
export R2_AHORA="$AHORA"

if [ "$BORRAR" = 1 ]; then
  R2_BUCKET="$R2_BUCKET" SALIDA="$SALIDA" bash scripts/r2/inventario.sh > /dev/null
  INV="$SALIDA/r2-inventario.csv"
  SUBIDAS=""
else
  INV="${POS[0]:-$SALIDA/r2-inventario.csv}"
  SUBIDAS="${POS[2]:-}"
fi
CLAVES="${POS[1]:-}"

# Subidas registradas y nunca vinculadas pasado el plazo (la base ya filtra: nunca las que tienen un reporte con su clave).
if [ -z "$SUBIDAS" ] && [ -n "${R2_DB_URL:-}" ]; then
  command -v psql >/dev/null || { echo "falta psql (cliente de Postgres)" >&2; exit 2; }
  PGOPTIONS="-c default_transaction_read_only=on ${PGOPTIONS:-}" \
    psql -X -q -At -v ON_ERROR_STOP=1 -v "dias=$DIAS_SUB" -f scripts/r2/sql/91_subidas_huerfanas.sql "$R2_DB_URL" > "$SALIDA/subidas-huerfanas.txt"
  SUBIDAS="$SALIDA/subidas-huerfanas.txt"
fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
if [ -n "$SUBIDAS" ]; then
  [ -f "$SUBIDAS" ] || { echo "no existe el archivo de subidas huérfanas: $SUBIDAS" >&2; exit 2; }
  tr -d '"\r' < "$SUBIDAS" | grep -v '^clave$' | grep -v '^$' > "$T/subidas.txt" || true
else
  : > "$T/subidas.txt"
  echo "AVISO: sin subidas-huerfanas.txt ni R2_DB_URL: no se consideran las subidas registradas de más de $DIAS_SUB días (solo «sin-registro», de más de $DIAS)."
fi

# 1) El cruce de siempre (solo lectura): deja huerfanos-candidatos.txt y en-vuelo-o-recientes.txt en $SALIDA.
if [ -n "$CLAVES" ]; then bash scripts/r2/reconciliar.sh "$INV" "$CLAVES"; else bash scripts/r2/reconciliar.sh "$INV"; fi

# 1b) Salvaguarda del cruce por URL: las fotos viejas (GMG) solo tienen URL y su ruta tiene que coincidir con la clave del objeto. Si no se puede
#     confirmar que coinciden, un objeto CON fila podría figurar como huérfano: el informe lo avisa y --borrar se niega a seguir.
CRUCE_DUDOSO=""
if [ -s "$SALIDA/fotos-en-otros-hosts.txt" ] && [ -z "${R2_HOSTS:-}" ]; then
  CRUCE_DUDOSO="hay fotos que solo tienen URL y R2_HOSTS no está definido: no se sabe cuáles apuntan a este bucket (definí R2_HOSTS=<dominio público de R2>)"
elif [ -s "$SALIDA/filas-url-sin-objeto.txt" ]; then
  CRUCE_DUDOSO="$(wc -l < "$SALIDA/filas-url-sin-objeto.txt" | tr -d ' ') fotos del bucket que solo tienen URL no encuentran su objeto: la URL no coincide con la clave (¿falta R2_PREFIJO_URL?) y esos objetos podrían figurar como huérfanos. Revisá $SALIDA/filas-url-sin-objeto.txt"
fi
[ -z "$CRUCE_DUDOSO" ] || echo "AVISO: el cruce por URL no es confiable: $CRUCE_DUDOSO"

# 2) El plan: clase;ruta;bytes;fecha. Una subida registrada entra solo si la base la lista como huérfana y el objeto tiene la edad del plazo.
{
  awk -F';' 'NF == 3 { print "sin-registro;" $1 ";" $2 ";" $3 }' "$SALIDA/huerfanos-candidatos.txt"
  awk -F';' -v corte="$CORTE_SUB" 'FILENAME == ARGV[1] { h[$0] = 1; next }
    $1 == "en-vuelo" && ($2 in h) && $4 < corte { print "subida-sin-vincular;" $2 ";" $3 ";" $4 }' "$T/subidas.txt" "$SALIDA/en-vuelo-o-recientes.txt"
} | sort -t';' -k2,2 > "$SALIDA/plan-limpieza.txt"
TOTAL="$(wc -l < "$SALIDA/plan-limpieza.txt" | tr -d ' ')"
echo
echo "== Plan de limpieza de huérfanos =="
awk -F';' '{ n[$1]++; b[$1] += $3; nt++; bt += $3 }
  END { for (c in n) printf "  %s: %d objetos (%.1f MB)\n", c, n[c], b[c] / 1048576; printf "total: %d objetos (%.1f MB)\n", nt, bt / 1048576 }' "$SALIDA/plan-limpieza.txt" | sort
[ "$TOTAL" -gt 0 ] || echo "total: 0 objetos (0.0 MB)"
echo "plan en $SALIDA/plan-limpieza.txt (rutas con ids de usuarios: no lo pegues en un issue ni en un chat)"

if [ "$BORRAR" != 1 ]; then
  echo "MODO INFORME: no se borró nada ni se escribió en el bucket o en la base."
  exit 0
fi

# 3) Borrado (solo con --borrar y todas sus salvaguardas).
[ "$TOTAL" -gt 0 ] || { echo "nada para borrar"; exit 0; }
[ -z "$CRUCE_DUDOSO" ] || { echo "no se borra nada: $CRUCE_DUDOSO" >&2; exit 5; }
[ "$TOTAL" -le "$TOPE" ] || { echo "el plan tiene $TOTAL objetos y el tope es $TOPE (R2_BORRAR_TOPE): no se borra nada. Revisá el plan; algo cambió o el tope es bajo." >&2; exit 3; }
[ "${R2_CONFIRMO_BORRAR:-}" = "$TOTAL" ] || { echo "R2_CONFIRMO_BORRAR (${R2_CONFIRMO_BORRAR:-sin definir}) no coincide con los $TOTAL objetos del plan: no se borra nada. Revisá el plan y repetí con R2_CONFIRMO_BORRAR=$TOTAL." >&2; exit 4; }
command -v rclone >/dev/null || { echo "falta rclone (>= 1.59)" >&2; exit 2; }
BASE="${R2_REMOTO:-r2}:$R2_BUCKET"
LOG="$SALIDA/limpieza-huerfanos.log"
mkdir -p "$RESPALDO"
nb=0; no=0; ne=0
while IFS=';' read -r clase ruta bytes fecha; do
  reg() { printf '%s;%s;%s;%s;%s;%s\n' "$(date -u '+%Y-%m-%d %H:%M:%S')" "$1" "$clase" "$ruta" "$bytes" "$fecha" >> "$LOG"; }
  # Una ruta rara (vacía, absoluta o con «..») nunca se toca.
  case "$ruta" in ''|/*|*..*) reg omitido-ruta-invalida; no=$((no + 1)); continue ;; esac
  dest="$RESPALDO/$ruta"
  mkdir -p "$(dirname "$dest")"
  if ! rclone copyto "$BASE/$ruta" "$dest" --s3-no-check-bucket >/dev/null 2>&1 || [ "$(stat -c %s "$dest" 2>/dev/null || echo -1)" != "$bytes" ]; then
    rm -f "$dest"; reg omitido-respaldo-fallido; no=$((no + 1)); continue
  fi
  if rclone deletefile "$BASE/$ruta" --s3-no-check-bucket >/dev/null 2>&1; then reg borrado; nb=$((nb + 1)); else reg error-borrado; ne=$((ne + 1)); fi
done < "$SALIDA/plan-limpieza.txt"
echo "borrados: $nb · omitidos (sin respaldo o ruta inválida): $no · con error: $ne · registro en $LOG · respaldo en $RESPALDO"
[ "$ne" = 0 ] || exit 1
