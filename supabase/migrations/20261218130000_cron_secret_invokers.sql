-- =============================================================================
-- Migración: los invocadores de pg_cron / triggers mandan el secreto de cron (G-03)
-- Fecha: 2026-12-18
-- Descripción:
--   Las Edge Functions notify, notify-ingreso, check-overdue-tasks y
--   check-overdue-visits ahora solo aceptan al servidor (service role o el
--   header `x-cron-secret`; ver supabase/functions/_shared/auth.ts). Esta
--   migración hace que quienes las invocan desde la base manden ese secreto,
--   leído de Vault (secret `cron_secret`) o del GUC `app.settings.cron_secret`:
--     - notifications.invoke_check_overdue_tasks()
--     - notifications.invoke_check_overdue_visits()
--     - notifications.notify_ingreso_supervisors()  (trigger de pileteria.ingresos)
--   Compatibilidad: si el secreto no está cargado en Vault, los tres siguen
--   mandando solo `Authorization: Bearer <service_role_key>` como hasta ahora
--   (la service role también es aceptada por las funciones).
--   Además invoke_check_overdue_tasks() resuelve URL y service role key por
--   GUC > Vault igual que sus hermanos (antes solo GUC, con 'local-dev-key').
--   Alta del secreto: ver docs/edge-functions.md (sección «Autenticación servidor-a-servidor»).
-- =============================================================================

-- Lee un secreto del servidor: GUC primero, Vault después; NULL si no está en ninguno.
-- Devuelve secretos descifrados: NO es invocable por los roles de la API.
CREATE OR REPLACE FUNCTION notifications.server_secret(p_guc TEXT, p_vault_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_value TEXT;
BEGIN
  v_value := nullif(current_setting(p_guc, true), '');

  IF v_value IS NULL THEN
    BEGIN
      SELECT decrypted_secret INTO v_value
      FROM vault.decrypted_secrets
      WHERE name = p_vault_name
      LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_value := NULL;
    END;
  END IF;

  RETURN nullif(v_value, '');
END;
$$;

REVOKE ALL ON FUNCTION notifications.server_secret(TEXT, TEXT) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION notifications.server_secret(TEXT, TEXT) IS
'Resuelve un secreto del servidor: GUC (p_guc) > vault.decrypted_secrets (p_vault_name). NULL si falta.
Solo para otras funciones SECURITY DEFINER del schema; sin EXECUTE para anon/authenticated.';

-- ----------------------------------------------------------------------------
-- invoke_check_overdue_tasks
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION notifications.invoke_check_overdue_tasks()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_cron_secret TEXT;
BEGIN
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL'),
    'http://localhost:54321'  -- default local
  );
  v_service_role_key := coalesce(
    notifications.server_secret('app.settings.service_role_key', 'service_role_key'),
    'local-dev-key'
  );
  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

  RAISE NOTICE 'Invocando check-overdue-tasks en %', v_url;

  PERFORM net.http_post(
    url := v_url || '/functions/v1/check-overdue-tasks',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
    body := '{}'::jsonb
  );

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Error invocando check-overdue-tasks: %', SQLERRM;
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_tasks() IS
'Invoca la Edge Function check-overdue-tasks via pg_net.
URL: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL > localhost.
Credenciales: service_role_key (GUC > Vault) y x-cron-secret (GUC app.settings.cron_secret > vault.cron_secret).';

-- ----------------------------------------------------------------------------
-- invoke_check_overdue_visits
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION notifications.invoke_check_overdue_visits()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_cron_secret TEXT;
BEGIN
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );

  IF v_url IS NULL THEN
    RAISE WARNING 'invoke_check_overdue_visits: URL del backend no resuelta; skip';
    RETURN;
  END IF;

  v_service_role_key := notifications.server_secret('app.settings.service_role_key', 'service_role_key');

  IF v_service_role_key IS NULL THEN
    RAISE WARNING 'invoke_check_overdue_visits: service_role_key no resuelto; skip';
    RETURN;
  END IF;

  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

  PERFORM net.http_post(
    url := v_url || '/functions/v1/check-overdue-visits',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'invoke_check_overdue_visits error: %', SQLERRM;
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_visits() IS
'Invoca la edge function check-overdue-visits via pg_net.
URL: GUC > vault.supabase_url > vault.BACK_URL. Credenciales: service_role_key y x-cron-secret (GUC > Vault).';

-- ----------------------------------------------------------------------------
-- notify_ingreso_supervisors (trigger)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION notifications.notify_ingreso_supervisors()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_cron_secret TEXT;
  v_piletero_nombre TEXT;
  v_cuenta_nombre TEXT;
BEGIN
  -- 1. URL: GUC > vault.supabase_url > vault.BACK_URL.
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );

  IF v_url IS NULL THEN
    RAISE WARNING 'notify_ingreso_supervisors: URL del backend no resuelta (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  -- 2. Credenciales: service role key (GUC > Vault) y secreto de cron (GUC > Vault, opcional).
  v_service_role_key := notifications.server_secret('app.settings.service_role_key', 'service_role_key');

  IF v_service_role_key IS NULL THEN
    RAISE WARNING 'notify_ingreso_supervisors: service_role_key no resuelto (visita_id=%, tipo=%); skip',
      NEW.visita_id, NEW.tipo;
    RETURN NEW;
  END IF;

  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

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
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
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
URL: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL.
Credenciales: service_role_key y x-cron-secret (GUC app.settings.* > Vault). Si falta URL o service role key, WARNING y skip.';

-- ----------------------------------------------------------------------------
-- Solo el servidor las ejecuta: el schema `notifications` está expuesto por la API
-- y estas funciones mandan la service role + el secreto de cron. pg_cron y los
-- triggers corren como su dueño (postgres), así que no necesitan EXECUTE de la API.
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION notifications.invoke_check_overdue_tasks() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION notifications.invoke_check_overdue_visits() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION notifications.notify_ingreso_supervisors() FROM PUBLIC, anon, authenticated;
