-- Estado de los reportes y cuántas fotos tienen (qué es evidencia)
SELECT r.estado::text AS estado, count(DISTINCT r.id) AS reportes, count(i.id) AS fotos
FROM pileteria.reportes r
LEFT JOIN pileteria.reporte_imagenes i ON i.reporte_id = r.id
GROUP BY 1
ORDER BY 1;
