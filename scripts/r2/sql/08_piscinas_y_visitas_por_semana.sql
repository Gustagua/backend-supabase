-- Piscinas con reportes y visitas por piscina y semana (semana lunes a domingo, hora de Argentina; valida el supuesto de 3 visitas)
SELECT count(DISTINCT piscina_id) AS piscinas_con_reporte,
       (SELECT round(avg(v), 2)
        FROM (SELECT count(*) AS v
              FROM pileteria.reportes
              GROUP BY piscina_id, date_trunc('week', realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires')) s)
         AS visitas_por_piscina_semana
FROM pileteria.reportes;
