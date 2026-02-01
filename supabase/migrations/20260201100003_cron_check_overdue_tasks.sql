-- ============================================================================
-- Migración: Cron job para verificar tareas atrasadas
-- Fecha: 2026-02-01
-- Descripción: Configura pg_cron para ejecutar check-overdue-tasks periódicamente
-- ============================================================================

-- Habilitar extensión pg_cron (ya debería estar disponible en Supabase)
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- Dar permisos al schema cron
GRANT USAGE ON SCHEMA cron TO postgres;

-- ============================================================================
-- FUNCIÓN: Llamar a la Edge Function check-overdue-tasks
-- ============================================================================

CREATE OR REPLACE FUNCTION notifications.invoke_check_overdue_tasks()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_response RECORD;
BEGIN
  -- Obtener la URL base del proyecto (configurar en secrets)
  -- En producción: usar vault o env vars
  v_url := current_setting('app.settings.supabase_url', true);
  v_service_role_key := current_setting('app.settings.service_role_key', true);
  
  -- Si no están configurados, usar valores locales por defecto
  IF v_url IS NULL OR v_url = '' THEN
    v_url := 'http://localhost:54321';
  END IF;
  
  -- Loggear intento
  RAISE NOTICE 'Invocando check-overdue-tasks en %', v_url;
  
  -- Llamar a la Edge Function usando pg_net (extensión de Supabase)
  -- Nota: En producción, asegurar que pg_net esté habilitado
  PERFORM net.http_post(
    url := v_url || '/functions/v1/check-overdue-tasks',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || COALESCE(v_service_role_key, 'local-dev-key'),
      'Content-Type', 'application/json'
    ),
    body := '{}'::jsonb
  );
  
EXCEPTION WHEN OTHERS THEN
  -- Loggear error pero no fallar (el cron continuará)
  RAISE WARNING 'Error invocando check-overdue-tasks: %', SQLERRM;
END;
$$;

-- ============================================================================
-- CRON JOBS
-- ============================================================================

-- Eliminar jobs existentes si los hay
SELECT cron.unschedule('check-overdue-tasks-morning')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-tasks-morning');

SELECT cron.unschedule('check-overdue-tasks-afternoon')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-tasks-afternoon');

SELECT cron.unschedule('check-overdue-tasks-evening')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-tasks-evening');

-- Programar ejecución 3 veces al día (horario de España/Argentina)
-- 8:00 AM - Inicio de jornada
SELECT cron.schedule(
  'check-overdue-tasks-morning',
  '0 8 * * *',  -- 8:00 AM todos los días
  $$SELECT notifications.invoke_check_overdue_tasks()$$
);

-- 14:00 - Después del almuerzo
SELECT cron.schedule(
  'check-overdue-tasks-afternoon',
  '0 14 * * *',  -- 2:00 PM todos los días
  $$SELECT notifications.invoke_check_overdue_tasks()$$
);

-- 18:00 - Final de jornada
SELECT cron.schedule(
  'check-overdue-tasks-evening',
  '0 18 * * *',  -- 6:00 PM todos los días
  $$SELECT notifications.invoke_check_overdue_tasks()$$
);

-- ============================================================================
-- COMENTARIOS
-- ============================================================================

COMMENT ON FUNCTION notifications.invoke_check_overdue_tasks() IS 
'Invoca la Edge Function check-overdue-tasks via HTTP.
Configurar app.settings.supabase_url y app.settings.service_role_key para producción.';

-- ============================================================================
-- NOTAS DE CONFIGURACIÓN PARA PRODUCCIÓN
-- ============================================================================
/*
Para configurar en producción, ejecutar:

ALTER DATABASE postgres SET app.settings.supabase_url = 'https://xxx.supabase.co';
ALTER DATABASE postgres SET app.settings.service_role_key = 'eyJ...';

O usar Supabase Vault:

SELECT vault.create_secret('supabase_url', 'https://xxx.supabase.co');
SELECT vault.create_secret('service_role_key', 'eyJ...');

Y modificar la función para leer del vault:

v_url := (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'supabase_url');
*/
