-- Fotos por mes (fecha de alta de la fila, hora de Argentina)
SELECT to_char(date_trunc('month', created_at AT TIME ZONE 'America/Argentina/Buenos_Aires'), 'YYYY-MM') AS mes,
       count(*) AS fotos
FROM pileteria.reporte_imagenes
GROUP BY 1
ORDER BY 1;
