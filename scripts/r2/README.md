# Medición de R2: inventario y reconciliación (solo lectura)

Scripts para medir cuánto ocupan las fotos en Cloudflare R2, cómo crecen y si el bucket y la base coinciden. Es la medición que valida los supuestos de volumen y costo de la auditoría de R2 (R2-01) y responde Q9 (datos reales) y Q10 (¿las fotos viejas están en este bucket?).

**La medición es de solo lectura** (las excepciones, con su flag explícito, son `limpiar-huerfanos.sh --borrar` y `backfill-bytes.sh --aplicar`, más abajo). Los scripts de medición usan únicamente `rclone size` y `rclone lsf`, y consultas `SELECT` en una sesión de Postgres de solo lectura. No borran, no copian, no mueven ni escriben nada en el bucket ni en la base. Las pruebas del repo (`scripts/test-r2.sh`, parte de `bin/check.sh`) lo verifican.

**Ningún secreto va al repo ni a la salida.** Las claves de R2 viven en la config local de `rclone` (en tu PC) y la cadena de conexión de la base en una variable de entorno. Las listas que dejan los scripts llevan rutas con ids de usuarios: quedan en `r2-salida/` (ignorada por git) y **no se pegan en un issue ni en un chat**; lo que se comparte son los resúmenes agregados.

## Paso a paso

### 1. Configurar `rclone` con un token de solo lectura (una vez)

1. En Cloudflare: R2 → *Manage R2 API Tokens* → crear un token con permiso **Object Read only** sobre el bucket de fotos. Guardá el *Access Key ID* y el *Secret Access Key* solo para el paso siguiente.
2. `rclone config` → `n` (nuevo remoto) → nombre `r2` → tipo `s3` → proveedor `Cloudflare` → pegá las dos claves → endpoint `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` → `acl` = `private`.
3. `rclone version` tiene que decir 1.59 o más. Con un token de solo objetos, los scripts ya pasan `--s3-no-check-bucket`.

Con un token de solo lectura, ni un error de tipeo puede modificar el bucket.

### 2. Inventario del bucket

```sh
R2_BUCKET=<bucket> bash scripts/r2/inventario.sh
```

Variables: `R2_BUCKET` (obligatoria), `R2_REMOTO` (default `r2`), `R2_PREFIJO` (inventariar solo un prefijo, p. ej. `reportes`; el CSV lleva la clave completa) y `SALIDA` (default `./r2-salida`).

Deja `r2-salida/r2-inventario.csv` (ruta;bytes;fecha-hora por objeto) y `resumen-inventario.txt`. El resumen trae:

- tamaño total, cantidad de objetos, tamaño medio, mediana, p90 y máximo;
- MB por mes de subida (fecha de modificación del objeto), con barras;
- MB por tipo de archivo (extensión) y por mes y tipo;
- objetos de más de 5 MB (`UMBRAL_MB` lo cambia; la lista queda en `objetos-mayores-5mb.txt`);
- top 10 de usuarios por MB (el id del piletero en la clave: `reportes/<id>/…` en las subidas v3, `<id>/…` en las anteriores; se muestran los 8 primeros caracteres, `R2_IDS_COMPLETOS=1` muestra el id entero).

`analizar-inventario.sh [csv]` repite el análisis sobre un CSV ya bajado, sin tocar el bucket. Si no tenés `rclone`, el panel de Cloudflare (R2 → bucket → *Metrics*) da el tamaño y la cantidad de objetos.

### 3. Consultas SQL de la base

Los archivos de `scripts/r2/sql/` (`01` a `13`) son `SELECT` de una sola sentencia; la primera línea de cada uno es su título. Hay dos formas de correrlos:

- **SQL Editor de Supabase**: pegá cada archivo y corrélo.
- **Desde la PC**, con la cadena de conexión de Supabase (*Project Settings → Database*) en una variable de entorno, nunca en un archivo del repo ni en un mensaje:

  ```sh
  R2_DB_URL='postgresql://…' bash scripts/r2/consultas.sh
  ```

  La sesión se abre con `default_transaction_read_only=on`. Con `SALIDA=…` además guarda `consultas.txt`. `psql` recibe la cadena como argumento, así que mientras corre se ve en la lista de procesos de tu usuario: en una PC compartida, usá el SQL Editor.

| Archivo | Qué responde |
|---|---|
| `01_fotos_por_mes` | Fotos por mes (hora de Argentina). |
| `02_fotos_por_reporte` | Distribución de fotos por reporte. |
| `03_fotos_por_piscina` | Resumen (promedio, mediana, p90, máximo) y top 10 de piscinas por fotos. |
| `04_reportes_por_dia_y_piletero` | Reportes por piletero y día. |
| `05_pileteros_activos_30d` | Pileteros con reportes en los últimos 30 días. |
| `06_host_de_las_urls` | Dónde viven las URLs (Q10): fotos viejas que no estén en R2. |
| `07_estado_de_reportes_con_fotos` | Estado de los reportes y sus fotos (qué es evidencia). |
| `08_piscinas_y_visitas_por_semana` | Piscinas con reportes y visitas por piscina y semana (lunes a domingo, hora de Argentina). |
| `09_fotos_del_historico` | Fotos de más de 90 días y semanas-piscina que quedarían con «1 por piscina y semana». |
| `10_estado_de_la_piscina_por_reporte` | Cuántos reportes serían «alerta». |
| `11_retraso_de_sincronizacion` | Retraso entre la visita y su llegada al servidor (p50, p90, p99). |
| `12_estado_de_las_fotos` | Estado de envío y de archivo de las fotos y los bytes registrados (vacíos hasta el backfill). |
| `13_control_bytes_por_mes` | Control del backfill: por mes de alta, fotos vinculadas, cuántas tienen `bytes_original` y cuánto suman; la fila `TOTAL` es lo que se compara con el inventario. |

### 4. Cruce de huérfanos (R2 contra la base)

```sh
R2_HOSTS=<dominio público de R2> R2_DB_URL='postgresql://…' bash scripts/r2/reconciliar.sh
```

- Necesita el inventario del paso 2 (`$SALIDA/r2-inventario.csv`).
- Las claves de la base salen de `sql/90_claves_db.sql`. Si no querés dar la cadena de conexión, corré ese archivo en el SQL Editor, exportá el resultado a CSV y pasalo: `bash scripts/r2/reconciliar.sh r2-salida/r2-inventario.csv claves.csv` (se acepta el encabezado `linea` y las comillas).
- `R2_HOSTS` (hosts separados por coma, por ejemplo el de `R2_PUBLIC_BASE`) dice cuáles URLs viejas apuntan a este bucket. Sin eso, las fotos que solo tienen URL no se cuentan como «sin objeto» (para no inventar falsos positivos) y el script lista sus hosts. Más variables: `R2_PREFIJO_URL`, `R2_DIAS_RECIENTE` (default 7), `R2_IGNORAR_PREFIJOS` (default `_papelera/`).

Qué dice:

- **Objetos de R2 sin fila en la base**, en tres grupos: *en vuelo* (hay una subida registrada en `fotos_subidas`, firmada o subida, sin vincular), *recientes* (menos de `R2_DIAS_RECIENTE` días: pueden estar en camino) y *candidatos a huérfanos* (el resto).
- **Filas de la base sin objeto en R2**: fotos vinculadas, no archivadas, cuya clave no está en el inventario. Las pendientes y descartadas (sin objeto por diseño) y las archivadas no cuentan.
- Las fotos con URL de otro host y cuántas son (Q10).

Salida en `$SALIDA`: `huerfanos-candidatos.txt`, `en-r2-sin-fila.txt`, `en-vuelo-o-recientes.txt`, `filas-sin-objeto.txt` y `fotos-en-otros-hosts.txt`. Una lista de candidatos **no es una orden de borrar**: la limpieza es `limpiar-huerfanos.sh` (sección siguiente), con salvaguardas y la decisión de Cristian.

Límites: la hora del inventario es la que informa `rclone` (el margen de «reciente» es de días, así que un desfase de zona horaria no cambia el resultado); las rutas de las URLs viejas se normalizan antes del cruce (sin `?query` ni `#fragmento` y con los `%xx` decodificados); las claves de `sign-upload` no llevan caracteres codificados. Si una foto que solo tiene URL (con host de `R2_HOSTS`) no encuentra su objeto, se cuenta en `filas_con_url_sin_objeto` y se lista en `filas-url-sin-objeto.txt`: señal de que la URL no coincide con la clave (por ejemplo, falta `R2_PREFIJO_URL`).

## Limpieza de huérfanos (informe por defecto)

`limpiar-huerfanos.sh` arma el **plan de limpieza** de objetos huérfanos de R2 y, solo si se lo piden con `--borrar`, los borra con respaldo y registro. **Sin el flag es un informe: no escribe en el bucket ni en la base.**

```sh
# Informe (lo normal): con las listas del cruce, o con R2_DB_URL para consultar la base en solo lectura
R2_HOSTS=<dominio público de R2> R2_DB_URL='postgresql://…' bash scripts/r2/limpiar-huerfanos.sh
# …o sin cadena de conexión: inventario, claves (sql/90) y subidas huérfanas (sql/91, con dias=3) exportadas del SQL Editor
bash scripts/r2/limpiar-huerfanos.sh r2-salida/r2-inventario.csv claves.csv subidas-huerfanas.csv
```

Qué entra al plan (nada más), con la fecha del objeto en R2:

| Clase | Qué es | Edad mínima |
|---|---|---|
| `sin-registro` | Objeto sin fila en `reporte_imagenes` (por clave ni por URL) y sin subida registrada en `fotos_subidas`. | **más de 7 días** (`R2_DIAS_RECIENTE`; el piso es 7: antes puede estar en vuelo entre el PUT y el reporte) |
| `subida-sin-vincular` | Objeto de una subida registrada (firmada o subida) que `pileteria.fotos_subidas_huerfanas` lista como huérfana. | **más de 3 días** (`R2_DIAS_SUBIDAS`; decisión de Cristian del 21/12/2026, «3 días, alto flujo»; el piso es 3) |

**Nunca** entran: objetos con fila en la base (las fotos migradas del sistema viejo, GMG, tienen fila: no se tocan), subidas ya vinculadas o descartadas, subidas cuyo reporte ya existe, objetos más nuevos que la edad mínima, ni lo que está en `_papelera/` (`R2_IGNORAR_PREFIJOS`). El plan queda en `$SALIDA/plan-limpieza.txt` (`clase;ruta;bytes;fecha`; lleva ids de usuarios: no lo pegues en un issue ni en un chat).

### Borrar (solo cuando Cristian lo confirme)

El borrado real **no está activado**: necesita el OK de Cristian (y el respaldo). Cuando lo dé, se corre a mano, con un remoto de `rclone` **con permiso de escritura** (`R2_REMOTO`, un token distinto del de lectura de la medición):

```sh
R2_REMOTO=r2-escritura R2_BUCKET=<bucket> R2_DB_URL='postgresql://…' \
  bash scripts/r2/limpiar-huerfanos.sh --borrar --respaldo /ruta/a/respaldo              # muestra el plan y sale con 4
R2_REMOTO=r2-escritura R2_BUCKET=<bucket> R2_DB_URL='postgresql://…' R2_CONFIRMO_BORRAR=<n> \
  bash scripts/r2/limpiar-huerfanos.sh --borrar --respaldo /ruta/a/respaldo              # borra los <n> del plan
```

Salvaguardas (todas a la vez):

- `--borrar` explícito y `--respaldo <carpeta>`: cada objeto se copia ahí y se verifica su tamaño **antes** de borrarlo; si el respaldo falla, ese objeto no se borra.
- Mide el bucket y consulta la base **en el momento** (no usa listas viejas) y `R2_CONFIRMO_BORRAR` tiene que ser la cantidad del plan que se acaba de mostrar; si no coincide, no borra.
- `R2_BORRAR_TOPE` (default 200 objetos por corrida): si el plan lo supera, no borra nada.
- **Cruce por URL confiable**: si hay fotos que solo tienen URL (las migradas de GMG) y `R2_HOSTS` no está definido, o alguna no encuentra su objeto (la URL no coincide con la clave), no borra nada (código 5): un objeto con fila podría figurar como huérfano. El informe lo avisa con `AVISO: el cruce por URL no es confiable`.
- Los plazos mínimos (7 y 3 días) no se pueden bajar; una ruta vacía, absoluta o con `..` nunca se toca.
- Solo usa `rclone copyto` y `rclone deletefile`, y solo dentro del bucket indicado. Es seguro repetirlo: lo que ya no está no vuelve a entrar al plan y lo que falló se retoma.

**Registro de lo borrado**: `$SALIDA/limpieza-huerfanos.log`, una línea por objeto: `fecha;resultado;clase;ruta;bytes;fecha-del-objeto` con resultado `borrado`, `omitido-respaldo-fallido`, `omitido-ruta-invalida` o `error-borrado`. No cambia la base: los estados `huerfana` y `borrada` de `fotos_subidas` quedan para cuando se active el borrado.

## Backfill de bytes de las fotos (`backfill-bytes.sh`)

Completa `pileteria.reporte_imagenes.bytes_original` y `bytes_actual` (iguales: la foto todavía es la original) con el tamaño de cada objeto del inventario de R2 (columnas de `docs/ciclo-archivo-fotos.md`). **Solo lee el inventario** (el CSV del paso 2): no usa `rclone`, no necesita credenciales de R2 y no toca el bucket. Se corre a mano desde la PC (decisión Q11: «PC primero, cron después»).

```sh
# Dry-run (lo normal): lee la base en solo lectura, arma el plan y no escribe nada
R2_HOSTS=<dominio público de R2> R2_DB_URL='postgresql://…' bash scripts/r2/backfill-bytes.sh
# …o sin cadena de conexión: inventario y fotos (sql/92) exportadas del SQL Editor
bash scripts/r2/backfill-bytes.sh r2-salida/r2-inventario.csv fotos.csv
# Cargar los bytes (escribe en la base; hace falta un usuario con permiso, el `postgres` de Supabase):
R2_HOSTS=<dominio público de R2> R2_DB_URL='postgresql://…' bash scripts/r2/backfill-bytes.sh --aplicar
```

- **Qué completa**: solo las fotos `vinculada` y `activa` cuyos bytes siguen sin cargar, cruzadas con el inventario por clave o, en las fotos viejas que solo tienen URL, por la ruta de la URL (mismas reglas y variables `R2_HOSTS` y `R2_PREFIJO_URL` que `reconciliar.sh`).
- **Qué nunca toca**: un valor ya cargado (si difiere del inventario, la foto queda en `backfill-distintos.txt` y no se pisa), las `recomprimida` (su objeto ya no es el original), las `archivada`, las pendientes y descartadas, y las fotos sin objeto en el inventario (`backfill-sin-objeto.txt`) o con URL de otro host.
- **Segunda corrida**: no cambia nada. El plan solo incluye lo que sigue sin cargar y el `UPDATE` repite esa condición, así que dos corridas seguidas (o una a medias) dejan la base igual.
- **`--aplicar`**: una sola transacción (o se cargan todas o ninguna). La cadena de conexión no se imprime ni va al repo.
- **Control**: al terminar con `--aplicar`, el script vuelve a sumar `bytes_original` en la base y lo compara con lo esperado según el inventario (sale con 1 si no coincide). La consulta `sql/13_control_bytes_por_mes.sql` da lo mismo por mes (fila `TOTAL`). El resumen muestra además cuánto del inventario tiene fila y cuánto no (huérfanos, `_papelera/`): con fila + sin fila = total del inventario. Los meses del control son los de alta de la fila; los del inventario, los de modificación del objeto, y pueden diferir en el límite del mes.

Salida en `$SALIDA` (rutas con ids de usuarios: no las pegues en un issue ni en un chat): `plan-backfill-bytes.txt` (`id;bytes`), `backfill-sin-objeto.txt`, `backfill-distintos.txt` y, si consultó la base, `fotos-bytes.txt`.

## Alerta de crecimiento del bucket (informe mensual y umbral)

`crecimiento.ts` (Deno) consulta la analítica de Cloudflare (GraphQL, dataset `r2StorageAdaptiveGroups`) y responde dos cosas: **cuántos GB y objetos tiene el bucket y cuánto creció en la ventana** (informe), y **si superó el umbral** (alerta). Solo lectura: no toca el bucket ni la base, y no necesita `rclone`.

```sh
CF_ACCOUNT_ID=<id de la cuenta> CF_API_TOKEN=<token> R2_BUCKET=<bucket> \
  deno run --allow-env --allow-net scripts/r2/crecimiento.ts [--solo-alerta]
```

| Variable | Qué es |
|---|---|
| `CF_ACCOUNT_ID` | Id de la cuenta de Cloudflare (obligatoria). |
| `CF_API_TOKEN` | Token de API con el permiso **Account Analytics: Read** (obligatoria; es solo lectura, no sirve para escribir en el bucket). |
| `R2_BUCKET` | Nombre del bucket de fotos (obligatoria). |
| `R2_UMBRAL_GB` | Umbral de alerta en GB (1 GB = 1.000.000.000 bytes; se cuentan datos + metadatos). Sin definirla rige **8 GB**, el umbral definitivo (decisión de Cristian del 21/12/2026: el 80 % de los 10 GB gratis de R2 Standard). Acepta coma decimal. |
| `R2_DIAS_INFORME` | Ventana del informe en días, de 1 a 31 (default 30; Cloudflare no deja consultar más de 31). |
| `SENTRY_DSN`, `SENTRY_ENVIRONMENT`, `SENTRY_RELEASE` | Opcionales: adónde se manda la alerta (el mismo Sentry de las Edge Functions, `function=r2-crecimiento`). Sin DSN la alerta queda en la salida y en el código de salida. |

Salida del informe: GB y objetos actuales y de hace N días, el crecimiento (GB, % y objetos), el umbral y qué porcentaje se usó. `--solo-alerta` no imprime nada mientras todo esté bajo el umbral (la corrida de rutina); el informe completo lo da la corrida mensual.

Códigos de salida: `0` bajo el umbral · `1` **alerta** (umbral superado: dice qué pasa y qué hacer) · `2` configuración o consulta fallida (falta una variable, token sin permiso, bucket sin datos…). Los datos de almacenamiento de Cloudflare pueden demorar unas horas.

**Programada**: `.forgejo/workflows/r2-crecimiento.yml` corre todos los lunes a las 12:00 UTC (y a mano con «Run workflow»): revisa el umbral y, el primer lunes del mes, deja además el informe en el log del job. Si supera el umbral el job queda en rojo y avisa a Sentry. **Falta, de Cristian** (secrets y variables del repo en Forgejo, nunca en el código): `CF_ACCOUNT_ID`, `CF_API_TOKEN`, `R2_BUCKET` y, para que avise a Sentry, `SENTRY_DSN`; la variable `R2_UMBRAL_GB` solo si se quiere un umbral distinto de los 8 GB. Mientras falten los tres primeros el job avisa y termina en verde sin consultar nada. Como alternativa sin CI, un cron en una PC con las mismas variables.

## Aviso de uso de Image Transformations (`transformaciones.ts`)

La web de supervisores arma miniaturas con Cloudflare Image Transformations (`/cdn-cgi/image/…`; front-pileteria-supervisores-web#9). El plan Free incluye **5.000 transformaciones únicas por mes**; al pasarlas, las nuevas devuelven el error 9422 y la web cae a la foto original. Decisión de Cristian del 21/12/2026 («Prender, con aviso cerca del tope»): se prenden y se avisa al **80 %** (4.000).

`transformaciones.ts` (Deno, solo lectura) consulta la analítica de Cloudflare (GraphQL, dataset de cuenta `imagesUniqueTransformationsAccumulatedSinceStartOfMonth`: únicas acumuladas desde el inicio del mes, por día) y toma la última fecha del mes en curso. Sin datos del mes cuenta 0.

```sh
CF_ACCOUNT_ID=<id de la cuenta> CF_API_TOKEN=<token> \
  deno run --allow-env --allow-net scripts/r2/transformaciones.ts [--solo-alerta]
```

| Variable | Qué es |
|---|---|
| `CF_ACCOUNT_ID`, `CF_API_TOKEN` | Las mismas de `crecimiento.ts` (token **Account Analytics: Read**, solo lectura). Obligatorias. |
| `CF_TRANSFORMACIONES_UMBRAL` | Umbral de aviso (entero). Sin definirla rige **4000** (80 % de 5.000). El aviso salta al **llegar** al umbral. |
| `SENTRY_DSN`, `SENTRY_ENVIRONMENT`, `SENTRY_RELEASE` | Opcionales: adónde se manda la alerta (`function=cf-transformaciones`). |

Códigos de salida: `0` bajo el umbral · `1` **alerta** (dice cuántas van, cuántas quedan y qué hacer) · `2` configuración o consulta fallida. `--solo-alerta` no imprime nada mientras todo esté bien. El conteo es el de Cloudflare: cada combinación de imagen de origen y parámetros cuenta una vez por mes calendario (`format` y `quality` no cuentan), y se reinicia el día 1. Los datos pueden demorar unas horas, y las transformaciones hechas con el binding de Workers pueden no aparecer en la analítica (no se usan acá).

**Programada**: el mismo workflow de crecimiento (`.forgejo/workflows/r2-crecimiento.yml`, lunes 12:00 UTC) tiene un paso aparte que corre aunque el de R2 falle; solo necesita `CF_ACCOUNT_ID` y `CF_API_TOKEN` (no `R2_BUCKET`). Si faltan, avisa y termina en verde. **Falta, de Cristian**: que el token de analíticas exista como secret (ya lo pide la alerta de R2) y, opcionalmente, la variable `CF_TRANSFORMACIONES_UMBRAL`. **No probado contra Cloudflare real**: los nombres del dataset y de sus campos salen del esquema público de la API GraphQL de Cloudflare; confirmarlos en la primera corrida a mano («Run workflow»).

## Papelera del archivado del histórico (`lifecycle-papelera.sh`) y su prueba en un bucket de prueba

El job de archivado (`archivar-fotos-historico`, #27, `docs/archivado-historico.md`) copia lo que elimina a `_papelera/<clave>` antes de borrar el original. `lifecycle-papelera.sh` pone la regla de lifecycle que vacía ese prefijo a los **7 días** (decisión de Cristian). **Por defecto solo informa**; `--aplicar` agrega la regla con `wrangler r2 bucket lifecycle add` (solo `list` y `add`: nunca `set` ni `replace`, que pisan todas las reglas), no la duplica y la vuelve a leer para confirmarla.

```sh
R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh             # informe
R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh --aplicar   # agrega la regla «papelera-historico» (PAPELERA_DIAS, default 7)
```

`prueba-archivado.ts` corre el mismo código del job contra un bucket de **prueba** (nombre terminado en `-prueba`, `-test` o `-dev`, repetido en `R2_PRUEBA_CONFIRMO`) con el token del archivado, y limpia todo al terminar; ver `docs/archivado-historico.md`. Los scripts de este directorio ya ignoran `_papelera/` (`R2_IGNORAR_PREFIJOS`).

## Pruebas

`deno test --allow-env scripts/r2/` prueba `crecimiento.ts` y `transformaciones.ts` sin red (con un `fetch` falso: consulta, informe, umbral, alerta a Sentry y errores) y `prueba-archivado.ts` contra un S3 falso que recalcula la firma SigV4 de cada pedido. `bash scripts/test-r2.sh` (también corre en `bin/check.sh` y en el CI) prueba el análisis, el cruce, la regla de la papelera (con un `wrangler` falso) y el backfill de bytes (también contra la base del check, con datos de prueba que borra al terminar) con datos sintéticos, los scripts con un `rclone` y un `psql` falsos, y las consultas SQL contra la base del check con datos de prueba en una transacción de solo lectura que se deshace.

## Infrequent Access del histórico (#28)

`lifecycle-ia.ts` valida y aplica (con confirmación) la regla de lifecycle de `infra/r2/lifecycle-ia-historico.json`, desactivada por defecto, y mide con el inventario cuántos GB tienen más de 120 días. Runbook, rollback y qué no está probado: `infra/r2/README.md`.
