-- =============================================================================
-- Migración: Índices para FKs detectados por Performance Advisor
-- Fecha: 2026-01-25
-- Nota: Solo se agregan índices faltantes; no se eliminan índices marcados como
-- "unused" porque el entorno local tiene bajo volumen y podríamos necesitar
-- esos índices en producción.
-- =============================================================================

-- pileteria.propiedad_mediciones
CREATE INDEX IF NOT EXISTS idx_propiedad_mediciones_propiedad
  ON pileteria.propiedad_mediciones (propiedad_id);

CREATE INDEX IF NOT EXISTS idx_propiedad_mediciones_medicion_tipo
  ON pileteria.propiedad_mediciones (medicion_tipo_id);

-- pileteria.propiedades_piscina (PK ya cubre propiedad_id; faltaba piscina_id)
CREATE INDEX IF NOT EXISTS idx_propiedades_piscina_piscina
  ON pileteria.propiedades_piscina (piscina_id);

-- pileteria.reporte_items (PK cubre reporte_id; faltaba item_id)
CREATE INDEX IF NOT EXISTS idx_reporte_items_item
  ON pileteria.reporte_items (item_id);

-- pileteria.reporte_mediciones
CREATE INDEX IF NOT EXISTS idx_reporte_mediciones_medicion_tipo
  ON pileteria.reporte_mediciones (medicion_tipo_id);

-- pileteria.reporte_tareas (PK cubre reporte_id; faltaba tarea_id)
CREATE INDEX IF NOT EXISTS idx_reporte_tareas_tarea
  ON pileteria.reporte_tareas (tarea_id);

-- pileteria.reportes (añadimos índice directo a revisor_id; los otros ya existen
-- pero añadimos índices simples para evitar falsos positivos del linter)
CREATE INDEX IF NOT EXISTS idx_reportes_piscina
  ON pileteria.reportes (piscina_id);

CREATE INDEX IF NOT EXISTS idx_reportes_piletero
  ON pileteria.reportes (piletero_id);

CREATE INDEX IF NOT EXISTS idx_reportes_revisor
  ON pileteria.reportes (revisor_id);

-- pileteria.tareas_piscina (PK cubre tarea_id; faltaba piscina_id)
CREATE INDEX IF NOT EXISTS idx_tareas_piscina_piscina
  ON pileteria.tareas_piscina (piscina_id);

-- stock.items
CREATE INDEX IF NOT EXISTS idx_items_unidad_medida
  ON stock.items (unidad_medida_id);

-- worker.user_cuentas (PK cubre user_id; agregamos índice por si el planner
-- necesita filtrar por cuenta_id)
CREATE INDEX IF NOT EXISTS idx_user_cuentas_user
  ON worker.user_cuentas (user_id);

-- worker.user_roles (PK cubre user_id, role_id; añadimos índices para granted_by
-- y role_id por avisos del linter)
CREATE INDEX IF NOT EXISTS idx_user_roles_role
  ON worker.user_roles (role_id);

CREATE INDEX IF NOT EXISTS idx_user_roles_granted_by
  ON worker.user_roles (granted_by);

-- =============================================================================
-- FIN DE MIGRACIÓN
-- =============================================================================