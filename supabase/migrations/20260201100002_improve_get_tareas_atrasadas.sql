-- ============================================================================
-- MEJORAR FUNCIÓN GET_TAREAS_ATRASADAS PARA INCLUIR PILETEROS
-- ============================================================================

-- Reemplazar la función con una versión que incluya los pileteros asignados
DROP FUNCTION IF EXISTS pileteria.get_tareas_atrasadas();

CREATE OR REPLACE FUNCTION pileteria.get_tareas_atrasadas()
RETURNS TABLE (
  tarea_piscina_id INT,
  tarea_id INT,
  tarea_nombre TEXT,
  piscina_id BIGINT,
  piscina_nombre TEXT,
  cuenta_id TEXT,
  cuenta_nombre TEXT,
  tipo_frecuencia TEXT,
  ultima_ejecucion TIMESTAMPTZ,
  dias_atraso INT,
  prioridad SMALLINT,
  piletero_ids UUID[]
)
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    tp.id::INT AS tarea_piscina_id,
    tp.tarea_id::INT AS tarea_id,
    t.nombre::TEXT AS tarea_nombre,
    p.id AS piscina_id,
    p.nombre::TEXT AS piscina_nombre,
    c.id::TEXT AS cuenta_id,
    c.nombre::TEXT AS cuenta_nombre,
    tp.tipo_frecuencia::TEXT,
    tp.ultima_ejecucion,
    CASE 
      WHEN tp.ultima_ejecucion IS NULL THEN 
        -- Si nunca se ejecutó, contar desde hace 30 días como máximo
        LEAST(30, (CURRENT_DATE - (NOW() - INTERVAL '30 days')::date))
      ELSE 
        (CURRENT_DATE - tp.ultima_ejecucion::date)
    END::INT AS dias_atraso,
    tp.prioridad,
    -- Obtener pileteros asignados a esta cuenta
    ARRAY(
      SELECT uc.user_id 
      FROM worker.user_cuentas uc 
      WHERE uc.cuenta_id = c.id
    ) AS piletero_ids
  FROM pileteria.tareas_piscina tp
  JOIN pileteria.tareas t ON t.id = tp.tarea_id
  JOIN pileteria.piscinas p ON p.id = tp.piscina_id
  JOIN clients.cuentas c ON c.id = p.cuenta_id
  WHERE tp.activo = true 
    AND t.activo = true
    AND p.activo = true
    AND tp.tipo_frecuencia IS NOT NULL
    AND (
      -- Diaria y no se hizo hoy
      (tp.tipo_frecuencia = 'diaria' 
        AND (tp.ultima_ejecucion IS NULL OR tp.ultima_ejecucion::date < CURRENT_DATE))
      OR
      -- Semanal: más de (intervalo * 7) días desde última ejecución
      (tp.tipo_frecuencia = 'semanal'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (tp.intervalo * 7 || ' days')::interval))
      OR
      -- Bisemanal: más de (intervalo * 14) días
      (tp.tipo_frecuencia = 'bisemanal'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (tp.intervalo * 14 || ' days')::interval))
      OR
      -- Mensual: más de (intervalo) meses
      (tp.tipo_frecuencia = 'mensual'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (tp.intervalo || ' months')::interval))
    )
    -- Solo incluir si hay pileteros asignados
    AND EXISTS (
      SELECT 1 FROM worker.user_cuentas uc WHERE uc.cuenta_id = c.id
    )
  ORDER BY dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

-- Permitir que service_role ejecute esta función
GRANT EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() TO service_role;

COMMENT ON FUNCTION pileteria.get_tareas_atrasadas() IS 
  'Retorna tareas atrasadas con pileteros asignados para notificaciones. Diseñada para correr en Edge Function';
