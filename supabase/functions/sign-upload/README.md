# sign-upload

Edge Function para firmar la subida de fotos a Cloudflare R2. Tiene **una sola versión, la 3** (sincronización del mobile): acciones `subir`, `confirmar`, `descartar` y `reemplazar`, clave determinística armada por el servidor, registro de subidas y errores con código estable. Documentación completa: [`docs/sign-upload-v3.md`](../../../docs/sign-upload-v3.md).

Las versiones 1 y 2 (firmar varios archivos con `files`/`filename`, con respaldo en Supabase Storage) **se retiraron** (backend-supabase#43, decisiones de Cristian del 18/12/2026 «Vers. mínima» y «Usuarios hoy»). Un pedido sin `accion` responde `422 valor_fuera_de_rango` con `detalle: accion`; la app con versión mínima obligatoria muestra «Actualizá la app».

## Defensas

- **Tipo de archivo**: solo `image/jpeg`, `image/png`, `image/webp`, `image/heic` o `image/heif` (sin distinguir mayúsculas). Otro tipo responde `415 tipo_no_permitido`.
- **Límite por usuario y hora**: 100 firmas nuevas por hora (`SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA`), contadas en `pileteria.fotos_subidas`. Al pasarlo responde `429 limite` con `Retry-After`.
- `reporte_local_id` solo admite letras, números, `-` y `_`: entra en la clave del objeto y no puede armar una ruta ajena.
- **Sin tope de tamaño por foto** (decisión de Cristian, 18/12/2026, «Tope foto»).

## Variables de entorno

### R2

- `R2_ACCOUNT_ID`
- `R2_ACCESS_KEY_ID`
- `R2_SECRET_ACCESS_KEY`
- `R2_BUCKET`
- `R2_PUBLIC_BASE`
- `R2_REGION` (opcional, default `auto`)
- `R2_S3_HOST` (opcional)

### Supabase

- `SUPABASE_URL` y `SUPABASE_SERVICE_ROLE_KEY` (validar la sesión del que llama y usar el registro de subidas)

### Runtime

- `SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA` (opcional, default `100`)
- `SIGN_UPLOAD_V3_URL_TTL_SECONDS` (opcional, default `900`)
- `SIGN_UPLOAD_V3_FIRMAR_TAMANO` y `SIGN_UPLOAD_V3_SOLO_SI_NO_EXISTE` (opcionales, default `true`; ver `docs/sign-upload-v3.md`)

Ya no se leen `SIGN_UPLOAD_MAX_FILES_PER_HOUR`, `SIGN_UPLOAD_MULTI_ATTEMPT`, `SUPABASE_STORAGE_BUCKET` ni `SUPABASE_PUBLIC_BASE` en esta función (se pueden borrar de los secrets de cada entorno; `SUPABASE_STORAGE_BUCKET` lo sigue usando `sign-read`).
