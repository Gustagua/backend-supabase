# Despliegue del backend: staging y producción

Cómo llega un cambio de este repo a Supabase. Lo decidido está en `docs-organizacion` (privado): `ADR-004` (el backend se despliega con la **integración Git de Supabase**, sin workflow con la CLI ni token de Supabase en Forgejo), `ADR-010` (ambientes y camino de un cambio) y `ADR-012` (cuándo se envía a GitHub), con la aclaración que hizo Cristian el 22/12/2026 (el ADR nuevo se escribe en docs-organizacion#25). Este documento es el runbook; si cambia una decisión, cambia primero el ADR.

> **Nunca un secreto acá, en un issue, en un PR ni en un log.** Este repo es público. De las claves y las URLs de conexión se dice dónde están, no su valor.

## Ambientes

| Ambiente | Proyecto de Supabase | Rama que lo despliega | Quién lo mueve |
|---|---|---|---|
| Local | Postgres en Docker (`compose.dev.yml`) | — | cada quien, con `bash bin/check.sh` |
| Staging | proyecto de staging, plan gratuito (lo crea Cristian) | `staging` | por tag o por pedido de Cristian |
| Producción | proyecto de producción | `production` | solo Cristian |

## El camino de un cambio

1. **PR a `develop`** en Forgejo, con revisión. El CI (`ci / check (pull_request)`) corre el check completo y, además, la guarda de [migraciones destructivas](#migraciones-destructivas).
2. **Promoción a staging**: un commit de `develop` pasa a `staging` con `scripts/promover.sh` (abajo). Queda el tag `promover/staging@<aaaammdd-hhmm>`.
3. **La rama `staging` va a GitHub al promoverla** (el envío lo arma infra) y la integración Git de Supabase aplica las migraciones al proyecto de staging.
4. **Se verifica en staging** (abajo, «Qué verificar después de un deploy»).
5. **Promoción a producción**: un commit que ya está en `staging` pasa a `production`, solo por Cristian. Queda el tag `promover/production@<aaaammdd-hhmm>`. Si Cristian no está, el deploy espera. **La rama `production` no se envía a GitHub hasta la primera salida a producción**; después de esa primera salida vuelve el envío en el momento (ADR-004), y la integración despliega al proyecto de producción.

Los tags `promover/*` son el **registro de versión desplegada** (qué commit está en cada ambiente y cuándo): `git tag -l 'promover/*' --sort=-creatordate`. Reemplazan al `backend@<fecha>` que proponía la auditoría: el nombre lo fijó ADR-010. Los agentes no crean estos tags ni promueven: lo hace Cristian (o infra a su pedido).

### Promover

```sh
git fetch origin
bash scripts/promover.sh staging --dry-run        # muestra qué se promueve y no toca nada
bash scripts/promover.sh staging                  # develop -> staging, tag promover/staging@…
bash scripts/promover.sh production               # staging -> production, tag promover/production@… (solo Cristian)
bash scripts/promover.sh staging --commit <sha>   # un commit puntual de develop, no la punta
```

- Siempre es un **avance rápido**: si la rama destino no es ancestro del commit, para; nunca fuerza ni reescribe historia.
- Solo se promueve lo que ya está en la rama de origen (`develop` para staging, `staging` para producción): no se salta un ambiente.
- Un único `git push --atomic` lleva la rama y el tag a Forgejo; si falla, no queda tag local.
- Antes de promover: el CI del commit tiene que estar en verde (`node ~/.claude/skills/orquestador-iterativo/scripts/forja.mjs --org gustagua checks backend-supabase <sha>`), y para producción el commit tiene que haber estado en staging y verificado.

## La integración Git de Supabase

La conecta Cristian desde el panel de Supabase; los agentes no tienen token ni acceso al panel (decisión «Token Supa»).

1. Crear el **proyecto de staging** (plan gratuito).
2. En cada proyecto, **Settings → Integrations → GitHub**: conectar el repo `Gustagua/backend-supabase` de GitHub, con el directorio `supabase` del repo y la rama del ambiente: `staging` para el proyecto de staging y `production` para el de producción.
3. Cargar en cada proyecto la **configuración por entorno** antes de promover (valores en cada proyecto, nunca en el repo):
   - hosts de imágenes permitidos (`imagenes_hosts_permitidos`; staging `dev-cdn.gustagua.com`, producción `cdn.gustagua.com` y `media.gustagua.com`): ver «Imágenes de reportes» en el [README](../README.md);
   - el secreto de Vault `cron_secret` y los secretos de las Edge Functions (`docs/edge-functions.md`).
   - los orígenes de las webs que llaman a las Edge Functions desde el navegador, en el secret `CORS_ALLOWED_ORIGINS` (orígenes completos separados por coma; sin él ninguna web recibe `Access-Control-Allow-Origin`): ver «Validación de entradas y CORS» en [edge-functions.md](./edge-functions.md).
   - los secretos de Sentry de las Edge Functions (`SENTRY_DSN`, `SENTRY_ENVIRONMENT` con el nombre del ambiente y `SENTRY_RELEASE`): ver [observabilidad.md](./observabilidad.md). Sin `SENTRY_DSN` las funciones andan igual, pero sin reporte de errores.

Quedan por **infra**, con el OK de Cristian (ADR-004, «Pasos para infra»): el envío de `staging` a GitHub al promoverla (el de `production`, recién con la primera salida a producción), y sacar la aprobación obligatoria de esas dos ramas en Forgejo; tags `promover/production@*` protegidos para que solo los cree Cristian (ADR-010). Hasta que Cristian conecte la integración, el backend **no se despliega solo**: nada de este repo depende de ese paso para mergear.

## Qué verificar después de un deploy

El criterio es que **el historial de migraciones del proyecto coincida con el del repo**. Con la URL de conexión del proyecto (Settings → Database → Connection string; se pasa por el entorno, no se escribe en ningún archivo):

```sh
DATABASE_URL='postgresql://…' bash scripts/verificar-migraciones-remotas.sh
```

Compara `supabase_migrations.schema_migrations` del proyecto con `supabase/migrations/`, solo lee, y sale con 0 si coinciden. Si dice que hay migraciones del repo sin aplicar, la integración no corrió o falló (mirar el panel de Supabase, pestaña de la integración); si dice que hay migraciones remotas que el repo no tiene, alguien aplicó algo a mano: no se resuelve editando el historial, se escribe una migración que lo reconcilie.

### Edge Functions

La integración Git de Supabase despliega **solo las Edge Functions declaradas en `supabase/config.toml`** (una sección `[functions.<nombre>]` por función). Las 10 de `supabase/functions/` están declaradas, con el `verify_jwt` con que se desplegaban hasta ahora (`false` en `sign-upload` y `sign-read`, que validan la auth ellas mismas; `true` en el resto, que es el valor por defecto). Una función nueva se declara en `config.toml` **en el mismo PR** que la crea: `scripts/test-pipeline-despliegue.sh` (parte de `bin/check.sh` y del CI) falla si una carpeta de `supabase/functions/` no está declarada.

Al conectar la integración por primera vez, Cristian confirma además en el panel que **despliega las Edge Functions** del directorio `supabase`; si no lo hiciera, se siguen desplegando con `supabase functions deploy` a mano hasta resolverlo (lo anota Cristian en este documento). Después de cada promoción se verifica también la versión de las funciones: en el panel del proyecto (Edge Functions, fecha y versión de cada una) o con `supabase functions list --project-ref <ref>`; las 10 tienen que estar y con fecha posterior a la promoción.

`supabase/config.toml` es también lo que lee la integración en cada deploy: si la CLI no lo acepta, el deploy falla antes de aplicar nada. Por eso `scripts/test-pipeline-despliegue.sh` corre `supabase db push --dry-run` contra una base inexistente y exige que el error sea de conexión y no de configuración.

## Migraciones destructivas

Las migraciones van solo hacia adelante y **preservan los datos**. Una migración **nueva** que borra o pisa datos o estructura no entra sin marca: la guarda `scripts/migraciones-destructivas.sh` (la corre el CI en los PR a `develop`) falla ante:

- `DELETE FROM` y `TRUNCATE`;
- `DROP TABLE`, `DROP COLUMN` y `DROP SCHEMA`;
- `ALTER COLUMN … TYPE`.

Se ignoran los comentarios, las migraciones que la base del PR ya tiene y los cuerpos de funciones (`CREATE FUNCTION … AS $$ … $$`, que no corren al migrar); un bloque `DO $$ … $$` sí cuenta. Si el borrado es intencional (por ejemplo, un catálogo duplicado), la migración lleva una línea con el motivo, y/o el PR el label `migracion-destructiva`:

```sql
-- migracion-destructiva: catálogo duplicado; se conserva una fila por código y se pasan las referencias antes
```

La marca no aprueba nada: avisa a quien revisa. La aprobación de una migración destructiva es de Cristian en la revisión del PR; antes de promoverla a producción conviene tener una copia reciente (`docs/backups.md`). Probarla en local: `bash scripts/migraciones-destructivas.sh --base origin/develop`.

### Borrados que quedan en el historial

Una base desde cero (`bash bin/check.sh`) corre 79 migraciones; la guarda solo mira las **nuevas**, así que las viejas se revisaron una vez (issue #17, medido con `pg_stat_user_tables.n_tup_del` migración por migración). Lo que borra filas de catálogo en una base vacía:

| Migración | Qué borra | Estado |
|---|---|---|
| `20260316190000_draft_reset_catalogos_y_normaliza_propiedades` | catálogos de stock y propiedades legacy | **Neutralizada**: sin ningún borrado; repone por UPSERT y desactiva (`activo = false`) lo que antes borraba. Mismo resultado en una base nueva, salvo las filas desactivadas (4 marcas y 8 propiedades `POOL_*`). Si el ambiente ya tiene productos en reportes, no toca los catálogos existentes. |
| `20260125100001_estado_piscina_enum` | la medición `estado_piscina` (retirada a propósito) y sus mapeos | Se deja: retira una fila de catálogo que dejó de existir en el modelo. |
| `20260201000001_unify_tareas_piscina` | la fila `task_config` de `catalog_versions` | Se deja: la tabla `task_config` se elimina en la misma migración. |

Las dos últimas solo las eliminaría un baseline (`docs/baseline-migraciones.md`, decisión de Cristian). Las migraciones ya aplicadas en Supabase no se vuelven a correr, y la integración solo compara versiones, no contenido: por eso se pudo neutralizar la primera sin tocar los ambientes existentes.

### Secretos y URLs en migraciones

Ninguna migración lleva la URL de un proyecto (`<ref>.supabase.co`), una clave ni un host de ambiente: se leen de Vault o de un GUC con `notifications.server_secret(guc, nombre_vault)` (ver el README, «Imágenes de reportes», y `docs/edge-functions.md`). `scripts/test-pipeline-despliegue.sh` (parte del check y del CI) falla si una migración trae una URL de proyecto escrita.

## Revertir

No hay reversa automática: una migración mergeada no se edita. Un cambio malo se corrige con **otra migración hacia adelante**, que sigue el mismo camino (develop → staging → production). Si un cambio dañó datos, se restaura desde la copia de seguridad (`docs/backups.md`).

## Pruebas de estos scripts

`bash scripts/test-pipeline-despliegue.sh` (lo corre `bin/check.sh`): la guarda sobre migraciones de ejemplo y sobre un repo temporal, `promover.sh` contra un remoto temporal (sin tocar el de verdad) y `verificar-migraciones-remotas.sh` contra la base local del check.
