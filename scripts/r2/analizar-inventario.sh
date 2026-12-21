#!/usr/bin/env bash
# Análisis del inventario de R2 (solo lectura: lee un CSV, no toca el bucket). Entrada: el CSV de inventario.sh, una línea por objeto
# «ruta;bytes;fecha-hora» (la salida de `rclone lsf --format pst --separator ';'`). Salida: texto agregado por stdout.
#
# Uso:   bash scripts/r2/analizar-inventario.sh [inventario.csv]      (por defecto $SALIDA/r2-inventario.csv)
# Env:   SALIDA            carpeta de salida (default ./r2-salida); acá deja objetos-mayores-5mb.txt
#        UMBRAL_MB         umbral de «objeto grande» (default 5)
#        R2_IDS_COMPLETOS  1 = el top de usuarios muestra el id entero (default: primeros 8 caracteres)
# Solo awk/sort: corre en cualquier Linux (también con mawk).
set -euo pipefail
export LC_ALL=C   # decimales con punto y orden estable, sin importar el idioma del sistema
SALIDA="${SALIDA:-./r2-salida}"
CSV="${1:-$SALIDA/r2-inventario.csv}"
UMBRAL_MB="${UMBRAL_MB:-5}"
[ -f "$CSV" ] || { echo "no existe el inventario: $CSV (corré antes scripts/r2/inventario.sh)" >&2; exit 2; }
mkdir -p "$SALIDA"
GRANDES="$SALIDA/objetos-mayores-${UMBRAL_MB}mb.txt"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Líneas válidas (3 campos, tamaño numérico); las demás se cuentan y se ignoran.
awk -F';' 'NF == 3 && $2 ~ /^[0-9]+$/ { print; next } { malas++ } END { print malas + 0 > "/dev/stderr" }' "$CSV" > "$T/ok.csv" 2> "$T/malas"
IGNORADAS="$(cat "$T/malas")"
N="$(wc -l < "$T/ok.csv" | tr -d ' ')"

echo "== Resumen =="
if [ "$N" = 0 ]; then
  echo "objetos: 0"; echo "(inventario vacío)"; [ "$IGNORADAS" = 0 ] || echo "líneas ignoradas (formato inesperado): $IGNORADAS"; exit 0
fi
cut -d';' -f2 "$T/ok.csv" | sort -n | awk '
  { a[NR] = $1; s += $1 }
  END {
    printf "objetos: %d\n", NR
    printf "tamano_total: %.2f MB (%d bytes) = %.3f GB\n", s / 1048576, s, s / 1073741824
    printf "tamano_medio: %.0f bytes\n", s / NR
    printf "tamano_mediana: %d bytes\n", a[int((NR + 1) / 2)]
    printf "tamano_p90: %d bytes\n", a[int((NR * 9 + 9) / 10)]
    printf "tamano_maximo: %d bytes\n", a[NR]
  }'
[ "$IGNORADAS" = 0 ] || echo "líneas ignoradas (formato inesperado): $IGNORADAS"

echo; echo "== MB por mes de subida (fecha de modificación del objeto) =="
awk -F';' '{ m = substr($3, 1, 7); n[m]++; b[m] += $2 }
  END { for (m in n) printf "%s objetos=%d MB=%.1f\n", m, n[m], b[m] / 1048576 }' "$T/ok.csv" | sort |
  awk '{ split($3, p, "="); mb[NR] = p[2] + 0; l[NR] = $0; if (mb[NR] > max) max = mb[NR] }
       END { for (i = 1; i <= NR; i++) { w = max > 0 ? int(mb[i] / max * 40 + 0.5) : 0; bar = ""; for (j = 0; j < w; j++) bar = bar "#"; printf "%s %s\n", l[i], bar } }'

# Tipo = extensión en minúsculas del último segmento de la ruta («(sin extension)» si no tiene).
awk -F';' '{ n = split($1, p, "/"); f = p[n]; k = split(f, q, "."); e = (k > 1) ? tolower(q[k]) : "(sin extension)"; print e ";" $2 ";" substr($3, 1, 7) }' "$T/ok.csv" > "$T/tipos.csv"

echo; echo "== Por tipo de archivo =="
awk -F';' '{ n[$1]++; b[$1] += $2 } END { for (e in n) printf "%s objetos=%d MB=%.1f\n", e, n[e], b[e] / 1048576 }' "$T/tipos.csv" | sort

echo; echo "== Por mes y tipo =="
awk -F';' '{ k = $3 " " $1; n[k]++; b[k] += $2 } END { for (k in n) printf "%s objetos=%d MB=%.1f\n", k, n[k], b[k] / 1048576 }' "$T/tipos.csv" | sort

echo; echo "== Objetos de más de ${UMBRAL_MB} MB =="
awk -F';' -v lim="$((UMBRAL_MB * 1048576))" '$2 > lim { n++; b += $2; print $1 ";" $2 > g }
  END { printf "cantidad=%d MB=%.1f (lista en %s)\n", n, b / 1048576, g }' g="$GRANDES" "$T/ok.csv"
[ -f "$GRANDES" ] || : > "$GRANDES"

echo; echo "== Top 10 usuarios por MB (id del piletero en la clave: reportes/<id>/… o <id>/…) =="
awk -F';' -v completo="${R2_IDS_COMPLETOS:-0}" '{ r = $1; sub(/^_papelera\//, "", r); n = split(r, p, "/")
    # Claves v3: reportes/<id>/<reporte>/<foto>.<ext>; claves anteriores: <id>/<reporte>/<archivo>.
    if (p[1] == "reportes" && n > 2) u = p[2]; else u = (n > 1) ? p[1] : "(raiz)"
    if (completo != 1) u = substr(u, 1, 8); c[u]++; b[u] += $2 }
  END { for (u in c) printf "%.1f MB objetos=%d %s\n", b[u] / 1048576, c[u], u }' "$T/ok.csv" | sort -rn | head -10
