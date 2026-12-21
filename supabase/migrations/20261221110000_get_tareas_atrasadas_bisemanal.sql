-- =============================================================================
-- #51: get_tareas_atrasadas() trata `bisemanal` como cada_x_semanas con intervalo = 2
-- =============================================================================
-- Diseño (docs-organizacion: docs/backend/tarea-alert-config.md): `bisemanal` se reemplazó por
-- `cada_x_semanas` con intervalo = 2. Un enum de Postgres no puede perder un valor, así que `bisemanal` sigue
-- existiendo y un cliente viejo todavía puede guardarlo; la migración 20260205200001 convirtió solo las
-- filas que había (intervalo * 2). Pero get_tareas_atrasadas() lo evaluaba junto con cada_x_semanas
-- como `intervalo * 7` días: una tarea bisemanal con intervalo 1 se marcaba atrasada a los 8 días en vez de
-- a los 15, y avisaba (y escalaba) el doble de rápido.
--
-- Acá se separa: `bisemanal` = `intervalo * 2` semanas (igual que la conversión de datos de la migración
-- anterior). Todo lo demás queda igual: mismas columnas, mismas reglas para diaria, cada_x_dias, semanal,
-- cada_x_semanas, mensual y cada_x_meses, y `dias_atraso` sigue siendo los días desde la última ejecución.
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
  WITH atrasadas AS (
    -- Paso 1: evaluar el atraso usando solo task_notification_config (campos de frecuencia duplicados por trigger).
    SELECT
      tnc.tarea_piscina_id,
      tnc.tipo_frecuencia,
      tnc.ultima_ejecucion,
      tnc.intervalo,
      tnc.dias_semana,
      tnc.dia_del_mes,
      tnc.enabled AS notificacion_enabled,
      tnc.reglas AS notificacion_reglas,
      CASE
        WHEN tnc.ultima_ejecucion IS NULL THEN 999
        ELSE (CURRENT_DATE - tnc.ultima_ejecucion::date)::int
      END AS dias_atraso
    FROM notifications.task_notification_config tnc
    WHERE tnc.enabled = true
      AND tnc.tipo_frecuencia IS NOT NULL
      AND (
        (tnc.tipo_frecuencia = 'diaria'
          AND (tnc.ultima_ejecucion IS NULL OR tnc.ultima_ejecucion::date < CURRENT_DATE))
        OR
        (tnc.tipo_frecuencia = 'cada_x_dias'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) || ' days')::interval))
        OR
        (tnc.tipo_frecuencia = 'semanal'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - '7 days'::interval))
        OR
        (tnc.tipo_frecuencia = 'cada_x_semanas'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) * 7 || ' days')::interval))
        OR
        -- Deprecado: equivale a cada_x_semanas con intervalo = 2.
        (tnc.tipo_frecuencia = 'bisemanal'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) * 14 || ' days')::interval))
        OR
        (tnc.tipo_frecuencia = 'mensual'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - '1 month'::interval))
        OR
        (tnc.tipo_frecuencia = 'cada_x_meses'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) || ' months')::interval))
      )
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
semanal, cada_x_semanas, mensual, cada_x_meses y bisemanal (= cada_x_semanas con intervalo 2). dias_atraso =
días desde la última ejecución (999 si nunca se hizo). Cada regla de notificacion_reglas lleva su propio
repetir_cada_horas (null = avisar una sola vez); el Edge Function check-overdue-tasks lo aplica.';
