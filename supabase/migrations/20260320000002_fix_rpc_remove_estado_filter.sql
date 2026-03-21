-- =============================================================================
-- Migración: Quitar filtro de estado en funciones RPC de reportes
-- Fecha: 2026-03-20
-- Descripción: El estado del reporte no se usa como filtro
-- =============================================================================

-- Actualizar función de piscinas stats (quitar filtro de estado)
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

-- Actualizar función de productos resumen (quitar filtro de estado)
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
