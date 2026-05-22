-- =============================================================================
-- Migración: Fix URL no resuelta en notify_ingreso_supervisors
-- Fecha: 2026-05-22
-- Descripción:
--   El hardening del 13/05 (20260513120100) eliminó el fallback de URL
--   hardcoded, asumiendo que `supabase_url` estaría en vault.decrypted_secrets.
--   En producción solo está `service_role_key`, por lo que el trigger sale
--   silenciosamente con `RAISE WARNING 'supabase_url no resuelto'` y NUNCA
--   invoca la edge function notify-ingreso (logs vacíos confirmado).
--
--   Esta migración añade un fallback en vault con nombre alternativo `BACK_URL`
--   (nombre que el usuario controla desde el dashboard, evita el prefijo
--   `supabase_*` que en Cloud puede estar reservado).
--
--   Si ninguno resuelve, loguea WARNING y skip — sin URLs hardcoded para no
--   atar el código al project_ref actual (rompería al migrar de proyecto).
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
  -- 1. Resolver URL: GUC > vault.supabase_url > vault.BACK_URL.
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
    BEGIN
      SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets
      WHERE name = 'BACK_URL'
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END IF;

  IF v_url IS NULL OR v_url = '' THEN
    RAISE WARNING 'notify_ingreso_supervisors: URL del backend no resuelta (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  -- 2. Resolver service role key: GUC > vault.service_role_key.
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
    RAISE WARNING 'notify_ingreso_supervisors: service_role_key no resuelto (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  -- 3. Resolver nombres (sin ellos no enviamos para evitar payload incompleto).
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

  -- 4. Fire-and-forget vía pg_net.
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
'Trigger que notifica supervisores en entrada/salida (via notify-ingreso edge function).
Resuelve URL desde: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL.
Service role key: GUC app.settings.service_role_key > vault.service_role_key.
Si falta URL o key, loguea WARNING y skip. Sin hardcodes para portabilidad entre proyectos.';
