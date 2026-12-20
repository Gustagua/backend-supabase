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
| | la función actual no cambia de comportamiento | `99_submit_reporte_v2.sql` (`submit_reporte` sigue igual), `50_submit_reporte_seguridad.sql` |
| | reenviar con fotos nuevas las suma sin duplicar; la respuesta trae el estado de cada foto | `99_submit_reporte_v2.sql` |
| | `add_product_to_report` idempotente | `95_add_product_idempotente_y_ultima_ejecucion.sql` |
| SYNC-12 `sign-upload` v3 | misma clave ante «subir» repetido (T-03); la clave sale del token | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | «confirmar» con otro tamaño borra el objeto y responde 409 | `sign_upload_v3_usecase_test.ts` |
| | exceso de firmas = 429 con `Retry-After` | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | las versiones 1 y 2 siguen respondiendo igual | `sign_upload_usecase_test.ts`, `upload_v3_test.ts` (`esPedidoV3`) |
| | «descartar» deja de contar la foto como pendiente | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | «subir» con otro tamaño antes de confirmar reemplaza al declarado | `sign_upload_v3_usecase_test.ts`, `9a_fotos_subidas.sql` |
| | una foto subida y sin vincular no es huérfana antes del plazo | `9a_fotos_subidas.sql` |
| | tipos permitidos, firma SigV4 y almacenamiento falso | `upload_v3_test.ts`, `sigv4_test.ts`, `r2_objects_test.ts` |
| SYNC-13 `registrar_ingreso` | repetir la entrada = «ya estaba»; salida sin entrada = `entrada_pendiente`; hotel no asignado se rechaza | `98_registrar_ingreso.sql` |
| SYNC-14 catálogos | asignar un hotel produce un cambio visible para ese piletero; lectura paginada con cursor; cursor más viejo que la retención = «bajá todo» | `97_sync_catalogos_cursor.sql` |
| SYNC-15 | el CI corre todo y falla si algo falla | `ci.yml`, `bin/check.sh`, `scripts/test-pipeline-despliegue.sh` |

Las dos pruebas manuales contra el bucket real de R2 (¿respeta el tamaño firmado?, ¿funciona «solo si no existe»?) no son automáticas: las corre Cristian con `scripts/r2-prueba-manual.ts` (ver `docs/sign-upload-v3.md`).

## Carril de contrato del mobile en el CI (no requerido)

**Decisión del orquestador (18/12/2026, por el mapa de decisiones):** el carril de contrato de la cola de reportes del mobile corre también acá, como job no requerido, en los PR que cambian migraciones o funciones que tocan `submit_reporte`. En el mobile sigue a pedido (`bash bin/contrato.sh`). Volverlo requerido es otra decisión.

- Workflow: `.forgejo/workflows/contrato.yml` (status `contrato / contrato (pull_request)`). No está en la protección de ramas: un rojo avisa pero no bloquea el merge.
- Cuándo corre: PR a `develop` que toca `supabase/migrations/**`, `supabase/functions/submit-reporte/**`, `supabase/functions/_shared/**` o el propio carril; y solo si el diff menciona `submit_reporte` o las tablas que escribe (`pileteria.reportes`, `reporte_imagenes`, `reporte_mediciones`, `reporte_tareas`, `reporte_items`, `fotos_subidas`). Si no, el job termina verde sin hacer nada.
- Qué hace: trae `develop` de `front-pileteria-pileteros-mobile`, aplica las migraciones **del PR** en una base de Supabase, levanta PostgREST y corre `test/contrato/` del mobile (el procesador real de la cola contra el backend real). Es el mismo test y los mismos datos que `bin/contrato.sh`; el job del CI no tiene Docker anidado, así que `scripts/contrato-ci.sh` arma la base como servicio del job y PostgREST como binario (versión y sha256 fijados, la misma versión que `compose.contrato.yml`).
- Sin credenciales: el secreto JWT y la clave del rol `authenticator` se generan en cada corrida y no salen del job.
- Acceso al mobile: el repo es privado en la forja y el job lo lee con el token del propio job. **Si la forja no se lo permite** (hoy no se lo permite: lo verificó el primer CI de este carril), el job no corre el contrato: deja un `::warning::` bien visible, hace solo una prueba de humo (las migraciones del PR aplican y PostgREST arranca sobre ellas) y termina verde, para no dejar un rojo permanente en todo PR que toca `submit_reporte`. Para que corra de verdad, Cristian tiene que habilitar en los ajustes de Actions de `front-pileteria-pileteros-mobile` (o de la organización) que los jobs de `backend-supabase` puedan leer ese repo, o cargar un token de solo lectura como secreto del repo y usarlo en el paso «Checkout de develop del mobile» (decisión de Cristian: permisos y secretos).
- Probarlo a mano contra una rama de backend: desde el mobile, `CONTRATO_BACKEND_REF=origin/<rama> bash bin/contrato.sh`.
