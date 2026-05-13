-- =============================================================================
-- Migración: Hardening del trigger notify_ingreso_supervisors
-- Fecha: 2026-05-13
-- Descripción:
--   1. Elimina URL hardcodeada del proyecto Supabase Cloud (riesgo de migración).
--   2. Resuelve URL/key vía vault + GUCs; si faltan, loguea WARNING y sale.
--   3. Logging de timestamp del ingreso para auditar discrepancias.
--   4. Skip notificación si net.http_post no está disponible (entornos sin pg_net).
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
  -- 1. Resolver URL del proyecto (GUC > vault > supabase internals).
  v_url := nullif(current_setting('app.settings.supabase_url', true), '');

  IF v_url IS NULL THEN
    BEGIN
      SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets
      WHERE name = 'supabase_url'
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  IF v_url IS NULL OR v_url = '' THEN
    v_url := nullif(current_setting('supabase.url', true), '');
  END IF;

  -- 2. Resolver service role key.
  v_service_role_key := nullif(current_setting('app.settings.service_role_key', true), '');

  IF v_service_role_key IS NULL THEN
    BEGIN
      SELECT decrypted_secret INTO v_service_role_key
      FROM vault.decrypted_secrets
      WHERE name = 'service_role_key'
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    v_service_role_key := nullif(current_setting('supabase.service_role_key', true), '');
  END IF;

  -- 3. Sin URL o key, no podemos llamar la edge function — loguear y salir.
  IF v_url IS NULL OR v_url = '' THEN
    RAISE WARNING 'notify_ingreso_supervisors: supabase_url no resuelto (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    RAISE WARNING 'notify_ingreso_supervisors: service_role_key no resuelto (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  -- 4. Resolver nombres (sin ellos no enviamos para evitar payload incompleto).
  SELECT COALESCE(TRIM(nombre || ' ' || COALESCE(apellido, '')), nombre)
    INTO v_piletero_nombre
  FROM worker.profiles
  WHERE id = NEW.piletero_id;

  SELECT nombre INTO v_cuenta_nombre
  FROM clients.cuentas
  WHERE id = NEW.cuenta_id;

  IF v_piletero_nombre IS NULL OR v_cuenta_nombre IS NULL THEN
    RAISE WARNING 'notify_ingreso_supervisors: nombres no resueltos (piletero=%, cuenta=%); skip',
      NEW.piletero_id, NEW.cuenta_id;
    RETURN NEW;
  END IF;

  -- 5. Fire-and-forget vía pg_net. Cualquier excepción se captura abajo.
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
      'timestamp', NEW."timestamp"
    ),
    timeout_milliseconds := 15000
  );

  RETURN NEW;

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'notify_ingreso_supervisors error (visita_id=%, tipo=%): %',
    NEW.visita_id, NEW.tipo, SQLERRM;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION notifications.notify_ingreso_supervisors() IS
'Trigger que notifica supervisores en entrada/salida (vía notify-ingreso edge function).
Resuelve URL/key desde GUC app.settings > vault > supabase.* internals.
NO usa URL hardcodeada — si no se resuelve, loguea WARNING y skip (no falla el INSERT).

NOTA: El trigger trg_notify_ingreso_supervisors en pileteria.ingresos ya fue creado
en migración 20260403100000. CREATE OR REPLACE FUNCTION no requiere recrear el trigger;
el trigger existente automáticamente usa la nueva definición de la función.';
