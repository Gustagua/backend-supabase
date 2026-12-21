-- =============================================================================
-- Migración: un token de notificaciones queda registrado para un solo usuario (issue backend-supabase#93)
-- Origen: seguimiento de front-pileteria-pileteros-mobile#35 (PR #101), pendiente P1. Decisión del orquestador
-- (21/12/2026), por el mapa de decisiones (seguridad barata, sin cambiar quién puede qué; sync-mobile.md §6.7).
--
-- El token FCM es del teléfono, no de la persona. Si en el mismo teléfono entra otro piletero, el servidor deja de
-- mandarle al anterior sus avisos, aunque el anterior haya cerrado sesión sin señal y su baja nunca haya llegado.
--
-- `notifications.register_push_token(user, token, info)` ahora, además de registrar el token para `user`, lo quita
-- de TODOS los demás usuarios (la columna `push_token` y el arreglo `push_tokens` de `notifications.user_preferences`).
-- Se serializa por token con un candado de transacción para que dos registros simultáneos del mismo token no dejen
-- el token en dos usuarios.
--
-- Qué NO cambia: la firma, los permisos (solo service_role ejecuta la interna; `public.register_push_token` sigue
-- abierto a authenticated y usa `auth.uid()`), ni qué ve cada rol. Los datos existentes no se tocan: un token que hoy
-- ya está repetido en dos usuarios se limpia la próxima vez que alguno lo registre.
--
-- Reversión (solo hacia adelante): volver a crear la función con el cuerpo de 20260202100001 + `SET search_path = ''`
-- y los nombres calificados.
-- =============================================================================

CREATE OR REPLACE FUNCTION notifications.register_push_token(
  p_user_id UUID,
  p_token TEXT,
  p_device_info JSONB DEFAULT '{}'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_current_tokens TEXT[];
BEGIN
  -- Un token vacío no identifica ningún teléfono: no se registra ni quita nada.
  IF p_token IS NULL OR p_token = '' THEN
    RETURN;
  END IF;

  -- Serializa los registros del mismo token (A y B a la vez no pueden quedarse los dos con él).
  PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('push_token:' || p_token, 0));

  -- El token es del teléfono: se quita de cualquier otro usuario que lo tuviera.
  UPDATE notifications.user_preferences
  SET
    push_tokens = CASE
      WHEN pg_catalog.array_remove(push_tokens, p_token) = '{}' THEN NULL
      ELSE pg_catalog.array_remove(push_tokens, p_token)
    END,
    push_token = CASE WHEN push_token = p_token THEN NULL ELSE push_token END,
    updated_at = pg_catalog.now()
  WHERE user_id <> p_user_id
    AND (push_token = p_token OR p_token = ANY (push_tokens));

  -- Tokens actuales del usuario
  SELECT push_tokens INTO v_current_tokens
  FROM notifications.user_preferences
  WHERE user_id = p_user_id;

  IF NOT FOUND THEN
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
      pg_catalog.now()
    );
  ELSE
    -- Agregar el token si no existe (máximo 5 dispositivos)
    IF v_current_tokens IS NULL THEN
      v_current_tokens := ARRAY[p_token];
    ELSIF NOT (p_token = ANY (v_current_tokens)) THEN
      v_current_tokens := (ARRAY[p_token] || v_current_tokens)[1:5];
    END IF;

    UPDATE notifications.user_preferences
    SET
      push_token = p_token,  -- Token principal (último dispositivo usado)
      push_tokens = v_current_tokens,
      device_info = p_device_info,
      updated_at = pg_catalog.now()
    WHERE user_id = p_user_id;
  END IF;
END;
$$;

-- CREATE OR REPLACE conserva los permisos, pero se repiten por si la función se recrea: solo service_role (la llama
-- el wrapper público, SECURITY DEFINER).
REVOKE EXECUTE ON FUNCTION notifications.register_push_token(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION notifications.register_push_token(uuid, text, jsonb) TO service_role;
