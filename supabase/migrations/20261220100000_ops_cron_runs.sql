-- =============================================================================
-- Migración: registro de corridas de los cron (ops.cron_runs) (G-19, issue #16)
-- Fecha: 2026-12-20
-- Descripción:
--   Los invocadores de las Edge Functions de cron (notifications.invoke_check_overdue_tasks()
--   e invoke_check_overdue_visits()) tragaban sus errores con RAISE WARNING: un cron que no
--   corría no dejaba rastro. Esta migración:
--     - crea el schema `ops` (NO está en la API: `supabase/config.toml` no lo expone) y la
--       tabla ops.cron_runs, una fila por corrida con su estado:
--         'encolado'  pg_net aceptó el pedido; todavía no hay respuesta de la función;
--         'ok'        la función respondió 2xx (distinto de 207);
--         'error'     el invocador no pudo llamar (URL o service role sin resolver, excepción)
--                     o la función no respondió, falló (no 2xx), respondió parcial (207) o
--                     venció el timeout de pg_net;
--     - hace que los dos invocadores registren cada corrida (se mantiene el RAISE WARNING);
--     - ops.reconciliar_cron_runs() completa las corridas 'encolado' con la respuesta de pg_net
--       (net._http_response, que pg_net borra a las 6 h) y marca como error las que no tienen
--       respuesta tras 1 hora; un pg_cron la corre cada 10 minutos.
--   Consulta: solo admin (política RLS) o el SQL editor / service role. Alerta por corrida
--   fallida: ver docs/observabilidad.md.
--   El trigger notify_ingreso_supervisors() NO se toca (no es un cron).
-- =============================================================================

CREATE SCHEMA IF NOT EXISTS ops;
COMMENT ON SCHEMA ops IS 'Operación del backend (registro de corridas de cron). No expuesto por la API.';

-- Solo lo ve un admin autenticado (si algún día se expone) y el servidor.
REVOKE ALL ON SCHEMA ops FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA ops TO authenticated;

CREATE TABLE IF NOT EXISTS ops.cron_runs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job text NOT NULL,
  estado text NOT NULL CHECK (estado IN ('encolado', 'ok', 'error')),
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  request_id bigint,
  status_code integer,
  error text
);

COMMENT ON TABLE ops.cron_runs IS
'Una fila por corrida de un cron que invoca una Edge Function. estado: encolado | ok | error.
request_id es el id del pedido en pg_net (net._http_response.id). error nunca lleva secretos.';

CREATE INDEX IF NOT EXISTS cron_runs_job_started_idx ON ops.cron_runs (job, started_at DESC);
CREATE INDEX IF NOT EXISTS cron_runs_pendientes_idx ON ops.cron_runs (request_id) WHERE estado = 'encolado';

ALTER TABLE ops.cron_runs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE ops.cron_runs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE ops.cron_runs TO authenticated;

DROP POLICY IF EXISTS cron_runs_select_admin ON ops.cron_runs;
CREATE POLICY cron_runs_select_admin ON ops.cron_runs
  FOR SELECT TO authenticated
  USING (public.is_admin());

-- ----------------------------------------------------------------------------
-- ops.registrar_cron_run: inserta una corrida. Solo la usan los invocadores (SECURITY DEFINER).
-- Nunca propaga un error: registrar no puede tirar abajo al cron.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.registrar_cron_run(
  p_job text,
  p_estado text,
  p_error text DEFAULT NULL,
  p_request_id bigint DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_id bigint;
BEGIN
  INSERT INTO ops.cron_runs (job, estado, error, request_id, finished_at)
  VALUES (p_job, p_estado, left(p_error, 500), p_request_id,
          CASE WHEN p_estado = 'encolado' THEN NULL ELSE now() END)
  RETURNING id INTO v_id;
  RETURN v_id;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'ops.registrar_cron_run(%): %', p_job, SQLERRM;
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION ops.registrar_cron_run(text, text, text, bigint) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION ops.registrar_cron_run(text, text, text, bigint) IS
'Registra una corrida de cron en ops.cron_runs. Interna: sin EXECUTE para la API.';

-- ----------------------------------------------------------------------------
-- ops.reconciliar_cron_runs: completa las corridas 'encolado' con la respuesta de pg_net.
-- Devuelve cuántas corridas actualizó.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.reconciliar_cron_runs()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_con_respuesta integer := 0;
  v_sin_respuesta integer := 0;
BEGIN
  -- pg_net puede no estar (base de pruebas): entonces solo corre el vencimiento de abajo.
  IF to_regclass('net._http_response') IS NOT NULL THEN
    UPDATE ops.cron_runs r
    SET estado = CASE
          WHEN x.timed_out OR x.error_msg IS NOT NULL THEN 'error'
          WHEN x.status_code BETWEEN 200 AND 299 AND x.status_code <> 207 THEN 'ok'
          ELSE 'error'
        END,
        status_code = x.status_code,
        finished_at = now(),
        error = CASE
          WHEN x.timed_out THEN 'timeout de pg_net'
          WHEN x.error_msg IS NOT NULL THEN left(x.error_msg, 500)
          WHEN x.status_code = 207 THEN 'respuesta parcial (207): ' || left(coalesce(x.content, ''), 450)
          WHEN x.status_code BETWEEN 200 AND 299 THEN NULL
          ELSE 'HTTP ' || coalesce(x.status_code::text, '?') || ': ' || left(coalesce(x.content, ''), 450)
        END
    FROM net._http_response x
    WHERE x.id = r.request_id AND r.estado = 'encolado';
    GET DIAGNOSTICS v_con_respuesta = ROW_COUNT;
  END IF;

  UPDATE ops.cron_runs
  SET estado = 'error',
      finished_at = now(),
      error = 'sin respuesta de pg_net tras 1 hora'
  WHERE estado = 'encolado' AND started_at < now() - interval '1 hour';
  GET DIAGNOSTICS v_sin_respuesta = ROW_COUNT;

  RETURN v_con_respuesta + v_sin_respuesta;
END;
$$;

REVOKE ALL ON FUNCTION ops.reconciliar_cron_runs() FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION ops.reconciliar_cron_runs() IS
'Completa las corridas encoladas con net._http_response (ok / error) y vence las que no tienen respuesta tras 1 hora.
La corre pg_cron (job ops-reconciliar-cron-runs). Interna: sin EXECUTE para la API.';

-- ----------------------------------------------------------------------------
-- invoke_check_overdue_tasks: ahora registra la corrida.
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
  v_request_id BIGINT;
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

  v_request_id := net.http_post(
    url := v_url || '/functions/v1/check-overdue-tasks',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
    body := '{}'::jsonb
  );

  PERFORM ops.registrar_cron_run('check-overdue-tasks', 'encolado', NULL, v_request_id);

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Error invocando check-overdue-tasks: %', SQLERRM;
  PERFORM ops.registrar_cron_run('check-overdue-tasks', 'error', 'invocación fallida: ' || SQLERRM);
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_tasks() IS
'Invoca la Edge Function check-overdue-tasks via pg_net y registra la corrida en ops.cron_runs.
URL: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL > localhost.
Credenciales: service_role_key (GUC > Vault) y x-cron-secret (GUC app.settings.cron_secret > vault.cron_secret).';

-- ----------------------------------------------------------------------------
-- invoke_check_overdue_visits: ahora registra la corrida (también las omitidas).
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
  v_request_id BIGINT;
BEGIN
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );

  IF v_url IS NULL THEN
    RAISE WARNING 'invoke_check_overdue_visits: URL del backend no resuelta; skip';
    PERFORM ops.registrar_cron_run('check-overdue-visits', 'error', 'omitida: URL del backend no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_service_role_key := notifications.server_secret('app.settings.service_role_key', 'service_role_key');

  IF v_service_role_key IS NULL THEN
    RAISE WARNING 'invoke_check_overdue_visits: service_role_key no resuelto; skip';
    PERFORM ops.registrar_cron_run('check-overdue-visits', 'error', 'omitida: service_role_key no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

  v_request_id := net.http_post(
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

  PERFORM ops.registrar_cron_run('check-overdue-visits', 'encolado', NULL, v_request_id);

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'invoke_check_overdue_visits error: %', SQLERRM;
  PERFORM ops.registrar_cron_run('check-overdue-visits', 'error', 'invocación fallida: ' || SQLERRM);
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_visits() IS
'Invoca la edge function check-overdue-visits via pg_net y registra la corrida en ops.cron_runs.
URL: GUC > vault.supabase_url > vault.BACK_URL. Credenciales: service_role_key y x-cron-secret (GUC > Vault).';

REVOKE ALL ON FUNCTION notifications.invoke_check_overdue_tasks() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION notifications.invoke_check_overdue_visits() FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------
-- Reconciliación cada 10 minutos (las respuestas de pg_net se borran a las 6 h).
-- ----------------------------------------------------------------------------
SELECT cron.unschedule('ops-reconciliar-cron-runs')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'ops-reconciliar-cron-runs');

SELECT cron.schedule(
  'ops-reconciliar-cron-runs',
  '*/10 * * * *',
  $$SELECT ops.reconciliar_cron_runs()$$
);
