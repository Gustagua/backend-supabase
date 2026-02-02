-- ============================================================================
-- MIGRACIÓN: Soporte múltiples dispositivos para push notifications
-- ============================================================================
-- Agrega columna push_tokens para soportar múltiples dispositivos por usuario.
-- El backend enviará push a todos los tokens activos del usuario.
-- ============================================================================

-- Agregar columna push_tokens (array de tokens)
ALTER TABLE notifications.user_preferences 
ADD COLUMN IF NOT EXISTS push_tokens TEXT[];

-- Comentario
COMMENT ON COLUMN notifications.user_preferences.push_tokens IS 
  'Array de tokens FCM para múltiples dispositivos. El backend envía a todos.';

-- Agregar columna para tracking del dispositivo
ALTER TABLE notifications.user_preferences 
ADD COLUMN IF NOT EXISTS device_info JSONB DEFAULT '{}';

COMMENT ON COLUMN notifications.user_preferences.device_info IS 
  'Información del dispositivo actual: platform, model, os_version';

-- ============================================================================
-- FUNCIÓN: Registrar o actualizar token de dispositivo
-- ============================================================================
-- Esta función maneja la lógica de agregar/actualizar tokens evitando duplicados.

CREATE OR REPLACE FUNCTION notifications.register_push_token(
  p_user_id UUID,
  p_token TEXT,
  p_device_info JSONB DEFAULT '{}'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_current_tokens TEXT[];
BEGIN
  -- Obtener tokens actuales
  SELECT push_tokens INTO v_current_tokens
  FROM notifications.user_preferences
  WHERE user_id = p_user_id;
  
  IF NOT FOUND THEN
    -- Crear registro nuevo
    INSERT INTO notifications.user_preferences (
      user_id,
      push_token,
      push_tokens,
      device_info,
      updated_at
    ) VALUES (
      p_user_id,
      p_token,
      ARRAY[p_token],
      p_device_info,
      NOW()
    );
  ELSE
    -- Actualizar registro existente
    -- Agregar token si no existe (máximo 5 dispositivos)
    IF v_current_tokens IS NULL THEN
      v_current_tokens := ARRAY[p_token];
    ELSIF NOT (p_token = ANY(v_current_tokens)) THEN
      -- Agregar al principio y mantener máximo 5
      v_current_tokens := (ARRAY[p_token] || v_current_tokens)[1:5];
    END IF;
    
    UPDATE notifications.user_preferences
    SET 
      push_token = p_token,  -- Token principal (último dispositivo usado)
      push_tokens = v_current_tokens,
      device_info = p_device_info,
      updated_at = NOW()
    WHERE user_id = p_user_id;
  END IF;
END;
$$;

-- Grant
GRANT EXECUTE ON FUNCTION notifications.register_push_token TO authenticated;

-- ============================================================================
-- FUNCIÓN: Eliminar token de dispositivo
-- ============================================================================

CREATE OR REPLACE FUNCTION notifications.unregister_push_token(
  p_user_id UUID,
  p_token TEXT DEFAULT NULL  -- Si es NULL, elimina todos los tokens
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  IF p_token IS NULL THEN
    -- Eliminar todos los tokens
    UPDATE notifications.user_preferences
    SET 
      push_token = NULL,
      push_tokens = NULL,
      updated_at = NOW()
    WHERE user_id = p_user_id;
  ELSE
    -- Eliminar token específico
    UPDATE notifications.user_preferences
    SET 
      push_tokens = array_remove(push_tokens, p_token),
      push_token = CASE 
        WHEN push_token = p_token THEN NULL 
        ELSE push_token 
      END,
      updated_at = NOW()
    WHERE user_id = p_user_id;
  END IF;
END;
$$;

-- Grant
GRANT EXECUTE ON FUNCTION notifications.unregister_push_token TO authenticated;
