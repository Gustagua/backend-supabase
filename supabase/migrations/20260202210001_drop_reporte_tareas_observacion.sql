-- =============================================================================
-- Migración: Eliminar columna observacion de reporte_tareas
-- Fecha: 2026-02-02
-- Descripción: Las tareas de piscina no necesitan observación individual.
--              La existencia del registro indica que la tarea fue completada.
-- =============================================================================

ALTER TABLE pileteria.reporte_tareas DROP COLUMN IF EXISTS observacion;
