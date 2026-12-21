-- =============================================================================
-- Migración: invocador del archivado del histórico de fotos (Edge Function `archivar-fotos-historico`)
-- Issue #27 (R2-08). Sigue a #25 (plan_historico_fotos) y #66 (ciclo de archivo de reporte_imagenes).
--
-- Decisiones de Cristian (18/12/2026) que esto aplica (ADR-009, «Histórico», «Papelera» y «Job archivo»):
--   · pasados 90 días se conserva una foto por pileta y semana y el resto se elimina, con papelera de 7 días;
--   · el job es una Edge Function con pg_cron, con un token de R2 propio; el cron llega a producción SOLO con su
--     aprobación («Aprueba prod»).
--
-- Esta migración NO programa nada: no hay `cron.schedule` acá. Crea una sola función, el invocador, que no se ejecuta
-- sola. Programarlo (un `cron.schedule` por entorno, a mano y con la aprobación de Cristian) está en docs/archivado-historico.md.
--
--   notifications.invoke_archivar_fotos_historico(p_dry_run boolean DEFAULT true)
--     Llama por pg_net a la Edge Function `archivar-fotos-historico` con la service role y el secreto de cron (el mismo patrón
--     de invoke_check_overdue_visits) y registra la corrida en ops.cron_runs. `p_dry_run` es true por defecto y también si
--     llega NULL: solo `false` archiva de verdad.
--
-- Reversión (solo hacia adelante; SQL para deshacerla a mano):
--   SELECT cron.unschedule('archivar-fotos-historico');   -- solo si se programó
--   DROP FUNCTION IF EXISTS notifications.invoke_archivar_fotos_historico(boolean);
-- =============================================================================

CREATE OR REPLACE FUNCTION notifications.invoke_archivar_fotos_historico(p_dry_run boolean DEFAULT true)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_cron_secret TEXT;
  v_request_id BIGINT;
BEGIN
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );

  IF v_url IS NULL THEN
    RAISE WARNING 'invoke_archivar_fotos_historico: URL del backend no resuelta; skip';
    PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'omitida: URL del backend no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_service_role_key := notifications.server_secret('app.settings.service_role_key', 'service_role_key');

  IF v_service_role_key IS NULL THEN
    RAISE WARNING 'invoke_archivar_fotos_historico: service_role_key no resuelto; skip';
    PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'omitida: service_role_key no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

  -- Solo un false explícito archiva: NULL cuenta como dry_run.
  v_request_id := net.http_post(
    url := v_url || '/functions/v1/archivar-fotos-historico',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
    body := jsonb_build_object('dry_run', coalesce(p_dry_run, true)),
    -- La función trabaja hasta ~2 minutos (tope de la Edge Function: 150 s).
    timeout_milliseconds := 150000
  );

  PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'encolado', NULL, v_request_id);

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'invoke_archivar_fotos_historico error: %', SQLERRM;
  PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'invocación fallida: ' || SQLERRM);
END;
$$;

COMMENT ON FUNCTION notifications.invoke_archivar_fotos_historico(boolean) IS
'Invoca la Edge Function archivar-fotos-historico via pg_net (dry_run por defecto; solo false archiva) y registra la corrida en ops.cron_runs.
NO está programada: el cron lo crea Cristian por entorno (docs/archivado-historico.md). URL: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL.
Credenciales: service_role_key y x-cron-secret (GUC > Vault).';

-- Interna: solo el servidor (pg_cron corre como postgres) la ejecuta.
REVOKE ALL ON FUNCTION notifications.invoke_archivar_fotos_historico(boolean) FROM PUBLIC, anon, authenticated;
