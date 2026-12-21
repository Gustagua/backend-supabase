-- Fotos vinculadas y activas con su clave de objeto y los bytes ya registrados (para backfill-bytes.sh). Una línea por foto: id;bytes_original;bytes_actual;estado_archivo;host;via;ruta
-- via = clave si la foto tiene clave de objeto; url si la ruta sale de la URL de una foto vieja. Los bytes vacíos son «sin cargar». Sin secretos: rutas de objetos.
-- Si lo corrés en el SQL Editor de Supabase, exportá el resultado a CSV: el script acepta el encabezado y las comillas.
SELECT concat_ws(';', id, COALESCE(bytes_original::text, ''), COALESCE(bytes_actual::text, ''), estado_archivo,
                 CASE WHEN url IS NOT NULL THEN split_part(url, '/', 3) ELSE '' END,
                 CASE WHEN clave IS NOT NULL THEN 'clave' ELSE 'url' END,
                 COALESCE(clave, regexp_replace(url, '^https?://[^/]+/', ''))) AS linea
FROM pileteria.reporte_imagenes
WHERE estado_foto = 'vinculada' AND estado_archivo IN ('activa', 'recomprimida') AND COALESCE(clave, url) IS NOT NULL;
