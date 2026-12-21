# Archivado del histórico de fotos (job con papelera)

Issue #27 (R2-08). Pasados 90 días se conserva **una foto por pileta y semana** y el resto se elimina del bucket de R2, con una **papelera de 7 días** para deshacerlo. Qué fotos se conservan lo decide el plan de #25 (`docs/plan-historico-fotos.md`); este job solo ejecuta lo que ese plan manda archivar.

Decisiones de Cristian que esto aplica (18/12/2026, ADR-009): «Histórico» (una foto por pileta y semana, sin recomprimir la que queda), «Papelera» (**7 días**: la auditoría proponía 30), «Job archivo» (Edge Function con `pg_cron` y un token de R2 propio, nunca en la app ni en el repo) y «Retención» (no hay marca «retener»). El cron llega a producción **solo con su aprobación** («Aprueba prod»). La foto tardía con hallazgo (21/12/2026) ya está resuelta en el plan: el job nunca borra una fila `conservar`.

## Qué hay y qué no está activo

| Pieza | Estado |
|---|---|
| Edge Function `archivar-fotos-historico` (`supabase/functions/archivar-fotos-historico/`) | Se despliega con el resto, pero **`dry_run` es el valor por defecto**: sin pedir `dry_run: false` a propósito no toca R2 ni la base. |
| Migración `20261221140000`: `notifications.invoke_archivar_fotos_historico(p_dry_run)` | Solo el invocador. **No programa nada**: no hay `cron.schedule` en ninguna migración. |
| Token de R2 propio (`R2_ARCHIVO_*`) | Lo crea y carga Cristian. Sin él, `dry_run: false` responde 503 y no hace nada. |
| Regla de lifecycle de `_papelera/` (`scripts/r2/lifecycle-papelera.sh`) | Escrita y probada; **aplicarla en el bucket real es de Cristian** (o infra con su OK). |
| `pg_cron` | **Sin crear** hasta la aprobación de Cristian. El SQL está más abajo. |

## La función

`POST /functions/v1/archivar-fotos-historico`, solo el servidor (`Authorization: Bearer <service role>` o `x-cron-secret`, como `check-overdue-*`: sin credenciales 401, con otras 403). `verify_jwt = true` en `config.toml`.

Cuerpo (todo opcional):

```json
{ "dry_run": true, "limite": 100 }
```

- `dry_run`: **true salvo que sea `false` explícito**. Cualquier otro valor (`"false"`, `0`, `null`) es un 400. En dry-run lee el plan y lo cuenta: no usa R2, no necesita el token y no escribe nada.
- `limite`: baja el tope de fotos de esta ejecución; no lo puede subir por encima del de la función.

Respuesta 200 (207 con `success: false` si hubo errores de R2 o la corrida se cortó por ellos; los errores se reportan a Sentry):

```json
{
  "success": true, "modo": "dry_run | ejecucion",
  "plan": { "filas": 292, "truncado": false, "semanas": 38, "a_archivar": 292 },
  "bytes": 1234567890, "fotos_sin_bytes": 0,
  "archivadas": 0, "omitidas": 0, "errores": 0, "reanudadas": 0,
  "quedan": 292, "detenida": null, "muestra": [ … ], "duration_ms": 1830
}
```

`bytes`: en dry-run, lo que se liberaría según la base (`bytes_actual` o `bytes_original`; `fotos_sin_bytes` cuenta las que todavía no tienen tamaño, ver `scripts/r2/backfill-bytes.sh`); en ejecución, lo archivado. `quedan`: fotos de la lectura que esta corrida no resolvió. `detenida`: `tope`, `presupuesto` (tiempo), `errores_seguidos` o `plan_truncado` (se hizo todo lo que traía la lectura pero el plan tiene más filas: `plan.truncado`); con cualquiera, hay que volver a llamar y la corrida siguiente continúa donde quedó.

## Qué lee: `pileteria.historico_fotos_a_archivar()`

El job no lee el plan entero: llama a `pileteria.historico_fotos_a_archivar(p_limite, p_ahora)` (solo `service_role`), que devuelve **solo las filas `archivar`** de `plan_historico_fotos()`, ordenadas por piscina y semana y con un tope de 1000 filas (el máximo de la API). La foto conservada de cada semana ya viene en cada fila (`imagen_id_conservada`). Esa función **no devuelve lo que una corrida anterior omitió** (registro `omitida` en `foto_historico_log`): semanas cuya conservada falta o no es de R2, fotos de otro origen, con objeto ausente o con objeto compartido. Así lo que se salta no ocupa la ventana ni tapa a las demás. Para reintentar algo omitido (por ejemplo después de restaurar la conservada) se borra su registro: `DELETE FROM pileteria.foto_historico_log WHERE accion IN ('archivar','verificar_conservada') AND resultado = 'omitida' AND imagen_id = <id>;`.

## Qué hace con cada foto (orden y garantías)

1. **Foto conservada verificada.** Antes de tocar una semana se hace `HEAD` de su foto conservada en R2. Si no está, o no es un objeto de R2 (foto vieja del Storage propio), **la semana entera se omite**: no se copia ni se borra nada, no se elige otra foto, no se cierra la semana y queda un registro `verificar_conservada / omitida` en `foto_historico_log` y un aviso a Sentry, **una sola vez** por semana.
2. **Se cierra la semana** (`foto_historico_semana`: foto que quedó y criterio). A partir de ahí no se reevalúa; lo que falte archivar de esa semana vuelve a salir en el plan como `semana_ya_cerrada`.
3. **Copia a `_papelera/<clave>`** (COPY dentro del bucket) y **`HEAD` de la copia con el mismo tamaño** que el original. Si no coincide, no se sigue con esa foto.
3b. **Objeto compartido.** `reporte_imagenes` no tiene unicidad sobre `url` ni `clave`: un reporte duplicado o una fila v1 repetida pueden apuntar al mismo objeto. Antes de copiar, el job pregunta qué otras filas usan esa clave (`pileteria.historico_filas_con_objeto`, confirmadas por el mismo resolvedor de claves que `sign-read`); si alguna **no archivada** la usa y no es otra de las fotos que se archivan en esa misma semana, **no toca el objeto** y deja un registro `omitida / objeto_compartido`. Así nunca se borra el objeto de la foto conservada. (Supone que las claves de R2 no llevan caracteres que una URL codifique salvo el espacio, como las que arma el servidor.)
4. **Registro `borrado_pendiente`** en `foto_historico_log`, **marca `archivada`** en `reporte_imagenes` (`estado_archivo`, `archivada_en`; la fila y la `url` se conservan: la app muestra «Foto archivada»), **borrado del original** y registro final `ok`.

Cada paso se puede repetir y **una segunda corrida no cambia nada**: lo archivado ya no sale en el plan, las semanas cerradas no se reevalúan y, si no hay nada que hacer, ni siquiera se llama a R2. Si el proceso cae a mitad:

- antes de la marca: la foto vuelve a salir en el plan y se retoma (si la copia ya estaba con el mismo tamaño no se rehace; si el original ya no está pero la copia sí, se sigue);
- después de la marca y antes del borrado: el registro queda en `borrado_pendiente` y la corrida siguiente lo retoma primero (verifica la copia y borra el original). Si la foto ya no está archivada (un admin la restauró), el registro pasa a `abandonada` y **no se borra nada**.

Nunca borra: una fila `conservar` del plan (incluidas las «tardía con hallazgo»), un objeto sin fila en la base, un objeto de otro origen (Storage propio, otro host) ni algo que ya esté en `_papelera/`, ni un objeto que otra fila vigente todavía usa. Si la foto cambió de estado entre el plan y la marca, no se borra.

**Límites por corrida:** tope de fotos (`ARCHIVO_TOPE_POR_EJECUCION`, 100; máximo duro 1000), presupuesto de tiempo (`ARCHIVO_PRESUPUESTO_MS`, 90 s; máximo 120 s, porque la Edge Function corta a los 150 s) y corte tras 3 errores de R2 seguidos. La primera vez habrá un atraso grande: se vacía llamándola de nuevo (a mano o con el cron diario) hasta que `quedan` sea 0. Una semana omitida (conservada ausente en R2) **se registra y se avisa a Sentry una sola vez** y deja de salir del plan (decisión de Cristian, «se conserva de más»: nunca elige otra foto ni borra nada de esa semana); se resuelve a mano mirando `foto_historico_log` (`verificar_conservada / omitida`) y, si corresponde, borrando ese registro para reintentar.

## Variables de entorno de la función

| Variable | Qué es |
|---|---|
| `R2_ARCHIVO_ACCESS_KEY_ID`, `R2_ARCHIVO_SECRET_ACCESS_KEY` | **Token propio del archivado**, distinto del de subida (`R2_ACCESS_KEY_ID`) y del de lectura. **Nunca cae al de subida**: sin estas dos, no hay archivado. Permiso mínimo en Cloudflare: *Object Read & Write* limitado al bucket de las fotos (hace falta leer el origen, escribir la copia y borrar). |
| `R2_BUCKET`, `R2_ACCOUNT_ID` (o `R2_S3_HOST`), `R2_REGION` | Los mismos que usa `sign-upload`. |
| `R2_PUBLIC_BASE`, `SUPABASE_URL`, `SUPABASE_STORAGE_BUCKET` | Para sacar la clave de las fotos viejas que solo tienen `url` (igual que `sign-read`). |
| `ARCHIVO_TOPE_POR_EJECUCION`, `ARCHIVO_PRESUPUESTO_MS`, `ARCHIVO_MAX_ERRORES_SEGUIDOS`, `ARCHIVO_MAX_FILAS_PLAN` (hasta 1000), `ARCHIVO_MAX_REANUDAR` | Límites (opcionales; valores por defecto en `config.ts`). |
| `SENTRY_DSN` y compañía | Como el resto de las funciones (`docs/observabilidad.md`). |

Los secretos van como secrets de la función (`supabase secrets set …`), nunca en el repo ni en un comentario.

## Firmador SigV4

`sign-upload/providers/sigv4.ts` ya firmaba HEAD y DELETE (#41); para el archivado `signedHeadersFor` suma **COPY** (encabezados firmados extra como `x-amz-copy-source`) y el hash del cuerpo. El resultado se prueba contra el ejemplo oficial de AWS (PUT con encabezados extra). `r2_signer.ts` (subida v1/v2) no cambia. Las operaciones de R2 del job están en `archivar-fotos-historico/r2_archivo.ts`.

## Papelera de 7 días (regla de lifecycle)

R2 no tiene papelera ni versionado. La «papelera» es el prefijo `_papelera/` del mismo bucket más **una regla de lifecycle** que expira lo que está bajo ese prefijo a los 7 días de su copia. Es la única regla de lifecycle que encaja: el resto del bucket no se borra por edad.

```sh
R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh             # informe: reglas actuales y qué agregaría
R2_BUCKET=<bucket> bash scripts/r2/lifecycle-papelera.sh --aplicar   # agrega la regla «papelera-historico» (wrangler ya autenticado)
```

Solo usa `wrangler r2 bucket lifecycle list` y `add` (no `set` ni `replace`, que pisan todas las reglas), no duplica la regla y la vuelve a leer para confirmarla. En el panel de Cloudflare es lo mismo: bucket → *Settings* → *Object lifecycle rules* → prefijo `_papelera/`, borrar a los 7 días. Los scripts de medición y limpieza de `scripts/r2/` ya ignoran `_papelera/`.

**Qué no está probado:** los comandos de `wrangler` salen de la documentación de Cloudflare y se probaron con un `wrangler` falso, no contra una cuenta real. Aplicar la regla en el bucket real y mirar el resultado queda para Cristian.

### Deshacer un archivado (dentro de los 7 días)

1. Buscar la foto en `pileteria.foto_historico_log` (`accion = 'archivar'`): `detalle.clave` y `detalle.papelera`.
2. Copiar de vuelta `_papelera/<clave>` a `<clave>` en R2 (`rclone copyto r2:<bucket>/_papelera/<clave> r2:<bucket>/<clave>`).
3. Como admin: `UPDATE pileteria.reporte_imagenes SET estado_archivo = 'activa', archivada_en = NULL WHERE id = <id>`. La semana sigue cerrada: el plan no la reevalúa, así que la foto restaurada puede volver a salir como `semana_ya_cerrada` en la próxima corrida si no es la conservada. Para que no pase, avisar a quien opera el job antes de restaurar muchas.

Pasados los 7 días, el objeto ya no existe: no hay vuelta atrás.

## Prueba en un bucket de prueba

El check no toca R2: usa un R2 y una base en memoria (`testing.ts`) y un S3 falso que **recalcula la firma SigV4** de cada pedido (`scripts/r2/prueba-archivado_test.ts`). La prueba real contra R2 la corre quien tenga el token, **solo en un bucket de prueba** (el nombre termina en `-prueba`, `-test` o `-dev` y hay que repetirlo en `R2_PRUEBA_CONFIRMO`):

```sh
R2_ACCOUNT_ID=… R2_BUCKET=<bucket>-prueba R2_ARCHIVO_ACCESS_KEY_ID=… R2_ARCHIVO_SECRET_ACCESS_KEY=… \
R2_PRUEBA_CONFIRMO=<bucket>-prueba \
  deno run --allow-env --allow-net scripts/r2/prueba-archivado.ts
```

Sube 4 objetos bajo `prueba-archivado/<fecha>/`, corre el mismo código del job y verifica: sin la conservada no se borra nada; con ella, las dos fotos quedan en `_papelera/` con el mismo tamaño y sin original; la conservada y un objeto ajeno no se tocan; una segunda corrida no cambia nada. Limpia todo al terminar y sale 1 si algo falla. También confirma que el token tiene los permisos justos y que R2 respeta el COPY.

**Qué no está probado:** esa corrida contra un bucket real de R2 (no hay credenciales en este entorno). Hasta que alguien la corra, lo único confirmado contra R2 es lo que dicen los tests con firmas verificadas.

## Programar el cron (SIN crear hasta que Cristian apruebe)

Cuando Cristian apruebe («Aprueba prod»), y en este orden:

1. Cargar los secrets `R2_ARCHIVO_*` (y `CRON_SECRET`, que ya existe) en la función del entorno.
2. Aplicar la regla de papelera (arriba).
3. Correr la prueba del bucket de prueba.
4. **Un dry-run a mano** y mirar el plan (`plan`, `bytes`, `muestra`). La service role se toma de una variable, nunca se pega en un chat:

   ```sh
   curl -s -X POST "$SUPABASE_URL/functions/v1/archivar-fotos-historico" \
     -H "Authorization: Bearer $SERVICE_ROLE_KEY" -H 'Content-Type: application/json' -d '{"dry_run": true}'
   ```

5. Una ejecución real chica (`{"dry_run": false, "limite": 5}`) y revisar `foto_historico_log` y un par de fotos en la app («Foto archivada»).
6. Recién entonces programar, por ejemplo todos los días a las 06:00 UTC mientras haya atraso y semanal después (el horario lo elige Cristian). En el SQL Editor del entorno, **a mano, no en una migración**:

   ```sql
   SELECT cron.schedule('archivar-fotos-historico', '0 6 * * *',
                        $$SELECT notifications.invoke_archivar_fotos_historico(false)$$);
   ```

   `invoke_archivar_fotos_historico()` sin argumento (o con `NULL`) es dry-run. Cada corrida queda en `ops.cron_runs` (job `archivar-fotos-historico`; `ops.reconciliar_cron_runs` la completa con la respuesta de la función, y un 207 cuenta como error).
7. Apagarlo: `SELECT cron.unschedule('archivar-fotos-historico');`.

## Despliegue

Función nueva: ya está declarada en `supabase/config.toml` (`[functions.archivar-fotos-historico]`). La migración solo agrega el invocador y las dos funciones de lectura del job. Con todo esto sin activar, desplegar no cambia nada en producción. Tests: `supabase/functions/archivar-fotos-historico/*_test.ts`, `supabase/functions/sign-upload/providers/sigv4_test.ts`, `scripts/r2/prueba-archivado_test.ts`, `scripts/test-r2.sh` (lifecycle) y `supabase/tests/9i_archivado_historico.sql`.

## Después: Infrequent Access del histórico (#28)

La regla de lifecycle que pasa a Infrequent Access lo que tiene más de 120 días (más que los 90 + 30 de este job) está versionada y **desactivada** en `infra/r2/lifecycle-ia-historico.json`; el runbook (cuándo conviene, medición, rollback) es `infra/r2/README.md`. Se activa solo después de que este job haya vaciado el atraso y con más de ~25 GB de histórico medidos.
