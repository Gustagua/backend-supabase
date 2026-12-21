#!/usr/bin/env bash
# Inventario del bucket de fotos de R2 con rclone (SOLO LECTURA: usa únicamente `rclone size` y `rclone lsf`).
# Deja en $SALIDA el CSV completo (r2-inventario.csv, con ids de usuarios: NO lo pegues en un issue ni en un chat) y muestra el análisis agregado.
#
# Uso:   R2_BUCKET=<bucket> bash scripts/r2/inventario.sh
# Env:   R2_BUCKET   nombre del bucket (obligatorio)
#        R2_REMOTO   nombre del remoto de rclone (default r2; ver README, paso 1: token de SOLO LECTURA)
#        R2_PREFIJO  opcional: inventariar solo bajo ese prefijo (el CSV lleva igual la clave completa, con el prefijo)
#        SALIDA      carpeta de salida (default ./r2-salida)
# Ningún secreto pasa por acá: las claves viven en la config local de rclone (~/.config/rclone/rclone.conf), nunca en el repo.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${R2_BUCKET:?falta R2_BUCKET (nombre del bucket)}"
R2_REMOTO="${R2_REMOTO:-r2}"
SALIDA="${SALIDA:-./r2-salida}"
command -v rclone >/dev/null || { echo "falta rclone (>= 1.59): https://rclone.org/install/" >&2; exit 2; }
mkdir -p "$SALIDA"
DESTINO="$R2_REMOTO:$R2_BUCKET${R2_PREFIJO:+/$R2_PREFIJO}"

echo "== rclone size $DESTINO =="
rclone size "$DESTINO" --s3-no-check-bucket
echo
# path;size;time (una línea por objeto). `lsf` solo lista.
# `lsf` lista las rutas relativas al prefijo: se las vuelve a poner para que sean la clave completa del objeto (la que guarda la base).
PREF="${R2_PREFIJO:-}"; PREF="${PREF#/}"; PREF="${PREF%/}"; [ -z "$PREF" ] || PREF="$PREF/"
rclone lsf -R --files-only --format pst --separator ';' --s3-no-check-bucket "$DESTINO" | awk -v p="$PREF" '{ print p $0 }' > "$SALIDA/r2-inventario.csv"
echo "inventario: $(wc -l < "$SALIDA/r2-inventario.csv" | tr -d ' ') objetos en $SALIDA/r2-inventario.csv"
echo
SALIDA="$SALIDA" bash scripts/r2/analizar-inventario.sh "$SALIDA/r2-inventario.csv" | tee "$SALIDA/resumen-inventario.txt"
