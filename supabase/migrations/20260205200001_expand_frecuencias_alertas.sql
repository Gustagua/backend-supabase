-- =============================================================================
-- MIGRACIÓN: Expandir frecuencias + alertas configurables + presets
-- =============================================================================
-- Fecha: 2026-02-05
-- Diseño: docs/backend/tarea-alert-config.md
--
-- Cambios:
-- 1. Expandir enum tipo_frecuencia (nuevos valores, deprecar bisemanal)
-- 2. Agregar columna dia_del_mes a tareas_piscina
-- 3. Expandir task_notification_config con campos duplicados de frecuencia
-- 4. Crear alert_presets + alert_preset_items
-- 5. Expandir task_preset_items con frecuencia + alert_preset_id
-- 6. Triggers de sincronización
-- 7. Actualizar get_tareas_atrasadas()
-- 8. Migrar datos bisemanal → cada_x_semanas
-- =============================================================================

-- =============================================================================
-- PARTE 1: EXPANDIR ENUM tipo_frecuencia
-- =============================================================================
-- Agregar nuevos valores al enum existente

ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_dias';
ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_semanas';
ALTER TYPE pileteria.tipo_frecuencia ADD VALUE IF NOT EXISTS 'cada_x_meses';

-- NOTA: No se puede eliminar 'bisemanal' de un enum en Postgres.
-- Se migran los datos y se documenta que 'bisemanal' está deprecado.
-- La lógica de negocio lo trata como cada_x_semanas con intervalo=2.

-- =============================================================================
-- PARTE 2: AGREGAR dia_del_mes A tareas_piscina
-- =============================================================================

ALTER TABLE pileteria.tareas_piscina
  ADD COLUMN IF NOT EXISTS dia_del_mes SMALLINT;

-- Validar rango 1-31
ALTER TABLE pileteria.tareas_piscina
  ADD CONSTRAINT chk_dia_del_mes CHECK (dia_del_mes IS NULL OR (dia_del_mes >= 1 AND dia_del_mes <= 31));

COMMENT ON COLUMN pileteria.tareas_piscina.dia_del_mes IS 
  'Día del mes para frecuencias mensual/cada_x_meses (1-31). Si es > días del mes, se usa el último día.';

-- =============================================================================
-- PARTE 3: EXPANDIR task_notification_config CON CAMPOS DUPLICADOS
-- =============================================================================
-- Estos campos se sincronizan via triggers desde pileteria.tareas_piscina.
-- Son read-only en esta tabla (solo los triggers los escriben).

ALTER TABLE notifications.task_notification_config
  ADD COLUMN IF NOT EXISTS tipo_frecuencia TEXT,
  ADD COLUMN IF NOT EXISTS intervalo INTEGER DEFAULT 1,
  ADD COLUMN IF NOT EXISTS dias_semana SMALLINT[],
  ADD COLUMN IF NOT EXISTS dia_del_mes SMALLINT,
  ADD COLUMN IF NOT EXISTS ultima_ejecucion TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS repetir_cada_horas INTEGER NOT NULL DEFAULT 24;

COMMENT ON COLUMN notifications.task_notification_config.tipo_frecuencia IS 
  'DUPLICADO (sync via trigger). Tipo de frecuencia desde tareas_piscina.';
COMMENT ON COLUMN notifications.task_notification_config.intervalo IS 
  'DUPLICADO (sync via trigger). Intervalo desde tareas_piscina.';
COMMENT ON COLUMN notifications.task_notification_config.dias_semana IS 
  'DUPLICADO (sync via trigger). Días de semana desde tareas_piscina.';
COMMENT ON COLUMN notifications.task_notification_config.dia_del_mes IS 
  'DUPLICADO (sync via trigger). Día del mes desde tareas_piscina.';
COMMENT ON COLUMN notifications.task_notification_config.ultima_ejecucion IS 
  'DUPLICADO (sync via trigger). Última ejecución desde tareas_piscina.';
COMMENT ON COLUMN notifications.task_notification_config.repetir_cada_horas IS 
  'Horas mínimas entre re-notificaciones para la misma tarea atrasada. Default: 24h.';

-- Índice para el batch: buscar configs activas con frecuencia definida
CREATE INDEX IF NOT EXISTS idx_task_notif_config_batch
  ON notifications.task_notification_config(tipo_frecuencia, ultima_ejecucion)
  WHERE enabled = true AND tipo_frecuencia IS NOT NULL;

-- =============================================================================
-- PARTE 4: CREAR ALERT PRESETS
-- =============================================================================

CREATE TABLE notifications.alert_presets (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL UNIQUE,
  descripcion TEXT,
  
  -- Reglas de escalamiento (mismo formato que task_notification_config.reglas)
  reglas JSONB NOT NULL DEFAULT '[
    {"dias_atraso_min": 1, "dias_atraso_max": 2, "destinatarios": ["piletero"], "canales": ["inapp"]},
    {"dias_atraso_min": 3, "dias_atraso_max": 6, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
    {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
  ]'::jsonb,
  
  repetir_cada_horas INTEGER NOT NULL DEFAULT 24,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE notifications.alert_presets IS 
  'Presets de configuración de alertas reutilizables. Se pueden aplicar a tareas individuales o en lote.';

-- Trigger updated_at
CREATE TRIGGER alert_presets_updated_at
  BEFORE UPDATE ON notifications.alert_presets
  FOR EACH ROW
  EXECUTE FUNCTION update_updated_at_column();

-- RLS
ALTER TABLE notifications.alert_presets ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Workers can read alert_presets"
  ON notifications.alert_presets FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Service role manages alert_presets"
  ON notifications.alert_presets FOR ALL
  TO service_role
  USING (true);

-- Grants
GRANT SELECT ON notifications.alert_presets TO authenticated;
GRANT ALL ON notifications.alert_presets TO service_role;
GRANT USAGE, SELECT ON SEQUENCE notifications.alert_presets_id_seq TO service_role;

-- FK opcional: task_notification_config puede referenciar un alert_preset
ALTER TABLE notifications.task_notification_config
  ADD COLUMN IF NOT EXISTS alert_preset_id BIGINT REFERENCES notifications.alert_presets(id) ON DELETE SET NULL;

COMMENT ON COLUMN notifications.task_notification_config.alert_preset_id IS 
  'Alert preset del que heredó su configuración. Informativo, no se actualiza automáticamente al cambiar el preset.';

-- =============================================================================
-- PARTE 5: SEED ALERT PRESETS
-- =============================================================================

INSERT INTO notifications.alert_presets (nombre, descripcion, reglas, repetir_cada_horas) VALUES
  ('Escalamiento rápido', 'Para tareas críticas. Escala a supervisor en 2 días, admin en 4.', '[
    {"dias_atraso_min": 1, "dias_atraso_max": 1, "destinatarios": ["piletero"], "canales": ["inapp", "push"]},
    {"dias_atraso_min": 2, "dias_atraso_max": 3, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "push", "whatsapp"]},
    {"dias_atraso_min": 4, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "push", "whatsapp", "email"]}
  ]'::jsonb, 12),
  
  ('Escalamiento normal', 'Para tareas regulares. Escala gradualmente en 3-7 días.', '[
    {"dias_atraso_min": 1, "dias_atraso_max": 2, "destinatarios": ["piletero"], "canales": ["inapp"]},
    {"dias_atraso_min": 3, "dias_atraso_max": 6, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
    {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
  ]'::jsonb, 24),
  
  ('Solo inapp', 'Solo notificaciones in-app, sin canales externos.', '[
    {"dias_atraso_min": 1, "dias_atraso_max": null, "destinatarios": ["piletero"], "canales": ["inapp"]}
  ]'::jsonb, 48),
  
  ('Escalamiento lento', 'Para tareas mensuales o de baja prioridad.', '[
    {"dias_atraso_min": 3, "dias_atraso_max": 7, "destinatarios": ["piletero"], "canales": ["inapp"]},
    {"dias_atraso_min": 8, "dias_atraso_max": 14, "destinatarios": ["piletero", "supervisor"], "canales": ["inapp", "whatsapp"]},
    {"dias_atraso_min": 15, "dias_atraso_max": null, "destinatarios": ["piletero", "supervisor", "admin"], "canales": ["inapp", "whatsapp", "email"]}
  ]'::jsonb, 48);

-- =============================================================================
-- PARTE 6: EXPANDIR task_preset_items CON FRECUENCIA + ALERT PRESET
-- =============================================================================

ALTER TABLE pileteria.task_preset_items
  ADD COLUMN IF NOT EXISTS tipo_frecuencia pileteria.tipo_frecuencia,
  ADD COLUMN IF NOT EXISTS dias_semana SMALLINT[],
  ADD COLUMN IF NOT EXISTS intervalo INTEGER DEFAULT 1,
  ADD COLUMN IF NOT EXISTS dia_del_mes SMALLINT,
  ADD COLUMN IF NOT EXISTS prioridad SMALLINT,
  ADD COLUMN IF NOT EXISTS alert_preset_id BIGINT REFERENCES notifications.alert_presets(id) ON DELETE SET NULL;

COMMENT ON COLUMN pileteria.task_preset_items.tipo_frecuencia IS 'Frecuencia a aplicar cuando se use este preset';
COMMENT ON COLUMN pileteria.task_preset_items.dias_semana IS 'Días de semana (0=dom..6=sab) a aplicar cuando se use este preset';
COMMENT ON COLUMN pileteria.task_preset_items.intervalo IS 'Intervalo de repetición a aplicar cuando se use este preset';
COMMENT ON COLUMN pileteria.task_preset_items.dia_del_mes IS 'Día del mes a aplicar cuando se use este preset';
COMMENT ON COLUMN pileteria.task_preset_items.prioridad IS 'Prioridad a aplicar cuando se use este preset';
COMMENT ON COLUMN pileteria.task_preset_items.alert_preset_id IS 'Preset de alertas a aplicar a la tarea cuando se use este preset';

-- Constraint para dia_del_mes en preset items
ALTER TABLE pileteria.task_preset_items
  ADD CONSTRAINT chk_preset_dia_del_mes CHECK (dia_del_mes IS NULL OR (dia_del_mes >= 1 AND dia_del_mes <= 31));

-- =============================================================================
-- PARTE 7: TRIGGERS DE SINCRONIZACIÓN
-- =============================================================================

-- 7a. Trigger: tareas_piscina INSERT → crear fila en task_notification_config
CREATE OR REPLACE FUNCTION notifications.trg_sync_tarea_piscina_insert()
RETURNS TRIGGER AS $$
BEGIN
  -- Crear config de notificación con campos de frecuencia duplicados
  INSERT INTO notifications.task_notification_config (
    tarea_piscina_id, enabled, tipo_frecuencia, intervalo, 
    dias_semana, dia_del_mes, ultima_ejecucion
  ) VALUES (
    NEW.id, true, NEW.tipo_frecuencia::TEXT, NEW.intervalo,
    NEW.dias_semana, NEW.dia_del_mes, NEW.ultima_ejecucion
  )
  ON CONFLICT (tarea_piscina_id) DO NOTHING;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_tarea_piscina_insert_notify ON pileteria.tareas_piscina;
CREATE TRIGGER trg_tarea_piscina_insert_notify
  AFTER INSERT ON pileteria.tareas_piscina
  FOR EACH ROW
  EXECUTE FUNCTION notifications.trg_sync_tarea_piscina_insert();

COMMENT ON FUNCTION notifications.trg_sync_tarea_piscina_insert() IS 
  'Crea fila en task_notification_config cuando se asigna una tarea a una piscina.';

-- 7b. Trigger: tareas_piscina UPDATE (frecuencia) → sync a task_notification_config
CREATE OR REPLACE FUNCTION notifications.trg_sync_tarea_piscina_frecuencia()
RETURNS TRIGGER AS $$
BEGIN
  -- Solo sincronizar si cambiaron campos de frecuencia
  IF (OLD.tipo_frecuencia IS DISTINCT FROM NEW.tipo_frecuencia)
    OR (OLD.intervalo IS DISTINCT FROM NEW.intervalo)
    OR (OLD.dias_semana IS DISTINCT FROM NEW.dias_semana)
    OR (OLD.dia_del_mes IS DISTINCT FROM NEW.dia_del_mes)
    OR (OLD.ultima_ejecucion IS DISTINCT FROM NEW.ultima_ejecucion)
  THEN
    UPDATE notifications.task_notification_config
    SET 
      tipo_frecuencia = NEW.tipo_frecuencia::TEXT,
      intervalo = NEW.intervalo,
      dias_semana = NEW.dias_semana,
      dia_del_mes = NEW.dia_del_mes,
      ultima_ejecucion = NEW.ultima_ejecucion,
      updated_at = NOW()
    WHERE tarea_piscina_id = NEW.id;
  END IF;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_tarea_piscina_update_notify ON pileteria.tareas_piscina;
CREATE TRIGGER trg_tarea_piscina_update_notify
  AFTER UPDATE ON pileteria.tareas_piscina
  FOR EACH ROW
  EXECUTE FUNCTION notifications.trg_sync_tarea_piscina_frecuencia();

COMMENT ON FUNCTION notifications.trg_sync_tarea_piscina_frecuencia() IS 
  'Sincroniza campos de frecuencia a task_notification_config cuando se actualizan en tareas_piscina.';

-- 7c. Expandir trigger existente de reporte_tareas para sincronizar ultima_ejecucion
--     El trigger existente ya actualiza pileteria.tareas_piscina.ultima_ejecucion.
--     Al hacer eso, el trigger 7b se dispara y propaga a task_notification_config.
--     → No se necesita trigger adicional aquí. La cadena es:
--       reporte_tareas INSERT → trg_update_ultima_ejecucion (actualiza tareas_piscina)
--       → trg_tarea_piscina_update_notify (propaga a task_notification_config)

-- =============================================================================
-- PARTE 8: MIGRAR DATOS EXISTENTES
-- =============================================================================

-- 8a. Migrar 'bisemanal' → 'cada_x_semanas' con intervalo=2
UPDATE pileteria.tareas_piscina
SET tipo_frecuencia = 'cada_x_semanas', intervalo = COALESCE(intervalo, 1) * 2
WHERE tipo_frecuencia = 'bisemanal';

-- 8b. Sincronizar campos duplicados en task_notification_config existentes
UPDATE notifications.task_notification_config tnc
SET 
  tipo_frecuencia = tp.tipo_frecuencia::TEXT,
  intervalo = tp.intervalo,
  dias_semana = tp.dias_semana,
  dia_del_mes = tp.dia_del_mes,
  ultima_ejecucion = tp.ultima_ejecucion
FROM pileteria.tareas_piscina tp
WHERE tnc.tarea_piscina_id = tp.id;

-- 8c. Crear task_notification_config para tareas_piscina que no tienen una
INSERT INTO notifications.task_notification_config (
  tarea_piscina_id, enabled, tipo_frecuencia, intervalo, 
  dias_semana, dia_del_mes, ultima_ejecucion
)
SELECT 
  tp.id, true, tp.tipo_frecuencia::TEXT, tp.intervalo,
  tp.dias_semana, tp.dia_del_mes, tp.ultima_ejecucion
FROM pileteria.tareas_piscina tp
WHERE tp.tipo_frecuencia IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM notifications.task_notification_config tnc 
    WHERE tnc.tarea_piscina_id = tp.id
  );

-- =============================================================================
-- PARTE 9: ACTUALIZAR get_tareas_atrasadas()
-- =============================================================================
-- Ahora lee de task_notification_config (campos duplicados) y solo hace join
-- para nombres (resultado pequeño).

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
  repetir_cada_horas INTEGER,
  piletero_ids UUID[],
  supervisor_ids UUID[],
  admin_ids UUID[]
) AS $$
BEGIN
  RETURN QUERY
  WITH atrasadas AS (
    -- Paso 1: Evaluar atraso usando solo task_notification_config (sin joins)
    SELECT 
      tnc.tarea_piscina_id,
      tnc.tipo_frecuencia,
      tnc.ultima_ejecucion,
      tnc.intervalo,
      tnc.dias_semana,
      tnc.dia_del_mes,
      tnc.enabled AS notificacion_enabled,
      tnc.reglas AS notificacion_reglas,
      tnc.repetir_cada_horas,
      CASE
        WHEN tnc.ultima_ejecucion IS NULL THEN 999
        ELSE (CURRENT_DATE - tnc.ultima_ejecucion::date)::int
      END AS dias_atraso
    FROM notifications.task_notification_config tnc
    WHERE tnc.enabled = true
      AND tnc.tipo_frecuencia IS NOT NULL
      AND (
        -- Diaria
        (tnc.tipo_frecuencia = 'diaria' 
          AND (tnc.ultima_ejecucion IS NULL OR tnc.ultima_ejecucion::date < CURRENT_DATE))
        OR
        -- Cada X días
        (tnc.tipo_frecuencia = 'cada_x_dias'
          AND (tnc.ultima_ejecucion IS NULL
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) || ' days')::interval))
        OR
        -- Semanal
        (tnc.tipo_frecuencia = 'semanal'
          AND (tnc.ultima_ejecucion IS NULL 
            OR tnc.ultima_ejecucion < CURRENT_DATE - '7 days'::interval))
        OR
        -- Cada X semanas
        (tnc.tipo_frecuencia IN ('cada_x_semanas', 'bisemanal')
          AND (tnc.ultima_ejecucion IS NULL 
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) * 7 || ' days')::interval))
        OR
        -- Mensual
        (tnc.tipo_frecuencia = 'mensual'
          AND (tnc.ultima_ejecucion IS NULL 
            OR tnc.ultima_ejecucion < CURRENT_DATE - '1 month'::interval))
        OR
        -- Cada X meses
        (tnc.tipo_frecuencia = 'cada_x_meses'
          AND (tnc.ultima_ejecucion IS NULL 
            OR tnc.ultima_ejecucion < CURRENT_DATE - (COALESCE(tnc.intervalo, 1) || ' months')::interval))
      )
  )
  -- Paso 2: Solo para las atrasadas, hacer joins para nombres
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
    a.repetir_cada_horas,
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
'Retorna tareas atrasadas. Paso 1: evalúa atraso desde task_notification_config (sin joins).
Paso 2: solo para atrasadas, resuelve nombres via join (resultado pequeño).
Soporta todos los tipos de frecuencia: diaria, cada_x_dias, semanal, cada_x_semanas, mensual, cada_x_meses.';

-- =============================================================================
-- PARTE 10: ACTUALIZAR CATALOG_VERSIONS
-- =============================================================================

UPDATE pileteria.catalog_versions 
SET version = version + 1, updated_at = NOW() 
WHERE catalog = 'tareas_piscina';
