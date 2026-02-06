-- ============================================
-- Migración: Completar triggers de delta sync para GPG Mobile
-- Fecha: 2026-02-05
-- ============================================
-- GPG Mobile sincroniza estos catálogos:
--   ✅ piscinas, propiedades, tareas, task_config (ya tienen trigger)
--   ✅ items, marcas, categorias, unidades_medida (ya tienen trigger)
--   ❌ propiedades_piscina, tareas_piscina (PK compuesta, falta trigger)
--   ❌ medicion_tipos, propiedad_mediciones (falta trigger)
--
-- Esta migración:
-- 1. Modifica columna entidad_id de BIGINT a TEXT para soportar PKs compuestas
-- 2. Modifica track_catalog_change() para soportar PKs compuestas
-- 3. Agrega triggers faltantes
-- 4. Registra catálogos en catalog_versions

-- =============================================================================
-- PASO 0: Modificar columna entidad_id para soportar PKs compuestas
-- =============================================================================

-- La columna entidad_id necesita ser TEXT para almacenar PKs compuestas como "1:5"
ALTER TABLE pileteria.sync_changes 
  ALTER COLUMN entidad_id TYPE TEXT USING entidad_id::TEXT;

-- =============================================================================
-- PASO 1: Modificar función para soportar PKs compuestas
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.track_catalog_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_action CHAR(1);
  v_data JSONB;
  v_cuenta_id UUID;
  v_entity_id TEXT;  -- TEXT para soportar PKs compuestas como "1:5"
BEGIN
  -- Determinar acción y datos
  IF TG_OP = 'DELETE' THEN
    v_action := 'D';
    v_data := to_jsonb(OLD);
  ELSIF TG_OP = 'INSERT' THEN
    v_action := 'I';
    v_data := to_jsonb(NEW);
  ELSE
    v_action := 'U';
    v_data := to_jsonb(NEW);
  END IF;

  -- Generar entity_id según estructura de la tabla
  -- Para tablas con 'id': usar el id directamente
  -- Para tablas con PK compuesta: concatenar con ':'
  v_entity_id := CASE
    -- Tablas con id simple
    WHEN v_data ? 'id' THEN 
      (v_data->>'id')
    
    -- propiedades_piscina: PK = (propiedad_id, piscina_id)
    WHEN v_data ? 'propiedad_id' AND v_data ? 'piscina_id' AND NOT (v_data ? 'medicion_tipo_id') THEN 
      (v_data->>'propiedad_id') || ':' || (v_data->>'piscina_id')
    
    -- tareas_piscina: PK = (tarea_id, piscina_id)
    WHEN v_data ? 'tarea_id' AND v_data ? 'piscina_id' THEN
      (v_data->>'tarea_id') || ':' || (v_data->>'piscina_id')
    
    -- propiedad_mediciones: PK = (propiedad_id, medicion_tipo_id)
    WHEN v_data ? 'propiedad_id' AND v_data ? 'medicion_tipo_id' THEN
      (v_data->>'propiedad_id') || ':' || (v_data->>'medicion_tipo_id')
    
    -- Fallback: serializar las primeras 3 keys como identificador
    ELSE 
      'composite'
  END;

  -- Extraer cuenta_id si existe en la entidad
  -- Para tablas sin cuenta_id directo, queda NULL (catálogos globales)
  v_cuenta_id := (v_data->>'cuenta_id')::UUID;

  -- Registrar cambio en sync_changes
  INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, datos, cuenta_id)
  VALUES (TG_TABLE_NAME, v_entity_id, v_action, v_data, v_cuenta_id);

  -- Actualizar versión del catálogo
  UPDATE pileteria.catalog_versions 
  SET version = version + 1, updated_at = NOW()
  WHERE catalog = TG_TABLE_NAME;

  -- Si no existe el catálogo, crearlo
  IF NOT FOUND THEN
    INSERT INTO pileteria.catalog_versions (catalog, version, updated_at)
    VALUES (TG_TABLE_NAME, 1, NOW())
    ON CONFLICT (catalog) DO UPDATE 
    SET version = pileteria.catalog_versions.version + 1,
        updated_at = NOW();
  END IF;

  -- Notificar para Realtime (Edge Function puede escuchar)
  PERFORM pg_notify('catalog_changes', json_build_object(
    'table', TG_TABLE_NAME,
    'action', v_action,
    'id', v_entity_id,
    'cuenta_id', v_cuenta_id
  )::text);

  RETURN COALESCE(NEW, OLD);
END;
$$;

COMMENT ON FUNCTION pileteria.track_catalog_change() IS 
'Trigger para registrar cambios en catálogos para delta sync. Soporta PKs simples y compuestas.';

-- =============================================================================
-- PASO 2: Agregar catálogos faltantes a catalog_versions
-- =============================================================================

INSERT INTO pileteria.catalog_versions (catalog, version) VALUES
  ('propiedades_piscina', 1),
  ('tareas_piscina', 1),
  ('medicion_tipos', 1),
  ('propiedad_mediciones', 1)
ON CONFLICT (catalog) DO NOTHING;

-- =============================================================================
-- PASO 3: Crear triggers para tablas faltantes
-- =============================================================================

-- TRIGGER: propiedades_piscina (qué propiedades tiene cada piscina)
-- Crítico: si se asigna cloración salina a una piscina, el móvil debe saberlo
DROP TRIGGER IF EXISTS track_changes_propiedades_piscina ON pileteria.propiedades_piscina;
CREATE TRIGGER track_changes_propiedades_piscina
AFTER INSERT OR UPDATE OR DELETE ON pileteria.propiedades_piscina
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- TRIGGER: tareas_piscina (qué tareas aplican a cada piscina + scheduling)
-- Crítico: cambios en frecuencia, última ejecución, etc.
DROP TRIGGER IF EXISTS track_changes_tareas_piscina ON pileteria.tareas_piscina;
CREATE TRIGGER track_changes_tareas_piscina
AFTER INSERT OR UPDATE OR DELETE ON pileteria.tareas_piscina
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- TRIGGER: medicion_tipos (tipos de medición: pH, cloro, temperatura, etc.)
-- Medio: cambia poco pero los rangos de alertas son importantes
DROP TRIGGER IF EXISTS track_changes_medicion_tipos ON pileteria.medicion_tipos;
CREATE TRIGGER track_changes_medicion_tipos
AFTER INSERT OR UPDATE OR DELETE ON pileteria.medicion_tipos
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- TRIGGER: propiedad_mediciones (qué mediciones habilita cada propiedad)
-- Medio: define qué mediciones ve el piletero según propiedades de la piscina
DROP TRIGGER IF EXISTS track_changes_propiedad_mediciones ON pileteria.propiedad_mediciones;
CREATE TRIGGER track_changes_propiedad_mediciones
AFTER INSERT OR UPDATE OR DELETE ON pileteria.propiedad_mediciones
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- =============================================================================
-- PASO 4: Índices para mejorar performance de consultas de sync
-- =============================================================================

-- Índice para filtrar cambios por tipo de entidad y fecha
CREATE INDEX IF NOT EXISTS idx_sync_changes_tipo_created 
  ON pileteria.sync_changes (tipo_entidad, created_at DESC);

-- Índice para filtrar cambios por cuenta (para delta sync filtrado)
CREATE INDEX IF NOT EXISTS idx_sync_changes_cuenta_created 
  ON pileteria.sync_changes (cuenta_id, created_at DESC) 
  WHERE cuenta_id IS NOT NULL;

-- =============================================================================
-- VERIFICACIÓN: Listar todos los triggers de delta sync activos
-- =============================================================================
-- Ejecutar después de la migración para verificar:
-- SELECT tgname, tgrelid::regclass as table_name
-- FROM pg_trigger 
-- WHERE tgname LIKE 'track_changes_%'
-- ORDER BY table_name;
