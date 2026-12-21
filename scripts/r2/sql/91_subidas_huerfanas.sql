-- Claves de las fotos subidas y nunca vinculadas a un reporte pasado el plazo (la limpieza de huérfanos las cruza con R2). Uso: psql -v dias=3
SELECT clave
FROM pileteria.fotos_subidas_huerfanas(make_interval(days => :dias))
WHERE clave IS NOT NULL;
