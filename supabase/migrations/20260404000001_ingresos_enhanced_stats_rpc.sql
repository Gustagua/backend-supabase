-- =============================================================================
-- Migración: Funciones RPC para vista mejorada de ingresos/egresos
-- Fecha: 2026-04-04
-- Descripción: 3 funciones para timeline de visitas, stats agrupados y resumen
-- =============================================================================

-- =============================================================================
-- FUNCIÓN 1: Timeline de visitas para gráfico dumbbell
-- =============================================================================
-- Retorna visitas pareadas (entrada+salida) con nombres resueltos.
-- Usado para visualizar horarios de entrada/salida en la web.

CREATE OR REPLACE FUNCTION pileteria.get_visitas_timeline(
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ,
  p_piletero_id UUID DEFAULT NULL,
  p_cuenta_id UUID DEFAULT NULL
)
RETURNS TABLE (
  visita_id UUID,
  piletero_id UUID,
  piletero_nombre TEXT,
  cuenta_id UUID,
  cuenta_nombre TEXT,
  entrada_ts TIMESTAMPTZ,
  salida_ts TIMESTAMPTZ,
  duracion_minutos INTEGER,
  fecha DATE
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pileteria, worker, clients, public
AS $$
BEGIN
  RETURN QUERY
  WITH visitas_pareadas AS (
    SELECT
      e.visita_id AS v_id,
      e.piletero_id AS v_piletero_id,
      e.cuenta_id AS v_cuenta_id,
      e.timestamp AS v_entrada_ts,
      s.timestamp AS v_salida_ts,
      CASE
        WHEN s.timestamp IS NOT NULL
        THEN ROUND(EXTRACT(EPOCH FROM (s.timestamp - e.timestamp)) / 60)::INTEGER
        ELSE NULL
      END AS v_duracion_min,
      (e.timestamp AT TIME ZONE 'America/Argentina/Buenos_Aires')::DATE AS v_fecha
    FROM pileteria.ingresos e
    LEFT JOIN pileteria.ingresos s
      ON s.visita_id = e.visita_id AND s.tipo = 'salida'
    WHERE e.tipo = 'entrada'
      AND e.timestamp >= p_fecha_inicio
      AND e.timestamp <= p_fecha_fin
      AND (p_piletero_id IS NULL OR e.piletero_id = p_piletero_id)
      AND (p_cuenta_id IS NULL OR e.cuenta_id = p_cuenta_id)
    ORDER BY e.timestamp DESC
    LIMIT 500
  )
  SELECT
    vp.v_id,
    vp.v_piletero_id,
    COALESCE(TRIM(CONCAT(wp.nombre, ' ', wp.apellido)), 'Sin nombre')::TEXT AS piletero_nombre,
    vp.v_cuenta_id,
    COALESCE(cc.nombre, 'Sin hotel')::TEXT AS cuenta_nombre,
    vp.v_entrada_ts,
    vp.v_salida_ts,
    vp.v_duracion_min,
    vp.v_fecha
  FROM visitas_pareadas vp
  LEFT JOIN worker.profiles wp ON wp.id = vp.v_piletero_id
  LEFT JOIN clients.cuentas cc ON cc.id = vp.v_cuenta_id
  ORDER BY vp.v_entrada_ts DESC;
END;
$$;

COMMENT ON FUNCTION pileteria.get_visitas_timeline IS
  'Retorna visitas pareadas entrada/salida con nombres para gráfico timeline';

GRANT EXECUTE ON FUNCTION pileteria.get_visitas_timeline(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) TO authenticated;


-- =============================================================================
-- FUNCIÓN 2: Estadísticas agrupadas por trabajador o por hotel
-- =============================================================================
-- Retorna horas totales, promedios de horario y duración agrupados.

CREATE OR REPLACE FUNCTION pileteria.get_ingresos_stats_by_group(
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ,
  p_group_by TEXT DEFAULT 'piletero',
  p_piletero_id UUID DEFAULT NULL,
  p_cuenta_id UUID DEFAULT NULL
)
RETURNS TABLE (
  group_id UUID,
  group_name TEXT,
  total_visitas BIGINT,
  visitas_completas BIGINT,
  total_horas NUMERIC,
  promedio_hora_entrada TEXT,
  promedio_hora_salida TEXT,
  promedio_duracion_minutos INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pileteria, worker, clients, public
AS $$
BEGIN
  RETURN QUERY
  WITH visitas_base AS (
    SELECT
      e.visita_id,
      e.piletero_id AS v_piletero_id,
      e.cuenta_id AS v_cuenta_id,
      e.timestamp AS entrada_ts,
      s.timestamp AS salida_ts,
      CASE
        WHEN s.timestamp IS NOT NULL
        THEN EXTRACT(EPOCH FROM (s.timestamp - e.timestamp)) / 60
        ELSE NULL
      END AS duracion_min
    FROM pileteria.ingresos e
    LEFT JOIN pileteria.ingresos s
      ON s.visita_id = e.visita_id AND s.tipo = 'salida'
    WHERE e.tipo = 'entrada'
      AND e.timestamp >= p_fecha_inicio
      AND e.timestamp <= p_fecha_fin
      AND (p_piletero_id IS NULL OR e.piletero_id = p_piletero_id)
      AND (p_cuenta_id IS NULL OR e.cuenta_id = p_cuenta_id)
  ),
  stats_agrupados AS (
    SELECT
      CASE WHEN p_group_by = 'piletero' THEN vb.v_piletero_id ELSE vb.v_cuenta_id END AS g_id,
      COUNT(*)::BIGINT AS g_total_visitas,
      COUNT(vb.salida_ts)::BIGINT AS g_visitas_completas,
      ROUND(COALESCE(SUM(vb.duracion_min), 0) / 60.0, 1) AS g_total_horas,
      CASE
        WHEN COUNT(*) > 0
        THEN TO_CHAR(
          (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (vb.entrada_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
          'HH24:MI'
        )
        ELSE NULL
      END AS g_prom_entrada,
      CASE
        WHEN COUNT(vb.salida_ts) > 0
        THEN TO_CHAR(
          (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (vb.salida_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
          'HH24:MI'
        )
        ELSE NULL
      END AS g_prom_salida,
      ROUND(AVG(vb.duracion_min))::INTEGER AS g_prom_duracion
    FROM visitas_base vb
    GROUP BY g_id
  )
  SELECT
    sa.g_id,
    CASE
      WHEN p_group_by = 'piletero'
      THEN COALESCE(TRIM(CONCAT(wp.nombre, ' ', wp.apellido)), 'Sin nombre')
      ELSE COALESCE(cc.nombre, 'Sin hotel')
    END::TEXT AS group_name,
    sa.g_total_visitas,
    sa.g_visitas_completas,
    sa.g_total_horas,
    sa.g_prom_entrada,
    sa.g_prom_salida,
    sa.g_prom_duracion
  FROM stats_agrupados sa
  LEFT JOIN worker.profiles wp
    ON p_group_by = 'piletero' AND wp.id = sa.g_id
  LEFT JOIN clients.cuentas cc
    ON p_group_by = 'cuenta' AND cc.id = sa.g_id
  ORDER BY sa.g_total_horas DESC NULLS LAST;
END;
$$;

COMMENT ON FUNCTION pileteria.get_ingresos_stats_by_group IS
  'Estadísticas de visitas agrupadas por trabajador o por hotel para un período';

GRANT EXECUTE ON FUNCTION pileteria.get_ingresos_stats_by_group(TIMESTAMPTZ, TIMESTAMPTZ, TEXT, UUID, UUID) TO authenticated;


-- =============================================================================
-- FUNCIÓN 3: Resumen global de ingresos
-- =============================================================================
-- Reemplaza las queries ineficientes del frontend con una sola llamada RPC.

CREATE OR REPLACE FUNCTION pileteria.get_ingresos_summary(
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ,
  p_piletero_id UUID DEFAULT NULL,
  p_cuenta_id UUID DEFAULT NULL
)
RETURNS TABLE (
  total_entradas BIGINT,
  total_salidas BIGINT,
  total_visitas BIGINT,
  visitas_completas BIGINT,
  total_horas NUMERIC,
  promedio_horas_dia NUMERIC,
  promedio_hora_entrada TEXT,
  promedio_hora_salida TEXT,
  promedio_duracion_minutos INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pileteria, worker, clients, public
AS $$
DECLARE
  v_dias INTEGER;
BEGIN
  -- Calcular días del período
  v_dias := GREATEST(EXTRACT(DAY FROM (p_fecha_fin - p_fecha_inicio))::INTEGER + 1, 1);

  RETURN QUERY
  WITH conteos AS (
    SELECT
      COUNT(*) FILTER (WHERE i.tipo = 'entrada')::BIGINT AS cnt_entradas,
      COUNT(*) FILTER (WHERE i.tipo = 'salida')::BIGINT AS cnt_salidas
    FROM pileteria.ingresos i
    WHERE i.timestamp >= p_fecha_inicio
      AND i.timestamp <= p_fecha_fin
      AND (p_piletero_id IS NULL OR i.piletero_id = p_piletero_id)
      AND (p_cuenta_id IS NULL OR i.cuenta_id = p_cuenta_id)
  ),
  visitas AS (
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
    LEFT JOIN pileteria.ingresos s
      ON s.visita_id = e.visita_id AND s.tipo = 'salida'
    WHERE e.tipo = 'entrada'
      AND e.timestamp >= p_fecha_inicio
      AND e.timestamp <= p_fecha_fin
      AND (p_piletero_id IS NULL OR e.piletero_id = p_piletero_id)
      AND (p_cuenta_id IS NULL OR e.cuenta_id = p_cuenta_id)
  ),
  visitas_stats AS (
    SELECT
      COUNT(*)::BIGINT AS v_total,
      COUNT(v.salida_ts)::BIGINT AS v_completas,
      ROUND(COALESCE(SUM(v.duracion_min), 0) / 60.0, 1) AS v_total_horas,
      CASE
        WHEN COUNT(*) > 0
        THEN TO_CHAR(
          (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (v.entrada_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
          'HH24:MI'
        )
        ELSE NULL
      END AS v_prom_entrada,
      CASE
        WHEN COUNT(v.salida_ts) > 0
        THEN TO_CHAR(
          (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM (v.salida_ts AT TIME ZONE 'America/Argentina/Buenos_Aires')::TIME)))::TIME,
          'HH24:MI'
        )
        ELSE NULL
      END AS v_prom_salida,
      ROUND(AVG(v.duracion_min))::INTEGER AS v_prom_duracion
    FROM visitas v
  )
  SELECT
    c.cnt_entradas,
    c.cnt_salidas,
    vs.v_total,
    vs.v_completas,
    vs.v_total_horas,
    ROUND(vs.v_total_horas / v_dias, 1) AS promedio_horas_dia,
    vs.v_prom_entrada,
    vs.v_prom_salida,
    vs.v_prom_duracion
  FROM conteos c, visitas_stats vs;
END;
$$;

COMMENT ON FUNCTION pileteria.get_ingresos_summary IS
  'Resumen global de ingresos con totales, horas y promedios para un período';

GRANT EXECUTE ON FUNCTION pileteria.get_ingresos_summary(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) TO authenticated;
