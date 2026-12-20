# Ciclo de archivo de las fotos y marca «retener»

Migración `20261220180000_reporte_imagenes_ciclo_archivo.sql` (issue #66, parte B-23a de #23). Solo prepara las columnas: no archiva ni borra nada.

| Tabla | Columna | Tipo / valor por defecto | Para qué |
|---|---|---|---|
| `pileteria.reporte_imagenes` | `estado_archivo` | `text`, `'activa'` (`activa`, `recomprimida`, `archivada`) | Ciclo de archivo de la foto. **No** es `estado_foto` (`pendiente`, `vinculada`, `descartada`), que es el estado del envío. |
| `pileteria.reporte_imagenes` | `archivada_en` | `timestamptz`, NULL | Cuándo se archivó. Obligatoria si `estado_archivo = 'archivada'`. |
| `pileteria.reporte_imagenes` | `bytes_original`, `bytes_actual` | `bigint`, NULL | Tamaño al subir y tamaño actual. NULL hasta el backfill de B-23b. |
| `pileteria.reportes` | `retener` | `boolean`, `false` | Un reporte con `retener = true` nunca entra al archivado. |

Archivar no borra la fila ni la `url`: la app muestra «Foto archivada (histórico)» cuando `estado_archivo = 'archivada'`.

## Quién las escribe

Las fija el servidor (`service_role`, el job de archivado y las funciones `SECURITY DEFINER`). Dos disparadores `BEFORE` rechazan con `42501` que un usuario con sesión (`authenticated`) que no sea admin:

- inserte o cambie `estado_archivo`, `archivada_en`, `bytes_original` o `bytes_actual` de una foto (solo vale `activa` y sin métricas);
- inserte o cambie `retener` de un reporte (un supervisor sí sigue actualizando el resto del reporte).

Hoy el admin no tiene política de UPDATE sobre `pileteria.reportes`, así que la marca `retener` solo se cambia desde el servidor. Quién la puede marcar desde las apps es una decisión pendiente de Cristian.

Reversión: el SQL para deshacerla a mano está en el encabezado de la migración. Tests: `supabase/tests/9e_ciclo_archivo.sql`.
