-- Reportes por día y piletero (promedio; el día en hora de Argentina)
SELECT count(*) AS reportes,
       count(DISTINCT (piletero_id, (realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires')::date)) AS dias_piletero,
       round(count(*)::numeric
             / nullif(count(DISTINCT (piletero_id, (realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires')::date)), 0), 2)
         AS reportes_por_piletero_dia
FROM pileteria.reportes;
