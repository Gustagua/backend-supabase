-- Fotos de visitas de más de 90 días y cuántas quedarían con «1 por piscina y semana» (solo cuenta, no mueve nada)
SELECT count(*) AS fotos_mayores_90d,
       count(DISTINCT (r.piscina_id, date_trunc('week', r.realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires')))
         AS semanas_piscina_con_foto
FROM pileteria.reporte_imagenes i
JOIN pileteria.reportes r ON r.id = i.reporte_id
WHERE r.realizado_en < now() - interval '90 days';
