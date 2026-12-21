# Ciclo de archivo de las fotos

Migración `20261220180000_reporte_imagenes_ciclo_archivo.sql` (issue #66, parte B-23a de #23). Solo prepara las columnas: no archiva ni borra nada.

| Tabla | Columna | Tipo / valor por defecto | Para qué |
|---|---|---|---|
| `pileteria.reporte_imagenes` | `estado_archivo` | `text`, `'activa'` (`activa`, `recomprimida`, `archivada`) | Ciclo de archivo de la foto. **No** es `estado_foto` (`pendiente`, `vinculada`, `descartada`), que es el estado del envío. |
| `pileteria.reporte_imagenes` | `archivada_en` | `timestamptz`, NULL | Cuándo se archivó. Obligatoria si `estado_archivo = 'archivada'`. |
| `pileteria.reporte_imagenes` | `bytes_original`, `bytes_actual` | `bigint`, NULL | Tamaño al subir y tamaño actual. NULL hasta el backfill de B-23b (`scripts/r2/backfill-bytes.sh`, ver `scripts/r2/README.md`). |

Archivar no borra la fila ni la `url`: la app muestra «Foto archivada (histórico)» cuando `estado_archivo = 'archivada'`.

## Quién las escribe

Las fija el servidor (`service_role`, el job de archivado y las funciones `SECURITY DEFINER`) o un admin. Un disparador `BEFORE` rechaza con `42501` que un usuario con sesión (`authenticated`) que no sea admin inserte o cambie `estado_archivo`, `archivada_en`, `bytes_original` o `bytes_actual` de una foto (al insertar solo vale `activa` y sin métricas).

No hay marca «retener» en los reportes: Cristian decidió que no hay obligaciones de retención (Q1) y el orquestador sacó la columna (comentario del issue #66).

Reversión: el SQL para deshacerla a mano está en el encabezado de la migración. Tests: `supabase/tests/9e_ciclo_archivo.sql`.
