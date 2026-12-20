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
