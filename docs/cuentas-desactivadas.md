# Cuentas desactivadas

Una cuenta está desactivada cuando su trabajador tiene `worker.profiles.activo = false` (lo cambia el admin, o el supervisor sobre los pileteros de sus cuentas, con `update_worker_profile`). Desde ese momento **no lee ni envía datos**, aunque su sesión siga abierta. Migración `20261222150000` (backend-supabase#103).

Bloquea **solo** `activo = false`. Un usuario sin fila en `worker.profiles` (por ejemplo, del portal de clientes) sigue igual. Reactivar la cuenta devuelve todo como estaba: no se borra ningún rol, hotel ni dato.

## Qué hace el servidor

| Qué | Cómo responde |
|---|---|
| Roles y cuentas (`has_role`, `has_any_role`, `my_cuenta_ids`, `is_admin`…) | No tiene ninguno: las RPC que exigen un rol responden `42501` y `create-worker`, 403 |
| Lectura y escritura directa de tablas y de `storage.objects` | La política restrictiva `solo_cuenta_activa`: no ve filas y no escribe. Solo puede **leer su propia fila de `worker.profiles`** |
| `submit_reporte_v2`, `registrar_ingreso`, `get_catalog_changes` | Error `cuenta_desactivada`, `PT403` (403). No reintentable. Va antes de la idempotencia |
| `add_product_to_report` | `{success: false, error: "cuenta_desactivada"}`, HTTP 200 (su forma de siempre) |
| `can_add_product_to_report` | `{can_add: false, reason: "cuenta_desactivada"}` |
| `sign-upload` (todas las acciones) | 403 `{codigo: "cuenta_desactivada", reintentable: false}` |
| `notifications-inbox` | 403 `{success: false, error: "cuenta_desactivada"}` |
| `sign-read` | 403 `sin_acceso` (la RLS no le deja ver la foto) |
| Avisos | No es destinataria (supervisores y pileteros de la cuenta, admins, visita prolongada). Una tarea atrasada se sigue avisando al supervisor y al admin aunque todos sus pileteros estén desactivados |

`register_push_token` no cambia: registrar el token de un teléfono se lo saca al usuario anterior, y a la cuenta desactivada no se le envían avisos.

`get_catalog_changes` falla en vez de responder vacío para que el teléfono no avance su cursor: al reactivar la cuenta recibe lo que cambió mientras tanto.

## Al escribir una migración

- **Toda tabla nueva con RLS** en los schemas de negocio lleva la política (lo verifica `supabase/tests/00_esquema.sql`):

  ```sql
  CREATE POLICY solo_cuenta_activa ON <schema>.<tabla> AS RESTRICTIVE FOR ALL TO authenticated
  USING ((SELECT public.cuenta_activa())) WITH CHECK ((SELECT public.cuenta_activa()));
  ```

- **Toda RPC `SECURITY DEFINER` nueva** salta la RLS: si no exige un rol o una cuenta con los ayudantes, tiene que preguntar `public.cuenta_activa()`.
- **Toda Edge Function nueva** que use la `service_role` en nombre de un usuario pregunta antes `cuenta_activa` con el JWT de quien llama (`supabase/functions/_shared/cuenta_activa.ts`).
- En las políticas, envolver `is_admin()` y compañía en `(SELECT …)`: se evalúan una vez por consulta y no por fila.
