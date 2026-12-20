# sign-upload

Edge Function provider-agnostica para firmar uploads de imagenes.

## Contrato

- `v1` (legacy): `{ uploads: [{ fileName, uploadUrl, publicUrl, headers }] }`
- `v2` (nuevo): `{ uploads: [{ fileName, provider, upload, publicUrl, attempts[] }], providerSelected, fallbackUsed, fallbackAvailable }`

- `v3` (sincronización del mobile): acciones `subir`, `confirmar` y `descartar`, clave determinística armada por el servidor, registro de subidas y errores con código estable, sin respaldo en Supabase Storage. Se elige con `accion` en el cuerpo, `?v=3` o `x-sign-upload-version: 3`. Documentación completa: [`docs/sign-upload-v3.md`](../../../docs/sign-upload-v3.md).

Seleccion de version (v1 y v2):

- Header: `x-sign-upload-version: 2`
- Query string: `?v=2`
- Body: `response_version: 2`

## Defensas de v1 y v2 (R2-03 / #21)

- **Tipo de archivo**: `content_type` solo puede ser `image/jpeg`, `image/png`, `image/webp`, `image/heic` o `image/heif` (sin distinguir mayusculas; si falta, `image/jpeg`). Cualquier otro responde `400` con `code: CONTENT_TYPE_NOT_ALLOWED` y no firma nada.
- **Limite por usuario y hora**: cuenta los **archivos de cada pedido de firma aceptado** (tabla `pileteria.firmas_solicitadas`, funcion `pileteria.firmas_solicitar`), no las filas de `reporte_imagenes`: se aplica aunque el reporte nunca se envie. Al pasarlo responde `429` con `code: UPLOAD_RATE_LIMIT`, encabezado `Retry-After` y `retry_after` en el cuerpo. Un pedido con mas archivos que el limite por si solo es `400 TOO_MANY_FILES`.
- **Falla cerrado**: si el registro del limite no responde o falta la configuracion de Supabase, el pedido se rechaza con `503 UPLOAD_RATE_LIMIT_UNAVAILABLE` (y se reporta a Sentry); antes, un error en la consulta dejaba pasar todo.
- `report_id` solo conserva letras, numeros, `-` y `_` (lo demas pasa a `_`): entra en la clave del objeto y no puede armar una ruta ajena.
- **Sin tope de tamano por foto** (decision de Cristian, 18/12/2026, «Tope foto»).

## Politica de providers

1. Primario: R2
2. Fallback de firma: Supabase Storage
3. Si ambos fallan: error `UPLOAD_SIGNING_UNAVAILABLE`

## Variables de entorno

### R2

- `R2_ACCOUNT_ID`
- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`
- `R2_BUCKET`
- `R2_PUBLIC_BASE`
- `R2_REGION` (opcional, default `auto`)
- `R2_S3_HOST` (opcional)

### Supabase fallback

- `SUPABASE_URL`
- `SUPABASE_SERVICE_ROLE_KEY`
- `SUPABASE_STORAGE_BUCKET` (opcional, default `reportes`)
- `SUPABASE_PUBLIC_BASE` (opcional)

### Runtime (v1 y v2)

- `SIGN_UPLOAD_MAX_FILES_PER_HOUR` (opcional, default `50`)
- `SIGN_UPLOAD_MULTI_ATTEMPT` (opcional, default `true`)

### Runtime (v3)

- `SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA` (opcional, default `300`)
- `SIGN_UPLOAD_V3_URL_TTL_SECONDS` (opcional, default `900`)
- `SIGN_UPLOAD_V3_FIRMAR_TAMANO` y `SIGN_UPLOAD_V3_SOLO_SI_NO_EXISTE` (opcionales, default `true`; ver `docs/sign-upload-v3.md`)
