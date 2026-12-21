-- Fotos por piscina (resumen de la distribución y las 10 piscinas con más fotos)
WITH por_piscina AS (
  SELECT r.piscina_id, count(i.id) AS fotos
  FROM pileteria.reporte_imagenes i
  JOIN pileteria.reportes r ON r.id = i.reporte_id
  GROUP BY 1
)
SELECT 'resumen' AS tipo, NULL::bigint AS piscina_id, count(*) AS piscinas_con_fotos,
       round(avg(fotos), 1) AS promedio,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY fotos) AS mediana,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY fotos) AS p90,
       max(fotos) AS maximo
FROM por_piscina
UNION ALL
(SELECT 'top', piscina_id, NULL, NULL, NULL, NULL, fotos FROM por_piscina ORDER BY fotos DESC, piscina_id LIMIT 10);
