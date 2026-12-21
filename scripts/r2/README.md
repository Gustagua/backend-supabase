# Medición de R2: inventario y reconciliación (solo lectura)

Scripts para medir cuánto ocupan las fotos en Cloudflare R2, cómo crecen y si el bucket y la base coinciden. Es la medición que valida los supuestos de volumen y costo de la auditoría de R2 (R2-01) y responde Q9 (datos reales) y Q10 (¿las fotos viejas están en este bucket?).

**Todo es de solo lectura.** Los scripts usan únicamente `rclone size` y `rclone lsf`, y consultas `SELECT` en una sesión de Postgres de solo lectura. No borran, no copian, no mueven ni escriben nada en el bucket ni en la base. Las pruebas del repo (`scripts/test-r2.sh`, parte de `bin/check.sh`) lo verifican.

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

Los archivos de `scripts/r2/sql/` (`01` a `12`) son `SELECT` de una sola sentencia; la primera línea de cada uno es su título. Hay dos formas de correrlos:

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

Salida en `$SALIDA`: `huerfanos-candidatos.txt`, `en-r2-sin-fila.txt`, `en-vuelo-o-recientes.txt`, `filas-sin-objeto.txt` y `fotos-en-otros-hosts.txt`. Una lista de candidatos **no es una orden de borrar**: la limpieza es otro issue, con salvaguardas y la decisión de Cristian.

Límites: la hora del inventario es la que informa `rclone` (el margen de «reciente» es de días, así que un desfase de zona horaria no cambia el resultado); las claves con caracteres codificados en la URL (`%xx`) no se decodifican, y las claves de `sign-upload` no los llevan.

## Pruebas

`bash scripts/test-r2.sh` (también corre en `bin/check.sh` y en el CI) prueba el análisis y el cruce con datos sintéticos, los scripts con un `rclone` y un `psql` falsos, y las consultas SQL contra la base del check con datos de prueba en una transacción de solo lectura que se deshace.
