#!/usr/bin/env bash
# Guarda de migraciones destructivas: una migración NUEVA que borra o pisa datos o estructura (DELETE FROM, TRUNCATE, DROP TABLE,
# DROP COLUMN, DROP SCHEMA, ALTER COLUMN ... TYPE) falla salvo que lleve la marca o el PR tenga el label `migracion-destructiva`.
#
#   bash scripts/migraciones-destructivas.sh --base origin/develop   # las migraciones que el HEAD tiene y la base no
#   bash scripts/migraciones-destructivas.sh a.sql b.sql             # archivos puntuales
#
# La marca es una línea en la propia migración, con el motivo:   -- migracion-destructiva: <por qué es seguro y qué datos toca>
# El label del PR llega por la variable PR_LABELS (lista separada por comas; la fija .forgejo/workflows/ci.yml).
# Las migraciones ya existentes en la base no se miran (una migración mergeada no se edita). Los cuerpos de funciones y procedimientos
# (CREATE FUNCTION … AS $$ … $$) no cuentan: no corren al migrar. Un DO $$ … $$ sí.
# Convención completa: docs/deploy.md.
set -euo pipefail
cd "$(dirname "$0")/.."

DIR="${MIGRACIONES_DIR:-supabase/migrations}"
LABEL="migracion-destructiva"

base=""
archivos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="${2:?--base necesita una referencia git}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) archivos+=("$1"); shift ;;
  esac
done

if [ -n "$base" ]; then
  git rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "la referencia $base no existe (¿falta el fetch de la rama base?)" >&2; exit 2; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    git cat-file -e "$base:$f" 2>/dev/null || archivos+=("$f")
  done < <(find "$DIR" -maxdepth 1 -name '*.sql' | sort)
fi

if [ ${#archivos[@]} -eq 0 ]; then
  echo "migraciones-destructivas: no hay migraciones nuevas que revisar"
  exit 0
fi

# Label del PR (sin espacios alrededor de cada nombre).
if printf '%s' "${PR_LABELS:-}" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -qx "$LABEL"; then
  echo "migraciones-destructivas: el PR tiene el label $LABEL; ${#archivos[@]} migración(es) sin revisar (la aprobación la da Cristian en la revisión)"
  exit 0
fi

# perl saca los comentarios y los cuerpos de funciones, y lista cada hallazgo como «línea: sentencia».
buscar() {
  perl -0777 -e '
    my $t = do { local $/; <STDIN> };
    my $limpio = $t;
    $limpio =~ s{/\*.*?\*/}{ my $s = $&; $s =~ s/[^\n]//g; $s }gse;          # comentarios de bloque (se conservan los saltos de línea)
    $limpio =~ s/--[^\n]*//g;                                                  # comentarios de línea
    $limpio =~ s{(create\s+(?:or\s+replace\s+)?(?:function|procedure)\b.*?\bas\s+\$(\w*)\$)(.*?)\$\2\$}{ my ($ini, $cuerpo) = ($1, $3); $cuerpo =~ s/[^\n]//g; $ini . $cuerpo . "\$$2\$" }gsie;
    my @reglas = (
      [q{DELETE FROM}, qr/\bdelete\s+from\b/i],
      [q{TRUNCATE}, qr/\btruncate\b/i],
      [q{DROP TABLE}, qr/\bdrop\s+table\b/i],
      [q{DROP COLUMN}, qr/\bdrop\s+column\b/i],
      [q{DROP SCHEMA}, qr/\bdrop\s+schema\b/i],
      [q{ALTER COLUMN ... TYPE}, qr/\balter\s+column\b[^;]*?\btype\b/i],
    );
    for my $r (@reglas) {
      my ($nombre, $re) = @$r;
      while ($limpio =~ /$re/g) {
        my $pos = $-[0];
        my $linea = 1 + (() = substr($limpio, 0, $pos) =~ /\n/g);
        print "  línea $linea: $nombre\n";
      }
    }
  '
}

fallos=0
for f in "${archivos[@]}"; do
  [ -f "$f" ] || { echo "no existe $f" >&2; exit 2; }
  if grep -Eqi -- '^[[:space:]]*--[[:space:]]*migracion-destructiva:[[:space:]]*[^[:space:]]' "$f"; then
    echo "migraciones-destructivas: $f lleva la marca (revisar el motivo en la revisión del PR)"
    continue
  fi
  hallazgos="$(buscar < "$f")"
  if [ -n "$hallazgos" ]; then
    echo "migración destructiva sin marca: $f" >&2
    printf '%s\n' "$hallazgos" >&2
    fallos=$((fallos + 1))
  fi
done

if [ "$fallos" -gt 0 ]; then
  cat >&2 <<EOF

$fallos migración(es) borran o pisan datos o estructura sin marca. Si es intencional, agregá a la migración una línea
  -- migracion-destructiva: <por qué es seguro y qué datos toca>
o poné el label «$LABEL» al PR; Cristian lo revisa antes de aprobar (docs/deploy.md). Si no era intencional, usá una forma que preserve los datos.
EOF
  exit 1
fi
echo "migraciones-destructivas: ${#archivos[@]} migración(es) revisadas, sin hallazgos"
