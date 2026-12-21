#!/usr/bin/env bash
# Check del repo: tests Deno de las Edge Functions + tests de los scripts de despliegue y de medición de R2 (y de su alerta de crecimiento) y de entorno local + Postgres de Supabase desde cero + migraciones + pgTAP + lint + prueba de copia/restauración; hace `down -v` antes y después.
# Desde la raíz: bash bin/check.sh   (con la cola de la PC: docker-slot.sh backend-supabase -- bash bin/check.sh)
#
# Modo CI (CI_SIN_COMPOSE=1, lo fija .forgejo/workflows/ci.yml): el job ya corre dentro de un contenedor con psql, pg_prove y deno,
# y la base (imagen de Supabase) es un servicio del job alcanzable por $PGHOST; no hay Docker anidado ni compose.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${CI_SIN_COMPOSE:-}" = "1" ]; then
  bash scripts/db-migrate.sh
  bash scripts/db-test.sh
  # La imagen del job no trae la Supabase CLI: el invariante de search_path lo cubre 00_esquema.sql.
  if command -v supabase >/dev/null 2>&1; then bash scripts/db-lint.sh; fi
  deno test --allow-env supabase/functions/
  # Scripts del pipeline de despliegue (guarda de migraciones destructivas, promoción, historial remoto): ver docs/deploy.md.
  bash scripts/test-pipeline-despliegue.sh
  # Scripts de medición de R2 (scripts/r2/, solo lectura) y limpieza de huérfanos (informe por defecto; borrado con salvaguardas, probado con un bucket falso) y backfill de bytes (probado con la base del check): análisis, cruce, plan de limpieza, carga de bytes y consultas SQL con datos sintéticos.
  bash scripts/test-r2.sh
  # Informe y alerta de crecimiento de R2 (scripts/r2/crecimiento.ts), aviso de Image Transformations (scripts/r2/transformaciones.ts; ambos sin red, con un fetch falso) y regla Infrequent Access (scripts/r2/lifecycle-ia.ts, con un wrangler falso; lee infra/r2/lifecycle-ia-historico.json).
  deno test --allow-env --allow-read=infra/r2 scripts/r2/
  # Scripts de entorno local (usuario de debug, reset, notificación de prueba, alta de usuarios, secrets de FCM), con curl y supabase falsos.
  bash scripts/test-scripts-locales.sh
  # Copia de seguridad: copia real + restauración + rotación (necesita pg_dump 17; si el entorno trae uno más viejo se omite sola).
  bash scripts/backup-prueba.sh
  exit 0
fi
C="docker compose -f compose.dev.yml"
trap '$C down -v --remove-orphans >/dev/null 2>&1 || true' EXIT
$C down -v --remove-orphans >/dev/null 2>&1 || true
$C run --rm cli bash scripts/db-migrate.sh
$C run --rm cli bash scripts/db-test.sh
$C run --rm cli bash scripts/db-lint.sh
$C run --rm deno test --allow-env supabase/functions/
$C run --rm cli bash scripts/test-pipeline-despliegue.sh
$C run --rm cli bash scripts/test-r2.sh
$C run --rm deno test --allow-env --allow-read=infra/r2 scripts/r2/
$C run --rm cli bash scripts/test-scripts-locales.sh
# Va al final: escribe datos de prueba en la base y la vacía/restaura (la tira el `down -v` del trap). Imagen aparte (dockerfile.backup): cliente 17 + openssl.
$C run --rm backup bash scripts/backup-prueba.sh
