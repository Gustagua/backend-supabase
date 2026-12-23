# backend-supabase

Backend Supabase del ecosistema Gustagua: migraciones, RLS, RPCs y Edge Functions

**Estado: migrado desde el monorepo `gustagua`** — repo creado según la nomenclatura de [ADR-001](https://github.com/Gustagua/docs-organizacion/blob/main/docs/decisiones/ADR-001-multi-repo-capa-usuario-plataforma.md); el código y su historial vienen del monorepo original.

## Contexto

Parte del sistema [Gustagua](https://github.com/Gustagua). La arquitectura, los flujos y las decisiones viven en la [documentación de la organización](https://github.com/Gustagua/docs-organizacion).

- Antes: `supabase/` y `scripts/` del monorepo. Docs técnicas del backend en [`docs/`](./docs); el esquema de datos vive en la [doc transversal](https://github.com/Gustagua/docs-organizacion/blob/main/docs/backend/schema.md).
- Los `front-*` lo consumen directo (supabase client vía [`lib-core`](https://github.com/Gustagua/lib-core)); no hay BFF todavía ([ADR-002](https://github.com/Gustagua/docs-organizacion/blob/main/docs/decisiones/ADR-002-bff-por-aplicacion-diferido.md)).
- Skills de dominio en `.claude/skills/` (Supabase y mejores prácticas de Postgres, con su procedencia en `skills-lock.json`).
- Stack: Supabase (Postgres, Auth, Storage, Realtime) y Edge Functions en Deno.

## La RLS es la autoridad de permisos

Toda tabla expuesta lleva **RLS**: es la única barrera real, porque los clientes hablan directo con la base. La clave `service_role` solo existe del lado servidor (Edge Functions, scripts locales); **nunca va al repo ni a un cliente**. Los scripts de entorno local no llevan ninguna clave escrita: la sacan de `supabase status` o de variables de entorno. Los scripts de la migración one-shot GM → Gustagua (`scripts/migration/`) ya no están en el árbol: quedaron en el tag `archivo/migracion-gm-gustagua` (ver [`docs/scripts-locales.md`](./docs/scripts-locales.md)); en el monorepo original su `.env` se había commiteado, y **esa clave debe considerarse comprometida y rotarse**.

**Cuentas desactivadas** (`worker.profiles.activo = false`): no leen ni envían datos. Toda tabla nueva suma la política `solo_cuenta_activa`: ver [`docs/cuentas-desactivadas.md`](./docs/cuentas-desactivadas.md).

## Desarrollo (Docker)

Todo corre en Docker; no hace falta nada en el host salvo Docker.

```sh
bash bin/check.sh                       # Postgres de Supabase desde cero + migraciones + pgTAP
docker compose -p mi-agente -f compose.dev.yml run --rm cli bash scripts/db-migrate.sh
docker compose -p mi-agente -f compose.dev.yml run --rm cli bash scripts/db-test.sh
docker compose -p mi-agente -f compose.dev.yml run --rm cli bash scripts/db-lint.sh
docker compose -p mi-agente -f compose.dev.yml down -v     # tirar la base
```

- La imagen `gustagua-backend-supabase-dev:latest` es una por repo: `-p` propio aísla contenedores y base; `docker compose build` solo cuando cambia `dockerfile.dev`.
- La base usa `public.ecr.aws/supabase/postgres` 17.x, la misma que Supabase; las migraciones se aplican con `psql` en orden de nombre.
- Tests pgTAP en `supabase/tests/`.. `supabase/tests/10_permisos.sql` es la **matriz de permisos por rol** (anon, piletero A y B, supervisor, gestor de stock y admin): cada tabla de negocio con SELECT, INSERT, UPDATE y DELETE, y cada función con su EXECUTE y sus llamadas. Una tabla o función nueva sin fila en la matriz rompe el check: agregala con su letra por rol (la leyenda está en el encabezado del archivo).
- Las copias de seguridad usan su propia imagen (`dockerfile.backup`, cliente Postgres 17): `docker compose -f compose.dev.yml build backup` una vez, y `… run --rm backup bash scripts/backup-prueba.sh`.
- CI de PR: `.forgejo/workflows/ci.yml` corre `bin/check.sh` (en modo `CI_SIN_COMPOSE=1`, con la base como servicio del job) en cada PR a `develop`, `staging` y `production`; el status es `ci / check (pull_request)`.
- Tests de servidor de la sincronización (qué cubre cada uno, cómo el CI falla si uno falla) y cómo se corre en local el carril de contrato del mobile antes de mergear un cambio a `submit_reporte_v2` (ya no está en el CI): [`docs/tests-servidor.md`](./docs/tests-servidor.md).

## Scripts de entorno local

Todos en bash (sin PowerShell), para el contenedor `cli` o para un host con la Supabase CLI y `supabase start`; las claves salen de `supabase status`, nunca del repo. Crear el usuario de debug (`debug@debug.com`) en la base del contenedor:

```sh
docker compose -p mi-agente -f compose.dev.yml run --rm cli bash scripts/db-migrate.sh
docker compose -p mi-agente -f compose.dev.yml run --rm cli bash scripts/create-debug-user.sh
```

`reset-supabase.sh` (reset + usuario de debug + seeds + Edge Functions), `send-test-notification.sh`, `create-user.sh` (worker o cliente, local o nube) y `setup-fcm-secrets.sh`: uso y detalles en [`docs/scripts-locales.md`](./docs/scripts-locales.md). `bin/check.sh` los prueba (`scripts/test-scripts-locales.sh`).

## Copias de seguridad

La base se copia **fuera de Supabase** (volcado de datos cifrado a un bucket de R2 aparte, 4 semanales y 3 mensuales) con `scripts/backup.sh`, y se restaura con `scripts/backup-restaurar.sh`. El runbook (qué entra y qué no, secretos, cómo correrlo y cómo reconstruir la base) está en [`docs/backups.md`](./docs/backups.md); `bin/check.sh` prueba una copia real y su restauración con conteos iguales.

## Observabilidad

Los errores de las Edge Functions van a **Sentry** y las corridas de los cron quedan en `ops.cron_runs`: ver [`docs/observabilidad.md`](./docs/observabilidad.md).

## Sincronización de catálogos

Los hoteles y las asignaciones de piletero entran en el registro de cambios (`pileteria.sync_changes`) y los teléfonos lo leen paginado con un cursor del servidor (`pileteria.get_catalog_changes`); un cursor más viejo que la retención responde «bajá todo». Contrato, cursor y retención: [`docs/sync-catalogos.md`](./docs/sync-catalogos.md).

## Visitas: `registrar_ingreso`

La entrada y la salida de un hotel se registran con la RPC `pileteria.registrar_ingreso` (idempotente por `(visita_id, tipo)`, con `entrada_pendiente` reintentable y validación del hotel asignado). El insert directo en `pileteria.ingresos` sigue para las apps viejas. Contrato y códigos: [`docs/registrar-ingreso.md`](./docs/registrar-ingreso.md).

## Reportes: `submit_reporte_v2`

Los reportes del motor de sincronización nuevo se envían con la RPC `pileteria.submit_reporte_v2`: errores con código del contrato (nunca `success:false` con HTTP 200), idempotencia por `(piletero, client_local_id)` y los ids de las fotos declarados en el reporte (primero el reporte, después las fotos; la respuesta trae el estado de cada foto). La RPC anterior `pileteria.submit_reporte` (formato `success:false`) se retiró en #43 (decisiones de Cristian del 18/12/2026: versión mínima obligatoria y sin usuarios hoy). Contrato y códigos: [`docs/submit-reporte-v2.md`](./docs/submit-reporte-v2.md).

## Medición de R2 (solo lectura)

Scripts para medir el tamaño de las fotos en R2, su crecimiento y los huérfanos (objetos sin fila y filas sin objeto), con consultas SQL de solo lectura y un `rclone` con token de solo lectura, más el informe mensual y la alerta de crecimiento del bucket (`scripts/r2/crecimiento.ts`, programada): [`scripts/r2/README.md`](./scripts/r2/README.md).

## Despliegue

El backend se despliega con la **integración Git de Supabase** desde las ramas `staging` y `production` (cada una a su proyecto); `develop` solo se revisa. Un commit se promueve con `scripts/promover.sh` (deja el tag `promover/<ambiente>@<fecha>`), el historial remoto se compara con el del repo con `scripts/verificar-migraciones-remotas.sh`, y el CI frena las migraciones nuevas que borran datos sin marca (`scripts/migraciones-destructivas.sh`). Runbook, pasos de Cristian y convención de migraciones destructivas: [`docs/deploy.md`](./docs/deploy.md).

## Imágenes de reportes (insert directo)

La política INSERT de `pileteria.reporte_imagenes` solo acepta URLs de imágenes del Storage propio (`<supabase_url>/storage/v1/object/...`) o de los hosts de R2/CDN que el servidor tenga configurados. **Antes de aplicar la migración `20261218160000` en un proyecto**, cargá los hosts de `R2_PUBLIC_BASE` (lista separada por comas, sin esquema = `https://`); sin esto, los reportes con fotos de R2 se rechazan (`42501`):

```sql
select vault.create_secret('cdn.gustagua.com,media.gustagua.com', 'imagenes_hosts_permitidos');
-- o, por GUC: alter database postgres set app.settings.imagenes_hosts_permitidos = 'cdn.gustagua.com,media.gustagua.com';
```

Desde la migración `20261218180000`, la política INSERT de `pileteria.reporte_imagenes` aplica la misma validación (`pileteria.imagen_url_valida`), así que un insert directo por PostgREST con un host no listado también se rechaza (`42501`). Cargá los hosts antes de aplicarla.

## Licencia

Uso propio — todos los derechos reservados. Ver [LICENSE](./LICENSE).
