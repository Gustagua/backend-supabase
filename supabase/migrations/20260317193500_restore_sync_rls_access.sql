-- =============================================================================
-- Restaurar acceso RLS para delta sync en mobile/web
-- Contexto: migración de performance recreó políticas pero omitió
-- pileteria.catalog_versions y pileteria.sync_changes.
-- =============================================================================

-- Asegurar que el rol authenticated tenga permisos SQL base
GRANT SELECT ON TABLE pileteria.catalog_versions TO authenticated;
GRANT SELECT ON TABLE pileteria.sync_changes TO authenticated;

-- Asegurar RLS habilitado
ALTER TABLE pileteria.catalog_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.sync_changes ENABLE ROW LEVEL SECURITY;

-- Re-crear política de lectura de versiones (idempotente)
DROP POLICY IF EXISTS "Catalog_versions lectura para autenticados" ON pileteria.catalog_versions;
DROP POLICY IF EXISTS pileteria_catalog_versions_select_authenticated ON pileteria.catalog_versions;

CREATE POLICY pileteria_catalog_versions_select_authenticated
ON pileteria.catalog_versions FOR SELECT TO authenticated
USING (true);

-- Re-crear política de lectura de cambios por cuenta (idempotente)
DROP POLICY IF EXISTS "Sync_changes según cuenta" ON pileteria.sync_changes;
DROP POLICY IF EXISTS pileteria_sync_changes_select_authenticated ON pileteria.sync_changes;

CREATE POLICY pileteria_sync_changes_select_authenticated
ON pileteria.sync_changes FOR SELECT TO authenticated
USING (
  cuenta_id IS NULL
  OR cuenta_id IN (SELECT public.my_cuenta_ids())
  OR public.is_admin()
);
