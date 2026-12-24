-- =============================================================================
-- Migración: get_cuenta_ingresos_stats promedia las horas en hora de Argentina
-- Issue: backend-supabase#106.
-- =============================================================================
-- `promedio_hora_entrada` y `promedio_hora_salida` se calculaban con `entrada_ts::TIME`, o sea en la zona de la
-- sesión (UTC en Supabase): la hoja «Visitas» del Excel mostraba 3 h más que la pantalla. Pasan a calcularse en
-- America/Argentina/Buenos_Aires, igual que en las demás RPCs de ingresos. Cambia solo eso: firma, autorización,
-- filtros y duraciones quedan como en 20261218190000. No se tocan los datos guardados (backend-supabase#105).

CREATE OR REPLACE FUNCTION pileteria.get_cuenta_ingresos_stats(
  p_cuenta_id UUID,
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ
)
RETURNS TABLE (
  total_visitas BIGINT,
  visitas_completas BIGINT,
  promedio_hora_entrada TEXT,
  promedio_hora_salida TEXT,
  promedio_duracion_minutos INTEGER,
  min_duracion_minutos INTEGER,
  max_duracion_minutos INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

  RETURN QUERY
  WITH visitas AS (
    SELECT
      e.visita_id,
      e.timestamp AS entrada_ts,
      s.timestamp AS salida_ts,
      CASE
        WHEN s.timestamp IS NOT NULL
        THEN EXTRACT(EPOCH FROM (s.timestamp - e.timestamp)) / 60
        ELSE NULL
      END AS duracion_min
    FROM pileteria.ingresos e
    LEFT JOIN pileteria.ingresos s ON s.visita_id = e.visita_id AND s.tipo = 'salida'
    WHERE e.cuenta_id = p_cuenta_id
      AND e.tipo = 'entrada'
      AND e.timestamp >= p_fecha_inicio
      AND e.timestamp <= p_fecha_fin
  )
  SELECT
    COUNT(*)::BIGINT AS total_visitas,
    COUNT(salida_ts)::BIGINT AS visitas_completas,
    -- Promedio de hora de entrada (formato HH:MM)
    CASE
      WHEN COUNT(*) > 0
      THEN TO_CHAR(
        (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (entrada_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
        'HH24:MI'
      )
      ELSE NULL
    END AS promedio_hora_entrada,
    -- Promedio de hora de salida (formato HH:MM)
    CASE
      WHEN COUNT(salida_ts) > 0
      THEN TO_CHAR(
        (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (salida_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
        'HH24:MI'
      )
      ELSE NULL
    END AS promedio_hora_salida,
    ROUND(AVG(duracion_min))::INTEGER AS promedio_duracion_minutos,
    ROUND(MIN(duracion_min))::INTEGER AS min_duracion_minutos,
    ROUND(MAX(duracion_min))::INTEGER AS max_duracion_minutos
  FROM visitas;
END;
$$;

REVOKE ALL ON FUNCTION pileteria.get_cuenta_ingresos_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_ingresos_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;
