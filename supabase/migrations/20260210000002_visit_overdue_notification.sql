-- Template de notificación para visitas prolongadas (>6h sin checkout).
INSERT INTO notifications.templates (code, title_template, body_template, default_priority, default_channels, category, description, variables)
VALUES (
  'visit_overdue',
  '¿Sigues en {{client_name}}?',
  'Llevas más de {{hours}} horas sin registrar salida. Haz click para marcar la salida.',
  'normal',
  '{inapp,push}',
  'visitas',
  'Recordatorio cuando un piletero lleva más de 6h con visita activa sin checkout',
  '{"client_name": "Nombre del hotel/cuenta", "hours": "Horas transcurridas"}'
);

-- ============================================================================
-- FUNCIÓN SQL: obtener visitas activas prolongadas (>6h sin salida)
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
  SELECT
    e.visita_id,
    e.piletero_id,
    e.cuenta_id,
    c.nombre        AS cuenta_nombre,
    e."timestamp"   AS entrada_ts,
    EXTRACT(EPOCH FROM (now() - e."timestamp"))::int / 3600 AS horas_activa
  FROM pileteria.ingresos e
  LEFT JOIN pileteria.ingresos s
    ON s.visita_id = e.visita_id
   AND s.tipo = 'salida'
  JOIN clients.cuentas c
    ON c.id = e.cuenta_id
  WHERE e.tipo = 'entrada'
    AND s.id IS NULL                                    -- sin salida
    AND e."timestamp" < now() - make_interval(hours => p_horas_minimo)
    AND e."timestamp" > now() - interval '48 hours'     -- no más viejas de 48h
  ORDER BY e."timestamp" ASC;
$$;

-- Permisos
GRANT EXECUTE ON FUNCTION pileteria.get_visitas_prolongadas(INT) TO service_role;
