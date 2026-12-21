-- Estado de la piscina por reporte (cuántos serían «alerta»)
SELECT estado::text AS estado, count(*) AS reportes
FROM pileteria.reportes
GROUP BY 1
ORDER BY 2 DESC, 1;
