#!/usr/bin/env bash
# Backfill de bytes de las fotos (backend-supabase#67, parte B-23b de #23): completa pileteria.reporte_imagenes.bytes_original (y bytes_actual, igual
# al original) con el tamaño de cada objeto del inventario de R2. Solo LEE el inventario (un CSV): no usa rclone ni toca el bucket, no necesita
# credenciales de R2. Por defecto es un DRY-RUN (lee la base en solo lectura y no escribe nada); con --aplicar escribe en la base.
#
# Uso:   R2_HOSTS=media.gustagua.com R2_DB_URL='postgresql://…' bash scripts/r2/backfill-bytes.sh [--aplicar] [inventario.csv] [fotos.txt]
#   inventario.csv  el de inventario.sh (default $SALIDA/r2-inventario.csv)
#   fotos.txt       el resultado de scripts/r2/sql/92_bytes_de_las_fotos.sql. Si no se pasa y hay R2_DB_URL, se consulta la base (sesión de solo lectura).
#                   Si lo corriste en el SQL Editor, exportá a CSV: se aceptan el encabezado «linea» y las comillas.
#   --aplicar       carga los bytes en la base. Necesita R2_DB_URL con un usuario que pueda escribir en pileteria.reporte_imagenes (el `postgres` de
#                   Supabase); lo normal es correrlo desde la PC de Cristian. Una sola transacción: o se cargan todos o ninguno.
# Env:   R2_DB_URL         cadena de conexión (nunca se imprime ni va al repo)
#        R2_HOSTS          hosts (coma) cuyas URLs viejas apuntan a este bucket (como en reconciliar.sh). Sin esto, las fotos que solo tienen URL no se cruzan.
#        R2_PREFIJO_URL    prefijo de ruta que R2_PUBLIC_BASE agrega antes de la clave (se saca de las rutas de las URLs)
#        SALIDA            carpeta de salida (default ./r2-salida)
# Reglas (la segunda corrida no cambia nada):
#   - solo se completan fotos `vinculada` y `activa` con bytes sin cargar: lo que ya tiene valor nunca se pisa (si difiere del inventario se lista aparte);
#   - las `recomprimida` no se tocan (su objeto ya no es el original) y las `archivada` ni se consultan;
#   - una foto sin objeto en el inventario no se toca (queda en backfill-sin-objeto.txt).
# Salida en $SALIDA (con ids de usuarios en las rutas: NO las pegues en un issue ni en un chat): plan-backfill-bytes.txt (id;bytes),
#   backfill-sin-objeto.txt, backfill-distintos.txt.
set -euo pipefail
export LC_ALL=C   # decimales con punto y orden estable, sin importar el idioma del sistema
cd "$(dirname "$0")/../.."
APLICAR=0
ARGS=()
for a in "$@"; do
  case "$a" in
    --aplicar) APLICAR=1 ;;
    -*) echo "opción desconocida: $a (solo existe --aplicar)" >&2; exit 2 ;;
    *) ARGS+=("$a") ;;
  esac
done
SALIDA="${SALIDA:-./r2-salida}"
INV="${ARGS[0]:-$SALIDA/r2-inventario.csv}"
FOTOS="${ARGS[1]:-}"
[ -f "$INV" ] || { echo "no existe el inventario: $INV (corré antes scripts/r2/inventario.sh)" >&2; exit 2; }
if [ "$APLICAR" = 1 ]; then : "${R2_DB_URL:?--aplicar necesita R2_DB_URL (cadena de conexión con permiso de escritura en la base)}"; fi
mkdir -p "$SALIDA"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Lecturas de la base: siempre en una sesión de solo lectura.
leer() { PGOPTIONS="-c default_transaction_read_only=on ${PGOPTIONS:-}" psql -X -q -At -v ON_ERROR_STOP=1 "$@" "$R2_DB_URL"; }

if [ -z "$FOTOS" ]; then
  : "${R2_DB_URL:?pasá el archivo de fotos (resultado de sql/92_bytes_de_las_fotos.sql) o definí R2_DB_URL}"
  command -v psql >/dev/null || { echo "falta psql (cliente de Postgres)" >&2; exit 2; }
  leer -f scripts/r2/sql/92_bytes_de_las_fotos.sql > "$SALIDA/fotos-bytes.txt"
  FOTOS="$SALIDA/fotos-bytes.txt"
fi
[ -f "$FOTOS" ] || { echo "no existe el archivo de fotos: $FOTOS" >&2; exit 2; }
tr -d '"\r' < "$FOTOS" | grep -v '^linea$' | grep -v '^$' > "$T/fotos.txt" || true

: > "$SALIDA/plan-backfill-bytes.txt"; : > "$SALIDA/backfill-sin-objeto.txt"; : > "$SALIDA/backfill-distintos.txt"

awk -F';' -v hosts="${R2_HOSTS:-}" -v prefurl="${R2_PREFIJO_URL:-}" -v dir="$SALIDA" -v resumen="$T/resumen.txt" -v esperado="$T/esperado.txt" '
  function esr2host(h,   i) { for (i = 1; i <= nh; i++) if (hs[i] == h) return 1; return 0 }
  function quitar(ruta,   p) {
    if (prefurl != "") { p = prefurl; sub(/^\//, "", p); sub(/\/?$/, "/", p); if (index(ruta, p) == 1) ruta = substr(ruta, length(p) + 1) }
    return ruta
  }
  # Ruta de una URL vieja -> clave de objeto: sin ?query ni #fragmento y con los %xx decodificados (igual que reconciliar.sh).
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
  BEGIN { nh = split(hosts, hs, ",") }
  # Archivo 1: inventario de R2. ruta;bytes;fecha-hora
  FILENAME == ARGV[1] {   # (no FNR == NR: con el inventario vacío fallaría)
    if (NF != 3 || $2 !~ /^[0-9]+$/) { malasinv++; next }
    tam[$1] = $2 + 0; ninv++; binv += $2
    next
  }
  # Archivo 2: fotos de la base. id;bytes_original;bytes_actual;estado_archivo;host;via;ruta
  {
    if (NF != 7 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]*$/ || $3 !~ /^[0-9]*$/) { malas++; next }
    id = $1; orig = $2; act = $3; arch = $4; host = $5; via = $6; ruta = $7
    if (arch != "activa") { nrecomp++; next }                 # recomprimida: el objeto ya no es el original
    if (via == "url") ruta = quitar(normurl(ruta))
    nfotos++
    if (orig != "") { ncargadas++; espero += orig }
    if (via == "url" && !esr2host(host)) { notrohost++; otros[host]++; next }
    if (ruta == "" || !(ruta in tam)) {
      nsinobj++; print id ";" ruta > (dir "/backfill-sin-objeto.txt"); next
    }
    b = tam[ruta]; usada[ruta] = 1; ncon++; bcon += b
    if ((orig != "" && orig + 0 != b) || (act != "" && act + 0 != b)) {
      ndist++; print id ";" orig ";" act ";" b > (dir "/backfill-distintos.txt"); next
    }
    if (orig != "" && act != "") { nigual++; next }
    ncompleta++; bcompleta += b; print id ";" b > (dir "/plan-backfill-bytes.txt")
    if (orig == "") espero += b
  }
  END {
    for (r in usada) { nobjcon++; bobjcon += tam[r] }
    printf "inventario: %d objetos (%.0f bytes)\n", ninv, binv > resumen
    printf "  con fila de foto activa: %d objetos (%.0f bytes)\n", nobjcon, bobjcon > resumen
    printf "  sin fila de foto activa (huérfanos, _papelera/, otras): %d objetos (%.0f bytes)\n", ninv - nobjcon, binv - bobjcon > resumen
    printf "fotos_vinculadas_activas: %d\n", nfotos > resumen
    printf "  con objeto en el inventario: %d (%.0f bytes)\n", ncon, bcon > resumen
    printf "    ya cargadas (nada que hacer): %d\n", nigual > resumen
    printf "    a completar: %d (%.0f bytes)\n", ncompleta, bcompleta > resumen
    printf "    con bytes distintos del inventario (no se tocan, ver backfill-distintos.txt): %d\n", ndist > resumen
    printf "  sin objeto en el inventario (no se tocan, ver backfill-sin-objeto.txt): %d\n", nsinobj > resumen
    printf "  con URL de otro host (no se cruzan): %d\n", notrohost > resumen
    for (h in otros) printf "    %s: %d\n", h, otros[h] > resumen
    printf "fotos_recomprimidas (no se tocan): %d\n", nrecomp > resumen
    if (malas + malasinv > 0) printf "lineas ignoradas por formato: fotos=%d inventario=%d\n", malas + 0, malasinv + 0 > resumen
    if (notrohost > 0 && hosts == "") printf "AVISO: R2_HOSTS sin definir. Si alguno de esos hosts es el dominio publico de R2 (R2_PUBLIC_BASE), repetilo con R2_HOSTS=<host>[,<host>] para cruzar esas fotos.\n" > resumen
    printf "%.0f\n", espero > esperado
  }
' "$INV" "$T/fotos.txt"
cat "$T/resumen.txt"
A_COMPLETAR="$(wc -l < "$SALIDA/plan-backfill-bytes.txt" | tr -d ' ')"
ESPERADO="$(cat "$T/esperado.txt")"

if [ "$APLICAR" != 1 ]; then
  echo
  echo "== Control =="
  echo "bytes_original que sumaría la base tras el backfill: $ESPERADO"
  echo
  echo "MODO DRY-RUN: no se escribió nada. Para cargar los $A_COMPLETAR bytes del plan: repetí con --aplicar (necesita R2_DB_URL)."
  exit 0
fi

command -v psql >/dev/null || { echo "falta psql (cliente de Postgres)" >&2; exit 2; }
echo
if [ "$A_COMPLETAR" = 0 ]; then
  CARGADAS=0
  echo "nada para cargar: la base ya tiene los bytes de todo lo que el inventario cubre."
else
  # Una transacción. Solo completa lo que sigue sin cargar (aunque la base haya cambiado desde que se armó el plan) y nunca pisa un valor.
  {
    echo "BEGIN;"
    echo "CREATE TEMP TABLE plan_bytes (id bigint PRIMARY KEY, bytes bigint NOT NULL CHECK (bytes >= 0)) ON COMMIT DROP;"
    echo "COPY plan_bytes FROM STDIN WITH (FORMAT csv, DELIMITER ';');"
    cat "$SALIDA/plan-backfill-bytes.txt"
    echo '\.'
    cat <<'SQL'
WITH cargadas AS (
  UPDATE pileteria.reporte_imagenes ri
     SET bytes_original = COALESCE(ri.bytes_original, p.bytes),
         bytes_actual   = COALESCE(ri.bytes_actual, p.bytes)
    FROM plan_bytes p
   WHERE ri.id = p.id
     AND ri.estado_foto = 'vinculada' AND ri.estado_archivo = 'activa'
     AND (ri.bytes_original IS NULL OR ri.bytes_actual IS NULL)
  RETURNING 1
)
SELECT count(*) FROM cargadas;
COMMIT;
SQL
  } > "$T/aplicar.sql"
  CARGADAS="$(psql -X -q -At -v ON_ERROR_STOP=1 -f "$T/aplicar.sql" "$R2_DB_URL" | tail -n 1)"
  echo "filas completadas: $CARGADAS (de $A_COMPLETAR en el plan)"
fi

# Control: lo que la base suma ahora (la consulta 13 muestra lo mismo por mes) contra lo esperado según el inventario.
AHORA="$(leer -c "SELECT COALESCE(sum(bytes_original), 0) FROM pileteria.reporte_imagenes WHERE estado_foto = 'vinculada' AND estado_archivo = 'activa' AND COALESCE(clave, url) IS NOT NULL" | tail -n 1)"
echo
echo "== Control =="
echo "bytes_original esperado según el inventario: $ESPERADO"
echo "bytes_original en la base ahora (sql/13_control_bytes_por_mes.sql, fila TOTAL): $AHORA"
if [ "$AHORA" = "$ESPERADO" ]; then
  echo "el control coincide."
else
  echo "EL CONTROL NO COINCIDE: la base cambió mientras corría el backfill o hay filas fuera del inventario con bytes. Repetí el dry-run y revisá backfill-distintos.txt." >&2
  exit 1
fi
