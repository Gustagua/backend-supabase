-- =============================================================================
-- MIGRACIÓN: Eliminar mediciones hardcodeadas de tabla reportes
-- =============================================================================
-- Las mediciones ahora se almacenan en pileteria.reporte_mediciones
-- con el sistema flexible de medicion_tipos.
-- Esta migración elimina los campos legacy de la tabla reportes.
-- =============================================================================

-- 1. Migrar datos existentes a reporte_mediciones (si los hay)
-- Esto preserva cualquier dato que ya exista en los campos legacy

DO $$
DECLARE
  v_reporte RECORD;
  v_ph_tipo_id INT;
  v_cloro_tipo_id INT;
  v_sal_tipo_id INT;
  v_temp_tipo_id INT;
  v_prod_tipo_id INT;
BEGIN
  -- Obtener IDs de tipos de medición
  SELECT id INTO v_ph_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'ph';
  SELECT id INTO v_cloro_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'cloro_libre';
  SELECT id INTO v_sal_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'sal_ppm';
  SELECT id INTO v_temp_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'temperatura';
  SELECT id INTO v_prod_tipo_id FROM pileteria.medicion_tipos WHERE codigo = 'produccion_cloro';

  -- Solo migrar si existen las columnas legacy
  IF EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_schema = 'pileteria' 
    AND table_name = 'reportes' 
    AND column_name = 'reactivo_ph'
  ) THEN
    -- Migrar datos de cada reporte con mediciones legacy
    FOR v_reporte IN 
      SELECT id, reactivo_ph, reactivo_cloro, sal_ppm, temperatura, porcentaje_produccion
      FROM pileteria.reportes
      WHERE reactivo_ph IS NOT NULL 
         OR reactivo_cloro IS NOT NULL 
         OR sal_ppm IS NOT NULL 
         OR temperatura IS NOT NULL 
         OR porcentaje_produccion IS NOT NULL
    LOOP
      -- pH
      IF v_reporte.reactivo_ph IS NOT NULL AND v_ph_tipo_id IS NOT NULL THEN
        INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
        VALUES (v_reporte.id, v_ph_tipo_id, v_reporte.reactivo_ph)
        ON CONFLICT (reporte_id, medicion_tipo_id) DO NOTHING;
      END IF;
      
      -- Cloro
      IF v_reporte.reactivo_cloro IS NOT NULL AND v_cloro_tipo_id IS NOT NULL THEN
        INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
        VALUES (v_reporte.id, v_cloro_tipo_id, v_reporte.reactivo_cloro)
        ON CONFLICT (reporte_id, medicion_tipo_id) DO NOTHING;
      END IF;
      
      -- Sal
      IF v_reporte.sal_ppm IS NOT NULL AND v_sal_tipo_id IS NOT NULL THEN
        INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
        VALUES (v_reporte.id, v_sal_tipo_id, v_reporte.sal_ppm)
        ON CONFLICT (reporte_id, medicion_tipo_id) DO NOTHING;
      END IF;
      
      -- Temperatura
      IF v_reporte.temperatura IS NOT NULL AND v_temp_tipo_id IS NOT NULL THEN
        INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
        VALUES (v_reporte.id, v_temp_tipo_id, v_reporte.temperatura)
        ON CONFLICT (reporte_id, medicion_tipo_id) DO NOTHING;
      END IF;
      
      -- Producción cloro
      IF v_reporte.porcentaje_produccion IS NOT NULL AND v_prod_tipo_id IS NOT NULL THEN
        INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_entero)
        VALUES (v_reporte.id, v_prod_tipo_id, v_reporte.porcentaje_produccion)
        ON CONFLICT (reporte_id, medicion_tipo_id) DO NOTHING;
      END IF;
    END LOOP;
    
    RAISE NOTICE 'Migrados datos legacy a reporte_mediciones';
  END IF;
END $$;

-- 2. Eliminar columnas legacy de reportes
ALTER TABLE pileteria.reportes 
  DROP COLUMN IF EXISTS reactivo_ph,
  DROP COLUMN IF EXISTS reactivo_cloro,
  DROP COLUMN IF EXISTS sal_ppm,
  DROP COLUMN IF EXISTS temperatura,
  DROP COLUMN IF EXISTS porcentaje_produccion;

-- =============================================================================
-- 3. Actualizar función RPC submit_reporte (sin campos legacy)
-- =============================================================================

-- Eliminar TODAS las versiones anteriores para evitar ambigüedad
DROP FUNCTION IF EXISTS pileteria.submit_reporte(
  BIGINT, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, INTEGER, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
);
DROP FUNCTION IF EXISTS pileteria.submit_reporte(
  INT, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, INT, TEXT, TIMESTAMPTZ,
  pileteria.medicion_input[], pileteria.tarea_input[], pileteria.item_input[], pileteria.imagen_input[]
);

CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id INT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'enviado',
  p_observaciones TEXT DEFAULT NULL,
  p_realizado_en TIMESTAMPTZ DEFAULT NOW(),
  p_mediciones pileteria.medicion_input[] DEFAULT '{}',
  p_tareas pileteria.tarea_input[] DEFAULT '{}',
  p_items pileteria.item_input[] DEFAULT '{}',
  p_imagenes pileteria.imagen_input[] DEFAULT '{}'
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_reporte_id BIGINT;
  v_existing_id BIGINT;
  v_piletero_id UUID;
  v_medicion pileteria.medicion_input;
  v_tarea pileteria.tarea_input;
  v_item pileteria.item_input;
  v_imagen pileteria.imagen_input;
  v_mediciones_count INT := 0;
  v_tareas_count INT := 0;
  v_items_count INT := 0;
  v_imagenes_count INT := 0;
BEGIN
  -- Obtener el piletero_id del usuario autenticado
  v_piletero_id := auth.uid();
  
  IF v_piletero_id IS NULL THEN
    RAISE EXCEPTION 'Usuario no autenticado';
  END IF;

  -- ==========================================================================
  -- IDEMPOTENCIA: Verificar si ya existe el reporte
  -- ==========================================================================
  SELECT id INTO v_existing_id
  FROM pileteria.reportes
  WHERE client_local_id = p_client_local_id;
  
  IF v_existing_id IS NOT NULL THEN
    RETURN json_build_object(
      'success', true,
      'reporte_id', v_existing_id,
      'already_exists', true,
      'message', 'Reporte ya existía'
    );
  END IF;

  -- ==========================================================================
  -- INSERT PRINCIPAL: Reporte (sin mediciones hardcodeadas)
  -- ==========================================================================
  INSERT INTO pileteria.reportes (
    piscina_id,
    piletero_id,
    estado,
    observaciones,
    realizado_en,
    client_local_id
  ) VALUES (
    p_piscina_id,
    v_piletero_id,
    p_estado::pileteria.estado_reporte,
    p_observaciones,
    p_realizado_en,
    p_client_local_id
  )
  RETURNING id INTO v_reporte_id;

  -- ==========================================================================
  -- INSERT: Mediciones (sistema flexible)
  -- ==========================================================================
  IF array_length(p_mediciones, 1) > 0 THEN
    FOREACH v_medicion IN ARRAY p_mediciones
    LOOP
      INSERT INTO pileteria.reporte_mediciones (
        reporte_id,
        medicion_tipo_id,
        valor_decimal,
        valor_entero,
        valor_enum
      ) VALUES (
        v_reporte_id,
        v_medicion.medicion_tipo_id,
        v_medicion.valor_decimal,
        v_medicion.valor_entero,
        v_medicion.valor_enum
      );
      v_mediciones_count := v_mediciones_count + 1;
    END LOOP;
  END IF;

  -- ==========================================================================
  -- INSERT: Tareas
  -- ==========================================================================
  IF array_length(p_tareas, 1) > 0 THEN
    FOREACH v_tarea IN ARRAY p_tareas
    LOOP
      INSERT INTO pileteria.reporte_tareas (
        reporte_id,
        tarea_id,
        observacion
      ) VALUES (
        v_reporte_id,
        v_tarea.tarea_id,
        v_tarea.observacion
      );
      v_tareas_count := v_tareas_count + 1;
    END LOOP;
  END IF;

  -- ==========================================================================
  -- INSERT: Items/Productos
  -- ==========================================================================
  IF array_length(p_items, 1) > 0 THEN
    FOREACH v_item IN ARRAY p_items
    LOOP
      INSERT INTO pileteria.reporte_items (
        reporte_id,
        item_id,
        cantidad_usada,
        marca_snapshot
      ) VALUES (
        v_reporte_id,
        v_item.item_id,
        v_item.cantidad,
        v_item.marca_snapshot
      );
      v_items_count := v_items_count + 1;
    END LOOP;
  END IF;

  -- ==========================================================================
  -- INSERT: Imágenes
  -- ==========================================================================
  IF array_length(p_imagenes, 1) > 0 THEN
    FOREACH v_imagen IN ARRAY p_imagenes
    LOOP
      INSERT INTO pileteria.reporte_imagenes (
        reporte_id,
        url
      ) VALUES (
        v_reporte_id,
        v_imagen.url
      );
      v_imagenes_count := v_imagenes_count + 1;
    END LOOP;
  END IF;

  -- ==========================================================================
  -- RETORNO
  -- ==========================================================================
  RETURN json_build_object(
    'success', true,
    'reporte_id', v_reporte_id,
    'already_exists', false,
    'mediciones_count', v_mediciones_count,
    'tareas_count', v_tareas_count,
    'items_count', v_items_count,
    'imagenes_count', v_imagenes_count
  );

EXCEPTION
  WHEN OTHERS THEN
    RAISE EXCEPTION 'Error en submit_reporte: %', SQLERRM;
END;
$$;

-- Permisos (con firma específica para evitar ambigüedad)
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ,
  pileteria.medicion_input[], pileteria.tarea_input[], pileteria.item_input[], pileteria.imagen_input[]
) TO authenticated;

COMMENT ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ,
  pileteria.medicion_input[], pileteria.tarea_input[], pileteria.item_input[], pileteria.imagen_input[]
) IS 
  'Inserta un reporte completo atómicamente. Las mediciones se guardan en reporte_mediciones.';
