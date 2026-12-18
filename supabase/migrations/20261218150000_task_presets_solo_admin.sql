-- =============================================================================
-- Migración: task_presets y task_preset_items editables solo por admin (G-05 / SEC-06)
-- Fecha: 2026-12-18
-- Descripción:
--   Las políticas "Admins can manage ..." eran FOR ALL USING (true) WITH CHECK (true):
--   cualquier usuario autenticado podía insertar, modificar y borrar presets.
--   Se reemplazan por políticas por comando: escritura solo public.is_admin().
--   La lectura para authenticated no cambia (las políticas "Workers can read ..."
--   se mantienen). Los datos existentes no se tocan.
-- =============================================================================

DROP POLICY IF EXISTS "Admins can manage task_presets" ON pileteria.task_presets;
DROP POLICY IF EXISTS "Admins can manage task_preset_items" ON pileteria.task_preset_items;

CREATE POLICY pileteria_task_presets_insert_admin
ON pileteria.task_presets FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_presets_update_admin
ON pileteria.task_presets FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_presets_delete_admin
ON pileteria.task_presets FOR DELETE TO authenticated
USING (public.is_admin());

CREATE POLICY pileteria_task_preset_items_insert_admin
ON pileteria.task_preset_items FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_preset_items_update_admin
ON pileteria.task_preset_items FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_preset_items_delete_admin
ON pileteria.task_preset_items FOR DELETE TO authenticated
USING (public.is_admin());
