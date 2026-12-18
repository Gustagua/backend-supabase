-- =============================================================================
-- Migración: RLS en las 4 tablas que estaban exceptuadas (G-04 / SEC-04)
-- Fecha: 2026-12-18
-- Descripción:
--   1. ENABLE RLS en pileteria.medicion_tipos, pileteria.propiedad_mediciones,
--      pileteria.reporte_mediciones y notifications.templates.
--   2. Catálogos (medicion_tipos, propiedad_mediciones, templates): lectura para
--      authenticated, escritura solo admin.
--   3. reporte_mediciones: lectura con el mismo criterio que pileteria.reportes
--      (admin, dueño del reporte o supervisor de una cuenta asignada); insert
--      del dueño del reporte (como reporte_items) o admin; update/delete solo admin.
--      submit_reporte es SECURITY DEFINER y no depende de estas políticas.
--   4. Las tablas nuevas de los schemas de negocio ya no nacen con DML para
--      authenticated (default privileges): cada tabla nueva debe declarar sus
--      GRANT junto con su RLS.
-- Nota: reportes.estado ya no tiene 'borrador' (ver 20260125100001), por eso el
--   insert se limita al dueño del reporte sin condición de estado.
-- =============================================================================

-- 1. Habilitar RLS
ALTER TABLE pileteria.medicion_tipos ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.propiedad_mediciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.reporte_mediciones ENABLE ROW LEVEL SECURITY;
ALTER TABLE notifications.templates ENABLE ROW LEVEL SECURITY;

-- anon nunca necesitó estos catálogos: sin sesión no se leen.
REVOKE ALL ON pileteria.medicion_tipos FROM anon;
REVOKE ALL ON pileteria.propiedad_mediciones FROM anon;

-- 2. Catálogos: lectura authenticated, escritura admin
CREATE POLICY pileteria_medicion_tipos_select_authenticated
ON pileteria.medicion_tipos FOR SELECT TO authenticated
USING (true);

CREATE POLICY pileteria_medicion_tipos_insert_admin
ON pileteria.medicion_tipos FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_medicion_tipos_update_admin
ON pileteria.medicion_tipos FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_medicion_tipos_delete_admin
ON pileteria.medicion_tipos FOR DELETE TO authenticated
USING (public.is_admin());

CREATE POLICY pileteria_propiedad_mediciones_select_authenticated
ON pileteria.propiedad_mediciones FOR SELECT TO authenticated
USING (true);

CREATE POLICY pileteria_propiedad_mediciones_insert_admin
ON pileteria.propiedad_mediciones FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedad_mediciones_update_admin
ON pileteria.propiedad_mediciones FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedad_mediciones_delete_admin
ON pileteria.propiedad_mediciones FOR DELETE TO authenticated
USING (public.is_admin());

CREATE POLICY notifications_templates_select_authenticated
ON notifications.templates FOR SELECT TO authenticated
USING (true);

CREATE POLICY notifications_templates_insert_admin
ON notifications.templates FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY notifications_templates_update_admin
ON notifications.templates FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY notifications_templates_delete_admin
ON notifications.templates FOR DELETE TO authenticated
USING (public.is_admin());

-- 3. reporte_mediciones: mismo criterio que reportes / reporte_items
CREATE POLICY pileteria_reporte_mediciones_select_authenticated
ON pileteria.reporte_mediciones FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

CREATE POLICY pileteria_reporte_mediciones_insert_authenticated
ON pileteria.reporte_mediciones FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
  )
);

CREATE POLICY pileteria_reporte_mediciones_update_admin
ON pileteria.reporte_mediciones FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_reporte_mediciones_delete_admin
ON pileteria.reporte_mediciones FOR DELETE TO authenticated
USING (public.is_admin());

-- 4. Default privileges: una tabla nueva no nace con DML para authenticated.
--    (service_role conserva ALL; las tablas existentes no cambian.)
DO $$
DECLARE
  schema_name text;
BEGIN
  FOREACH schema_name IN ARRAY ARRAY['worker', 'clients', 'pileteria', 'stock', 'trabajos', 'notifications']
  LOOP
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I REVOKE ALL ON TABLES FROM authenticated;', schema_name);
  END LOOP;
END
$$;
