#!/usr/bin/env bash
# Promueve un commit a `staging` o a `production` y deja el registro de versión (tag), como dice ADR-010 de docs-organizacion:
#
#   bash scripts/promover.sh staging [--commit <sha>] [--dry-run]       # develop  -> staging,    tag promover/staging@<aaaammdd-hhmm>
#   bash scripts/promover.sh production [--commit <sha>] [--dry-run]    # staging  -> production, tag promover/production@<aaaammdd-hhmm>
#
# Lo corre Cristian (o infra a su pedido): los agentes no crean tags de deploy ni promueven. La promoción a `production` es solo de Cristian.
# Es siempre un avance rápido (fast-forward): la rama de destino tiene que ser ancestro del commit; nunca pisa historia ni fuerza el push.
# Un solo `git push --atomic` lleva la rama y el tag al remoto (`origin`, Forgejo); de ahí el envío inmediato a GitHub, donde la integración
# Git de Supabase despliega, lo arma infra (ADR-004). Sin --commit se usa la punta de la rama de origen (develop o staging).
# Antes de promover: el CI del commit tiene que estar verde (`ci / check (pull_request)`) y, para producción, haber estado en staging.
# Ver docs/deploy.md.
set -euo pipefail
cd "$(dirname "$0")/.."

REMOTO="${PROMOVER_REMOTO:-origin}"
ambiente="${1:-}"
[ $# -gt 0 ] && shift
commit=""
simular=0
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) commit="${2:?--commit necesita un sha}"; shift 2 ;;
    --dry-run) simular=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "argumento desconocido: $1" >&2; exit 2 ;;
  esac
done

case "$ambiente" in
  staging) origen="develop"; destino="staging" ;;
  production) origen="staging"; destino="production" ;;
  *) echo "uso: bash scripts/promover.sh staging|production [--commit <sha>] [--dry-run]" >&2; exit 2 ;;
esac

git fetch --quiet "$REMOTO" "+refs/heads/$origen:refs/remotes/$REMOTO/$origen" 2>/dev/null || { echo "no existe la rama $origen en $REMOTO: no hay de dónde promover" >&2; exit 1; }
# La rama de destino puede no existir todavía (primera promoción).
if git fetch --quiet "$REMOTO" "+refs/heads/$destino:refs/remotes/$REMOTO/$destino" 2>/dev/null; then
  actual="$(git rev-parse "refs/remotes/$REMOTO/$destino^{commit}")"
else
  actual=""
fi

sha="$(git rev-parse --verify -q "${commit:-refs/remotes/$REMOTO/$origen}^{commit}")" || { echo "el commit $commit no existe" >&2; exit 1; }
git merge-base --is-ancestor "$sha" "refs/remotes/$REMOTO/$origen" || { echo "el commit $sha no está en $origen: se promueve solo lo que ya pasó por $origen" >&2; exit 1; }

if [ -n "$actual" ]; then
  if [ "$actual" = "$sha" ]; then echo "$destino ya está en $sha: no hay nada para promover" >&2; exit 1; fi
  git merge-base --is-ancestor "$actual" "$sha" || { echo "$destino ($actual) no es ancestro de $sha: no es un avance rápido; no se fuerza nada" >&2; exit 1; }
fi

tag="promover/$ambiente@$(date -u +%Y%m%d-%H%M)"
if git rev-parse --verify -q "refs/tags/$tag" >/dev/null; then echo "el tag $tag ya existe: esperá un minuto" >&2; exit 1; fi

echo "promover $ambiente: ${actual:-(rama nueva)} -> $sha, tag $tag"
git log --oneline -n 10 "${actual:+$actual..}$sha" | sed 's/^/  /'
if [ "$simular" = 1 ]; then echo "(--dry-run: no se creó ni se empujó nada)"; exit 0; fi

git tag "$tag" "$sha"
if ! git push --atomic "$REMOTO" "$sha:refs/heads/$destino" "refs/tags/$tag"; then
  git tag -d "$tag" >/dev/null
  echo "el push falló (¿rama protegida?); no quedó tag local" >&2
  exit 1
fi
echo "listo: $destino en $sha, registrado en $tag. Verificá el historial remoto con scripts/verificar-migraciones-remotas.sh"
