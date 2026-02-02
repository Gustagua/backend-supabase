-- ============================================================================
-- MIGRACION: Funciones wrapper para push tokens en schema public
-- 
-- Crea funciones públicas que llaman a las funciones del schema notifications
-- automáticamente usando el user_id del usuario autenticado.
-- ============================================================================

-- Función wrapper: register_push_token()
-- Obtiene automáticamente el user_id del usuario autenticado
CREATE OR REPLACE FUNCTION public.register_push_token(
  p_token TEXT,
  p_device_info JSONB DEFAULT '{}'::jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Llamar a la función del schema notifications con el user_id actual
  PERFORM notifications.register_push_token(
    auth.uid(),
    p_token,
    p_device_info
  );
END;
$$;

COMMENT ON FUNCTION public.register_push_token(TEXT, JSONB) IS
'Registra o actualiza el token FCM del usuario autenticado.
Uso: SELECT public.register_push_token(''token-fcm'', ''{"platform":"android"}'');';

GRANT EXECUTE ON FUNCTION public.register_push_token(TEXT, JSONB) TO authenticated;

-- Función wrapper: unregister_push_token()
-- Obtiene automáticamente el user_id del usuario autenticado
CREATE OR REPLACE FUNCTION public.unregister_push_token(p_token TEXT DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Llamar a la función del schema notifications con el user_id actual
  PERFORM notifications.unregister_push_token(
    auth.uid(),
    p_token
  );
END;
$$;

COMMENT ON FUNCTION public.unregister_push_token(TEXT) IS
'Desregistra el token FCM del usuario autenticado.
Si p_token es NULL, desregistra todos los tokens.
Uso: SELECT public.unregister_push_token(''token-fcm'');';

GRANT EXECUTE ON FUNCTION public.unregister_push_token(TEXT) TO authenticated;
