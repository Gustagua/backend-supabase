# `sign-upload` versión 3 y registro de subidas (SYNC-12)

Edge Function `sign-upload`, versión 3: la vía del motor de sincronización del mobile para subir fotos. Cubre los defectos D-06 (la reanudación por foto no funciona: cada reintento firmaba una clave nueva y dejaba objetos huérfanos) y D-22 (`sign-upload` no limitaba nada y su respaldo cortaba en 10 MB). Contrato transversal: `docs/contrato-sync.md` §4 de `docs-organizacion`. Decisiones: ADR-006 (fotos originales, subida idempotente, primero el reporte), ADR-009 (R2 detrás de Supabase) y las decisiones de Cristian del 18/12/2026 «Tope foto» (sin tope de tamaño) y «Foto dañada» (se puede descartar con constancia).

Es la **única** versión de `sign-upload`: las versiones 1 y 2 (firma de varios archivos, con respaldo en Supabase Storage y su límite por hora en `pileteria.firmas_solicitadas`) se retiraron en backend-supabase#43, por las decisiones de Cristian del 18/12/2026 «Vers. mínima» (la app obliga a actualizar) y «Usuarios hoy» (no hay nadie usando la app, no hace falta compatibilidad). Un pedido sin `accion` responde `422 valor_fuera_de_rango` (`detalle: accion`).

## Cómo se pide

`accion` en el cuerpo (`subir`, `confirmar`, `descartar` o `reemplazar`). Todo pedido exige `Authorization: Bearer <JWT del usuario>`. Un cuerpo vacío o que no es un objeto JSON se trata como `{}` y responde el mismo `422 valor_fuera_de_rango` sobre `accion`.

## Pedidos y respuestas

Siempre `POST` con cuerpo JSON. El teléfono no conoce R2: hace el `PUT` a la dirección que devuelve `subir`.

| Pedido | Respuesta 200 |
|---|---|
| `{accion: "subir", foto_id, reporte_local_id, bytes, tipo}` | `{estado: "subir", url, encabezados, vence_en}` — o `{estado: "ya_subida"}` |
| `{accion: "confirmar", foto_id}` | `{estado: "subida"}` o `{estado: "vinculada"}` |
| `{accion: "descartar", foto_id}` | `{estado: "descartada"}` |
| `{accion: "reemplazar", foto_id, foto_id_nueva, reporte_local_id}` | `{estado: "reemplazada"}` — o `{estado: "vinculada"}` |

- `foto_id`: UUID generado en el teléfono al capturar. `reporte_local_id`: la misma clave que el reporte envía como `client_local_id`; solo letras, números, `-` y `_` (hasta 100): entra en la clave del objeto. `bytes`: entero mayor que cero (el tamaño del archivo; **sin tope**). `tipo`: `image/jpeg`, `image/png`, `image/webp`, `image/heic` o `image/heif`.
- `subir` devuelve la dirección **prefirmada** (`url`), los `encabezados` que el teléfono tiene que mandar tal cual en el `PUT` (`Content-Type`, `Content-Length` con el tamaño declarado y `If-None-Match: *`) y `vence_en` (15 minutos; `SIGN_UPLOAD_V3_URL_TTL_SECONDS`, tope 1 hora).
- `subir` responde `ya_subida` solo si el servidor tiene la foto confirmada **y su objeto sigue en el almacenamiento**. Si el registro la daba por subida o vinculada pero el objeto ya no está, es el estado `faltante` del contrato (decisión del orquestador, 20/12/2026): la respuesta es `estado: "subir"` con `motivo: "faltante"`, el registro vuelve a `firmada` y su fila en el reporte a `pendiente`. Es el único caso en que `sign-upload` emite `faltante`; `submit_reporte_v2` no lo emite.
- `confirmar` consulta el objeto en R2 (`HEAD`): si existe y pesa lo declarado, lo marca subido y, si el reporte ya declaró la foto, lo vincula (`vinculada`). Repetirlo da el mismo resultado.
- `descartar` es idempotente, deja constancia aunque la foto nunca se haya firmado y borra el objeto si existía. Una foto **ya vinculada** no se descarta (no se pierde un dato del piletero): responde `vinculada` y no toca nada.

## Reemplazar una foto

Para «Sacar de nuevo» (backend-supabase#100, decisión de Cristian del 22/12/2026 «El servidor reemplaza»): la foto `foto_id_nueva` ocupa el lugar de `foto_id` en el reporte `reporte_local_id`.

- **La vieja deja de esperarse, sin constancia**: no cuenta en «faltan N fotos» ni en «N fotos no se pudieron enviar». **La nueva queda declarada** en el reporte y se vincula al confirmarse. No hace falta reenviar el reporte.
- **Cualquier orden**: antes o después de `subir` y `confirmar` de la nueva (si ya estaba subida, queda `vinculada` en el acto) y antes o después de que llegue el reporte (si llega después, declarando la vieja, el servidor pone la nueva en su lugar; la respuesta de `submit_reporte_v2` trae la nueva y no la vieja).
- **Idempotente**: repetir el mismo pedido responde `reemplazada` sin cambiar nada. Si se sacó de nuevo dos veces (1→2 y 2→3), los dos pedidos sirven en cualquier orden y queda la 3.
- `estado: "reemplazada"` es la confirmación: recién ahí el teléfono puede borrar el archivo viejo. El servidor borra el objeto de la vieja si existía; si el almacenamiento falla responde `almacenamiento_no_disponible` (503) con el reemplazo ya hecho, y el reintento completa el borrado.
- Después, `subir` o `confirmar` de la vieja responden `foto_descartada`.
- **Una foto ya vinculada no se reemplaza**: responde `estado: "vinculada"` y no toca nada (tampoco declara la nueva).
- **Solo el dueño del reporte**: el reporte se busca por el usuario del token y `reporte_local_id`; una foto declarada en el reporte de otro responde `sin_acceso` (403).

| Error | Cuándo |
|---|---|
| `valor_fuera_de_rango` (422) | Falta un campo, no tiene el formato o `foto_id_nueva` es igual a `foto_id` |
| `foto_descartada` (409) | La vieja ya se había descartado con constancia |
| `dato_repetido` (409) | Alguna de las dos es de otro reporte, o la vieja ya se había reemplazado por otra |
| `sin_acceso` (403) | La foto es del reporte de otro usuario |

## Reglas del servidor

1. **Clave determinística armada por el servidor**: `reportes/<usuario>/<reporte_local_id>/<foto_id>.<ext>`. El usuario sale del token, nunca del pedido. Pedir la firma de nuevo da la misma clave, así que repetir una subida no duplica objetos.
2. **Tamaño atado**: se firma el tamaño declarado (`Content-Length`). Al confirmar, el servidor consulta el objeto y, si no pesa lo declarado, lo **borra** y responde `tamano_no_coincide` (409): el teléfono vuelve a medir el archivo y lo declara de nuevo. Mientras la foto no esté confirmada, un `subir` con otro tamaño (o tipo) **reemplaza** al declarado y borra el objeto anterior. No hay tope de tamaño (decisión de Cristian).
3. **Solo si no existe**: el `PUT` lleva `If-None-Match: *` firmado; si el objeto ya está, R2 responde 412 y el teléfono pasa a confirmar.
4. **Tipo atado**: el `Content-Type` va firmado y solo se aceptan los tipos de imagen de arriba.
5. **Límite de firmas por usuario**: se cuentan fotos **nuevas** firmadas en la última hora en el registro (no filas de `reporte_imagenes`); reintentar una foto que ya está en el registro no gasta cupo. Por defecto **100 por hora** (`SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA`; decisión de Cristian del 21/12/2026: «100 estaba bien»). Al excederlo, **429** con `Retry-After` (segundos hasta que la firma más vieja salga de la hora) y `retry_after` en el cuerpo.
6. **Sin respaldo en Supabase Storage**: si R2 no responde, la respuesta es `almacenamiento_no_disponible` (503, reintentar). No hay fallback.
7. **La foto queda hecha al confirmar**, no al terminar el `PUT`.

## Errores

Cuerpo: `{codigo, mensaje, reintentable, detalle?, retry_after?}`. El teléfono clasifica por `codigo` (y por el estado HTTP donde el contrato lo dice), nunca por el texto. El `detalle` solo se devuelve en errores del pedido (4xx).

| `codigo` | HTTP | Clase | Cuándo |
|---|---|---|---|
| `sin_sesion` | 401 | Sin sesión | Token ausente, inválido o vencido |
| `sin_acceso` | 403 | Inválido | Al reemplazar, la foto es del reporte de otro usuario |
| `cuenta_desactivada` | 403 | Inválido | La cuenta se desactivó: ninguna acción se atiende ([`cuentas-desactivadas.md`](./cuentas-desactivadas.md)) |
| `valor_fuera_de_rango` | 422 | Inválido | Un campo no cumple el formato (`detalle` nombra cuál) |
| `tipo_no_permitido` | 415 | Inválido | El tipo no está en la lista |
| `limite` | 429 + `Retry-After` | Frenar | Demasiadas firmas del mismo usuario |
| `tamano_no_coincide` | 409 | Reintentar **una sola vez** | Al confirmar, el objeto no pesa lo declarado (se borró) |
| `no_encontrada` | 404 | Reintentar desde «subir» | Al confirmar, la foto no está en el registro o su objeto no está |
| `dato_repetido` | 409 | Inválido | El mismo `foto_id` ya pertenece a otro reporte |
| `foto_descartada` | 409 | Inválido | La foto se descartó: no se vuelve a firmar ni a confirmar |
| `almacenamiento_no_disponible` | 503 | Reintentar | R2 no responde o no está configurado |
| `error_interno` | 500 | Reintentar | Fallo inesperado (se reporta a Sentry) |

`dato_repetido` y `foto_descartada` aclaran dos casos que el contrato no nombraba; ver el cuerpo del PR para el texto que falta en `docs-organizacion#13`.

## Registro de subidas: `pileteria.fotos_subidas`

Una fila por `(piletero_id, foto_id)`: `reporte_local_id`, `clave`, `url`, `tipo`, `bytes_declarados` y `estado` (`firmada`, `subida`, `vinculada`, `descartada`, `huerfana`, `borrada`) con sus marcas de tiempo. Una foto reemplazada queda `descartada` con `reemplazada_por` (el id de la nueva) y, a diferencia de una descartada, sin constancia en el reporte. **Solo la escriben las funciones `pileteria.fotos_*`** (`SECURITY DEFINER`, ejecutables solo por `service_role`, o sea la Edge Function); el piletero solo lee sus filas (RLS). Es independiente de `reporte_imagenes.estado_archivo` (ciclo de archivo, #23): el estado de cada foto en el reporte vive en `reporte_imagenes.estado_foto` (`pendiente`, `vinculada`, `descartada`).

| Función | Qué hace |
|---|---|
| `fotos_firmar` | Firma idempotente de una foto, con el límite por hora |
| `fotos_obtener` | Lee el registro de una foto |
| `fotos_confirmar` | La pasa a `subida` y, si su reporte ya la declaró, a `vinculada` |
| `fotos_descartar` | La pasa a `descartada` (y su fila en el reporte); no toca una foto ya vinculada |
| `fotos_marcar_faltante` | Su objeto ya no está: vuelve a `firmada` (y su fila en el reporte, a `pendiente`) |
| `fotos_reemplazar` | Pone una foto en el lugar de otra del mismo reporte (ver «Reemplazar una foto») |
| `aplicar_reemplazo_foto` | Interna: cambia la fila del reporte según el reemplazo anotado |
| `fotos_subidas_huerfanas(plazo)` | Lista lo subido y sin vincular pasado el plazo (3 días por defecto), nunca si ya existe un reporte con su clave. Es lo que usa la limpieza de #26; solo lista |
| `vincular_foto_declarada` (disparador) | Al insertarse una foto `pendiente` en `reporte_imagenes`: si ya está subida la vincula; si el piletero la descartó antes, la da por descartada; si ya se reemplazó, pone la nueva en su lugar |

**Llegue primero la que llegue**: el reporte (`submit_reporte_v2`) declara los ids de sus fotos y no las espera. Si la foto ya estaba subida, el disparador la vincula en el acto; si se sube después, `confirmar` la vincula. Un candado por piletero hace que los dos caminos, si corren a la vez, no se pierdan.

**Plazo de la limpieza (R2-09 / #26)**: una foto subida y sin vincular no es huérfana antes del plazo (su reporte puede tardar días: el teléfono no se abrió o el reporte necesita atención). `fotos_subidas_huerfanas` usa **3 días** por defecto: Cristian lo decidió el 21/12/2026 («3 días, alto flujo»; el informe de sincronización proponía 30). La limpieza (`scripts/r2/limpiar-huerfanos.sh`, #26) lo pasa además como parámetro. La función solo lista: el borrado real necesita el OK de Cristian.

## Variables de entorno de la versión 3

| Variable | Default | Para qué |
|---|---|---|
| `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_BUCKET`, `R2_PUBLIC_BASE`, `R2_REGION`, `R2_S3_HOST` | — | `R2_PUBLIC_BASE` arma la `url` que queda en `reporte_imagenes` al vincular. Sin ellas: `almacenamiento_no_disponible` |
| `SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA` | `100` | Límite de fotos nuevas firmadas por usuario por hora |
| `SIGN_UPLOAD_V3_URL_TTL_SECONDS` | `900` | Vida de la dirección prefirmada (máximo 3600) |
| `SIGN_UPLOAD_V3_FIRMAR_TAMANO` | `true` | Firma el `Content-Length`. Apagar solo si la prueba manual dice que R2 no lo acepta |
| `SIGN_UPLOAD_V3_SOLO_SI_NO_EXISTE` | `true` | Pide `If-None-Match: *`. Apagar solo si la prueba manual dice que no funciona |

Valores solo en los secrets de cada proyecto; nunca en el repo.

## Pruebas

- **Deno** (`supabase/functions/sign-upload/**/*_test.ts`, almacenamiento y registro falsos): misma clave ante pedidos repetidos (T-03), `confirmar` con otro tamaño, exceso de firmas con `Retry-After`, `descartar`, `faltante`, `ya_subida`, tipos y validaciones, errores con código y estado, y que una firma SigV4 reproduce el ejemplo oficial de AWS. Un pedido de la v1 o v2 sigue por su camino (`esPedidoV3` y los tests del caso de uso de siempre).
- **pgTAP** `supabase/tests/9n_reemplazar_foto.sql`: reemplazo en cualquier orden respecto de la subida y del reporte, repetido, encadenado, foto vinculada o descartada, dueño y huérfanas.
- **pgTAP** `supabase/tests/9a_fotos_subidas.sql`: firma idempotente, límite por hora, confirmar, vínculo en cualquier orden, descartar, `faltante`, huérfanas con plazo, RLS y permisos. `10_permisos.sql` suma la tabla y las funciones a la matriz.
- **Dos pruebas manuales en el bucket real** (una sola vez, con credenciales que no están en el repo): `scripts/r2-prueba-manual.ts` (instrucciones en su encabezado). Responde si R2 respeta el tamaño firmado y si «solo si no existe» funciona con una dirección prefirmada. Cualquiera sea el resultado el diseño no se cae: `confirmar` verifica el tamaño y la clave es determinística. Si una condición no se respeta, se apaga su variable de la tabla de arriba.
