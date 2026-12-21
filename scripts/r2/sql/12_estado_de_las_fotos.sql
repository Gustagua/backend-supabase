-- Estado de envío y de archivo de las fotos, con los bytes registrados (vacíos hasta el backfill de bytes)
SELECT estado_foto, estado_archivo, count(*) AS fotos,
       count(bytes_original) AS con_bytes_original,
       COALESCE(sum(bytes_original), 0) AS bytes_original,
       COALESCE(sum(bytes_actual), 0) AS bytes_actual
FROM pileteria.reporte_imagenes
GROUP BY 1, 2
ORDER BY 1, 2;
