-- =============================================================================
-- MIGRACIÓN: Función RPC para subir reportes atómicamente
-- =============================================================================
-- Esta función recibe todo el payload del reporte y lo inserta en una
-- transacción. Si CUALQUIER parte falla, se hace rollback completo.
-- =============================================================================

-- Tipo para mediciones en el payload
DROP TYPE IF EXISTS pileteria.medicion_input CASCADE;
CREATE TYPE pileteria.medicion_input AS (
  medicion_tipo_id INT,
  valor_decimal DECIMAL,
  valor_entero INT,
  valor_enum VARCHAR(50)
);

-- Tipo para tareas en el payload
DROP TYPE IF EXISTS pileteria.tarea_input CASCADE;
CREATE TYPE pileteria.tarea_input AS (
  tarea_id INT,
  observacion TEXT
);

-- Tipo para items/productos en el payload
DROP TYPE IF EXISTS pileteria.item_input CASCADE;
CREATE TYPE pileteria.item_input AS (
  item_id INT,
  cantidad DECIMAL,
  precio_unitario DECIMAL,
  marca_snapshot TEXT
);

-- Tipo para imágenes en el payload
DROP TYPE IF EXISTS pileteria.imagen_input CASCADE;
CREATE TYPE pileteria.imagen_input AS (
  url TEXT
);

-- =============================================================================
-- FUNCIÓN PRINCIPAL: submit_reporte
-- =============================================================================
-- Inserta un reporte completo atómicamente.
-- Si el reporte ya existe (por client_local_id), retorna el ID existente.
-- Si cualquier insert falla, se hace rollback de TODO.
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id INT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'enviado',
  p_reactivo_ph DECIMAL DEFAULT NULL,
  p_reactivo_cloro DECIMAL DEFAULT NULL,
  p_sal_ppm DECIMAL DEFAULT NULL,
  p_temperatura DECIMAL DEFAULT NULL,
  p_porcentaje_produccion INT DEFAULT NULL,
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
    -- Ya existe, retornar sin hacer nada
    RETURN json_build_object(
      'success', true,
      'reporte_id', v_existing_id,
      'already_exists', true,
      'message', 'Reporte ya existía'
    );
  END IF;

  -- ==========================================================================
  -- INSERT PRINCIPAL: Reporte
  -- ==========================================================================
  INSERT INTO pileteria.reportes (
    piscina_id,
    piletero_id,
    estado,
    reactivo_ph,
    reactivo_cloro,
    sal_ppm,
    temperatura,
    porcentaje_produccion,
    observaciones,
    realizado_en,
    client_local_id
  ) VALUES (
    p_piscina_id,
    v_piletero_id,
    p_estado,
    p_reactivo_ph,
    p_reactivo_cloro,
    p_sal_ppm,
    p_temperatura,
    p_porcentaje_produccion,
    p_observaciones,
    p_realizado_en,
    p_client_local_id
  )
  RETURNING id INTO v_reporte_id;

  -- ==========================================================================
  -- INSERT: Mediciones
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
        cantidad,
        precio_unitario,
        marca_snapshot
      ) VALUES (
        v_reporte_id,
        v_item.item_id,
        v_item.cantidad,
        v_item.precio_unitario,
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
  -- RETORNO EXITOSO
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
    -- Cualquier error hace rollback automático de toda la transacción
    RAISE EXCEPTION 'Error al insertar reporte: %', SQLERRM;
END;
$$;

-- Permisos
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte TO authenticated;

-- Comentario
COMMENT ON FUNCTION pileteria.submit_reporte IS 
'Inserta un reporte completo (con mediciones, tareas, items, imágenes) en una 
transacción atómica. Si cualquier parte falla, se hace rollback de TODO.
Soporta idempotencia via client_local_id.';
