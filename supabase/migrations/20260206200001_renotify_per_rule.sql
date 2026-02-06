-- =============================================================================
-- MIGRACIÓN: Mover repetir_cada_horas al JSONB de reglas (por regla)
-- =============================================================================
-- Antes: repetir_cada_horas era una columna global en task_notification_config
--        y alert_presets. Ahora cada regla de escalamiento tiene su propio
--        repetir_cada_horas (null = notificar solo una vez).
-- =============================================================================

-- =============================================================================
-- PARTE 1: ACTUALIZAR REGLAS EXISTENTES EN task_notification_config
-- =============================================================================
-- Migrar el valor global de repetir_cada_horas a cada regla que no lo tenga.

UPDATE notifications.task_notification_config
SET reglas = (
  SELECT jsonb_agg(
    CASE 
      WHEN r->>'repetir_cada_horas' IS NULL 
      THEN r || jsonb_build_object('repetir_cada_horas', repetir_cada_horas)
      ELSE r
    END
  )
  FROM jsonb_array_elements(reglas) AS r
)
WHERE reglas IS NOT NULL 
  AND jsonb_array_length(reglas) > 0;

-- =============================================================================
-- PARTE 2: ACTUALIZAR REGLAS EXISTENTES EN alert_presets
-- =============================================================================

UPDATE notifications.alert_presets
SET reglas = (
  SELECT jsonb_agg(
    CASE 
      WHEN r->>'repetir_cada_horas' IS NULL 
      THEN r || jsonb_build_object('repetir_cada_horas', repetir_cada_horas)
      ELSE r
    END
  )
  FROM jsonb_array_elements(reglas) AS r
)
WHERE reglas IS NOT NULL 
  AND jsonb_array_length(reglas) > 0;

-- =============================================================================
-- PARTE 3: ELIMINAR COLUMNA LEGACY
-- =============================================================================

ALTER TABLE notifications.task_notification_config
  DROP COLUMN IF EXISTS repetir_cada_horas;

ALTER TABLE notifications.alert_presets
  DROP COLUMN IF EXISTS repetir_cada_horas;

-- =============================================================================
-- PARTE 4: RE-SEED ALERT PRESETS CON repetir_cada_horas POR REGLA
-- =============================================================================
-- Actualizar los presets existentes para que cada regla tenga su propio valor.

UPDATE notifications.alert_presets
SET reglas = '[
  {"dias_atraso_min": 1, "dias_atraso_max": 1, "destinatarios": ["piletero"], "canales": ["inapp", "push"], "repetir_cada_horas": 12},
  {"dias_atraso_min": 2, "dias_atraso_max": 3, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "push", "whatsapp"], "repetir_cada_horas": 12},
  {"dias_atraso_min": 4, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "push", "whatsapp", "email"], "repetir_cada_horas": 6}
]'::jsonb
WHERE nombre = 'Escalamiento rápido';

UPDATE notifications.alert_presets
SET reglas = '[
  {"dias_atraso_min": 1, "dias_atraso_max": 2, "destinatarios": ["piletero"], "canales": ["inapp"], "repetir_cada_horas": 24},
  {"dias_atraso_min": 3, "dias_atraso_max": 6, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"], "repetir_cada_horas": 24},
  {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"], "repetir_cada_horas": 12}
]'::jsonb
WHERE nombre = 'Escalamiento normal';

UPDATE notifications.alert_presets
SET reglas = '[
  {"dias_atraso_min": 1, "dias_atraso_max": null, "destinatarios": ["piletero"], "canales": ["inapp"], "repetir_cada_horas": 48}
]'::jsonb
WHERE nombre = 'Solo inapp';

UPDATE notifications.alert_presets
SET reglas = '[
  {"dias_atraso_min": 3, "dias_atraso_max": 7, "destinatarios": ["piletero"], "canales": ["inapp"], "repetir_cada_horas": 48},
  {"dias_atraso_min": 8, "dias_atraso_max": 14, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"], "repetir_cada_horas": 48},
  {"dias_atraso_min": 15, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"], "repetir_cada_horas": 24}
]'::jsonb
WHERE nombre = 'Escalamiento lento';

-- =============================================================================
-- PARTE 5: ACTUALIZAR get_tareas_atrasadas() SIN repetir_cada_horas
-- =============================================================================
-- La función ya no necesita retornar la columna, el Edge Function lee
-- repetir_cada_horas desde la regla aplicable en el JSONB.

DROP FUNCTION IF EXISTS pileteria.get_tareas_atrasadas();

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
        (tnc.tipo_frecuencia IN ('cada_x_semanas', 'bisemanal')
          AND (tnc.ultima_ejecucion IS NULL 
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) * 7 || ' days')::interval))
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
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas() TO service_role;

COMMENT ON FUNCTION pileteria.get_tareas_atrasadas() IS 
'Retorna tareas atrasadas. Cada regla en notificacion_reglas incluye su propio
repetir_cada_horas (null = notificar solo una vez). El Edge Function lee el
cooldown desde la regla aplicable.';
