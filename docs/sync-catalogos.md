# Bajada de catálogos: registro de cambios y lectura con cursor del servidor (SYNC-14)

Cómo se entera el teléfono de que un catálogo cambió. Cubre los defectos D-23 y D-24 de la auditoría de sincronización (§6.5 y §6.6). El lado del teléfono (bajada dentro del ciclo, aplicar las bajas) es SYNC-28.

## Qué se registra

Cada cambio de un catálogo deja una fila en `pileteria.sync_changes` (lo escriben triggers; nadie escribe a mano). Lo nuevo:

| `tipo_entidad` | Origen | `entidad_id` | `cuenta_id` | `user_id` (destinatario) |
|---|---|---|---|---|
| `cuentas` (hoteles) | `clients.cuentas` | el id del hotel | el propio hotel | — |
| `user_cuentas` (asignaciones) | `worker.user_cuentas` | `<user_id>:<cuenta_id>` | el hotel | el piletero asignado |

- Los dos suben también la versión del catálogo `cuentas` en `pileteria.catalog_versions` (antes quedaba fija en 1).
- `accion` es `I` (alta), `U` (cambio) o `D` (baja, lápida). `datos` trae la fila completa (la vieja, en una baja).
- Una asignación va **dirigida** al piletero (`user_id`): la ve él y los admin, no sus compañeros del mismo hotel. Así ve también su **baja**: al quitarle un hotel (o al borrar el hotel) ya no pertenece a él por `cuenta_id`, pero la lápida le llega igual.
- Un hotel solo lo ven quienes lo tienen asignado y los admin. Si se **borra** el hotel, el piletero recibe la baja de su asignación (`user_cuentas` + `D`) y de ahí saca el hotel del teléfono; la baja del propio hotel (`cuentas` + `D`) la ven los admin. Lo normal es dar de baja con `activo = false`, que es un cambio (`U`) que sí le llega.
- Cuando el piletero recibe un `user_cuentas` + `I`, le toca bajar ese hotel **y sus piscinas** (las piscinas viejas no se re-emiten: el cambio que las registró es anterior a su asignación). Es trabajo del cliente (SYNC-28).

## Lectura: `pileteria.get_catalog_changes(p_cursor text, p_limit int)`

`rpc` de PostgREST sobre el schema `pileteria`, ejecutable por `authenticated`. `SECURITY INVOKER`: la RLS de `sync_changes` decide qué ve cada uno; la función no recibe ni filtra por usuario.

```json
{ "bajar_todo": false,
  "cambios": [{ "id": 12, "tipo_entidad": "user_cuentas", "entidad_id": "<user>:<cuenta>",
                "accion": "I", "datos": { }, "cuenta_id": "<uuid>", "created_at": "…" }],
  "hay_mas": false,
  "cursor": "812:0" }
```

- `p_limit`: por defecto 500, mínimo 1, máximo 1000 (la respuesta es un solo JSON: el `max_rows` de la API no la corta).
- `hay_mas = true`: pedir otra página con el `cursor` devuelto, sin esperar. El teléfono **guarda el cursor solo cuando aplicó todos los cambios** de la respuesta; si algo falla, no lo avanza y vuelve a pedir desde el anterior (aplicar un cambio dos veces es inocuo: alta y cambio son upsert, baja es borrar si existe).
- Los cambios salen en orden de cursor, no de `id`.
- Una cuenta desactivada recibe el error `cuenta_desactivada` (`PT403`) en vez de una respuesta: el cursor no avanza ([`cuentas-desactivadas.md`](./cuentas-desactivadas.md)).

### El cursor

Es texto `xmin_w:id`, no una hora. `xmin_w` es la transacción que escribió el cambio (lo fija la base, en la transacción del escritor). La función entrega solo lo que está por debajo de `pg_snapshot_xmin(pg_current_snapshot())`, es decir, de transacciones ya terminadas, y ordena por `(xmin_w, id)`. Por eso una escritura que confirma tarde no queda detrás de un cursor que ya avanzó: espera y sale en la lectura siguiente. Con la hora (`created_at = now()`, el inicio de la transacción) se perdería. El teléfono no interpreta el cursor: lo guarda y lo devuelve tal cual.

Una transacción muy larga con escrituras retrasa la entrega de lo posterior hasta que termina; no pierde nada.

### «Bajá todo»

`bajar_todo = true` (con `cambios` vacío y un `cursor` desde el cual seguir) cuando:

| `motivo` | Cuándo |
|---|---|
| `sin_cursor` | El teléfono no manda cursor (primera vez, o «forzar resincronización»). |
| `cursor_antiguo` | El cursor no está por encima de lo ya purgado: puede faltar algo. |
| `cursor_invalido` | No se entiende, o es de una base distinta. Ante la duda, bajar todo. |

El teléfono baja los catálogos completos (como hoy, por tabla) **después** de recibir el cursor y sigue desde ahí; lo que cambie durante la bajada vuelve a llegar en la lectura siguiente.

## Retención

`pileteria.purgar_sync_changes(p_retener interval default '90 days')` borra el registro más viejo que 90 días y anota en `pileteria.sync_retencion` hasta qué transacción purgó. La corre `pg_cron` todos los días a las 03:30 (`pileteria-purgar-sync-changes`); `authenticated` y `anon` no pueden ejecutarla. Cambiar la retención = reprogramar el job con otro intervalo (`cron.schedule('pileteria-purgar-sync-changes', '30 3 * * *', $$SELECT pileteria.purgar_sync_changes(interval '60 days')$$)`), a decisión de Cristian.

Un teléfono que no se conecta más de 90 días recibe `cursor_antiguo` y baja todo: no hay otro costo.

## Restaurar en un proyecto nuevo

`xmin_w` y `purgado_hasta` son ids de transacción del cluster que los escribió: en otro proyecto el contador es otro. Por eso `sync_changes` y `sync_retencion` **no entran en la copia** (`docs/backups.md`) y `scripts/backup-restaurar.sh` vacía `sync_changes` y deja `purgado_hasta` en el contador del destino. Todo cursor anterior a la restauración (más alto o más bajo que el contador nuevo) recibe `bajar_todo` **una sola vez**; los que se entregan desde ahí siguen bien. `scripts/backup-prueba.sh` lo verifica con cursores de ambos lados.

## Pruebas

`supabase/tests/97_sync_catalogos_cursor.sql` (triggers, visibilidad por piletero, paginación, orden por transacción, retención, permisos) y la matriz de permisos en `10_permisos.sql`.
