-- =============================================================================
-- Migración: Índices faltantes (segunda pasada) para avisos de FKs sin índice
-- Fecha: 2026-01-25
-- Notas: Algunos FK ya están cubiertos por PK compuestas, pero el linter
-- requiere índices explícitos en la columna FK.
-- =============================================================================

-- pileteria.propiedades_piscina (PK cubre propiedad_id, pero agregamos índice directo)
CREATE INDEX IF NOT EXISTS idx_propiedades_piscina_propiedad
  ON pileteria.propiedades_piscina (propiedad_id);

-- pileteria.reporte_items (PK cubre reporte_id; agregamos índice directo)
CREATE INDEX IF NOT EXISTS idx_reporte_items_reporte
  ON pileteria.reporte_items (reporte_id);

-- pileteria.reporte_tareas (PK cubre reporte_id; agregamos índice directo)
CREATE INDEX IF NOT EXISTS idx_reporte_tareas_reporte
  ON pileteria.reporte_tareas (reporte_id);

-- pileteria.tareas_piscina (PK cubre tarea_id; agregamos índice directo)
CREATE INDEX IF NOT EXISTS idx_tareas_piscina_tarea
  ON pileteria.tareas_piscina (tarea_id);

-- worker.user_roles (PK cubre user_id; agregamos índice directo)
CREATE INDEX IF NOT EXISTS idx_user_roles_user
  ON worker.user_roles (user_id);

-- =============================================================================
-- FIN DE MIGRACIÓN
-- =============================================================================