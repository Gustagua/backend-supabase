-- Dónde viven las URLs de las fotos (host): detecta fotos viejas que no estén en R2 (pregunta Q10). «(sin url)» = pendiente o descartada
SELECT COALESCE(NULLIF(split_part(url, '/', 3), ''), '(sin url)') AS host,
       count(*) AS fotos,
       count(*) FILTER (WHERE clave IS NOT NULL) AS con_clave
FROM pileteria.reporte_imagenes
GROUP BY 1
ORDER BY count(*) DESC, COALESCE(NULLIF(split_part(url, '/', 3), ''), '(sin url)') COLLATE "C";
