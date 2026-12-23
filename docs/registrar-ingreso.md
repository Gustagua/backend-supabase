# Visitas: `pileteria.registrar_ingreso` (SYNC-13)

Vía del motor de sincronización del mobile para registrar la entrada y la salida de un hotel. Cubre los defectos D-17, D-18 y D-19 (parcial) de la auditoría de sincronización (§6.4). Contrato transversal: `docs/contrato-sync.md` §2.1 y §5 de `docs-organizacion`.

## Llamada

`rpc` de PostgREST sobre el schema `pileteria`, ejecutable por `authenticated` (no por `anon`). `SECURITY DEFINER` con `search_path` vacío; el piletero es siempre el del token (`auth.uid()`), nunca un parámetro.

| Parámetro | Tipo | Notas |
|---|---|---|
| `p_visita_id` | `uuid` | El que eligió la pantalla; la entrada y la salida de una visita lo comparten |
| `p_tipo` | `text` | `entrada` o `salida` |
| `p_cuenta_id` | `uuid` | El hotel |
| `p_timestamp` | `timestamptz` | Hora **con zona** (el teléfono manda UTC) |
| `p_latitud`, `p_longitud` | `numeric` | Opcionales; latitud en [-90, 90], longitud en [-180, 180] |
| `p_registrado_offline` | `boolean` | `true` si se hizo sin conexión (por defecto `false`) |

Respuesta correcta (`jsonb`): `estado` (`registrado` o `ya_estaba`), `ya_estaba` (booleano), `ingreso_id`, `visita_id`, `tipo`, `cuenta_id`, `timestamp`, `registrado_offline`. Si ya estaba, devuelve **lo guardado** (no cambia nada, aunque el reintento traiga otra hora u otro hotel).

## Reglas

- **Idempotente por `(visita_id, tipo)`**: repetir una entrada o una salida responde `ya_estaba`. Va antes que las demás validaciones: un reintento cuya respuesta se perdió termina en «ya estaba» aunque en el medio le hayan quitado el hotel.
- **Salida sin entrada**: `entrada_pendiente`, de la clase «reintentar». No deja nada guardado.
- **Hotel**: la entrada exige que el hotel esté asignado al piletero (`worker.user_cuentas`). La salida hereda el hotel de su entrada y debe ser el mismo; si la entrada no existe y el hotel no es suyo, responde `hotel_no_asignado` (esperar no lo arregla).
- **Salida anterior a su entrada**, o de otro hotel: `valor_fuera_de_rango`.
- Un `visita_id` que ya usa otro piletero: `dato_repetido` (no se lee ni se pisa lo ajeno).
- **Quién**: solo un piletero (o un admin) registra entradas y salidas (decisión de Cristian del 21/12/2026, «Ingresos»). Otro rol, aunque tenga el hotel, recibe `42501` `forbidden` (403: sesión válida sin permiso; el contrato lo clasifica «inválido» y se informa). El admin puede registrar en cualquier hotel; el piletero, solo en los de sus cuentas.

## Errores

Forma del contrato §2.1: `RAISE EXCEPTION` con SQLSTATE propio, `message` = código y `hint` = texto para el piletero. El SQLSTATE `PTnnn` hace que PostgREST responda con el estado HTTP `nnn`; el teléfono clasifica **por `message`**, no por el estado ni por el texto.

| `message` | SQLSTATE (HTTP) | Clase | Cuándo |
|---|---|---|---|
| `entrada_pendiente` | `PT409` (409) | Reintentar | Salida cuya entrada todavía no está en el servidor |
| `hotel_no_asignado` | `PT422` (422) | Inválido | El hotel no está asignado al piletero |
| `valor_fuera_de_rango` | `PT422` (422) | Inválido | Tipo, hotel, hora o ubicación inválidos; salida que no cuadra con su entrada |
| `dato_repetido` | `PT409` (409) | Inválido | El `visita_id` es de otro piletero |
| `sin_sesion` | `PT401` (401) | Sin sesión | La llamada no trae usuario |
| `cuenta_desactivada` | `PT403` (403) | Inválido | La cuenta se desactivó. Va antes de todo lo demás, también de la idempotencia ([`cuentas-desactivadas.md`](./cuentas-desactivadas.md)) |

## Lo que no cambia

El insert directo en `pileteria.ingresos` (política `pileteria_ingresos_insert_piletero_o_admin`: piletero con el hotel en sus cuentas, o admin) sigue funcionando para las apps viejas; se cierra cuando se retiren (auditoría §7). Los disparadores de `ingresos` (pareja entrada/salida, notificación) siguen aplicando a las dos vías.
