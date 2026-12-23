-- =============================================================================
-- #100: los días de atraso de las tareas se cuentan en hora de Argentina
-- =============================================================================
-- Decisión de Cristian (22/12/2026): «Hora de Argentina». El día de `ultima_ejecucion` y el «hoy» se toman en
-- America/Argentina/Buenos_Aires (UTC-3, sin horario de verano), no en la zona de la sesión (UTC en Supabase): así una
-- tarea hecha entre las 21:00 y las 24:00 cuenta como hecha ese día, y el aviso dice lo mismo que la web y la app
-- (lib-core#17). La regla de días no cambia. `tarea_vencida` no se toca: recibe «hoy» y usa `tarea_vence_el`.
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.tarea_vence_el(
  p_tipo_frecuencia TEXT,
  p_intervalo INTEGER,
  p_ultima_ejecucion TIMESTAMPTZ
) RETURNS DATE
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN u.dia IS NULL THEN NULL
    WHEN p_tipo_frecuencia = 'diaria' THEN u.dia + 1
    WHEN p_tipo_frecuencia = 'cada_x_dias' THEN u.dia + COALESCE(p_intervalo, 1)
    WHEN p_tipo_frecuencia = 'semanal' THEN u.dia + 7
    WHEN p_tipo_frecuencia = 'cada_x_semanas' THEN u.dia + COALESCE(p_intervalo, 1) * 7
    -- Deprecado: equivale a cada_x_semanas con intervalo = 2.
    WHEN p_tipo_frecuencia = 'bisemanal' THEN u.dia + COALESCE(p_intervalo, 1) * 14
    WHEN p_tipo_frecuencia = 'mensual' THEN (u.dia + INTERVAL '1 month')::date
    WHEN p_tipo_frecuencia = 'cada_x_meses' THEN (u.dia + COALESCE(p_intervalo, 1) * INTERVAL '1 month')::date
  END
  FROM (SELECT (p_ultima_ejecucion AT TIME ZONE 'America/Argentina/Buenos_Aires')::date AS dia) u
$$;

COMMENT ON FUNCTION pileteria.tarea_vence_el(TEXT, INTEGER, TIMESTAMPTZ) IS
'Día en que vence una tarea: día de la última ejecución en hora de Argentina + período según la frecuencia. NULL si nunca
se hizo o no tiene frecuencia reconocida. Par de TaskSchedule.dueDate de lib-core.';

-- get_tareas_atrasadas(): igual que en 20261222100000, salvo que «hoy» es el día de Argentina. CREATE OR REPLACE
-- conserva los permisos (solo service_role) y se repite `SET search_path = ''` porque reemplaza los SET.
CREATE OR REPLACE FUNCTION pileteria.get_tareas_atrasadas()
RETURNS TABLE (
  tarea_piscina_id BIGINT,
  piscina_id BIGINT,
  piscina_nombre TEXT,
  cuenta_id UUID,
  cuenta_nombre TEXT,
  tarea_id BIGINT,
  tarea_nombre TEXT,
  tipo_frecuencia TEXT,
  obligatorio BOOLEAN,
  ultima_ejecucion TIMESTAMPTZ,
  dias_atraso INTEGER,
  prioridad SMALLINT,
  notificacion_enabled BOOLEAN,
  notificacion_reglas JSONB,
  piletero_ids UUID[],
  supervisor_ids UUID[],
  admin_ids UUID[]
) AS $$
BEGIN
  RETURN QUERY
  WITH atrasadas AS (
    -- Paso 1: días de atraso de cada tarea según la única regla, pileteria.tarea_vencida (NULL = no está atrasada).
    -- Usa solo task_notification_config (campos de frecuencia duplicados por trigger).
    SELECT
      tnc.tarea_piscina_id,
      tnc.tipo_frecuencia,
      tnc.ultima_ejecucion,
      tnc.enabled AS notificacion_enabled,
      tnc.reglas AS notificacion_reglas,
      pileteria.tarea_vencida(tnc.tipo_frecuencia, tnc.intervalo, tnc.ultima_ejecucion,
        (now() AT TIME ZONE 'America/Argentina/Buenos_Aires')::date) AS dias_atraso
    FROM notifications.task_notification_config tnc
    WHERE tnc.enabled = true
  )
  -- Paso 2: solo para las atrasadas, joins para nombres y destinatarios.
  SELECT
    a.tarea_piscina_id,
    p.id AS piscina_id,
    p.nombre AS piscina_nombre,
    c.id AS cuenta_id,
    c.nombre AS cuenta_nombre,
    t.id AS tarea_id,
    t.nombre AS tarea_nombre,
    a.tipo_frecuencia,
    tp.obligatorio,
    a.ultima_ejecucion,
    a.dias_atraso,
    tp.prioridad,
    a.notificacion_enabled,
    a.notificacion_reglas,
    worker.get_users_by_role_for_cuenta(c.id, 'piletero') AS piletero_ids,
    worker.get_users_by_role_for_cuenta(c.id, 'supervisor_pileteria') AS supervisor_ids,
    worker.get_admins() AS admin_ids
  FROM atrasadas a
  JOIN pileteria.tareas_piscina tp ON tp.id = a.tarea_piscina_id
  JOIN pileteria.tareas t ON t.id = tp.tarea_id
  JOIN pileteria.piscinas p ON p.id = tp.piscina_id
  JOIN clients.cuentas c ON c.id = p.cuenta_id
  WHERE a.dias_atraso IS NOT NULL
    AND tp.activo = true
    AND t.activo = true
    AND p.activo = true
    AND array_length(worker.get_users_by_role_for_cuenta(c.id, 'piletero'), 1) > 0
  ORDER BY a.dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '';

-- Mismos permisos que antes (idempotente): solo el servidor.
REVOKE EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() TO service_role;
