# R2: regla de lifecycle «Infrequent Access» para el histórico (issue #28, R2-11)

`lifecycle-ia-historico.json` es la configuración de lifecycle **completa** del bucket de fotos. La regla nueva, `ia-historico`, pasa a Infrequent Access (IA) las fotos con más de **120 días**. Está **desactivada** (`enabled: false`) y **no se aplica sola**: la decisión de activarla es de Cristian, con la medición de abajo. Nada de esto se probó contra un bucket real de R2 (ver «Qué no está probado»).

## Cuándo conviene (y cuándo no)

- IA cuesta USD 0,01 por GB-mes contra USD 0,015 de Standard, pero **pierde la capa gratuita de 10 GB** (que es solo de Standard), tiene **mínimo de 30 días** de almacenamiento, **cobra USD 0,01 por GB al leer o copiar** y cada transición es una operación clase A. Por debajo de unos **25 GB** de histórico sale **más caro** que dejar todo en Standard; también si esas fotos se miran seguido. Cifras de la auditoría R2 (§3.1): `~/.claude/orgs/gustagua/estado/auditoria/r2-retencion.md`; revisarlas contra la página de precios de Cloudflare antes de activar.
- **Regla de 120 días, mayor que la del job de archivado** (#27 actúa sobre fotos de más de 90 días y espera 30 más por la sincronización): así no se mueve una foto que el job todavía va a tocar ni se borra algo de IA antes de los 30 días mínimos. La edad cuenta desde la última modificación del objeto: **copiar o sobrescribir un objeto la reinicia**.
- Solo después de archivar el histórico. Antes de activar: que el job de #27 esté corriendo y haya **vaciado el atraso** (`quedan: 0` en su respuesta). Lo que quede serán las fotos conservadas (una por pileta y semana).
- Decisión de Cristian del 18/12/2026 («Histórico»): la foto que queda se guarda como está, sin recomprimir; IA solo cambia la clase de almacenamiento, no toca los bytes.

## 1. Medir

Con el inventario de `scripts/r2/inventario.sh` (R2-01; ver `scripts/r2/README.md`):

```sh
R2_BUCKET=<bucket> R2_INVENTARIO=r2-salida/r2-inventario.csv \
  deno run --allow-env --allow-read --allow-write --allow-run scripts/r2/lifecycle-ia.ts
```

Es el modo informe: valida el JSON, muestra las reglas actuales del bucket y dice cuántos GB tienen más de 120 días (sin contar `_papelera/`) y si superan el umbral (`IA_UMBRAL_GB`, 25). No cambia nada. `WRANGLER` cambia el comando (por defecto `npx wrangler`, ya autenticado con un token con permiso *Workers R2 Storage Write*).

## 2. `lifecycle set` pisa TODO

`wrangler r2 bucket lifecycle set <bucket> --file <json>` (y el PUT de la API, y `cf r2 buckets lifecycle replace`) **reemplaza toda la configuración del bucket**: lo que no esté en el archivo se borra, incluida la regla por defecto que aborta multipart incompletos a los 7 días. Por eso el JSON lleva las tres reglas:

| id | prefijo | qué hace |
|---|---|---|
| `default-abort-multipart` | todo | aborta multipart incompletos a los 7 días (la que R2 trae por defecto) |
| `papelera-historico` | `_papelera/` | borra a los 7 días lo que el job de #27 mandó a la papelera (la misma que aplica `scripts/r2/lifecycle-papelera.sh`) |
| `ia-historico` | todo | transición a `InfrequentAccess` a los 120 días (`maxAge` 10368000 s). **Desactivada** |

**Antes de aplicar**, mirá `wrangler r2 bucket lifecycle list <bucket>` (el informe lo muestra): si el bucket tiene otra regla, agregala al JSON, porque `set` la borraría. El script se niega a trabajar con un archivo al que le falte la papelera o el multipart.

El formato es el de la API de Cloudflare (`PUT /accounts/{id}/r2/buckets/{bucket}/lifecycle`): `rules[].id`, `enabled`, `conditions.prefix`, y `deleteObjectsTransition`, `abortMultipartUploadsTransition` o `storageClassTransitions[]` con `condition` `{type: "Age", maxAge: <segundos>}` (o `{type: "Date", date}`); la clase se llama **`InfrequentAccess`** (no `STANDARD_IA`, que es el nombre en la API S3). `scripts/r2/lifecycle-ia.ts` valida todo eso y `scripts/r2/lifecycle-ia_test.ts` lo prueba (corre en `bin/check.sh` y en CI).

## 3. Probar en un bucket de prueba

Todo esto con un bucket aparte (nombre terminado en `-prueba`), nunca con el real:

1. Subir unos objetos y, para no esperar 120 días, aplicar **a mano** en el bucket de prueba una copia del JSON con la regla `ia-historico` activada y `maxAge` de 86400 (1 día): `wrangler r2 bucket lifecycle set <bucket-prueba> --file <copia>`. El script de abajo no sirve para esto a propósito: exige 120 días.
2. Esperar a que se cumpla el día (Cloudflare procesa las reglas cada 24 horas) y verificar que el objeto pasó a IA (panel de R2 o `HEAD`, encabezado `x-amz-storage-class`).
3. **Verificar que el dominio público lo sirve igual**: con el bucket de prueba conectado a un dominio de prueba, `curl -sI https://<dominio-de-prueba>/<clave>` tiene que dar `200` con el mismo `content-length` y `content-type` que antes de la transición. Anotar la latencia de la primera lectura. Después repetir en el real con `media.gustagua.com` y una foto vieja, y con una foto firmada por `sign-read` (#44) si ya está cerrado el acceso público.
4. Verificar que el job de archivado sigue andando sobre un objeto en IA (la copia a `_papelera/` lee el original y paga el cargo de lectura).

## 4. Aplicar en el real (Cristian, o infra con su OK)

Solo con la medición sobre el umbral y el atraso del job vacío:

```sh
export R2_BUCKET=<bucket> R2_INVENTARIO=<csv> R2_CONFIRMO_APLICAR=<bucket>
deno run --allow-env --allow-read --allow-write --allow-run scripts/r2/lifecycle-ia.ts --aplicar            # registra la regla, desactivada
deno run --allow-env --allow-read --allow-write --allow-run scripts/r2/lifecycle-ia.ts --aplicar --activar  # la activa (se niega si no supera el umbral)
```

`--activar` no edita el JSON del repo: sube una copia con `enabled: true`. Cloudflare aplica la regla en las siguientes 24 horas y mueve de golpe todo lo que ya tenga más de 120 días (una operación clase A por objeto).

## 5. Rollback

1. **Frenar**: `... lifecycle-ia.ts --desactivar` (hace `wrangler r2 bucket lifecycle remove <bucket> --id ia-historico`; no toca las otras reglas). Equivale a subir de nuevo el JSON versionado (`--aplicar`, sin `--activar`).
2. Lo que **ya pasó a IA no vuelve solo**: el lifecycle no puede devolver un objeto a Standard. Hay que copiarlo sobre sí mismo con `x-amz-storage-class: STANDARD` (CopyObject de la API S3, por ejemplo `aws s3 cp s3://<bucket>/<clave> s3://<bucket>/<clave> --storage-class STANDARD --endpoint-url https://<ACCOUNT_ID>.r2.cloudflarestorage.com`, o en lote con `--recursive`). Cuesta el cargo de lectura de IA (USD 0,01 por GB) y una operación clase A por objeto, y **reinicia la edad del objeto**: por eso se frena la regla (paso 1) **antes** de copiar.
3. Las fotos y las URLs no cambian en ningún momento: la regla solo cambia la clase de almacenamiento, no la clave ni los bytes.

## Qué no está probado

- No se corrió contra Cloudflare real (no hay credenciales en este entorno): ni el `set`, ni la transición, ni la lectura de `media.gustagua.com` sobre un objeto en IA. La documentación de Cloudflare **no dice nada sobre dominios personalizados con IA** ni sobre la latencia de lectura: el paso 3 de arriba es el criterio de aceptación del issue y lo corre quien tenga el token, antes de activar.
- El esquema se validó contra la referencia de la API de Cloudflare (`PUT .../r2/buckets/{bucket}/lifecycle`, consultada el 21/12/2026) y contra la página de lifecycle; el comando `wrangler r2 bucket lifecycle set --file` es el de esa documentación y en las pruebas se usa un wrangler falso que reemplaza toda la configuración, como el real.
- El comando de rollback con `aws s3 cp --storage-class STANDARD` sale de la documentación de R2 (CopyObject con `x-amz-storage-class`) y no se probó.
