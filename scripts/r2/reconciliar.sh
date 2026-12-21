#!/usr/bin/env bash
# Cruce de huérfanos entre R2 y la base (SOLO LECTURA: lee dos archivos y escribe listas en $SALIDA; no toca el bucket ni la base).
#   - objetos de R2 sin fila en la base (candidatos a huérfanos), y
#   - filas de la base cuya foto no está en R2.
#
# Uso:   R2_HOSTS=media.gustagua.com bash scripts/r2/reconciliar.sh [inventario.csv] [claves-db.txt]
#   inventario.csv  el de inventario.sh (default $SALIDA/r2-inventario.csv)
#   claves-db.txt   el resultado de scripts/r2/sql/90_claves_db.sql. Si no se pasa y hay R2_DB_URL, se consulta la base (sesión de solo lectura).
#                   Si lo corriste en el SQL Editor, exportá a CSV: se aceptan el encabezado «linea» y las comillas.
# Env:   R2_HOSTS             hosts (separados por coma) cuyas URLs viejas apuntan a este bucket (ej. el dominio de R2_PUBLIC_BASE). Sin esto,
#                             las fotos que solo tienen URL no se cuentan como «sin objeto» (se avisa y se lista su host).
#        R2_PREFIJO_URL       prefijo de ruta que R2_PUBLIC_BASE agrega antes de la clave (si lo hay; se saca de las rutas de las URLs)
#        R2_DIAS_RECIENTE     un objeto de menos de N días puede estar en vuelo, no es candidato (default 7)
#        R2_IGNORAR_PREFIJOS  prefijos de objetos que no son fotos de reportes (coma; default «_papelera/»)
#        R2_AHORA             «AAAA-MM-DD HH:MM:SS» (UTC) para fijar la fecha de «ahora» (pruebas)
#        SALIDA               carpeta de salida (default ./r2-salida)
# Salida: resumen por stdout y, en $SALIDA, las listas (rutas con ids de usuarios: NO las pegues en un issue ni en un chat):
#   huerfanos-candidatos.txt, en-r2-sin-fila.txt, en-vuelo-o-recientes.txt, filas-sin-objeto.txt, filas-url-sin-objeto.txt, fotos-en-otros-hosts.txt
# Las URLs viejas se normalizan (sin ?query ni #fragmento, con los %xx decodificados) antes de cruzarlas con las claves de R2.
# Una lista de candidatos NO es una orden de borrar: el borrado es otro issue (con salvaguardas y decisión de Cristian).
set -euo pipefail
export LC_ALL=C   # decimales con punto y orden estable, sin importar el idioma del sistema
cd "$(dirname "$0")/../.."
SALIDA="${SALIDA:-./r2-salida}"
INV="${1:-$SALIDA/r2-inventario.csv}"
CLAVES="${2:-}"
DIAS="${R2_DIAS_RECIENTE:-7}"
[ -f "$INV" ] || { echo "no existe el inventario: $INV (corré antes scripts/r2/inventario.sh)" >&2; exit 2; }
mkdir -p "$SALIDA"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

if [ -z "$CLAVES" ]; then
  : "${R2_DB_URL:?pasá el archivo de claves (resultado de sql/90_claves_db.sql) o definí R2_DB_URL}"
  command -v psql >/dev/null || { echo "falta psql (cliente de Postgres)" >&2; exit 2; }
  PGOPTIONS="-c default_transaction_read_only=on ${PGOPTIONS:-}" \
    psql -X -q -At -v ON_ERROR_STOP=1 -f scripts/r2/sql/90_claves_db.sql "$R2_DB_URL" > "$SALIDA/claves-db.txt"
  CLAVES="$SALIDA/claves-db.txt"
fi
[ -f "$CLAVES" ] || { echo "no existe el archivo de claves: $CLAVES" >&2; exit 2; }

# Claves normalizadas: sin comillas, sin retorno de carro, sin la línea de encabezado.
tr -d '"\r' < "$CLAVES" | grep -v '^linea$' | grep -v '^$' > "$T/db.txt" || true

if [ -n "${R2_AHORA:-}" ]; then AHORA="$R2_AHORA"; else AHORA="$(date -u '+%Y-%m-%d %H:%M:%S')"; fi
CORTE="$(date -u -d "$AHORA UTC -$DIAS days" '+%Y-%m-%d %H:%M:%S')"

for f in huerfanos-candidatos en-r2-sin-fila en-vuelo-o-recientes filas-sin-objeto filas-url-sin-objeto fotos-en-otros-hosts; do : > "$SALIDA/$f.txt"; done

awk -F';' -v hosts="${R2_HOSTS:-}" -v prefurl="${R2_PREFIJO_URL:-}" -v ignorar="${R2_IGNORAR_PREFIJOS:-_papelera/}" \
    -v corte="$CORTE" -v dias="$DIAS" -v dir="$SALIDA" '
  function esr2host(h,   i) { for (i = 1; i <= nh; i++) if (hs[i] == h) return 1; return 0 }
  function quitar(ruta,   p) {
    if (prefurl != "") { p = prefurl; sub(/^\//, "", p); sub(/\/?$/, "/", p); if (index(ruta, p) == 1) ruta = substr(ruta, length(p) + 1) }
    return ruta
  }
  function ignorado(ruta,   i) { for (i = 1; i <= ni; i++) if (ip[i] != "" && index(ruta, ip[i]) == 1) return 1; return 0 }
  # Ruta de una URL vieja -> clave de objeto: sin ?query ni #fragmento y con los %xx decodificados (una URL con %20 es la clave con espacio).
  function hexv(c) { return index("0123456789abcdef", tolower(c)) - 1 }
  function normurl(ruta,   out, h) {
    sub(/[?#].*$/, "", ruta)
    out = ""
    while (match(ruta, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
      h = hexv(substr(ruta, RSTART + 1, 1)) * 16 + hexv(substr(ruta, RSTART + 2, 1))
      out = out substr(ruta, 1, RSTART - 1) (h > 0 ? sprintf("%c", h) : "")
      ruta = substr(ruta, RSTART + RLENGTH)
    }
    return out ruta
  }
  BEGIN { nh = split(hosts, hs, ","); ni = split(ignorar, ip, ",") }
  # Archivo 1: claves de la base. origen;estado;estado_archivo;host;via;ruta   (via = clave: es una clave de R2; url: sale de la URL de la foto)
  FILENAME == ARGV[1] {   # (no FNR == NR: con el archivo de claves vacío fallaría)
    if (NF != 6) { malas++; next }
    origen = $1; est = $2; arch = $3; host = $4; via = $5; ruta = $6
    if (via == "url") ruta = quitar(normurl(ruta))
    if (ruta == "") next
    if (origen == "imagen") {
      nimg++
      conocida[ruta] = 1
      if (est != "vinculada") { npend++; next }       # pendiente o descartada: no tiene objeto por diseño
      if (arch == "archivada") { narch++; next }      # archivada: su objeto ya no tiene por qué estar
      if (via == "clave" || esr2host(host)) { debe[ruta] = 1; ndebe++; if (via == "url") debeurl[ruta] = 1 }
      else { otros[host]++; otroslista[++no] = host ";" ruta }
    } else if (origen == "subida") {
      if (est == "firmada" || est == "subida") enviuelo[ruta] = 1   # registrada y todavía sin vincular
      else if (est == "vinculada") conocida[ruta] = 1
    }
    next
  }
  # Archivo 2: inventario de R2. ruta;bytes;fecha-hora
  {
    if (NF != 3 || $2 !~ /^[0-9]+$/) { malasinv++; next }
    ruta = $1; bytes = $2; fecha = $3
    if (ignorado(ruta)) { nign++; bign += bytes; next }
    nobj++; bobj += bytes
    enr2[ruta] = 1
    if (ruta in conocida) next
    nsin++; bsin += bytes; print ruta ";" bytes ";" fecha > (dir "/en-r2-sin-fila.txt")
    if (ruta in enviuelo) { nvuelo++; bvuelo += bytes; print "en-vuelo;" ruta ";" bytes ";" fecha > (dir "/en-vuelo-o-recientes.txt") }
    else if (fecha >= corte) { nrec++; brec += bytes; print "reciente;" ruta ";" bytes ";" fecha > (dir "/en-vuelo-o-recientes.txt") }
    else { nhue++; bhue += bytes; print ruta ";" bytes ";" fecha > (dir "/huerfanos-candidatos.txt") }
  }
  END {
    for (r in debe) if (!(r in enr2)) { nfila++; print r > (dir "/filas-sin-objeto.txt") }
    for (r in debeurl) if (!(r in enr2)) { nfurl++; print r > (dir "/filas-url-sin-objeto.txt") }
    for (i = 1; i <= no; i++) print otroslista[i] > (dir "/fotos-en-otros-hosts.txt")
    printf "objetos_en_r2: %d (%.1f MB)", nobj, bobj / 1048576
    if (nign) printf "  [fuera del cruce, prefijos ignorados: %d objetos, %.1f MB]", nign, bign / 1048576
    printf "\n"
    printf "filas_en_la_base (reporte_imagenes): %d  [pendientes o descartadas, sin objeto por diseño: %d; archivadas: %d]\n", nimg, npend, narch
    printf "\n== Objetos de R2 sin fila en la base ==\n"
    printf "total: %d (%.1f MB)\n", nsin, bsin / 1048576
    printf "  en_vuelo (subida registrada, sin vincular): %d (%.1f MB)\n", nvuelo, bvuelo / 1048576
    printf "  recientes (menos de %d dias, pueden estar en vuelo): %d (%.1f MB)\n", dias, nrec, brec / 1048576
    printf "  huerfanos_candidatos (el resto): %d (%.1f MB)\n", nhue, bhue / 1048576
    printf "\n== Filas de la base sin objeto en R2 ==\n"
    printf "filas_que_deberian_estar_en_R2: %d\n", ndebe
    printf "filas_sin_objeto: %d\n", nfila
    printf "filas_con_url_sin_objeto: %d  [fotos de R2 que solo tienen URL y cuyo objeto no aparece: si no es esperable, la URL no coincide con la clave]\n", nfurl
    if (no > 0) {
      printf "\nfotos de la base con URL de otro host (no se cruzan; pregunta Q10): %d\n", no
      for (h in otros) printf "  %s: %d\n", h, otros[h]
      if (hosts == "") printf "AVISO: R2_HOSTS sin definir. Si alguno de esos hosts es el dominio publico de R2 (R2_PUBLIC_BASE), repetilo con R2_HOSTS=<host>[,<host>] para cruzar esas fotos.\n"
    }
    if (malas + malasinv > 0) printf "\nlineas ignoradas por formato: claves=%d inventario=%d\n", malas + 0, malasinv + 0
  }
' "$T/db.txt" "$INV"
