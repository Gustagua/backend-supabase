# Scripts de entorno local

Todos son **bash** (no queda ningún `.ps1` en `scripts/`) y comparten `scripts/local-lib.sh`. Corren en dos entornos:

- **Contenedor `cli`** (`docker compose -p <carril> -f compose.dev.yml run --rm cli bash scripts/<script>.sh`): la base es Postgres de Supabase **sin** Auth ni API. Sirven los que solo necesitan la base (`create-debug-user.sh`, `reset-supabase.sh --solo-seeds`).
- **Host con la Supabase CLI** y `supabase start`: URL de la API, clave `service_role` y URL de la base salen de `supabase status -o env`. Si hace falta, se pisan con `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` y `DB_URL`. **Ninguna clave está escrita en el repo.**

| Script | Para qué |
|---|---|
| `create-debug-user.sh [--todos-los-roles]` | Crea `debug@debug.com` / `debug` con su perfil y el rol de piletero (`supabase/seed/debug_user.sql`). Con Auth usa la API admin; sin Auth (la base del contenedor `cli`) inserta el usuario en `auth.users`. Idempotente. |
| `reset-supabase.sh [--solo-seeds] [--sin-seeds] [--sin-usuario-debug] [--sin-funciones] [--probar-seeds]` | `supabase db reset`, usuario de debug con todos los roles, seeds (`test_mediciones.sql`) y `supabase functions serve` en segundo plano. `--probar-seeds` corre los seeds en una transacción que se deshace. |
| `send-test-notification.sh [--user-id <uuid>] [--channels inapp,push] [--priority …] [--interactivo] [--simular]` | Llama a la Edge Function `notify` con la service role local. `--simular` muestra la llamada sin mandarla. |
| `create-user.sh worker\|cliente … [--nube] [--si]` | Alta de un worker (perfil, roles, cuentas) o de una cuenta de cliente con su usuario, por la API. La contraseña va por `USER_PASSWORD` o se pide sin eco. |
| `setup-fcm-secrets.sh <service-account.json> [<project id>]` | `supabase secrets set` de `FCM_PROJECT_ID` y `FCM_SERVICE_ACCOUNT` (por archivo temporal, no por argumentos) en el proyecto **linkeado**. |

**Aviso:** `supabase/seed/test_mediciones.sql` hoy falla contra las migraciones actuales (busca las categorías de stock «Quimicos» y «Equipamiento», que el catálogo de `20260316190000` ya no tiene, y el `INSERT` de ítems revienta por `categoria_id` nulo). El reset sigue con los demás seeds y termina con error; arreglar el seed es un seguimiento aparte (qué categorías usar es dato del negocio).

Reglas comunes:

- **Solo contra lo local.** `create-debug-user.sh`, `reset-supabase.sh` y `send-test-notification.sh` cortan si la API o la base no son de esta máquina (la contraseña de debug es pública). `create-user.sh` solo sale de lo local con `--nube`, que exige `SUPABASE_URL` (https) y `SUPABASE_SERVICE_ROLE_KEY` por variables de entorno.
- Sin `jq`: el JSON se arma con escapes propios y se rechazan los valores con saltos de línea.
- Las pruebas son `scripts/test-scripts-locales.sh` (parte de `bin/check.sh` y del CI): usan un `curl` y una `supabase` falsos y dejan la base como estaba.

## Qué pasó con los `.ps1`

`create-debug-user.ps1`, `reset-supabase.ps1`, `send-test-notification.ps1`, `create-user-cloud.ps1` y `setup-fcm-secrets.ps1` se portaron a bash (los nombres son los mismos con `.sh`; `create-user-cloud` pasó a `create-user.sh` y ya no es interactivo, todo va por opciones). Dejaron de estar la clave `service_role` demo escrita en tres de ellos y la ruta de Windows del service account de Firebase.

## Archivo histórico: migración GM → Gustagua

`scripts/migration/` (migración one-shot de datos desde GMGustagua, en Python, con su README) salió del árbol. Quedó en el tag **`archivo/migracion-gm-gustagua`** (el estado de `develop` justo antes de sacarlo):

```sh
git show archivo/migracion-gm-gustagua:scripts/migration/README_MIGRACIÓN.md
git checkout archivo/migracion-gm-gustagua -- scripts/migration     # para volver a usarlo (sin su .env)
```
