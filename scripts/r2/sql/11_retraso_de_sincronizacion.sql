-- Retraso entre la visita y su llegada al servidor (define el margen de seguridad del histórico)
SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY d) AS p50,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY d) AS p90,
       percentile_cont(0.99) WITHIN GROUP (ORDER BY d) AS p99,
       max(d) AS maximo,
       count(*) FILTER (WHERE d < interval '0') AS con_retraso_negativo
FROM (SELECT created_at - realizado_en AS d FROM pileteria.reportes) t;
