-- Fotos por reporte (distribución: cuántos reportes tienen 1, 2, 3… fotos)
SELECT n AS fotos_en_reporte, count(*) AS reportes
FROM (SELECT reporte_id, count(*) AS n FROM pileteria.reporte_imagenes GROUP BY 1) t
GROUP BY 1
ORDER BY 1;
