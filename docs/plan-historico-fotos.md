# Plan del histórico de fotos (dry-run)

Migración `20261221100000_plan_historico_fotos.sql` (issue #25, R2-07). Solo **calcula** qué fotos de más de 90 días se conservan y cuáles se pueden archivar: no archiva, no borra ni cambia ninguna fila. El job que lo ejecuta (con papelera) es el issue #27: `docs/archivado-historico.md`.

Decisiones de Cristian (18/12/2026, ADR-009): pasados 90 días se conserva **una foto por pileta y semana**; la de un reporte con hallazgo y, si no hay, la más reciente. Semana de lunes a domingo en hora de Argentina; las semanas sin visitas no tienen foto. No hay marca «retener» (decisión del orquestador, 20/12/2026): el plan no lee ninguna.

## La función

`pileteria.plan_historico_fotos(p_ahora timestamptz DEFAULT now())` — `STABLE`, `SECURITY DEFINER`, `search_path` vacío. Solo `service_role` la ejecuta (devuelve fotos de todas las cuentas). `p_ahora` existe para probar y para repetir el mismo plan; el job usa el valor por defecto.

Devuelve una fila por foto, ordenada por piscina, semana, conservada primero:

| Columna | Qué es |
|---|---|
| `imagen_id`, `reporte_id`, `piscina_id` | La foto, su reporte y su piscina. |
| `semana` | El lunes (hora de Argentina) de la semana de la visita (`realizado_en`). |
| `accion` | `conservar` o `archivar`. |
| `motivo` | `reporte_con_hallazgo`, `mas_reciente_de_la_semana`, `otra_foto_conservada_en_la_semana`, `conservada_en_semana_cerrada`, `semana_ya_cerrada` o `tardia_con_hallazgo`. |
| `imagen_id_conservada`, `criterio` | La foto que queda en esa piscina y semana, y por qué quedó (`hallazgo` o `mas_reciente`). |

Ejemplo (dry-run, como el job): `SELECT * FROM pileteria.plan_historico_fotos();`

## Qué entra al plan

Sale de la base, no del listado de R2: una foto sin fila nunca aparece. Cuentan las fotos con objeto vigente (`estado_archivo` activa o recomprimida, `estado_foto` vinculada y con `url`). Las ya archivadas, descartadas o pendientes no.

Una semana entra cuando se cumplen **todas**:

1. **Semana completa de más de 90 días**: el lunes siguiente 00:00 (Argentina) quedó a más de 90 días de `p_ahora` (justo 90 días todavía no).
2. **Margen de 30 días por sincronización**: ningún reporte de esa piscina y semana llegó al servidor (`reportes.created_at`) en los últimos 30 días. Si alguno sí, la semana entera espera: un reporte hecho sin conexión y subido tarde podría traer la foto con el hallazgo.
3. **No está cerrada**: si la semana figura en `foto_historico_semana` no se reevalúa. La foto conservada no cambia; solo se proponen para archivar (`semana_ya_cerrada`) las fotos que llegaron después, cuyo reporte pasó el margen de 30 días y que no tienen hallazgo. Si el reporte de la foto tardía **tiene hallazgo** y la foto **llegó después de cerrada la semana** (`foto_historico_semana.procesada_en`; llegó = la fila `reporte_imagenes.created_at` o, si es posterior, su vinculación `fotos_subidas.vinculada_en`), también se conserva (`conservar`, motivo `tardia_con_hallazgo`, `criterio` `hallazgo`, `imagen_id_conservada` = ella misma): la semana queda con dos o más fotos y la que ya estaba conservada no se toca (decisión de Cristian del 21/12/2026, «Foto tardía», #73). Lo mismo vale para una foto de un reporte con hallazgo que se vinculó después de cerrada la semana. En cambio, una foto con hallazgo que ya estaba cuando se cerró la semana y que el plan mandó archivar (porque se conservó otra) sigue siendo de `archivar` aunque haya quedado vigente: no se «rescata». Si la semana cerrada no tiene una foto conservada vigente (por ejemplo `imagen_id_conservada` es NULL), no se propone archivar nada de ella. Una semana cerrada sin fotos tardías no aparece.

## Qué foto se conserva

Una por piscina y semana. Un reporte tiene **hallazgo** si cumple alguna:

- `estado` malo o muy malo;
- `observaciones` con texto (un campo en blanco no cuenta);
- alguna medición con estado fuera del rango ideal: `warning_bajo`, `warning_alto`, `critico_bajo` o `critico_alto` (el estado que ya calcula el disparador del catálogo al guardar; `ideal` y `sin_rango` no).

Se conserva la foto de un reporte con hallazgo y, si no hay, la más reciente. Entre varias candidatas gana la del reporte con `realizado_en` más nuevo, y a igualdad la de mayor `id`. Las demás de esa semana van a `archivar`.

Excepción en una semana ya cerrada: las fotos tardías de reportes con hallazgo se suman a la conservada (ver arriba), de modo que esa semana puede traer más de una fila `conservar`; el job (#27) solo archiva las filas `archivar`.

## Tablas de control (las escribe el job de #27)

- `pileteria.foto_historico_semana (piscina_id, semana, imagen_id_conservada, criterio, procesada_en)`, clave `(piscina_id, semana)`: semana cerrada y foto que quedó. `semana` es un lunes.
- `pileteria.foto_historico_log (id, imagen_id, accion, resultado, detalle, creado_en)`: lo que hizo el job con cada foto. Sin FK a la foto: sobrevive a ella.

Ninguna se escribe por la API (RLS activa, sin DML para `authenticated`); un admin puede leerlas. `service_role` las escribe. Tests: `supabase/tests/9f_plan_historico_fotos.sql` y la matriz de `10_permisos.sql`.

Reversión: el SQL para deshacerla a mano está en el encabezado de la migración.
