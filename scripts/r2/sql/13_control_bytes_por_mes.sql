-- Control de bytes por mes: fotos vinculadas, cuántas ya tienen bytes registrados y cuánto suman (mes de alta de la fila, hora de Argentina); la última fila es el total
SELECT COALESCE(to_char(date_trunc('month', created_at AT TIME ZONE 'America/Argentina/Buenos_Aires'), 'YYYY-MM'), 'TOTAL') AS mes,
       count(*) AS fotos,
       count(bytes_original) AS con_bytes_original,
       count(*) - count(bytes_original) AS sin_bytes_original,
       COALESCE(sum(bytes_original), 0) AS bytes_original,
       COALESCE(sum(bytes_actual), 0) AS bytes_actual
FROM pileteria.reporte_imagenes
WHERE estado_foto = 'vinculada'
GROUP BY ROLLUP (date_trunc('month', created_at AT TIME ZONE 'America/Argentina/Buenos_Aires'))
ORDER BY GROUPING(date_trunc('month', created_at AT TIME ZONE 'America/Argentina/Buenos_Aires')), 1;
