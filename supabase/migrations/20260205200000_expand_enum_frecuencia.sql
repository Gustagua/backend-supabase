-- =============================================================================
-- MIGRACIÓN: Agregar nuevos valores al enum tipo_frecuencia
-- =============================================================================
-- NOTA: ALTER TYPE ADD VALUE no se puede usar en la misma transacción
-- donde luego se usa el valor nuevo (limitación de PostgreSQL).
-- Por eso esta migración va separada de la que usa los nuevos valores.
-- =============================================================================

ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_dias';
ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_semanas';
ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_meses';
