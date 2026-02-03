-- Migración: Eliminar columna icono de propiedades
-- La columna icono no se usa en el frontend y no aporta valor

ALTER TABLE pileteria.propiedades DROP COLUMN IF EXISTS icono;

-- Actualizar el seed para no usar icono
COMMENT ON TABLE pileteria.propiedades IS 'Catálogo de propiedades de piscinas. Cada propiedad puede habilitar mediciones específicas.';
