-- =============================================================================
-- MIGRACIÓN: Unificar tareas_piscina + task_config
-- =============================================================================
-- Objetivo: Una sola tabla para definir qué tareas aplican a cada piscina,
-- con qué frecuencia, y cuándo se realizaron por última vez.
--
-- Cambios:
-- 1. Agregar campos de frecuencia a tareas_piscina (de task_config)
-- 2. Agregar campo ultima_ejecucion para tracking de atrasos
-- 3. Migrar datos existentes de task_config
-- 4. Eliminar tabla task_config (redundante)
-- 5. Crear trigger para actualizar ultima_ejecucion automáticamente
-- 6. Crear función para obtener tareas atrasadas (notificaciones)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. AGREGAR COLUMNAS A tareas_piscina
-- -----------------------------------------------------------------------------
ALTER TABLE pileteria.tareas_piscina
  ADD COLUMN IF NOT EXISTS tipo_frecuencia pileteria.tipo_frecuencia,
  ADD COLUMN IF NOT EXISTS dias_semana SMALLINT[],
  ADD COLUMN IF NOT EXISTS intervalo INTEGER NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS prioridad SMALLINT,
  ADD COLUMN IF NOT EXISTS ultima_ejecucion TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS activo BOOLEAN NOT NULL DEFAULT true;

COMMENT ON COLUMN pileteria.tareas_piscina.tipo_frecuencia IS 'Frecuencia: diaria, semanal, bisemanal, mensual. NULL = opcional/sin programar';
COMMENT ON COLUMN pileteria.tareas_piscina.dias_semana IS 'Días de la semana (0=dom, 1=lun...6=sab). Aplica a semanal/bisemanal';
COMMENT ON COLUMN pileteria.tareas_piscina.intervalo IS 'Cada N unidades (ej: intervalo=2 + semanal = cada 2 semanas)';
COMMENT ON COLUMN pileteria.tareas_piscina.prioridad IS 'Prioridad para ordenar alertas (menor = más urgente)';
COMMENT ON COLUMN pileteria.tareas_piscina.ultima_ejecucion IS 'Timestamp de la última vez que se realizó esta tarea en esta piscina';
COMMENT ON COLUMN pileteria.tareas_piscina.activo IS 'Soft delete';

-- -----------------------------------------------------------------------------
-- 2. MIGRAR DATOS DE task_config (si existen)
-- -----------------------------------------------------------------------------
-- Primero: configs específicas por piscina
UPDATE pileteria.tareas_piscina tp
SET 
  tipo_frecuencia = tc.tipo_frecuencia,
  dias_semana = tc.dias_semana,
  intervalo = tc.intervalo,
  prioridad = tc.prioridad,
  activo = tc.activo
FROM pileteria.task_config tc
WHERE tc.tarea_id = tp.tarea_id 
  AND tc.piscina_id = tp.piscina_id;

-- Segundo: configs globales (piscina_id = NULL) aplicar a todas las que no tienen
UPDATE pileteria.tareas_piscina tp
SET 
  tipo_frecuencia = tc.tipo_frecuencia,
  dias_semana = tc.dias_semana,
  intervalo = tc.intervalo,
  prioridad = COALESCE(tp.prioridad, tc.prioridad)
FROM pileteria.task_config tc
WHERE tc.tarea_id = tp.tarea_id 
  AND tc.piscina_id IS NULL
  AND tp.tipo_frecuencia IS NULL;

-- -----------------------------------------------------------------------------
-- 3. CALCULAR ultima_ejecucion DESDE reporte_tareas EXISTENTES
-- -----------------------------------------------------------------------------
-- Actualizar ultima_ejecucion con el MAX(realizado_en) de reportes existentes
UPDATE pileteria.tareas_piscina tp
SET ultima_ejecucion = sub.max_realizado
FROM (
  SELECT 
    rt.tarea_id,
    r.piscina_id,
    MAX(r.realizado_en) as max_realizado
  FROM pileteria.reporte_tareas rt
  JOIN pileteria.reportes r ON r.id = rt.reporte_id
  GROUP BY rt.tarea_id, r.piscina_id
) sub
WHERE tp.tarea_id = sub.tarea_id 
  AND tp.piscina_id = sub.piscina_id;

-- -----------------------------------------------------------------------------
-- 4. ELIMINAR TABLA task_config (ya no se necesita)
-- -----------------------------------------------------------------------------
DROP TABLE IF EXISTS pileteria.task_config;

-- Eliminar de catalog_versions si existe
DELETE FROM pileteria.catalog_versions WHERE catalog = 'task_config';

-- -----------------------------------------------------------------------------
-- 5. CREAR TRIGGER PARA ACTUALIZAR ultima_ejecucion
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pileteria.trg_update_ultima_ejecucion()
RETURNS TRIGGER AS $$
BEGIN
  -- Actualizar ultima_ejecucion en tareas_piscina
  UPDATE pileteria.tareas_piscina tp
  SET ultima_ejecucion = r.realizado_en
  FROM pileteria.reportes r
  WHERE tp.tarea_id = NEW.tarea_id
    AND tp.piscina_id = r.piscina_id
    AND r.id = NEW.reporte_id;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Crear trigger (drop primero por si existe)
DROP TRIGGER IF EXISTS trg_reporte_tareas_update_ultima ON pileteria.reporte_tareas;

CREATE TRIGGER trg_reporte_tareas_update_ultima
AFTER INSERT ON pileteria.reporte_tareas
FOR EACH ROW
EXECUTE FUNCTION pileteria.trg_update_ultima_ejecucion();

COMMENT ON FUNCTION pileteria.trg_update_ultima_ejecucion() IS 
  'Actualiza ultima_ejecucion en tareas_piscina cuando se registra una tarea en un reporte';

-- -----------------------------------------------------------------------------
-- 6. FUNCIÓN PARA OBTENER TAREAS ATRASADAS (para notificaciones)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pileteria.get_tareas_atrasadas()
RETURNS TABLE (
  piscina_id BIGINT,
  piscina_nombre TEXT,
  cuenta_id UUID,
  cuenta_nombre TEXT,
  tarea_id BIGINT,
  tarea_nombre TEXT,
  tipo_frecuencia pileteria.tipo_frecuencia,
  ultima_ejecucion TIMESTAMPTZ,
  dias_atraso INTEGER,
  prioridad SMALLINT
) AS $$
BEGIN
  RETURN QUERY
  SELECT 
    p.id AS piscina_id,
    p.nombre AS piscina_nombre,
    c.id AS cuenta_id,
    c.nombre AS cuenta_nombre,
    t.id AS tarea_id,
    t.nombre AS tarea_nombre,
    tp.tipo_frecuencia,
    tp.ultima_ejecucion,
    CASE
      WHEN tp.ultima_ejecucion IS NULL THEN 999
      ELSE (CURRENT_DATE - tp.ultima_ejecucion::date)::int
    END AS dias_atraso,
    tp.prioridad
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
  ORDER BY dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION pileteria.get_tareas_atrasadas() IS 
  'Retorna tareas atrasadas para notificaciones. Diseñada para correr en Edge Function cada 12h';

-- -----------------------------------------------------------------------------
-- 7. ÍNDICES PARA PERFORMANCE
-- -----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_tareas_piscina_frecuencia 
  ON pileteria.tareas_piscina(tipo_frecuencia) 
  WHERE tipo_frecuencia IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_tareas_piscina_ultima_ejecucion 
  ON pileteria.tareas_piscina(ultima_ejecucion) 
  WHERE ultima_ejecucion IS NOT NULL;

-- -----------------------------------------------------------------------------
-- 8. ACTUALIZAR CATALOG_VERSIONS
-- -----------------------------------------------------------------------------
-- Incrementar versión de tareas_piscina para que los clientes resyncs
UPDATE pileteria.catalog_versions 
SET version = version + 1, updated_at = NOW() 
WHERE catalog = 'tareas_piscina';

-- Si no existe, crear
INSERT INTO pileteria.catalog_versions (catalog, version)
VALUES ('tareas_piscina', 1)
ON CONFLICT (catalog) DO NOTHING;
