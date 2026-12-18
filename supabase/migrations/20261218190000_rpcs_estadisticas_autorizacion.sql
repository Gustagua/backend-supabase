-- =============================================================================
-- Migración: autorización en las 7 RPCs SECURITY DEFINER de estadísticas
-- Issue: backend-supabase#7 (G-06). Decisión de Cristian (18/12/2026), «RPCs estad.»:
--   las 7 funciones quedan solo para admin y supervisor de piletería, con el mismo
--   alcance que la RLS de `pileteria.ingresos` (el supervisor ve solo sus cuentas).
-- =============================================================================
-- Hasta hoy las 7 funciones corrían como dueño (SECURITY DEFINER, saltando la RLS) y
-- no validaban a quien llama: cualquier usuario autenticado (un piletero) o incluso
-- `anon` (PUBLIC tiene EXECUTE por defecto) leía las estadísticas de cualquier cuenta.
--
-- Ahora cada función:
--   1. exige admin o supervisor_pileteria (`public.is_supervisor_pileteria()` ya incluye
--      admin) y, si recibe `p_cuenta_id`, que sea de `my_cuenta_ids()` (admin: cualquiera);
--      si no, lanza 42501 (insufficient_privilege);
--   2. con filtros nulos, el supervisor solo recibe filas de sus cuentas; el admin, todas;
--   3. lleva `SET search_path = ''` (todos los objetos ya estaban calificados);
--   4. queda con EXECUTE solo para `authenticated` (REVOKE a PUBLIC y anon).
-- Se conservan firmas y tipos de retorno: el Excel de reporte de cliente y la vista de
-- Ingresos de la web siguen funcionando para admin y supervisores.

-- Validación común. Devuelve true si quien llama es admin. Interna: solo se llama desde
-- las RPCs (que corren como dueño), por eso nadie más necesita EXECUTE.
CREATE OR REPLACE FUNCTION pileteria.stats_autorizar(p_cuenta_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_es_admin BOOLEAN := public.is_admin();
BEGIN
  IF NOT public.is_supervisor_pileteria() THEN
    RAISE EXCEPTION 'No tenés permiso para ver estadísticas: se requiere rol admin o supervisor_pileteria.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_cuenta_id IS NOT NULL
     AND NOT v_es_admin
     AND NOT EXISTS (SELECT 1 FROM public.my_cuenta_ids() AS c(id) WHERE c.id = p_cuenta_id) THEN
    RAISE EXCEPTION 'No tenés permiso para ver estadísticas de esa cuenta: no está asignada a tu usuario.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  RETURN v_es_admin;
END;
$$;

COMMENT ON FUNCTION pileteria.stats_autorizar(UUID) IS
  'Valida que quien llama sea admin o supervisor_pileteria y que p_cuenta_id (si viene) sea de sus cuentas; admin = todas. Lanza 42501. Interna de las RPCs de estadísticas.';

REVOKE ALL ON FUNCTION pileteria.stats_autorizar(UUID) FROM PUBLIC, anon, authenticated;

-- get_cuenta_piscinas_stats
CREATE OR REPLACE FUNCTION pileteria.get_cuenta_piscinas_stats(
  p_cuenta_id UUID,
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ
)
RETURNS TABLE (
  piscina_id BIGINT,
  piscina_nombre TEXT,
  total_reportes BIGINT,
  promedio_ph NUMERIC,
  promedio_cloro NUMERIC,
  min_ph NUMERIC,
  max_ph NUMERIC,
  min_cloro NUMERIC,
  max_cloro NUMERIC
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_ph_tipo_id INT;
  v_cloro_tipo_id INT;
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

  SELECT id INTO v_ph_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'ph';
  SELECT id INTO v_cloro_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'cloro_libre';

  RETURN QUERY
  SELECT
    p.id AS piscina_id,
    p.nombre AS piscina_nombre,
    COUNT(DISTINCT r.id)::BIGINT AS total_reportes,
    ROUND(AVG(CASE WHEN rm.medicion_tipo_id = v_ph_tipo_id THEN rm.valor_decimal END), 2) AS promedio_ph,
    ROUND(AVG(CASE WHEN rm.medicion_tipo_id = v_cloro_tipo_id THEN rm.valor_decimal END), 2) AS promedio_cloro,
    MIN(CASE WHEN rm.medicion_tipo_id = v_ph_tipo_id THEN rm.valor_decimal END) AS min_ph,
    MAX(CASE WHEN rm.medicion_tipo_id = v_ph_tipo_id THEN rm.valor_decimal END) AS max_ph,
    MIN(CASE WHEN rm.medicion_tipo_id = v_cloro_tipo_id THEN rm.valor_decimal END) AS min_cloro,
    MAX(CASE WHEN rm.medicion_tipo_id = v_cloro_tipo_id THEN rm.valor_decimal END) AS max_cloro
  FROM pileteria.piscinas p
  LEFT JOIN pileteria.reportes r ON r.piscina_id = p.id
    AND r.realizado_en >= p_fecha_inicio
    AND r.realizado_en <= p_fecha_fin
  LEFT JOIN pileteria.reporte_mediciones rm ON rm.reporte_id = r.id
  WHERE p.cuenta_id = p_cuenta_id
    AND p.activo = true
  GROUP BY p.id, p.nombre
  ORDER BY p.nombre;
END;
$$;

REVOKE ALL ON FUNCTION pileteria.get_cuenta_piscinas_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_piscinas_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;

-- get_cuenta_productos_resumen
CREATE OR REPLACE FUNCTION pileteria.get_cuenta_productos_resumen(
  p_cuenta_id UUID,
  p_fecha_inicio TIMESTAMPTZ,
  p_fecha_fin TIMESTAMPTZ
)
RETURNS TABLE (
  categoria_id BIGINT,
  categoria_nombre TEXT,
  item_id BIGINT,
  item_nombre TEXT,
  total_cantidad NUMERIC,
  unidad_abreviatura TEXT,
  veces_usado BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

  RETURN QUERY
  SELECT
    c.id AS categoria_id,
    c.nombre AS categoria_nombre,
    i.id AS item_id,
    i.nombre AS item_nombre,
    COALESCE(SUM(ri.cantidad_usada), 0)::NUMERIC AS total_cantidad,
    um.abreviatura AS unidad_abreviatura,
    COUNT(ri.reporte_id)::BIGINT AS veces_usado
  FROM pileteria.reporte_items ri
  JOIN pileteria.reportes r ON r.id = ri.reporte_id
  JOIN pileteria.piscinas p ON p.id = r.piscina_id
  JOIN stock.items i ON i.id = ri.item_id
  JOIN stock.categorias c ON c.id = i.categoria_id
  LEFT JOIN stock.unidades_medida um ON um.id = i.unidad_medida_id
  WHERE p.cuenta_id = p_cuenta_id
    AND r.realizado_en >= p_fecha_inicio
    AND r.realizado_en <= p_fecha_fin
  GROUP BY c.id, c.nombre, i.id, i.nombre, um.abreviatura
  ORDER BY c.nombre, i.nombre;
END;
$$;

REVOKE ALL ON FUNCTION pileteria.get_cuenta_productos_resumen(UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_productos_resumen(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;

-- get_cuenta_ingresos_stats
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
        (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM entrada_ts::TIME)))::TIME,
        'HH24:MI'
      )
      ELSE NULL
    END AS promedio_hora_entrada,
    -- Promedio de hora de salida (formato HH:MM)
    CASE
      WHEN COUNT(salida_ts) > 0
      THEN TO_CHAR(
        (INTERVAL '1 second' * AVG(EXTRACT(EPOCH FROM salida_ts::TIME)))::TIME,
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

-- get_hotel_productos_usados_dia
CREATE OR REPLACE FUNCTION pileteria.get_hotel_productos_usados_dia(
  p_cuenta_id UUID,
  p_fecha DATE
)
RETURNS TABLE (
  item_id BIGINT,
  item_nombre TEXT,
  total_cantidad NUMERIC,
  unidad_abreviatura TEXT,
  veces_usado BIGINT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

  RETURN QUERY
  SELECT
    i.id AS item_id,
    COALESCE(MAX(NULLIF(ri.nombre_snapshot, '')), i.nombre, 'Desconocido') AS item_nombre,
    COALESCE(SUM(ri.cantidad_usada), 0)::NUMERIC AS total_cantidad,
    um.abreviatura AS unidad_abreviatura,
    COUNT(ri.reporte_id)::BIGINT AS veces_usado
  FROM pileteria.reporte_items ri
  JOIN pileteria.reportes r ON r.id = ri.reporte_id
  JOIN pileteria.piscinas p ON p.id = r.piscina_id
  LEFT JOIN stock.items i ON i.id = ri.item_id
  LEFT JOIN stock.unidades_medida um ON um.id = i.unidad_medida_id
  WHERE p.cuenta_id = p_cuenta_id
    AND p.activo = true
    AND (r.realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires')::DATE = p_fecha
  GROUP BY i.id, i.nombre, um.abreviatura
  ORDER BY item_nombre;
END;
$$;

REVOKE ALL ON FUNCTION pileteria.get_hotel_productos_usados_dia(UUID, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_hotel_productos_usados_dia(UUID, DATE) TO authenticated;

-- get_visitas_timeline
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
SET search_path = ''
AS $$
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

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
      AND ((SELECT public.is_admin()) OR e.cuenta_id IN (SELECT public.my_cuenta_ids()))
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

REVOKE ALL ON FUNCTION pileteria.get_visitas_timeline(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_visitas_timeline(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) TO authenticated;

-- get_ingresos_stats_by_group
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
SET search_path = ''
AS $$
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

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
      AND ((SELECT public.is_admin()) OR e.cuenta_id IN (SELECT public.my_cuenta_ids()))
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

REVOKE ALL ON FUNCTION pileteria.get_ingresos_stats_by_group(TIMESTAMPTZ, TIMESTAMPTZ, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_ingresos_stats_by_group(TIMESTAMPTZ, TIMESTAMPTZ, TEXT, UUID, UUID) TO authenticated;

-- get_ingresos_summary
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
SET search_path = ''
AS $$
DECLARE
  v_dias INTEGER;
BEGIN
  -- Autorización (G-06): admin o supervisor de piletería con alcance sobre la cuenta.
  PERFORM pileteria.stats_autorizar(p_cuenta_id);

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
      AND ((SELECT public.is_admin()) OR i.cuenta_id IN (SELECT public.my_cuenta_ids()))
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
      AND ((SELECT public.is_admin()) OR e.cuenta_id IN (SELECT public.my_cuenta_ids()))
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

REVOKE ALL ON FUNCTION pileteria.get_ingresos_summary(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_ingresos_summary(TIMESTAMPTZ, TIMESTAMPTZ, UUID, UUID) TO authenticated;

