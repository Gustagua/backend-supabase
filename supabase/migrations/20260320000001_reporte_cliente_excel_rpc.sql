-- =============================================================================
-- Migración: Funciones RPC para reportes Excel de clientes
-- Fecha: 2026-03-20
-- Descripción: 3 funciones para generar estadísticas agregadas por cliente y período
-- =============================================================================

-- =============================================================================
-- FUNCIÓN 1: Estadísticas de piscinas con promedios de mediciones
-- =============================================================================
-- Retorna piscinas activas de una cuenta con promedios de pH y cloro por período.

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
SET search_path = pileteria, stock, clients, public
AS $$
DECLARE
  v_ph_tipo_id INT;
  v_cloro_tipo_id INT;
BEGIN
  -- Obtener IDs de tipos de medición por código (más seguro que hardcodear IDs)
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

COMMENT ON FUNCTION pileteria.get_cuenta_piscinas_stats IS
  'Obtiene estadísticas de piscinas activas con promedios de mediciones (pH, cloro) para un cliente en un período';

GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_piscinas_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;


-- =============================================================================
-- FUNCIÓN 2: Resumen de productos usados por categoría
-- =============================================================================
-- Retorna productos usados en reportes del cliente agrupados por categoría.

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
SET search_path = pileteria, stock, clients, public
AS $$
BEGIN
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

COMMENT ON FUNCTION pileteria.get_cuenta_productos_resumen IS
  'Obtiene resumen de productos usados agrupados por categoría para un cliente en un período';

GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_productos_resumen(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;


-- =============================================================================
-- FUNCIÓN 3: Estadísticas de ingresos (entradas/salidas)
-- =============================================================================
-- Retorna estadísticas agregadas de visitas de pileteros al cliente.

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
SET search_path = pileteria, clients, public
AS $$
BEGIN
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

COMMENT ON FUNCTION pileteria.get_cuenta_ingresos_stats IS
  'Obtiene estadísticas de visitas (entrada/salida/duración) para un cliente en un período';

GRANT EXECUTE ON FUNCTION pileteria.get_cuenta_ingresos_stats(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;
