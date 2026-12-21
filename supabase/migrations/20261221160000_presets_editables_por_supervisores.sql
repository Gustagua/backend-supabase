-- =============================================================================
-- Migración: presets de tareas comunes, editables por admin y por cualquier supervisor (issue #90)
-- Fecha: 2026-12-21
-- Descripción:
--   Decisión de Cristian del 21/12/2026 («Presets cuenta», origen backend-supabase#74): los presets son
--   comunes y los edita cualquier supervisor. No hay columna de cuenta en `task_presets` ni en
--   `task_preset_items` y no se agrega: la escritura no tiene alcance por cuenta.
--   Las políticas de escritura (INSERT, UPDATE y DELETE) de las dos tablas pasan de `public.is_admin()`
--   a `public.is_supervisor_pileteria()`, que es TRUE para admin y para supervisor_pileteria. Un piletero,
--   un gestor de stock o un anónimo siguen sin poder escribir. La lectura no cambia.
--   Los datos existentes no se tocan.
-- =============================================================================

DROP POLICY IF EXISTS pileteria_task_presets_insert_admin ON pileteria.task_presets;
DROP POLICY IF EXISTS pileteria_task_presets_update_admin ON pileteria.task_presets;
DROP POLICY IF EXISTS pileteria_task_presets_delete_admin ON pileteria.task_presets;
DROP POLICY IF EXISTS pileteria_task_preset_items_insert_admin ON pileteria.task_preset_items;
DROP POLICY IF EXISTS pileteria_task_preset_items_update_admin ON pileteria.task_preset_items;
DROP POLICY IF EXISTS pileteria_task_preset_items_delete_admin ON pileteria.task_preset_items;

CREATE POLICY pileteria_task_presets_insert_supervisor
ON pileteria.task_presets FOR INSERT TO authenticated
WITH CHECK (public.is_supervisor_pileteria());

CREATE POLICY pileteria_task_presets_update_supervisor
ON pileteria.task_presets FOR UPDATE TO authenticated
USING (public.is_supervisor_pileteria())
WITH CHECK (public.is_supervisor_pileteria());

CREATE POLICY pileteria_task_presets_delete_supervisor
ON pileteria.task_presets FOR DELETE TO authenticated
USING (public.is_supervisor_pileteria());

CREATE POLICY pileteria_task_preset_items_insert_supervisor
ON pileteria.task_preset_items FOR INSERT TO authenticated
WITH CHECK (public.is_supervisor_pileteria());

CREATE POLICY pileteria_task_preset_items_update_supervisor
ON pileteria.task_preset_items FOR UPDATE TO authenticated
USING (public.is_supervisor_pileteria())
WITH CHECK (public.is_supervisor_pileteria());

CREATE POLICY pileteria_task_preset_items_delete_supervisor
ON pileteria.task_preset_items FOR DELETE TO authenticated
USING (public.is_supervisor_pileteria());
