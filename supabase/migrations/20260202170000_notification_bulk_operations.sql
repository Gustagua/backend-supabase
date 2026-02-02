-- ============================================================================
-- NOTIFICATION BULK OPERATIONS
-- ============================================================================
-- Funciones para operaciones masivas en notificaciones:
-- - mark_all_as_read: Marcar todas como leídas
-- - delete_all_notifications: Eliminar todas las notificaciones
-- - delete_read_notifications: Eliminar solo las notificaciones leídas
-- ============================================================================

-- Función para marcar TODAS las notificaciones como leídas
CREATE OR REPLACE FUNCTION notifications.mark_all_as_read(p_user_id UUID)
RETURNS INT
LANGUAGE plpgsql
AS $$
DECLARE
  affected_count INT;
BEGIN
  UPDATE notifications.notifications
  SET 
    read_at = NOW(),
    status = 'read'
  WHERE recipient_id = p_user_id
    AND read_at IS NULL
    AND 'inapp' = ANY(channels);
  
  GET DIAGNOSTICS affected_count = ROW_COUNT;
  RETURN affected_count;
END;
$$;

-- Función para eliminar TODAS las notificaciones de un usuario
CREATE OR REPLACE FUNCTION notifications.delete_all_notifications(p_user_id UUID)
RETURNS INT
LANGUAGE plpgsql
AS $$
DECLARE
  affected_count INT;
BEGIN
  DELETE FROM notifications.notifications
  WHERE recipient_id = p_user_id
    AND 'inapp' = ANY(channels);
  
  GET DIAGNOSTICS affected_count = ROW_COUNT;
  RETURN affected_count;
END;
$$;

-- Función para eliminar SOLO las notificaciones LEÍDAS de un usuario
CREATE OR REPLACE FUNCTION notifications.delete_read_notifications(p_user_id UUID)
RETURNS INT
LANGUAGE plpgsql
AS $$
DECLARE
  affected_count INT;
BEGIN
  DELETE FROM notifications.notifications
  WHERE recipient_id = p_user_id
    AND read_at IS NOT NULL
    AND 'inapp' = ANY(channels);
  
  GET DIAGNOSTICS affected_count = ROW_COUNT;
  RETURN affected_count;
END;
$$;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT EXECUTE ON FUNCTION notifications.mark_all_as_read TO authenticated;
GRANT EXECUTE ON FUNCTION notifications.delete_all_notifications TO authenticated;
GRANT EXECUTE ON FUNCTION notifications.delete_read_notifications TO authenticated;

-- ============================================================================
-- COMMENTS
-- ============================================================================

COMMENT ON FUNCTION notifications.mark_all_as_read IS 
  'Marca todas las notificaciones in-app de un usuario como leídas. Retorna el número de notificaciones afectadas.';

COMMENT ON FUNCTION notifications.delete_all_notifications IS 
  'Elimina todas las notificaciones in-app de un usuario. Retorna el número de notificaciones eliminadas.';

COMMENT ON FUNCTION notifications.delete_read_notifications IS 
  'Elimina solo las notificaciones in-app leídas de un usuario. Retorna el número de notificaciones eliminadas.';
