-- =============================================================================
-- Migración: Nueva lógica de get_visitas_prolongadas + cron
-- Fecha: 2026-05-22
-- Descripción:
--   1. Reescribe pileteria.get_visitas_prolongadas para evaluar SOLO la última
--      entrada de cada piletero. Razón: por bugs anteriores quedaron entradas
--      sin salida correspondiente en la BD (data legacy ya estabilizada). La
--      lógica vieja iteraba todas las entradas huérfanas y notificaba ruido.
--   2. Añade cap superior de 24h: si la última entrada es de hace >24h, casi
--      seguro es data corrupta o el piletero ya no la va a cerrar — no notificar.
--   3. Crea wrapper notifications.invoke_check_overdue_visits() (faltaba) y
--      programa cron a las 01:00 ARG (04:00 UTC) — fuera de horario laboral
--      a propósito: es un recordatorio pasivo, no urgente.
-- =============================================================================

-- ============================================================================
-- PARTE 1: nueva lógica de get_visitas_prolongadas
-- ============================================================================

CREATE OR REPLACE FUNCTION pileteria.get_visitas_prolongadas(
  p_horas_minimo INT DEFAULT 6
)
RETURNS TABLE (
  visita_id     UUID,
  piletero_id   UUID,
  cuenta_id     UUID,
  cuenta_nombre TEXT,
  entrada_ts    TIMESTAMPTZ,
  horas_activa  INT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  WITH ultima_entrada_por_piletero AS (
    SELECT DISTINCT ON (e.piletero_id)
      e.visita_id,
      e.piletero_id,
      e.cuenta_id,
      e."timestamp" AS entrada_ts
    FROM pileteria.ingresos e
    WHERE e.tipo = 'entrada'
    ORDER BY e.piletero_id, e."timestamp" DESC
  )
  SELECT
    ue.visita_id,
    ue.piletero_id,
    ue.cuenta_id,
    c.nombre        AS cuenta_nombre,
    ue.entrada_ts,
    (EXTRACT(EPOCH FROM (now() - ue.entrada_ts))::int / 3600) AS horas_activa
  FROM ultima_entrada_por_piletero ue
  LEFT JOIN pileteria.ingresos s
    ON s.visita_id = ue.visita_id
   AND s.tipo = 'salida'
  JOIN clients.cuentas c
    ON c.id = ue.cuenta_id
  WHERE s.id IS NULL                                                  -- última sin salida
    AND ue.entrada_ts < now() - make_interval(hours => p_horas_minimo) -- ≥ N horas
    AND ue.entrada_ts > now() - interval '24 hours'                   -- < 24h (no legacy)
  ORDER BY ue.entrada_ts ASC;
$$;

COMMENT ON FUNCTION pileteria.get_visitas_prolongadas(INT) IS
'Devuelve la ÚLTIMA entrada de cada piletero si está sin salida correspondiente
y tiene entre p_horas_minimo y 24h de antigüedad. Ignora entradas huérfanas
históricas (data legacy de cuando entradas y salidas quedaban desbalanceadas).';

GRANT EXECUTE ON FUNCTION pileteria.get_visitas_prolongadas(INT) TO service_role;

-- ============================================================================
-- PARTE 2: wrapper invoke_check_overdue_visits
-- ============================================================================

CREATE OR REPLACE FUNCTION notifications.invoke_check_overdue_visits()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
BEGIN
  -- Misma cadena de resolución que notify_ingreso_supervisors.
  v_url := nullif(current_setting('app.settings.supabase_url', true), '');

  IF v_url IS NULL THEN
    BEGIN
      SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'supabase_url' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN NULL; END;
  END IF;

  IF v_url IS NULL OR v_url = '' THEN
    BEGIN
      SELECT decrypted_secret INTO v_url
      FROM vault.decrypted_secrets WHERE name = 'BACK_URL' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN NULL; END;
  END IF;

  IF v_url IS NULL OR v_url = '' THEN
    RAISE WARNING 'invoke_check_overdue_visits: URL del backend no resuelta; skip';
    RETURN;
  END IF;

  v_service_role_key := nullif(current_setting('app.settings.service_role_key', true), '');

  IF v_service_role_key IS NULL THEN
    BEGIN
      SELECT decrypted_secret INTO v_service_role_key
      FROM vault.decrypted_secrets WHERE name = 'service_role_key' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN NULL; END;
  END IF;

  IF v_service_role_key IS NULL OR v_service_role_key = '' THEN
    RAISE WARNING 'invoke_check_overdue_visits: service_role_key no resuelto; skip';
    RETURN;
  END IF;

  PERFORM net.http_post(
    url := v_url || '/functions/v1/check-overdue-visits',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'invoke_check_overdue_visits error: %', SQLERRM;
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_visits() IS
'Invoca la edge function check-overdue-visits via pg_net.
Resolución de URL/key idéntica a notify_ingreso_supervisors.';

-- ============================================================================
-- PARTE 3: cron a las 01:00 ARG (04:00 UTC)
-- ============================================================================

SELECT cron.unschedule('check-overdue-visits')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-visits');

SELECT cron.schedule(
  'check-overdue-visits',
  '0 4 * * *',  -- 04:00 UTC = 01:00 Argentina (UTC-3)
  $$SELECT notifications.invoke_check_overdue_visits()$$
);
