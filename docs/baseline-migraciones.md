# Baseline de migraciones: evaluación

Evaluación pedida por el issue #17 («evaluar un baseline: `supabase db dump` → `0000_baseline.sql` para las migraciones»). **No se aplicó**, por decisión del orquestador (21/12/2026, mapa §2): el historial de migraciones queda como está (opción A), sin baseline ni squash, y no se toca ningún historial remoto. Decisión: http://localhost:3000/Gustagua/backend-supabase/issues/17#issuecomment-6002. Un baseline o squash futuro se le pregunta a Cristian (resetea el historial remoto, §3) y se ensaya primero en staging.

## Situación (21/12/2026)

- 79 migraciones en `supabase/migrations/`, desde `20260118000001` hasta `20261221100000`. Una base desde cero las aplica todas en pocos segundos (parte del `bin/check.sh`).
- Hay una versión en el historial remoto por cada archivo (`supabase_migrations.schema_migrations`); la integración Git de Supabase compara **versiones**, no contenido.
- Quedan dos borrados históricos de filas de catálogo (ver `docs/deploy.md`, «Borrados que quedan en el historial») y cinco redefiniciones de la misma función de notificaciones. El resto del historial es ruido de iteración, no un riesgo.

## Opciones

| | A. Dejar el historial (hoy) | B. Baseline solo para bases nuevas | C. Squash con reseteo del historial remoto |
|---|---|---|---|
| Qué es | Nada cambia | `0000_baseline.sql` (volcado del esquema) se usa para armar bases nuevas; el historial sigue igual | Se reemplazan las 79 por un baseline y se reparan (`supabase migration repair`) los historiales de staging y producción |
| Riesgo | Ninguno | El baseline y el historial pueden divergir (dos fuentes de verdad); `supabase db dump` exige acceso al proyecto, que los agentes no tienen (decisión «Token Supa») | Alto: toca `schema_migrations` de producción; un error rompe la integración Git de Supabase en el siguiente deploy |
| Beneficio | Sin trabajo | Bases locales y de CI más rápidas (hoy ya son pocos segundos) | Historial corto y sin borrados |
| Quién | — | Cristian (el volcado sale de su proyecto) | Cristian (§3: resetea el historial remoto) |

## Decisión

**A, decidida** (ver arriba). Motivos: La base desde cero ya es rápida (pocos segundos) y reproducible, el único borrado destructivo serio quedó neutralizado en #17 y la guarda frena los nuevos. Conviene reconsiderar el baseline (opción C) **cuando exista el proyecto de staging**: ahí se puede ensayar el `migration repair` sin tocar producción, y el volcado lo hace Cristian con su acceso. Mientras tanto, cada migración nueva sigue la convención de `docs/deploy.md` (solo hacia adelante, sin borrados sin marca, sin URLs ni secretos).
