-- ============================================================================
-- SISTEMA DE NOTIFICACIONES MULTICANAL
-- ============================================================================
-- Arquitectura:
--   1. notifications: Cola central de notificaciones
--   2. notification_channels: Canales configurados por usuario
--   3. notification_deliveries: Tracking de entregas por canal
--   4. notification_templates: Templates reutilizables (opcional)
--
-- Flujo:
--   Worker detecta evento → Inserta en notifications → 
--   Trigger llama a Edge Function → Distribuye a canales configurados
-- ============================================================================

-- Schema para notificaciones (separado de los dominios de negocio)
CREATE SCHEMA IF NOT EXISTS notifications;

-- ============================================================================
-- ENUMS
-- ============================================================================

-- Prioridad/categoría de la notificación
CREATE TYPE notifications.priority AS ENUM (
  'low',       -- Informativo, puede esperar
  'normal',    -- Normal, enviar cuando corresponda
  'high',      -- Importante, enviar pronto
  'critical'   -- Urgente, enviar inmediatamente
);

-- Canales de envío disponibles
CREATE TYPE notifications.channel AS ENUM (
  'inapp',     -- Notificación in-app (guardada en DB, leída desde app)
  'push',      -- Push notification (Firebase/APNs)
  'email',     -- Correo electrónico
  'whatsapp',  -- WhatsApp Business API
  'sms'        -- SMS (futuro)
);

-- Estado de la notificación
CREATE TYPE notifications.status AS ENUM (
  'pending',    -- Pendiente de procesar
  'processing', -- En proceso de envío
  'sent',       -- Enviada a todos los canales
  'partial',    -- Enviada a algunos canales (falló en otros)
  'failed',     -- Falló completamente
  'read'        -- Leída por el usuario (solo aplica a inapp)
);

-- Estado de entrega por canal
CREATE TYPE notifications.delivery_status AS ENUM (
  'pending',    -- Pendiente
  'sent',       -- Enviada al proveedor
  'delivered',  -- Confirmada entrega (si el canal lo soporta)
  'read',       -- Leída (si el canal lo soporta)
  'failed',     -- Falló
  'skipped'     -- Saltada (usuario no tiene este canal configurado)
);

-- ============================================================================
-- TABLA PRINCIPAL: notifications
-- ============================================================================
-- Cola central de notificaciones. Cada fila es UNA notificación a UN usuario.
-- Si se debe notificar a N usuarios, se insertan N filas.

CREATE TABLE notifications.notifications (
  id BIGSERIAL PRIMARY KEY,
  
  -- Destinatario
  recipient_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  
  -- Contenido
  title TEXT NOT NULL,                    -- Título/encabezado
  body TEXT NOT NULL,                     -- Cuerpo del mensaje
  priority notifications.priority NOT NULL DEFAULT 'normal',
  
  -- Canales destino (array de canales a los que enviar)
  channels notifications.channel[] NOT NULL DEFAULT '{inapp}',
  
  -- Metadata
  category TEXT,                          -- Categoría para agrupar (ej: 'tareas', 'reportes', 'stock')
  action_url TEXT,                        -- Deep link o URL para acción
  data JSONB DEFAULT '{}',                -- Datos adicionales específicos del contexto
  
  -- Estado
  status notifications.status NOT NULL DEFAULT 'pending',
  
  -- Origen (para debugging y analytics)
  source TEXT,                            -- Qué generó la notificación (ej: 'worker:overdue_tasks')
  source_ref TEXT,                        -- Referencia al objeto origen (ej: 'tarea_piscina:123')
  
  -- Timestamps
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  processed_at TIMESTAMPTZ,               -- Cuando se empezó a procesar
  completed_at TIMESTAMPTZ,               -- Cuando se terminó de enviar
  read_at TIMESTAMPTZ,                    -- Cuando se leyó (para inapp)
  
  -- Índices
  CONSTRAINT valid_channels CHECK (array_length(channels, 1) > 0)
);

-- Índices para consultas frecuentes
CREATE INDEX idx_notifications_recipient ON notifications.notifications(recipient_id);
CREATE INDEX idx_notifications_status ON notifications.notifications(status) WHERE status = 'pending';
CREATE INDEX idx_notifications_created ON notifications.notifications(created_at DESC);
CREATE INDEX idx_notifications_category ON notifications.notifications(category) WHERE category IS NOT NULL;

-- ============================================================================
-- TABLA: notification_deliveries
-- ============================================================================
-- Tracking de entrega por canal. Una notificación puede tener N deliveries.

CREATE TABLE notifications.notification_deliveries (
  id BIGSERIAL PRIMARY KEY,
  notification_id BIGINT NOT NULL REFERENCES notifications.notifications(id) ON DELETE CASCADE,
  
  channel notifications.channel NOT NULL,
  status notifications.delivery_status NOT NULL DEFAULT 'pending',
  
  -- Respuesta del proveedor
  provider_response JSONB,                -- Respuesta del API externo
  provider_id TEXT,                       -- ID de mensaje del proveedor (para tracking)
  
  -- Tracking de errores
  attempts INT NOT NULL DEFAULT 0,
  last_error TEXT,
  
  -- Timestamps
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  sent_at TIMESTAMPTZ,
  delivered_at TIMESTAMPTZ,
  read_at TIMESTAMPTZ,
  
  UNIQUE(notification_id, channel)
);

CREATE INDEX idx_deliveries_notification ON notifications.notification_deliveries(notification_id);
CREATE INDEX idx_deliveries_status ON notifications.notification_deliveries(status) WHERE status = 'pending';

-- ============================================================================
-- TABLA: user_notification_preferences
-- ============================================================================
-- Preferencias de notificación por usuario y canal.

CREATE TABLE notifications.user_preferences (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  
  -- Canales habilitados (el usuario puede desactivar canales)
  channels_enabled notifications.channel[] NOT NULL DEFAULT '{inapp}',
  
  -- Configuración por canal
  email_address TEXT,                     -- Email alternativo (si no usa el de auth)
  whatsapp_number TEXT,                   -- Número de WhatsApp
  push_token TEXT,                        -- Token de Firebase/APNs
  
  -- Preferencias de contenido
  quiet_hours_start TIME,                 -- Inicio de horas silenciosas
  quiet_hours_end TIME,                   -- Fin de horas silenciosas
  min_priority notifications.priority DEFAULT 'low', -- Prioridad mínima para notificar
  
  -- Por categoría (JSONB para flexibilidad)
  -- Ej: {"tareas": {"channels": ["inapp", "whatsapp"], "min_priority": "high"}}
  category_preferences JSONB DEFAULT '{}',
  
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  UNIQUE(user_id)
);

-- ============================================================================
-- TABLA: notification_templates (opcional, para mensajes predefinidos)
-- ============================================================================

CREATE TABLE notifications.templates (
  id SERIAL PRIMARY KEY,
  code TEXT NOT NULL UNIQUE,              -- Código único (ej: 'task_overdue')
  
  -- Templates con placeholders {{variable}}
  title_template TEXT NOT NULL,           -- "Tarea atrasada: {{task_name}}"
  body_template TEXT NOT NULL,            -- "La tarea {{task_name}} en {{pool_name}} lleva {{days}} días de atraso"
  
  -- Defaults
  default_priority notifications.priority NOT NULL DEFAULT 'normal',
  default_channels notifications.channel[] NOT NULL DEFAULT '{inapp}',
  category TEXT,
  
  -- Metadata
  description TEXT,                       -- Descripción para admins
  variables JSONB,                        -- Documentación de variables esperadas
  
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Templates iniciales
INSERT INTO notifications.templates (code, title_template, body_template, default_priority, default_channels, category, description, variables) VALUES
  ('task_overdue', 
   'Tarea atrasada: {{task_name}}', 
   'La tarea "{{task_name}}" en {{pool_name}} lleva {{days_overdue}} días de atraso.',
   'high', '{inapp,whatsapp}', 'tareas',
   'Notificación cuando una tarea programada está atrasada',
   '{"task_name": "Nombre de la tarea", "pool_name": "Nombre de la piscina", "days_overdue": "Días de atraso"}'),
   
  ('task_due_today', 
   'Tareas para hoy', 
   'Tienes {{count}} tareas programadas para hoy en {{pool_count}} piscinas.',
   'normal', '{inapp}', 'tareas',
   'Resumen matutino de tareas del día',
   '{"count": "Número de tareas", "pool_count": "Número de piscinas"}'),
   
  ('report_submitted', 
   'Reporte enviado', 
   'Tu reporte de {{pool_name}} fue enviado correctamente.',
   'low', '{inapp}', 'reportes',
   'Confirmación de envío de reporte',
   '{"pool_name": "Nombre de la piscina"}'),
   
  ('report_reviewed', 
   'Reporte revisado', 
   'Tu reporte de {{pool_name}} del {{date}} fue {{status}} por {{reviewer}}.',
   'normal', '{inapp}', 'reportes',
   'Notificación de revisión de reporte',
   '{"pool_name": "Nombre de la piscina", "date": "Fecha del reporte", "status": "aprobado/observado", "reviewer": "Nombre del revisor"}');

-- ============================================================================
-- FUNCIONES AUXILIARES
-- ============================================================================

-- Función para crear una notificación desde un template
CREATE OR REPLACE FUNCTION notifications.create_from_template(
  p_template_code TEXT,
  p_recipient_id UUID,
  p_variables JSONB DEFAULT '{}',
  p_channels notifications.channel[] DEFAULT NULL,
  p_priority notifications.priority DEFAULT NULL,
  p_source TEXT DEFAULT NULL,
  p_source_ref TEXT DEFAULT NULL,
  p_action_url TEXT DEFAULT NULL
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
  v_template notifications.templates%ROWTYPE;
  v_title TEXT;
  v_body TEXT;
  v_notification_id BIGINT;
  v_key TEXT;
  v_value TEXT;
BEGIN
  -- Obtener template
  SELECT * INTO v_template 
  FROM notifications.templates 
  WHERE code = p_template_code AND active = true;
  
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Template not found: %', p_template_code;
  END IF;
  
  -- Reemplazar variables en title y body
  v_title := v_template.title_template;
  v_body := v_template.body_template;
  
  FOR v_key, v_value IN SELECT * FROM jsonb_each_text(p_variables)
  LOOP
    v_title := REPLACE(v_title, '{{' || v_key || '}}', v_value);
    v_body := REPLACE(v_body, '{{' || v_key || '}}', v_value);
  END LOOP;
  
  -- Insertar notificación
  INSERT INTO notifications.notifications (
    recipient_id,
    title,
    body,
    priority,
    channels,
    category,
    action_url,
    data,
    source,
    source_ref
  ) VALUES (
    p_recipient_id,
    v_title,
    v_body,
    COALESCE(p_priority, v_template.default_priority),
    COALESCE(p_channels, v_template.default_channels),
    v_template.category,
    p_action_url,
    p_variables,
    COALESCE(p_source, 'template:' || p_template_code),
    p_source_ref
  )
  RETURNING id INTO v_notification_id;
  
  RETURN v_notification_id;
END;
$$;

-- Función para marcar notificación como leída
CREATE OR REPLACE FUNCTION notifications.mark_as_read(p_notification_id BIGINT, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE notifications.notifications
  SET 
    read_at = NOW(),
    status = 'read'
  WHERE id = p_notification_id 
    AND recipient_id = p_user_id
    AND read_at IS NULL;
  
  RETURN FOUND;
END;
$$;

-- Función para obtener notificaciones no leídas de un usuario
CREATE OR REPLACE FUNCTION notifications.get_unread(p_user_id UUID, p_limit INT DEFAULT 50)
RETURNS TABLE (
  id BIGINT,
  title TEXT,
  body TEXT,
  priority notifications.priority,
  category TEXT,
  action_url TEXT,
  data JSONB,
  created_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
AS $$
  SELECT 
    n.id,
    n.title,
    n.body,
    n.priority,
    n.category,
    n.action_url,
    n.data,
    n.created_at
  FROM notifications.notifications n
  WHERE n.recipient_id = p_user_id
    AND n.read_at IS NULL
    AND 'inapp' = ANY(n.channels)
  ORDER BY 
    CASE n.priority 
      WHEN 'critical' THEN 1 
      WHEN 'high' THEN 2 
      WHEN 'normal' THEN 3 
      ELSE 4 
    END,
    n.created_at DESC
  LIMIT p_limit;
$$;

-- ============================================================================
-- GRANTS
-- ============================================================================

GRANT USAGE ON SCHEMA notifications TO authenticated;
GRANT SELECT ON notifications.notifications TO authenticated;
GRANT SELECT ON notifications.templates TO authenticated;
GRANT SELECT, INSERT, UPDATE ON notifications.user_preferences TO authenticated;
GRANT EXECUTE ON FUNCTION notifications.mark_as_read TO authenticated;
GRANT EXECUTE ON FUNCTION notifications.get_unread TO authenticated;

-- Para Edge Functions (service role)
GRANT ALL ON SCHEMA notifications TO service_role;
GRANT ALL ON ALL TABLES IN SCHEMA notifications TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA notifications TO service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA notifications TO service_role;

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

ALTER TABLE notifications.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE notifications.notification_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE notifications.user_preferences ENABLE ROW LEVEL SECURITY;

-- Usuarios solo ven sus propias notificaciones
CREATE POLICY "Users see own notifications"
  ON notifications.notifications FOR SELECT
  USING (recipient_id = auth.uid());

-- Solo service_role puede insertar/actualizar notificaciones
CREATE POLICY "Service role manages notifications"
  ON notifications.notifications FOR ALL
  USING (auth.role() = 'service_role');

-- Usuarios pueden gestionar sus preferencias
CREATE POLICY "Users manage own preferences"
  ON notifications.user_preferences FOR ALL
  USING (user_id = auth.uid());

-- Deliveries solo visibles para service_role
CREATE POLICY "Service role sees deliveries"
  ON notifications.notification_deliveries FOR ALL
  USING (auth.role() = 'service_role');

-- ============================================================================
-- COMENTARIOS
-- ============================================================================

COMMENT ON SCHEMA notifications IS 'Sistema de notificaciones multicanal';
COMMENT ON TABLE notifications.notifications IS 'Cola central de notificaciones pendientes y enviadas';
COMMENT ON TABLE notifications.notification_deliveries IS 'Tracking de entrega por canal';
COMMENT ON TABLE notifications.user_preferences IS 'Preferencias de notificación por usuario';
COMMENT ON TABLE notifications.templates IS 'Templates de mensajes predefinidos';
COMMENT ON FUNCTION notifications.create_from_template IS 'Crea una notificación usando un template predefinido';
COMMENT ON FUNCTION notifications.mark_as_read IS 'Marca una notificación como leída';
COMMENT ON FUNCTION notifications.get_unread IS 'Obtiene notificaciones no leídas de un usuario';
