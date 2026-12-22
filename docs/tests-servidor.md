# Tests de servidor y CI (SYNC-15, D-16)

Qué prueba el servidor de la ruta crítica de sincronización, dónde está cada prueba y qué hace el CI si una falla.

## Cómo corren

- `bash bin/check.sh` levanta una base nueva (imagen de Supabase), aplica las migraciones en orden y corre, en este orden: pgTAP (`supabase/tests/*.sql`), lint de la base, los tests de Deno (`supabase/functions/`), las pruebas de los scripts del pipeline de despliegue y la prueba de copia y restauración. Corta en el primer paso que falle (`set -euo pipefail`).
- El CI de PR (`.forgejo/workflows/ci.yml`, status `ci / check (pull_request)`, requerido) corre ese mismo `bin/check.sh` en cada PR a `develop`, `staging` y `production`. La base es un servicio del job; no hay Docker anidado.
- **Falla si alguno falla.** `scripts/test-pipeline-despliegue.sh` lo prueba con tests rotos de mentira (fuera de `supabase/`): `pg_prove` sale distinto de 0 con un test fallido, con un plan que no coincide y con un error de SQL; `deno test` sale distinto de 0 con un test fallido y si no encuentra tests; y `db-test.sh` y `check.sh` no se tragan el código de salida. Si alguien le agrega un `|| true` a un paso, esa prueba lo marca.

## Qué cubre cada ítem de la ola S1

| Ítem | Criterio | Dónde |
|---|---|---|
| SYNC-11 `submit_reporte_v2` | misma clave dos veces = mismo reporte; la clave de otro usuario no choca | `99_submit_reporte_v2.sql` |
| | pileta no asignada = «inválido»; producto o tarea inexistente = error que lo nombra | `99_submit_reporte_v2.sql` |
| | la RPC anterior `submit_reporte` ya no existe (retirada en #43); el INSERT directo sigue protegido | `99_submit_reporte_v2.sql`, `50_submit_reporte_seguridad.sql` |
| | reenviar con fotos nuevas las suma sin duplicar; la respuesta trae el estado de cada foto | `99_submit_reporte_v2.sql` |
| | `add_product_to_report` idempotente | `95_add_product_idempotente_y_ultima_ejecucion.sql` |
| SYNC-12 `sign-upload` v3 | misma clave ante «subir» repetido (T-03); la clave sale del token | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | «confirmar» con otro tamaño borra el objeto y responde 409 | `sign_upload_v3_usecase_test.ts` |
| | exceso de firmas = 429 con `Retry-After` | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | las versiones 1 y 2 se retiraron: un pedido sin `accion` responde `valor_fuera_de_rango` | `upload_v3_test.ts`, `cuerpo_pedido_test.ts` |
| | «descartar» deja de contar la foto como pendiente | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | «subir» con otro tamaño antes de confirmar reemplaza al declarado | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | una foto subida y sin vincular no es huérfana antes del plazo | `9a_fotos_subidas.sql` |
| | tipos permitidos, firma SigV4 y almacenamiento falso | `upload_v3_test.ts`, `sigv4_test.ts`, `r2_objects_test.ts` |
| SYNC-13 `registrar_ingreso` | repetir la entrada = «ya estaba»; salida sin entrada = `entrada_pendiente`; hotel no asignado se rechaza | `98_registrar_ingreso.sql` |
| SYNC-14 catálogos | asignar un hotel produce un cambio visible para ese piletero; lectura paginada con cursor; cursor más viejo que la retención = «bajá todo» | `97_sync_catalogos_cursor.sql` |
| SYNC-15 | el CI corre todo y falla si algo falla | `ci.yml`, `bin/check.sh`, `scripts/test-pipeline-despliegue.sh` |

Las dos pruebas manuales contra el bucket real de R2 (¿respeta el tamaño firmado?, ¿funciona «solo si no existe»?) no son automáticas: las corre Cristian con `scripts/r2-prueba-manual.ts` (ver `docs/sign-upload-v3.md`).

## Carril de contrato del mobile: se corre en local, no en el CI

**Decisión de Cristian (21/12/2026, «CI lee mobile»):** «saca ese check, se valida en local no en gh». Reemplaza la decisión del orquestador del 18/12/2026: el job `.forgejo/workflows/contrato.yml` (que corría el carril de contrato en los PR y, sin acceso al repo del mobile, terminaba verde con una advertencia) **se borró**. El CI de PR es solo `ci / check (pull_request)`.

- **Antes de mergear un cambio a `submit_reporte_v2`** (o a `registrar_ingreso`, sus tablas o las funciones de `supabase/functions/submit-reporte/` y `_shared/`), quien lo hace corre el carril de contrato del mobile en su máquina: desde `front-pileteria-pileteros-mobile`, `bash bin/contrato.sh`. Ese script trae la cola real de reportes del mobile (`test/contrato/`) y la prueba por PostgREST contra el backend.
- Contra una rama de backend: `CONTRATO_BACKEND_REF=origin/<rama> bash bin/contrato.sh`.
- `scripts/contrato-ci.sh` (la variante sin Docker anidado que usaba el job) quedó sin uso en el CI; se puede borrar cuando se quiera.
