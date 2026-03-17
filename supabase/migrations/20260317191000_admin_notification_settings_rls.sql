-- =============================================================================
-- Migracion: Habilitar gestion de configuracion de notificaciones para admins
-- Fecha: 2026-03-17
-- Descripcion:
--   Permite que usuarios autenticados con rol admin gestionen:
--   - notifications.task_notification_config
--   - notifications.alert_presets
--   Mantiene acceso total de service_role y acceso de solo lectura de workers.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- task_notification_config: admins pueden ver y modificar todas las configs
-- -----------------------------------------------------------------------------

DROP POLICY IF EXISTS notifications_task_config_admin_select
  ON notifications.task_notification_config;

CREATE POLICY notifications_task_config_admin_select
  ON notifications.task_notification_config FOR SELECT
  TO authenticated
  USING (public.is_admin());

DROP POLICY IF EXISTS notifications_task_config_admin_insert
  ON notifications.task_notification_config;

CREATE POLICY notifications_task_config_admin_insert
  ON notifications.task_notification_config FOR INSERT
  TO authenticated
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS notifications_task_config_admin_update
  ON notifications.task_notification_config;

CREATE POLICY notifications_task_config_admin_update
  ON notifications.task_notification_config FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS notifications_task_config_admin_delete
  ON notifications.task_notification_config;

CREATE POLICY notifications_task_config_admin_delete
  ON notifications.task_notification_config FOR DELETE
  TO authenticated
  USING (public.is_admin());

-- -----------------------------------------------------------------------------
-- alert_presets: admins pueden crear/editar/eliminar presets
-- -----------------------------------------------------------------------------

DROP POLICY IF EXISTS notifications_alert_presets_admin_insert
  ON notifications.alert_presets;

CREATE POLICY notifications_alert_presets_admin_insert
  ON notifications.alert_presets FOR INSERT
  TO authenticated
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS notifications_alert_presets_admin_update
  ON notifications.alert_presets;

CREATE POLICY notifications_alert_presets_admin_update
  ON notifications.alert_presets FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS notifications_alert_presets_admin_delete
  ON notifications.alert_presets;

CREATE POLICY notifications_alert_presets_admin_delete
  ON notifications.alert_presets FOR DELETE
  TO authenticated
  USING (public.is_admin());
