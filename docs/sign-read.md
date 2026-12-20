# `sign-read`: lectura firmada de fotos (G-27 / SEC-12)

Edge Function que devuelve un **link firmado de corta duración** para ver una foto de reporte. Implementa la decisión de Cristian del 18/12/2026 («Fotos login»: fotos privadas con links firmados) y el contrato fijado por el orquestador el 20/12/2026, sobre el ADR-009 de `docs-organizacion` (R2 detrás de Supabase; la lectura también pasa por el servidor). Las apps dejan de armar URLs de fotos: piden el link cada vez que muestran una.

## Contrato

`POST /functions/v1/sign-read`, `Authorization: Bearer <JWT del usuario>`, cuerpo JSON:

```json
{ "id": 123 }
```

- `id`: `pileteria.reporte_imagenes.id` (entero positivo, o su texto de dígitos). **Nunca una URL**: el servidor no firma nada que mande el cliente.

Respuesta 200:

```json
{ "url": "https://…?X-Amz-…", "expires_at": "2026-12-20T12:05:00.000Z" }
```

El link vence a los **5 minutos** (`SIGN_READ_URL_TTL_SECONDS`, tope 1 hora). La respuesta lleva `Cache-Control: no-store`. Al vencer, la app pide otro link con el mismo `id`; no guarda links.

Errores: `{codigo, mensaje, reintentable}`. La app clasifica por `codigo`.

| `codigo` | HTTP | Cuándo | Reintentable |
|---|---|---|---|
| `sin_sesion` | 401 | Token ausente, inválido o vencido | no (iniciar sesión) |
| `metodo_no_permitido` | 405 | No es `POST` | no |
| `valor_fuera_de_rango` | 422 | Falta `id` o no es un entero positivo | no |
| `sin_acceso` | **403** | La RLS del reporte no le deja ver esa foto (o no existe: no se distingue, así no se recorren ids) | no |
| `no_encontrada` | 404 | La foto es visible pero todavía no tiene objeto (`pendiente` o `descartada`) | no |
| `origen_no_firmable` | 422 | Es una foto vieja cuya URL no es de nuestro almacenamiento | no |
| `almacenamiento_no_disponible` | 503 | R2 o el Storage no están configurados o no respondieron | sí |
| `error_interno` | 500 | Fallo inesperado (se reporta a Sentry) | sí |

## Cómo decide

1. Valida el JWT con `getUser()` (`verify_jwt = false` en `config.toml`, como `sign-upload`: así pasa el preflight del navegador y la validación queda en la función).
2. **Lee la foto con el JWT de quien llama**, no con la service role: la política SELECT de `reporte_imagenes` (admin, el piletero del reporte, el supervisor de la cuenta) es la única barrera. Si no ve la fila, 403.
3. Resuelve el objeto:
   - foto con `clave` (la arma el servidor al vincularla, `sign-upload` v3): objeto de R2 con esa clave;
   - foto vieja (solo `url`): se saca la clave de la URL si empieza con `R2_PUBLIC_BASE`, o si es del Storage propio **y del bucket `reportes`** (ningún otro). Cualquier otra URL: `origen_no_firmable`. Una clave con `..`, segmentos vacíos o caracteres de control no se firma.
   - La `url` de una foto vieja pudo escribirla el piletero (la política INSERT solo valida el host): si su clave apunta a la carpeta de **otro usuario** (`<uuid>/…` o `reportes/<uuid>/…` distinto del piletero del reporte), no se firma (403). Falta cerrar esto en origen (ver «Pendiente de seguimiento»).
4. Firma: R2 con SigV4 (`GET`, solo `host` firmado, `R2_ACCESS_KEY_ID`/`R2_SECRET_ACCESS_KEY` del servidor); el Storage propio con `createSignedUrl` (service role).

## Base de datos (migración `20261220170000`)

- El bucket `reportes` del Storage deja de ser público y se borra la política de lectura sin sesión.
- «Users can view report images» ya no deja a cualquier usuario con sesión leer todo el bucket: ve lo que subió él o un objeto cuyo nombre es la `clave` de una foto de un reporte que la RLS le deja ver. Nunca se compara con la `url` (la escribe el piletero y le serviría para «adoptar» el objeto de otro). Las fotos viejas (solo `url`) se leen únicamente por `sign-read`. Así no hay forma de saltarse el link firmado por la API de Storage. La subida y el borrado de lo propio no cambian.
- Test pgTAP: `supabase/tests/9d_fotos_privadas.sql`.

## Variables de entorno

| Variable | Default | Para qué |
|---|---|---|
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_BUCKET`, `R2_ACCOUNT_ID` (o `R2_S3_HOST`), `R2_REGION` | — | Las mismas de `sign-upload`: sin ellas, `almacenamiento_no_disponible` |
| `R2_PUBLIC_BASE` | — | Prefijo de las URLs viejas de R2, para sacarles la clave |
| `SUPABASE_STORAGE_BUCKET` | `reportes` | Único bucket del Storage propio que se firma |
| `SIGN_READ_URL_TTL_SECONDS` | `300` | Vida del link (máximo 3600) |

Valores solo en los secrets de cada proyecto; nunca en el repo.

## Orden de despliegue (lo hace Cristian o infra con su OK)

1. Desplegar `sign-read` y la migración.
2. Publicar las apps que piden el link (web: front-pileteria-supervisores-web#31; mobile). Mientras tanto la web sigue usando la URL guardada.
3. **Recién después**, cerrar R2: quitar el dominio público (`cdn`/`media`) y el acceso público del bucket en Cloudflare, para que una URL sin firma dé 403. Esto no se hace desde el repo. Con un solo paso se rompen las fotos de las apps que todavía no piden el link.

## Pruebas

- Deno (`supabase/functions/sign-read/*_test.ts`, sin red): 403 con la RLS cerrada, `id` inválido, 401, URL que manda el cliente ignorada, claves con `..`, bucket ajeno, carpeta de otro usuario, firma SigV4 con vencimiento, 503 reintentable y 500 sin filtrar el detalle.
- El rate limit y el tope de `sign-upload` (backend-supabase#21 y #41) no cambian y siguen cubiertos por sus tests (`sign_upload_legacy_http_test.ts`, `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql`, `9c_firmas_solicitadas.sql`).

## Pendiente de seguimiento

Las fotos viejas se firman por la clave que sale de su URL. Para no depender de eso: una migración que complete `reporte_imagenes.clave` de las filas viejas y que la política INSERT y `submit_reporte` rechacen una URL cuya clave no sea de la carpeta del piletero. Es una issue aparte (no entra acá: toca el contrato de las apps instaladas).
