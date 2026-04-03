-- =============================================================================
-- MIGRACIÓN: Notificaciones push a supervisores por entrada/salida de pileteros
-- Fecha: 2026-04-03
-- Descripción:
--   Cuando un piletero hace check-in/check-out en un hotel, se notifica
--   a los supervisores asignados a ese cliente en tiempo real.
--   Una sola notificación por visita que se actualiza (entrada → progreso → salida).
-- =============================================================================

-- ============================================================================
-- PARTE 1: TEMPLATES DE NOTIFICACIÓN
-- ============================================================================

INSERT INTO notifications.templates (code, title_template, body_template, default_priority, default_channels, category, description, variables) VALUES
  ('ingreso_entrada',
   '{{cuenta_nombre}} · {{piletero_nombre}}',
   'Ingresó a las {{hora}}',
   'normal', '{inapp,push}', 'visitas',
   'Notificación a supervisores cuando un piletero ingresa a un hotel',
   '{"cuenta_nombre": "Nombre del hotel/cuenta", "piletero_nombre": "Nombre del piletero", "hora": "Hora de entrada HH:MM"}'),

  ('ingreso_salida',
   '{{cuenta_nombre}} · {{piletero_nombre}}',
   '{{hora_entrada}} → {{hora_salida}} ({{duracion}})
{{pool_emojis}}
{{pool_resumen}}',
   'normal', '{inapp,push}', 'visitas',
   'Notificación a supervisores cuando un piletero sale de un hotel, con resumen de piletas',
   '{"cuenta_nombre": "Nombre del hotel", "piletero_nombre": "Nombre del piletero", "hora_entrada": "HH:MM entrada", "hora_salida": "HH:MM salida", "duracion": "Xh Ym", "pool_emojis": "Emojis de colores por pileta", "pool_resumen": "Ej: 3 OK · 1 atención · 1 sin reporte"}');

-- ============================================================================
-- PARTE 2: TRIGGER FUNCTION
-- ============================================================================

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
  -- Obtener configuración
  v_url := current_setting('app.settings.supabase_url', true);
  v_service_role_key := current_setting('app.settings.service_role_key', true);

  -- Default local
  IF v_url IS NULL OR v_url = '' THEN
    v_url := 'http://localhost:54321';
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
      'Authorization', 'Bearer ' || COALESCE(v_service_role_key, 'local-dev-key'),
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
    )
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
Llama a la Edge Function notify-ingreso via pg_net (fire-and-forget).';

-- ============================================================================
-- PARTE 3: TRIGGER
-- ============================================================================

CREATE TRIGGER trg_notify_ingreso_supervisors
  AFTER INSERT ON pileteria.ingresos
  FOR EACH ROW
  EXECUTE FUNCTION notifications.notify_ingreso_supervisors();

COMMENT ON TRIGGER trg_notify_ingreso_supervisors ON pileteria.ingresos IS
'Notifica supervisores del hotel cuando un piletero hace check-in/check-out.';
