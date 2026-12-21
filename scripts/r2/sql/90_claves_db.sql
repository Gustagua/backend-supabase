-- Claves de objeto que la base conoce (para cruzar con el inventario de R2 con reconciliar.sh). Una línea por foto: origen;estado_foto;estado_archivo;host;via;ruta
-- «imagen» = pileteria.reporte_imagenes (via = clave si la foto tiene clave de objeto; url si la ruta sale de la URL de una foto vieja); «subida» = pileteria.fotos_subidas (estado de la subida).
-- Sin secretos: son rutas de objetos. Si lo corrés en el SQL Editor de Supabase, exportá el resultado a CSV: el script acepta el encabezado y las comillas.
SELECT concat_ws(';', 'imagen', estado_foto, estado_archivo,
                 CASE WHEN url IS NOT NULL THEN split_part(url, '/', 3) ELSE '' END,
                 CASE WHEN clave IS NOT NULL THEN 'clave' ELSE 'url' END,
                 COALESCE(clave, regexp_replace(url, '^https?://[^/]+/', ''))) AS linea
FROM pileteria.reporte_imagenes
WHERE COALESCE(clave, url) IS NOT NULL
UNION ALL
SELECT concat_ws(';', 'subida', estado, '', CASE WHEN url IS NOT NULL THEN split_part(url, '/', 3) ELSE '' END, 'clave', clave)
FROM pileteria.fotos_subidas
WHERE clave IS NOT NULL;
