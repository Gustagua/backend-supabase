# sign-upload

Edge Function provider-agnostica para firmar uploads de imagenes.

## Contrato

- `v1` (legacy): `{ uploads: [{ fileName, uploadUrl, publicUrl, headers }] }`
- `v2` (nuevo): `{ uploads: [{ fileName, provider, upload, publicUrl, attempts[] }], providerSelected, fallbackUsed, fallbackAvailable }`

Seleccion de version:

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

### Runtime

- `SIGN_UPLOAD_MAX_FILES_PER_HOUR` (opcional, default `50`)
- `SIGN_UPLOAD_MULTI_ATTEMPT` (opcional, default `true`)
