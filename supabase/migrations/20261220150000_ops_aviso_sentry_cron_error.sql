-- =============================================================================
-- Migración: aviso a Sentry cuando una corrida de cron queda en error (issue #57, seguimiento de #16)
-- Fecha: 2026-12-20
-- Descripción:
--   Decisión de Cristian (18/12/2026): Sentry es el centro único de errores (web, mobile y backend).
--   Hasta ahora una corrida de cron en `error` (ops.cron_runs) solo se veía consultando la tabla.
--   Esta migración:
--     - agrega ops.cron_runs.aviso_sentry_at: cuándo se avisó la corrida. Se avisa UNA sola vez
--       por corrida (la marca se pone después de encolar el envío);
--     - crea ops.avisar_cron_errores(): manda a Sentry, con pg_net, un evento por cada corrida en
--       `error` sin avisar (de las últimas 24 h: una corrida vieja no se avisa de golpe al cargar el
--       DSN). Lo llama ops.reconciliar_cron_runs() (pg_cron, cada 10 min), así que cubre tanto las
--       corridas que la reconciliación pasa a error como las que el invocador registró ya en error;
--     - el DSN sale de la config del servidor, nunca de una migración: GUC `app.settings.sentry_dsn`
--       o secreto de Vault `sentry_dsn` (ver notifications.server_secret). El entorno, de
--       `app.settings.sentry_environment` o Vault `sentry_environment` (por defecto 'unknown').
--       Sin DSN (o con uno inválido) no se manda nada y el registro en ops.cron_runs queda igual.
--     - el evento lleva solo: nombre del cron, entorno, estado HTTP y el texto de error recortado a
--       300 caracteres con los correos tapados. Sin datos personales ni secretos.
--   Usa la API de ingesta `/api/<proyecto>/store/` de Sentry (cuerpo JSON): pg_net solo manda
--   cuerpos jsonb, y el formato envelope de Sentry no es JSON.
-- =============================================================================

ALTER TABLE ops.cron_runs ADD COLUMN IF NOT EXISTS aviso_sentry_at timestamptz;

COMMENT ON COLUMN ops.cron_runs.aviso_sentry_at IS
'Cuándo se encoló el aviso a Sentry de esta corrida en error (una sola vez). NULL: sin avisar (o sin DSN).';

CREATE INDEX IF NOT EXISTS cron_runs_sin_avisar_idx ON ops.cron_runs (id)
  WHERE estado = 'error' AND aviso_sentry_at IS NULL;

-- ----------------------------------------------------------------------------
-- ops.avisar_cron_errores: manda a Sentry las corridas en error sin avisar. Devuelve cuántas avisó.
-- Nunca propaga un error: avisar no puede tirar abajo la reconciliación ni al cron.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION ops.avisar_cron_errores()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_dsn text;
  v_partes text[];
  v_url text;
  v_clave text;
  v_entorno text;
  v_run record;
  v_evento jsonb;
  v_avisadas integer := 0;
BEGIN
  v_dsn := notifications.server_secret('app.settings.sentry_dsn', 'sentry_dsn');
  IF v_dsn IS NULL THEN
    RETURN 0;  -- sin DSN: no se manda nada
  END IF;

  -- https://<clave>@<host>[/<prefijo>]/<proyecto>
  v_partes := regexp_match(btrim(v_dsn), '^(https?)://([^:@/]+)(?::[^@/]*)?@([^/]+)((?:/[^/]+)*?)/([0-9]+)/?$');
  IF v_partes IS NULL THEN
    RAISE WARNING 'ops.avisar_cron_errores: el DSN de Sentry no es válido; no se avisa';
    RETURN 0;
  END IF;
  v_clave := v_partes[2];
  v_url := v_partes[1] || '://' || v_partes[3] || v_partes[4] || '/api/' || v_partes[5] || '/store/';
  v_entorno := coalesce(notifications.server_secret('app.settings.sentry_environment', 'sentry_environment'), 'unknown');

  FOR v_run IN
    SELECT id, job, started_at, status_code, error
    FROM ops.cron_runs
    WHERE estado = 'error'
      AND aviso_sentry_at IS NULL
      AND coalesce(finished_at, started_at) > now() - interval '24 hours'
    ORDER BY id
    FOR UPDATE SKIP LOCKED
  LOOP
    BEGIN
      v_evento := jsonb_build_object(
        'event_id', replace(gen_random_uuid()::text, '-', ''),
        'timestamp', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
        'platform', 'other',
        'level', 'error',
        'logger', 'ops.cron',
        'environment', v_entorno,
        'message', 'Corrida de cron en error: ' || v_run.job,
        'fingerprint', jsonb_build_array('cron-run-error', v_run.job),
        'tags', jsonb_build_object('cron', v_run.job, 'component', 'pg_cron'),
        'extra', jsonb_build_object(
          'run_id', v_run.id,
          'started_at', v_run.started_at,
          'status_code', v_run.status_code,
          'error', left(regexp_replace(coalesce(v_run.error, ''),
                                       '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', '[email]', 'g'), 300)
        )
      );

      PERFORM net.http_post(
        url := v_url,
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'X-Sentry-Auth', 'Sentry sentry_version=7, sentry_client=gustagua-pg/1.0, sentry_key=' || v_clave
        ),
        body := v_evento,
        timeout_milliseconds := 5000
      );

      UPDATE ops.cron_runs SET aviso_sentry_at = now() WHERE id = v_run.id;
      v_avisadas := v_avisadas + 1;
    EXCEPTION WHEN OTHERS THEN
      -- La corrida queda sin avisar y se reintenta en la próxima reconciliación. Nunca se loguea el DSN.
      RAISE WARNING 'ops.avisar_cron_errores (corrida %): %', v_run.id, SQLERRM;
    END;
  END LOOP;

  RETURN v_avisadas;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'ops.avisar_cron_errores: %', SQLERRM;
  RETURN v_avisadas;
END;
$$;

REVOKE ALL ON FUNCTION ops.avisar_cron_errores() FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION ops.avisar_cron_errores() IS
'Manda a Sentry (pg_net) un evento por cada corrida de ops.cron_runs en error sin avisar de las últimas 24 h, una sola vez por corrida.
DSN: GUC app.settings.sentry_dsn > Vault sentry_dsn; sin DSN no hace nada. Interna: sin EXECUTE para la API.';

-- ----------------------------------------------------------------------------
-- ops.reconciliar_cron_runs: igual que antes, y al final avisa a Sentry las corridas en error.
-- Sigue devolviendo cuántas corridas actualizó (el aviso no cuenta).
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

  -- Aviso a Sentry de las corridas en error (una vez cada una). Nunca rompe la reconciliación.
  BEGIN
    PERFORM ops.avisar_cron_errores();
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'ops.reconciliar_cron_runs: no se pudo avisar a Sentry: %', SQLERRM;
  END;

  RETURN v_con_respuesta + v_sin_respuesta;
END;
$$;

REVOKE ALL ON FUNCTION ops.reconciliar_cron_runs() FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION ops.reconciliar_cron_runs() IS
'Completa las corridas encoladas con net._http_response (ok / error), vence las que no tienen respuesta tras 1 hora y avisa a Sentry las corridas en error (ops.avisar_cron_errores).
La corre pg_cron (job ops-reconciliar-cron-runs). Interna: sin EXECUTE para la API.';
