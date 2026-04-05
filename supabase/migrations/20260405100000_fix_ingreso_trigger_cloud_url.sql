-- =============================================================================
-- FIX: Trigger de notificaciones usa URL hardcodeada en vez de GUC variables
-- En Supabase Cloud no se pueden setear app.settings.* desde el rol postgres.
-- =============================================================================

CREATE OR REPLACE FUNCTION notifications.notify_ingreso_supervisors()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_piletero_nombre TEXT;
  v_cuenta_nombre TEXT;
BEGIN
  -- Intentar leer de GUC (funciona en local con ALTER DATABASE)
  v_url := current_setting('app.settings.supabase_url', true);
  v_service_role_key := current_setting('app.settings.service_role_key', true);

  -- Fallback: leer de vault si disponible, sino hardcodear URL del proyecto
  IF v_url IS NULL OR v_url = '' THEN
    -- Intentar leer de supabase_functions internal (Supabase Cloud)
    BEGIN
      SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets
      WHERE name = 'supabase_url'
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  -- Último fallback: URL hardcodeada del proyecto
  IF v_url IS NULL OR v_url = '' THEN
    v_url := coalesce(
      nullif(current_setting('supabase.url', true), ''),
      'https://nfpbxwlwidqtpuqofblh.supabase.co'
    );
  END IF;

  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    BEGIN
      SELECT decrypted_secret INTO v_service_role_key
      FROM vault.decrypted_secrets
      WHERE name = 'service_role_key'
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  -- Si aún no hay key, intentar leer del setting interno de Supabase
  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    v_service_role_key := current_setting('supabase.service_role_key', true);
  END IF;

  -- Sin key no podemos autenticarnos, salir silenciosamente
  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    RAISE WARNING 'notify_ingreso_supervisors: no service_role_key available, skipping';
    RETURN NEW;
  END IF;

  -- Obtener nombre del piletero
  SELECT COALESCE(nombre || ' ' || COALESCE(apellido, ''), nombre)
  INTO v_piletero_nombre
  FROM worker.profiles
  WHERE id = NEW.piletero_id;

  -- Obtener nombre de la cuenta/hotel
  SELECT nombre
  INTO v_cuenta_nombre
  FROM clients.cuentas
  WHERE id = NEW.cuenta_id;

  -- Si no encontramos datos, no notificar pero no fallar
  IF v_piletero_nombre IS NULL OR v_cuenta_nombre IS NULL THEN
    RETURN NEW;
  END IF;

  -- Fire-and-forget: llamar Edge Function via pg_net
  PERFORM net.http_post(
    url := v_url || '/functions/v1/notify-ingreso',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ),
    body := jsonb_build_object(
      'tipo', NEW.tipo,
      'visita_id', NEW.visita_id,
      'piletero_id', NEW.piletero_id,
      'cuenta_id', NEW.cuenta_id,
      'piletero_nombre', v_piletero_nombre,
      'cuenta_nombre', v_cuenta_nombre,
      'timestamp', NEW.timestamp
    ),
    timeout_milliseconds := 15000
  );

  RETURN NEW;

EXCEPTION WHEN OTHERS THEN
  -- Nunca fallar el INSERT por un error de notificación
  RAISE WARNING 'Error en notify_ingreso_supervisors: %', SQLERRM;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION notifications.notify_ingreso_supervisors() IS
'Trigger function que notifica a supervisores cuando un piletero registra entrada o salida.
Llama a la Edge Function notify-ingreso via pg_net (fire-and-forget).
Intenta resolver URL y key desde: GUC app.settings > vault > supabase.* internals > hardcoded.';
