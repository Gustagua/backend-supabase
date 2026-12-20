# Observabilidad del backend (G-19)

Dos cosas, según quién falla:

| Qué falla | Dónde queda | Cómo se ve |
|---|---|---|
| Una **Edge Function** (excepción o corrida con errores parciales) | **Sentry**, el mismo centro de errores que las apps (decisión de Cristian, 18/12/2026: «Sentry para web y mobile, así tenemos un solo centro de info») | Panel de Sentry, filtrando por `environment` y por el tag `function` |
| Un **cron** (el invocador no llamó, la función no respondió o devolvió error) | Tabla `ops.cron_runs` (una fila por corrida) | SQL editor de Supabase |

## Edge Functions → Sentry

`supabase/functions/_shared/error-reporter.ts` manda el evento a Sentry con `fetch` (sin SDK ni dependencias nuevas). Cada Edge Function llama `reportError(error, { function, req })` en el `catch` que devuelve el 500; `check-overdue-tasks`, `check-overdue-visits` y `notify-ingreso` además reportan con `reportMessage` cuando la corrida termina con errores parciales (respuesta 207).

Cada evento lleva: tag `function`, `environment`, `release` y el **ID real del usuario** (`user.id`, el `sub` del JWT del que llamó; las llamadas del servidor no tienen usuario). **Nunca** correo, nombre, ubicación, IP, cuerpo, headers ni URL del pedido; los correos que aparezcan dentro de un mensaje de error se reemplazan por `[email]`.

Configuración: **secrets de cada proyecto de Supabase** (valores en el panel o con `supabase secrets set`, nunca en el repo ni en un issue; este repo es público):

| Secret | Valor |
|---|---|
| `SENTRY_DSN` | DSN del proyecto de Sentry de las Edge Functions. **Si falta, no se reporta nada y nada falla.** |
| `SENTRY_ENVIRONMENT` | `develop`, `staging` o `production`, según el proyecto de Supabase. |
| `SENTRY_RELEASE` | Versión del backend (por ejemplo el sha corto del commit desplegado). |

Reportar nunca rompe una función: espera como máximo 2 s a Sentry y cualquier fallo se ignora (queda el log de la función).

Probar un DSN nuevo (un evento aparece en el panel con entorno, versión y el usuario de prueba):

```sh
SENTRY_DSN=<dsn> SENTRY_ENVIRONMENT=develop SENTRY_RELEASE=prueba \
  docker compose -f compose.dev.yml run --rm -e SENTRY_DSN -e SENTRY_ENVIRONMENT -e SENTRY_RELEASE \
  deno run --allow-env --allow-net scripts/probar-reporte-errores.ts
```

Dónde se aloja Sentry (nube o propio), la cuenta y el DSN son de Cristian / infra: ver las pendientes del PR.

## Cron → `ops.cron_runs`

Antes, `notifications.invoke_check_overdue_tasks()` e `invoke_check_overdue_visits()` tragaban sus errores con `RAISE WARNING`. Ahora cada corrida deja una fila:

| `estado` | Significa |
|---|---|
| `encolado` | pg_net aceptó el pedido; todavía no hay respuesta de la función |
| `ok` | la función respondió 2xx (distinto de 207) |
| `error` | no se pudo llamar (URL o service role sin resolver, excepción), la función falló (no 2xx), respondió parcial (207), venció el timeout o pg_net no respondió en 1 hora; la columna `error` dice cuál |

Un pg_cron (`ops-reconciliar-cron-runs`, cada 10 minutos) completa las corridas `encolado` con la respuesta de pg_net (`net._http_response`, que pg_net borra a las 6 horas) y vence las que quedaron sin respuesta.

```sql
-- Corridas fallidas de los últimos 7 días
select job, started_at, status_code, error
from ops.cron_runs
where estado = 'error' and started_at > now() - interval '7 days'
order by started_at desc;

-- Última corrida de cada cron
select distinct on (job) job, estado, started_at, error
from ops.cron_runs order by job, started_at desc;
```

- El schema `ops` **no está expuesto por la API** (no figura en `[api].schemas` de `supabase/config.toml`). La tabla tiene RLS con una sola política: SELECT para admin. Nadie escribe desde la API.
- El trigger `notify_ingreso_supervisors()` (no es un cron) no se registra acá: sigue con `RAISE WARNING`.
- La tabla crece unas ~10 filas por día; no hay purga automática.
- Una corrida `error` **no avisa sola**: hoy se mira con la consulta de arriba. Un aviso (por ejemplo un check que alerte si la última corrida está en `error`) queda como pendiente del PR.
