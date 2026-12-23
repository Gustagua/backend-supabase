# Reportes: `pileteria.submit_reporte_v2` (SYNC-11)

Vía del motor de sincronización del mobile para enviar un reporte. Cubre los defectos D-07 (un rechazo del servidor se reintenta para siempre), D-08 (clave de idempotencia débil) y D-19 (parcial: hora con zona) de la auditoría de sincronización (§6.2). Contrato transversal: `docs/contrato-sync.md` §2.1 y §3 de `docs-organizacion`; decisiones en los ADR-006 y ADR-007 («primero el reporte, después las fotos», decisión de Cristian del 18/12/2026).

La RPC anterior `pileteria.submit_reporte` (formato `success:false`) **se retiró** en backend-supabase#43, por las decisiones de Cristian del 18/12/2026 «Vers. mínima» (la app obliga a actualizar) y «Usuarios hoy» (nadie usa la app hoy, sin compatibilidad). `submit_reporte_v2` es la única RPC de envío de reportes.

## Llamada

`rpc` de PostgREST sobre el schema `pileteria`, ejecutable por `authenticated` (no por `anon`). `SECURITY DEFINER` con `search_path` vacío; el piletero es siempre el del token (`auth.uid()`), nunca un parámetro.

| Parámetro | Tipo | Notas |
|---|---|---|
| `p_piscina_id` | `bigint` | La pileta. Tiene que ser de una cuenta del piletero o del supervisor que reporta (o el usuario ser admin) |
| `p_client_local_id` | `text` | Clave del reporte, estable por borrador. Obligatoria |
| `p_estado` | `text` | Estado de la pileta (`pileteria.estado_piscina`). Por defecto `regular` |
| `p_observaciones` | `text` | Opcional |
| `p_realizado_en` | `timestamptz` | Hora **con zona** (el teléfono manda UTC). Si falta, la hora del servidor |
| `p_mediciones` | `jsonb` | Lista de `{medicion_tipo_id, valor_decimal, valor_entero, valor_enum}` |
| `p_tareas` | `jsonb` | Lista de `{tarea_id}` (acepta e ignora `observacion`: la columna se eliminó a propósito) |
| `p_items` | `jsonb` | Lista de `{item_id, cantidad, marca_snapshot}` |
| `p_fotos` | `jsonb` | Lista de ids de foto (UUID en texto), generados en el teléfono al capturarlas. El reporte **no espera** a que estén subidas |

Respuesta correcta (`jsonb`):

| Campo | Qué es |
|---|---|
| `estado` | `registrado` (reporte creado) o `ya_estaba` |
| `ya_estaba` | booleano |
| `reporte_id` | Id del servidor |
| `counts` | `mediciones`, `tareas`, `items` y `fotos` guardados; `null` si ya estaba |
| `fotos` | Una entrada `{foto_id, estado}` por cada foto declarada del reporte (también las de envíos anteriores) |
| `fotos_pendientes` | Cuántas están `pendiente` (la web de supervisores muestra «faltan N fotos») |

## Reglas

- **Quién reporta**: un piletero o un supervisor de piletería con la pileta en una de sus cuentas, o un admin (decisión de Cristian del 21/12/2026, «Reportar»; el mismo criterio vale para el INSERT directo en `pileteria.reportes`). Otro rol, aunque tenga la cuenta, recibe `42501` `forbidden` (403: sesión válida sin permiso; «inválido» en el contrato). El reporte queda a nombre de quien lo envía.
- **Idempotente por `(piletero, client_local_id)`.** Dos pileteros con la misma clave no chocan (T-10). Repetir el envío devuelve el mismo reporte **sin cambiar sus datos**; las fotos declaradas que el reporte no conocía se **suman** y las que ya tenía no se duplican ni cambian de estado. La consulta de idempotencia va **antes** de las validaciones de contenido: un reintento cuya respuesta se perdió termina en `ya_estaba` aunque en el medio se haya borrado un producto o se le haya sacado la pileta. Dos envíos simultáneos con la misma clave los serializa el índice único `(piletero_id, client_local_id)`.
- **Foto reemplazada** (backend-supabase#100): si una foto declarada ya se reemplazó con `sign-upload` («reemplazar»), el reporte queda con la nueva en su lugar y `fotos` trae la nueva, no la vieja ([`sign-upload-v3.md`](./sign-upload-v3.md)).
- **Todo o nada.** Las validaciones corren antes de escribir; un rechazo no deja nada guardado (ni reporte ni fotos).
- **Fotos.** Cada id declarado queda como fila de `pileteria.reporte_imagenes` con `estado_foto = 'pendiente'`, sin URL ni clave. El servidor **no arma la URL** acá: la foto la vincula `sign-upload` v3 (backend-supabase#41) cuando la confirma, que pasa la fila a `vinculada` y le pone `url` y `clave`. Un id repetido en la misma lista es una sola foto; el mismo id en reportes distintos no choca (la unicidad es por reporte).
- **Estados de foto en la respuesta**: `pendiente` (declarada, todavía no llegó), `vinculada` (el servidor la tiene y la unió al reporte), `descartada` (el piletero la descartó con constancia; el reporte muestra «1 foto no se pudo enviar»). El estado `faltante` del contrato todavía no se emite: ver «Lo que queda para #41».
- **Hora.** `p_realizado_en` es `timestamptz`: el servidor guarda el instante exacto que manda el teléfono (UTC con zona). `ultima_ejecucion` de la tarea solo avanza (migración 20261218210000, #37).
- **Productos y tareas**: `item_id` y `tarea_id` tienen que existir; repetidos en el mismo reporte se rechazan. Los productos usan `cantidad >= 0`. Las mediciones usan un tipo existente y un valor dentro de `valor_min`/`valor_max` del tipo; el tipo 6 (`estado_piscina`) se ignora, como en la RPC anterior.

## Errores

Forma del contrato §2.1: `RAISE EXCEPTION` con SQLSTATE propio, `message` = código, `hint` = texto para el piletero y `detail` = el dato que lo causa. El SQLSTATE `PTnnn` hace que PostgREST responda con el estado HTTP `nnn`; el teléfono clasifica **por `message`**, no por el estado ni por el texto.

| `message` | SQLSTATE (HTTP) | Clase | `detail` | Cuándo |
|---|---|---|---|---|
| `pileta_no_asignada` | `PT422` (422) | Inválido | `piscina_id=<id>` | La pileta no es de una cuenta del piletero. Una pileta inexistente responde igual (no revela si existe) |
| `producto_inexistente` | `PT422` (422) | Inválido | `item_id=<id>` | Un producto del reporte ya no existe |
| `tarea_inexistente` | `PT422` (422) | Inválido | `tarea_id=<id>` | Una tarea del reporte ya no existe |
| `dato_repetido` | `PT409` (409) | Inválido | `item_id=<id>`, `tarea_id=<id>` o `medicion_tipo_id=<id>` | Un producto, una tarea o una medición vienen repetidos |
| `valor_fuera_de_rango` | `PT422` (422) | Inválido | el dato (`estado=…`, `medicion_tipo_id=…, valor=…`, `cantidad del item_id=…`, `foto_id=…`, `client_local_id`) | Un valor está fuera de su rango o tiene formato inválido: estado inexistente, medición fuera de sus límites o de un tipo inexistente, cantidad negativa, id de foto que no es UUID, listas que no son listas, falta la clave del reporte |
| `sin_sesion` | `PT401` (401) | Sin sesión | | La llamada no trae usuario |
| `cuenta_desactivada` | `PT403` (403) | Inválido | | La cuenta se desactivó. Va antes de todo lo demás, también de la idempotencia ([`cuentas-desactivadas.md`](./cuentas-desactivadas.md)) |
| (SQLSTATE `40001`, `40P01`, `55P03`, `57014`, 5xx) | los de la base | Reintentar | | Conflicto pasajero de la base (contrato §2) |

Un permiso denegado **con** sesión válida (`42501` + 403, por ejemplo si un despliegue olvida el `GRANT EXECUTE`) no es «sin sesión»: el contrato lo trata como inválido y se informa al servicio de errores.

## Lo que queda para #41 (`sign-upload` v3)

- Vincular la foto: pasar la fila `pendiente` a `vinculada`, con `url` y `clave`, al confirmar la subida; y el caso inverso («llegue primero la que llegue»), que `submit_reporte_v2` vincule al declarar una foto que ya está en el registro de subidas (`pileteria.fotos_subidas`, que crea #41).
- Descartar: pasar la fila a `descartada`.
- El límite por hora de `sign-upload` v1/v2 cuenta filas de `reporte_imagenes` por `created_at`; las fotos pendientes cuentan igual. #41 lo reemplaza por el registro de firmas (v3), así que no se toca acá.
- El estado `faltante` del contrato (§3) necesita ese registro (una foto que el servidor dio por subida y ya no tiene): lo emite #41 cuando exista.

## Lo que no cambia

El insert directo en `pileteria.reporte_imagenes` (política `pileteria_reporte_imagenes_insert_authenticated`, que sigue exigiendo una URL permitida y ahora además solo admite la vía vieja: `foto_id` y `clave` nulos y `estado_foto = 'vinculada'`; esas columnas las fija el servidor, así que una foto `pendiente` o `descartada`, o una clave de objeto, no se pueden insertar a mano; la tabla además exige `foto_id` en toda foto `pendiente`). Las filas existentes quedan `vinculada`, con su URL, y `foto_id` nulo.

**Orden de despliegue** (informe §6.8): la web de supervisores tiene que mostrar una foto `pendiente` (sin URL) **antes** de que salga la app que usa esta función.
