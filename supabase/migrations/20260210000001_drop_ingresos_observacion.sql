-- Elimina la columna observacion de pileteria.ingresos.
-- Campo innecesario: no aporta valor operativo.
ALTER TABLE pileteria.ingresos DROP COLUMN IF EXISTS observacion;
