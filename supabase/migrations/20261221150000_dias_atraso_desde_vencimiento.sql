-- =============================================================================
-- #82: dias_atraso de get_tareas_atrasadas() = días pasados desde que la tarea venció
-- =============================================================================
-- Decisión de Cristian (21/12/2026), «Días atraso»: «Días desde que venció».
--
-- Antes, `dias_atraso` eran los días desde la última ejecución: una semanal hecha hace 8 días figuraba con 8 días
-- de atraso (en realidad venció hace 1) y las reglas de escalamiento (1-2, 3-6, 7+) escalaban demasiado pronto.
--
-- Ahora una tarea vence el día `ultima_ejecucion + período` y
--   dias_atraso = hoy − (ultima_ejecucion::date + período)
-- Una diaria vence el día siguiente a su última ejecución (hecha ayer → 0, anteayer → 1); semanal = 7 días,
-- cada_x_dias = intervalo días, cada_x_semanas = intervalo × 7, bisemanal (deprecado) = intervalo × 14,
-- mensual = 1 mes y cada_x_meses = intervalo meses.
--
-- Una tarea está atrasada (se lista) cuando dias_atraso >= 1, o sea, cuando ya pasó el día en que vencía; con 0
-- días vence hoy y todavía no se avisa. Nunca hecha (ultima_ejecucion nula): se lista con 999, como antes.
-- Qué tareas se listan no cambia salvo la diaria hecha ayer, que dejó de listarse (0 días de atraso: no tenía
-- regla de escalamiento que le aplicara, la primera regla arranca en 1).
--
-- Los días de la semana y del mes de la tarea (dias_semana, dia_del_mes) no entran: no se eligió la opción de
-- días fijos.
--
-- CREATE OR REPLACE conserva los permisos (solo service_role). `SET search_path = ''` va en la definición
-- porque CREATE OR REPLACE reemplaza los SET de la función; todos los nombres están calificados.
-- =============================================================================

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
  WITH vencimientos AS (
    -- Paso 1: cuándo vence cada tarea, usando solo task_notification_config (campos de frecuencia duplicados
    -- por trigger). `vence_el` es el día en que cumple su período; NULL si nunca se hizo.
    SELECT
      tnc.tarea_piscina_id,
      tnc.tipo_frecuencia,
      tnc.ultima_ejecucion,
      tnc.enabled AS notificacion_enabled,
      tnc.reglas AS notificacion_reglas,
      CASE
        WHEN tnc.ultima_ejecucion IS NULL THEN NULL
        WHEN tnc.tipo_frecuencia = 'diaria' THEN tnc.ultima_ejecucion::date + 1
        WHEN tnc.tipo_frecuencia = 'cada_x_dias' THEN tnc.ultima_ejecucion::date + COALESCE(tnc.intervalo, 1)
        WHEN tnc.tipo_frecuencia = 'semanal' THEN tnc.ultima_ejecucion::date + 7
        WHEN tnc.tipo_frecuencia = 'cada_x_semanas' THEN tnc.ultima_ejecucion::date + COALESCE(tnc.intervalo, 1) * 7
        -- Deprecado: equivale a cada_x_semanas con intervalo = 2.
        WHEN tnc.tipo_frecuencia = 'bisemanal' THEN tnc.ultima_ejecucion::date + COALESCE(tnc.intervalo, 1) * 14
        WHEN tnc.tipo_frecuencia = 'mensual' THEN (tnc.ultima_ejecucion::date + INTERVAL '1 month')::date
        WHEN tnc.tipo_frecuencia = 'cada_x_meses'
          THEN (tnc.ultima_ejecucion::date + COALESCE(tnc.intervalo, 1) * INTERVAL '1 month')::date
      END AS vence_el
    FROM notifications.task_notification_config tnc
    WHERE tnc.enabled = true
      AND tnc.tipo_frecuencia IN
        ('diaria', 'cada_x_dias', 'semanal', 'cada_x_semanas', 'bisemanal', 'mensual', 'cada_x_meses')
  ),
  atrasadas AS (
    -- Paso 2: días pasados desde el vencimiento (999 si nunca se hizo); solo las que ya vencieron antes de hoy.
    SELECT
      v.tarea_piscina_id,
      v.tipo_frecuencia,
      v.ultima_ejecucion,
      v.notificacion_enabled,
      v.notificacion_reglas,
      CASE
        WHEN v.ultima_ejecucion IS NULL THEN 999
        ELSE (CURRENT_DATE - v.vence_el)::int
      END AS dias_atraso
    FROM vencimientos v
    WHERE v.ultima_ejecucion IS NULL OR v.vence_el < CURRENT_DATE
  )
  -- Paso 3: solo para las atrasadas, joins para nombres y destinatarios.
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
  WHERE tp.activo = true
    AND t.activo = true
    AND p.activo = true
    AND array_length(worker.get_users_by_role_for_cuenta(c.id, 'piletero'), 1) > 0
  ORDER BY a.dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '';

-- Mismos permisos que antes (idempotente): solo el servidor.
REVOKE EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() TO service_role;

COMMENT ON FUNCTION pileteria.get_tareas_atrasadas() IS
'Tareas atrasadas, evaluadas solo con notifications.task_notification_config. Frecuencias: diaria, cada_x_dias,
semanal, cada_x_semanas, mensual, cada_x_meses y bisemanal (= cada_x_semanas con intervalo 2). Una tarea vence el
día ultima_ejecucion + período y dias_atraso = días pasados desde ese vencimiento (se lista desde 1; 999 si nunca
se hizo). Cada regla de notificacion_reglas lleva su propio repetir_cada_horas (null = avisar una sola vez); el
Edge Function check-overdue-tasks lo aplica.';
