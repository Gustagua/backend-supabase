-- =============================================================================
-- MIGRACIÓN CONSOLIDADA: Sistema de notificaciones completo
-- =============================================================================
-- Combina:
--   - Cron job para verificar tareas atrasadas
--   - Configuración de notificaciones por tarea (tabla dedicada)
--   - Campos de inbox (dismissed_at, índices)
--
-- NOTA: La configuración de notificaciones se almacena en notifications schema,
-- NO en pileteria.tareas_piscina, para mantener separación de concerns.
-- =============================================================================

-- ============================================================================
-- PARTE 1: CRON JOB PARA TAREAS ATRASADAS
-- ============================================================================

-- Habilitar extensión pg_cron
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- Permisos al schema cron
GRANT USAGE ON SCHEMA cron TO postgres;

-- Función para invocar Edge Function
CREATE OR REPLACE FUNCTION notifications.invoke_check_overdue_tasks()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
BEGIN
  -- Obtener configuración (usar vault o env vars en producción)
  v_url := current_setting('app.settings.supabase_url', true);
  v_service_role_key := current_setting('app.settings.service_role_key', true);
  
  -- Defaults locales
  IF v_url IS NULL OR v_url = '' THEN
    v_url := 'http://localhost:54321';
  END IF;
  
  RAISE NOTICE 'Invocando check-overdue-tasks en %', v_url;
  
  -- Llamar a la Edge Function usando pg_net
  PERFORM net.http_post(
    url := v_url || '/functions/v1/check-overdue-tasks',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || COALESCE(v_service_role_key, 'local-dev-key'),
      'Content-Type', 'application/json'
    ),
    body := '{}'::jsonb
  );
  
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Error invocando check-overdue-tasks: %', SQLERRM;
END;
$$;

COMMENT ON FUNCTION notifications.invoke_check_overdue_tasks() IS 
'Invoca la Edge Function check-overdue-tasks via HTTP.
Configurar app.settings.supabase_url y app.settings.service_role_key para producción.';

-- Programar cron (cada 3 horas)
SELECT cron.unschedule('check-overdue-tasks')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-tasks');

SELECT cron.schedule(
  'check-overdue-tasks',
  '0 */3 * * *',  -- 0:00, 3:00, 6:00, 9:00, 12:00, 15:00, 18:00, 21:00
  $$SELECT notifications.invoke_check_overdue_tasks()$$
);

-- ============================================================================
-- PARTE 2: CONFIGURACIÓN DE NOTIFICACIONES POR TAREA
-- ============================================================================
-- Tabla dedicada en notifications schema (NO en pileteria.tareas_piscina)

CREATE TABLE notifications.task_notification_config (
  id SERIAL PRIMARY KEY,
  tarea_piscina_id BIGINT NOT NULL UNIQUE,
  enabled BOOLEAN NOT NULL DEFAULT true,
  
  -- Reglas de escalamiento como JSONB
  -- [{ dias_atraso_min, dias_atraso_max, destinatarios[], canales[] }]
  reglas JSONB NOT NULL DEFAULT '[
    {"dias_atraso_min": 1, "dias_atraso_max": 2, "destinatarios": ["piletero"], "canales": ["inapp"]},
    {"dias_atraso_min": 3, "dias_atraso_max": 6, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
    {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
  ]'::jsonb,
  
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  -- FK diferida para evitar dependencias circulares en migraciones
  CONSTRAINT fk_task_notification_config_tarea_piscina
    FOREIGN KEY (tarea_piscina_id) 
    REFERENCES pileteria.tareas_piscina(id) 
    ON DELETE CASCADE
);

CREATE INDEX idx_task_notification_config_tarea 
  ON notifications.task_notification_config(tarea_piscina_id);

CREATE INDEX idx_task_notification_config_enabled 
  ON notifications.task_notification_config(tarea_piscina_id) 
  WHERE enabled = true;

COMMENT ON TABLE notifications.task_notification_config IS 
'Configuración de notificaciones por tarea_piscina. Define reglas de escalamiento según días de atraso.';

COMMENT ON COLUMN notifications.task_notification_config.reglas IS 
'Array de reglas de escalamiento. Cada regla: 
{ dias_atraso_min, dias_atraso_max (null=infinito), destinatarios[], canales[] }.
Destinatarios: piletero, supervisor, admin. Canales: inapp, whatsapp, email, push, sms.';

-- RLS para task_notification_config
ALTER TABLE notifications.task_notification_config ENABLE ROW LEVEL SECURITY;

-- Service role puede todo
CREATE POLICY "Service role manages task_notification_config"
  ON notifications.task_notification_config FOR ALL
  USING (auth.role() = 'service_role');

-- Workers pueden ver configuraciones de cuentas asignadas
CREATE POLICY "Workers see assigned task configs"
  ON notifications.task_notification_config FOR SELECT
  USING (
    tarea_piscina_id IN (
      SELECT tp.id 
      FROM pileteria.tareas_piscina tp
      JOIN pileteria.piscinas p ON p.id = tp.piscina_id
      JOIN worker.user_cuentas uc ON uc.cuenta_id = p.cuenta_id
      WHERE uc.user_id = auth.uid()
    )
  );

-- Grants
GRANT SELECT ON notifications.task_notification_config TO authenticated;
GRANT ALL ON notifications.task_notification_config TO service_role;
GRANT USAGE, SELECT ON SEQUENCE notifications.task_notification_config_id_seq TO service_role;

-- ============================================================================
-- PARTE 3: FUNCIONES AUXILIARES PARA DESTINATARIOS
-- ============================================================================

-- Obtener usuarios por rol asignados a una cuenta
CREATE OR REPLACE FUNCTION worker.get_users_by_role_for_cuenta(
  p_cuenta_id UUID,
  p_role_codigo TEXT
)
RETURNS UUID[]
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_user_ids UUID[];
BEGIN
  SELECT ARRAY_AGG(uc.user_id)
  INTO v_user_ids
  FROM worker.user_cuentas uc
  JOIN worker.user_roles ur ON ur.user_id = uc.user_id
  JOIN worker.roles r ON r.id = ur.role_id
  WHERE uc.cuenta_id = p_cuenta_id
    AND r.codigo = p_role_codigo
    AND r.activo = true;
  
  RETURN COALESCE(v_user_ids, '{}');
END;
$$;

COMMENT ON FUNCTION worker.get_users_by_role_for_cuenta(UUID, TEXT) IS
'Retorna array de user_ids con un rol específico asignados a una cuenta.
Ejemplo: get_users_by_role_for_cuenta(cuenta_id, ''supervisor_pileteria'')';

-- Obtener administradores del sistema
CREATE OR REPLACE FUNCTION worker.get_admins()
RETURNS UUID[]
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_user_ids UUID[];
BEGIN
  SELECT ARRAY_AGG(ur.user_id)
  INTO v_user_ids
  FROM worker.user_roles ur
  JOIN worker.roles r ON r.id = ur.role_id
  JOIN worker.profiles p ON p.id = ur.user_id
  WHERE r.codigo = 'admin'
    AND r.activo = true
    AND p.activo = true;
  
  RETURN COALESCE(v_user_ids, '{}');
END;
$$;

COMMENT ON FUNCTION worker.get_admins() IS
'Retorna array de user_ids con rol admin activo.';

-- Grants para funciones
GRANT EXECUTE ON FUNCTION worker.get_users_by_role_for_cuenta(UUID, TEXT) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION worker.get_admins() TO authenticated, service_role;

-- ============================================================================
-- PARTE 4: ACTUALIZAR get_tareas_atrasadas() CON CONFIG DE NOTIFICACIONES
-- ============================================================================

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
  tipo_frecuencia pileteria.tipo_frecuencia,
  obligatorio BOOLEAN,
  ultima_ejecucion TIMESTAMPTZ,
  dias_atraso INTEGER,
  prioridad SMALLINT,
  -- Config desde tabla dedicada
  notificacion_enabled BOOLEAN,
  notificacion_reglas JSONB,
  -- Destinatarios pre-calculados
  piletero_ids UUID[],
  supervisor_ids UUID[],
  admin_ids UUID[]
) AS $$
BEGIN
  RETURN QUERY
  SELECT 
    tp.id AS tarea_piscina_id,
    p.id AS piscina_id,
    p.nombre AS piscina_nombre,
    c.id AS cuenta_id,
    c.nombre AS cuenta_nombre,
    t.id AS tarea_id,
    t.nombre AS tarea_nombre,
    tp.tipo_frecuencia,
    tp.obligatorio,
    tp.ultima_ejecucion,
    CASE
      WHEN tp.ultima_ejecucion IS NULL THEN 999
      ELSE (CURRENT_DATE - tp.ultima_ejecucion::date)::int
    END AS dias_atraso,
    tp.prioridad,
    -- Config desde tabla notifications.task_notification_config
    COALESCE(tnc.enabled, true) AS notificacion_enabled,
    COALESCE(tnc.reglas, '[
      {"dias_atraso_min": 1, "dias_atraso_max": 2, "destinatarios": ["piletero"], "canales": ["inapp"]},
      {"dias_atraso_min": 3, "dias_atraso_max": 6, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
      {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
    ]'::jsonb) AS notificacion_reglas,
    -- Destinatarios pre-calculados
    worker.get_users_by_role_for_cuenta(c.id, 'piletero') AS piletero_ids,
    worker.get_users_by_role_for_cuenta(c.id, 'supervisor_pileteria') AS supervisor_ids,
    worker.get_admins() AS admin_ids
  FROM pileteria.tareas_piscina tp
  JOIN pileteria.tareas t ON t.id = tp.tarea_id
  JOIN pileteria.piscinas p ON p.id = tp.piscina_id
  JOIN clients.cuentas c ON c.id = p.cuenta_id
  LEFT JOIN notifications.task_notification_config tnc ON tnc.tarea_piscina_id = tp.id
  WHERE tp.activo = true 
    AND t.activo = true
    AND p.activo = true
    AND tp.tipo_frecuencia IS NOT NULL
    -- Solo si notificaciones están habilitadas (default: true)
    AND COALESCE(tnc.enabled, true) = true
    -- Solo si hay al menos un piletero asignado
    AND array_length(worker.get_users_by_role_for_cuenta(c.id, 'piletero'), 1) > 0
    AND (
      -- Diaria y no se hizo hoy
      (tp.tipo_frecuencia = 'diaria' 
        AND (tp.ultima_ejecucion IS NULL OR tp.ultima_ejecucion::date < CURRENT_DATE))
      OR
      -- Semanal: más de (intervalo * 7) días desde última ejecución
      (tp.tipo_frecuencia = 'semanal'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (COALESCE(tp.intervalo, 1) * 7 || ' days')::interval))
      OR
      -- Bisemanal: más de (intervalo * 14) días
      (tp.tipo_frecuencia = 'bisemanal'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (COALESCE(tp.intervalo, 1) * 14 || ' days')::interval))
      OR
      -- Mensual: más de (intervalo) meses
      (tp.tipo_frecuencia = 'mensual'
        AND (tp.ultima_ejecucion IS NULL 
          OR tp.ultima_ejecucion < CURRENT_DATE - (COALESCE(tp.intervalo, 1) || ' months')::interval))
    )
  ORDER BY dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION pileteria.get_tareas_atrasadas() IS 
'Retorna tareas atrasadas con configuración de notificaciones desde notifications.task_notification_config.
Incluye piletero_ids, supervisor_ids y admin_ids para escalamiento.
Si no existe config específica, usa defaults.';

-- ============================================================================
-- PARTE 5: CAMPOS DE INBOX PARA NOTIFICACIONES
-- ============================================================================

-- Campo dismissed_at (soft delete para inbox)
ALTER TABLE notifications.notifications
  ADD COLUMN IF NOT EXISTS dismissed_at TIMESTAMPTZ;

COMMENT ON COLUMN notifications.notifications.dismissed_at IS 
'Timestamp cuando el usuario descartó la notificación del inbox. Soft delete para auditoría.';

-- Índice para queries del inbox (inapp no descartadas)
CREATE INDEX IF NOT EXISTS idx_notifications_inbox 
ON notifications.notifications (recipient_id, created_at DESC)
WHERE dismissed_at IS NULL AND 'inapp' = ANY(channels);

-- Índice para conteo de no leídas (badges)
CREATE INDEX IF NOT EXISTS idx_notifications_unread 
ON notifications.notifications (recipient_id)
WHERE read_at IS NULL AND dismissed_at IS NULL AND 'inapp' = ANY(channels);

-- ============================================================================
-- PARTE 6: RLS MEJORADAS PARA NOTIFICACIONES
-- ============================================================================

-- Eliminar políticas existentes para recrearlas
DROP POLICY IF EXISTS "Users see own notifications" ON notifications.notifications;
DROP POLICY IF EXISTS "Service role manages notifications" ON notifications.notifications;

-- SELECT: usuarios ven solo sus notificaciones
CREATE POLICY "Users see own notifications"
ON notifications.notifications FOR SELECT
USING (recipient_id = auth.uid());

-- UPDATE: usuarios pueden actualizar sus notificaciones (read_at, dismissed_at)
DROP POLICY IF EXISTS "Users update own notifications" ON notifications.notifications;
CREATE POLICY "Users update own notifications"
ON notifications.notifications FOR UPDATE
USING (recipient_id = auth.uid())
WITH CHECK (recipient_id = auth.uid());

-- INSERT: solo service role
DROP POLICY IF EXISTS "Service role inserts notifications" ON notifications.notifications;
CREATE POLICY "Service role inserts notifications"
ON notifications.notifications FOR INSERT
WITH CHECK (current_setting('role') = 'service_role');

-- DELETE: solo service role
DROP POLICY IF EXISTS "Service role deletes notifications" ON notifications.notifications;
CREATE POLICY "Service role deletes notifications"
ON notifications.notifications FOR DELETE
USING (current_setting('role') = 'service_role');

-- RLS para notification_deliveries
DROP POLICY IF EXISTS "Users see own deliveries" ON notifications.notification_deliveries;
DROP POLICY IF EXISTS "Service role sees deliveries" ON notifications.notification_deliveries;

CREATE POLICY "Users see own deliveries"
ON notifications.notification_deliveries FOR SELECT
USING (
  notification_id IN (
    SELECT id FROM notifications.notifications WHERE recipient_id = auth.uid()
  )
);

CREATE POLICY "Service role manages deliveries"
ON notifications.notification_deliveries FOR ALL
USING (current_setting('role') = 'service_role');

-- ============================================================================
-- PARTE 7: FUNCIÓN DE LIMPIEZA DE NOTIFICACIONES ANTIGUAS
-- ============================================================================

CREATE OR REPLACE FUNCTION notifications.cleanup_old_notifications(
  p_days_old INTEGER DEFAULT 90,
  p_dismissed_days INTEGER DEFAULT 30
)
RETURNS INTEGER AS $$
DECLARE
  v_deleted INTEGER := 0;
  v_temp INTEGER;
BEGIN
  -- Eliminar notificaciones descartadas hace más de X días
  DELETE FROM notifications.notifications
  WHERE dismissed_at IS NOT NULL 
    AND dismissed_at < NOW() - (p_dismissed_days || ' days')::INTERVAL;
  
  GET DIAGNOSTICS v_temp = ROW_COUNT;
  v_deleted := v_temp;
  
  -- Eliminar notificaciones muy antiguas (incluso no descartadas)
  DELETE FROM notifications.notifications
  WHERE created_at < NOW() - (p_days_old || ' days')::INTERVAL
    AND status IN ('sent', 'delivered', 'failed');
  
  GET DIAGNOSTICS v_temp = ROW_COUNT;
  v_deleted := v_deleted + v_temp;
  
  RETURN v_deleted;
END;
$$ LANGUAGE plpgsql;

COMMENT ON FUNCTION notifications.cleanup_old_notifications(INTEGER, INTEGER) IS
'Limpia notificaciones antiguas. Params: días para normales (default 90), días para descartadas (default 30).';

GRANT EXECUTE ON FUNCTION notifications.cleanup_old_notifications(INTEGER, INTEGER) TO service_role;

-- ============================================================================
-- PARTE 8: INSERTAR CONFIGS DEFAULT PARA TAREAS EXISTENTES
-- ============================================================================
-- Esto crea configuraciones iniciales para las tareas_piscina existentes.
-- Si no hay datos en la tabla, este INSERT no hace nada.

-- Tareas diarias: escalar rápido
INSERT INTO notifications.task_notification_config (tarea_piscina_id, enabled, reglas)
SELECT tp.id, true, '[
  {"dias_atraso_min": 1, "dias_atraso_max": 1, "destinatarios": ["piletero"], "canales": ["inapp"]},
  {"dias_atraso_min": 2, "dias_atraso_max": 3, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
  {"dias_atraso_min": 4, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
]'::jsonb
FROM pileteria.tareas_piscina tp
WHERE tp.tipo_frecuencia = 'diaria'
ON CONFLICT (tarea_piscina_id) DO NOTHING;

-- Tareas semanales: más margen
INSERT INTO notifications.task_notification_config (tarea_piscina_id, enabled, reglas)
SELECT tp.id, true, '[
  {"dias_atraso_min": 1, "dias_atraso_max": 3, "destinatarios": ["piletero"], "canales": ["inapp"]},
  {"dias_atraso_min": 4, "dias_atraso_max": 7, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
  {"dias_atraso_min": 8, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
]'::jsonb
FROM pileteria.tareas_piscina tp
WHERE tp.tipo_frecuencia = 'semanal'
ON CONFLICT (tarea_piscina_id) DO NOTHING;

-- Tareas mensuales/bisemanales: aún más margen
INSERT INTO notifications.task_notification_config (tarea_piscina_id, enabled, reglas)
SELECT tp.id, true, '[
  {"dias_atraso_min": 1, "dias_atraso_max": 7, "destinatarios": ["piletero"], "canales": ["inapp"]},
  {"dias_atraso_min": 8, "dias_atraso_max": 14, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
  {"dias_atraso_min": 15, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
]'::jsonb
FROM pileteria.tareas_piscina tp
WHERE tp.tipo_frecuencia IN ('bisemanal', 'mensual')
ON CONFLICT (tarea_piscina_id) DO NOTHING;

-- ============================================================================
-- COMENTARIOS FINALES
-- ============================================================================

COMMENT ON SCHEMA notifications IS 
'Sistema de notificaciones multicanal. Incluye:
- notifications: cola central de notificaciones
- notification_deliveries: tracking de entrega por canal
- user_preferences: preferencias por usuario
- templates: templates de mensajes
- task_notification_config: configuración de escalamiento por tarea';

