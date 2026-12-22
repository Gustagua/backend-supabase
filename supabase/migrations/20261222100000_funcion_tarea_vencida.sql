-- =============================================================================
-- #68: pileteria.tarea_vencida(...) = única regla SQL de «atrasada»; la usa get_tareas_atrasadas()
-- =============================================================================
-- Par en SQL de `TaskSchedule` de lib-core (lib-core#3, G-22): los mismos casos dan lo mismo en las dos capas
-- (tabla de casos en supabase/tests/9h_tarea_vencida.sql, copia de la de lib-core). La regla es la de la Decisión de
-- Cristian (21/12/2026, #82) y no cambia: una tarea vence el día `ultima_ejecucion + período` y figura como atrasada
-- desde 1 día de atraso; nunca hecha = 999.
--
--   pileteria.tarea_vence_el(tipo, intervalo, ultima)       -> fecha de vencimiento (NULL: sin frecuencia o nunca hecha)
--   pileteria.tarea_vencida(tipo, intervalo, ultima, hoy)   -> días de atraso (>= 1), 999 nunca hecha, NULL no atrasada
--
-- Son funciones puras (no leen tablas), SECURITY INVOKER, `SET search_path = ''` y solo para service_role (las llama
-- `get_tareas_atrasadas()` y quien más programe un cron del servidor). El día de `ultima_ejecucion` se toma en la zona
-- horaria de la sesión (UTC en Supabase), como antes: en qué zona se cuenta el día es una decisión pendiente de
-- Cristian (ver PR de lib-core#3). `hoy` es un parámetro (no CURRENT_DATE) para poder probar cualquier fecha.
-- `get_tareas_atrasadas()` no cambia de firma ni de resultado: solo deja de repetir la lógica de frecuencia.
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
    WHEN p_ultima_ejecucion IS NULL THEN NULL
    WHEN p_tipo_frecuencia = 'diaria' THEN p_ultima_ejecucion::date + 1
    WHEN p_tipo_frecuencia = 'cada_x_dias' THEN p_ultima_ejecucion::date + COALESCE(p_intervalo, 1)
    WHEN p_tipo_frecuencia = 'semanal' THEN p_ultima_ejecucion::date + 7
    WHEN p_tipo_frecuencia = 'cada_x_semanas' THEN p_ultima_ejecucion::date + COALESCE(p_intervalo, 1) * 7
    -- Deprecado: equivale a cada_x_semanas con intervalo = 2.
    WHEN p_tipo_frecuencia = 'bisemanal' THEN p_ultima_ejecucion::date + COALESCE(p_intervalo, 1) * 14
    WHEN p_tipo_frecuencia = 'mensual' THEN (p_ultima_ejecucion::date + INTERVAL '1 month')::date
    WHEN p_tipo_frecuencia = 'cada_x_meses'
      THEN (p_ultima_ejecucion::date + COALESCE(p_intervalo, 1) * INTERVAL '1 month')::date
  END
$$;

CREATE OR REPLACE FUNCTION pileteria.tarea_vencida(
  p_tipo_frecuencia TEXT,
  p_intervalo INTEGER,
  p_ultima_ejecucion TIMESTAMPTZ,
  p_hoy DATE
) RETURNS INTEGER
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT CASE
    -- Sin frecuencia (opcional) o tipo desconocido: nunca está atrasada.
    WHEN p_tipo_frecuencia IS NULL OR p_tipo_frecuencia NOT IN
      ('diaria', 'cada_x_dias', 'semanal', 'cada_x_semanas', 'bisemanal', 'mensual', 'cada_x_meses') THEN NULL
    -- Nunca hecha: atrasada, sin vencimiento del cual contar días.
    WHEN p_ultima_ejecucion IS NULL THEN 999
    -- Ya pasó el día en que vencía (con 0 días vence hoy y todavía no está atrasada).
    WHEN pileteria.tarea_vence_el(p_tipo_frecuencia, p_intervalo, p_ultima_ejecucion) < p_hoy
      THEN p_hoy - pileteria.tarea_vence_el(p_tipo_frecuencia, p_intervalo, p_ultima_ejecucion)
    ELSE NULL
  END
$$;

REVOKE EXECUTE ON FUNCTION pileteria.tarea_vence_el(TEXT, INTEGER, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.tarea_vence_el(TEXT, INTEGER, TIMESTAMPTZ) TO service_role;
REVOKE EXECUTE ON FUNCTION pileteria.tarea_vencida(TEXT, INTEGER, TIMESTAMPTZ, DATE) FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.tarea_vencida(TEXT, INTEGER, TIMESTAMPTZ, DATE) TO service_role;

COMMENT ON FUNCTION pileteria.tarea_vence_el(TEXT, INTEGER, TIMESTAMPTZ) IS
'Día en que vence una tarea: última ejecución (por fecha) + período según la frecuencia. NULL si nunca se hizo o no tiene
frecuencia reconocida. Par de TaskSchedule.dueDate de lib-core.';
COMMENT ON FUNCTION pileteria.tarea_vencida(TEXT, INTEGER, TIMESTAMPTZ, DATE) IS
'Única regla SQL de «atrasada» (par de TaskSchedule.overdueOn de lib-core): días de atraso el día p_hoy (>= 1), 999 si
nunca se hizo, NULL si no está atrasada o no tiene frecuencia. Con 0 días la tarea vence hoy y todavía no figura.';

-- get_tareas_atrasadas(): misma firma y mismo resultado, ahora sin lógica de frecuencia propia. CREATE OR REPLACE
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
      pileteria.tarea_vencida(tnc.tipo_frecuencia, tnc.intervalo, tnc.ultima_ejecucion, CURRENT_DATE) AS dias_atraso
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
