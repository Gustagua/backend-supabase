-- Pileteros activos en los últimos 30 días (con al menos un reporte)
SELECT count(DISTINCT piletero_id) AS pileteros_activos_30d
FROM pileteria.reportes
WHERE realizado_en > now() - interval '30 days';
