-- =============================================================================
-- Migracion: RPC para resumen diario de productos usados por hotel
-- Fecha: 2026-04-01
-- Descripcion: Centraliza la consulta en backend para GPG Web (vista hotel)
-- =============================================================================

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
SET search_path = pileteria, stock, clients, public
AS $$
BEGIN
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

COMMENT ON FUNCTION pileteria.get_hotel_productos_usados_dia IS
  'Retorna resumen de productos usados por hotel en un dia (GPG Web).';

GRANT EXECUTE ON FUNCTION pileteria.get_hotel_productos_usados_dia(UUID, DATE) TO authenticated;
