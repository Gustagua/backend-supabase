-- =============================================================================
-- MIGRACIÓN: Fix submit_reporte con reporte_tareas sin observacion
-- =============================================================================
-- Contexto:
-- - 20260202210001_drop_reporte_tareas_observacion.sql eliminó la columna
--   pileteria.reporte_tareas.observacion.
-- - La función RPC pileteria.submit_reporte seguía intentando insertar esa
--   columna, provocando que la RPC retorne success=false.
--
-- Esta migración actualiza la función para insertar solo (reporte_id, tarea_id)
-- y seguir aceptando el campo observacion en el JSON (se ignora).
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id INT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'regular',
  p_observaciones TEXT DEFAULT NULL,
  p_realizado_en TIMESTAMPTZ DEFAULT NOW(),
  p_mediciones JSON DEFAULT '[]'::JSON,
  p_tareas JSON DEFAULT '[]'::JSON,
  p_items JSON DEFAULT '[]'::JSON,
  p_imagenes JSON DEFAULT '[]'::JSON
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_reporte_id BIGINT;
  v_existing_id BIGINT;
  v_piletero_id UUID;
  v_medicion RECORD;
  v_tarea RECORD;
  v_item RECORD;
  v_imagen RECORD;
  v_mediciones_count INT := 0;
  v_tareas_count INT := 0;
  v_items_count INT := 0;
  v_imagenes_count INT := 0;
  v_estado pileteria.estado_piscina;
BEGIN
  v_piletero_id := auth.uid();

  IF v_piletero_id IS NULL THEN
    RAISE EXCEPTION 'Usuario no autenticado';
  END IF;

  -- Validar y convertir estado
  BEGIN
    v_estado := p_estado::pileteria.estado_piscina;
  EXCEPTION WHEN invalid_text_representation THEN
    v_estado := 'regular'::pileteria.estado_piscina;
  END;

  -- IDEMPOTENCIA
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

  -- INSERT PRINCIPAL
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
    v_estado,
    p_observaciones,
    p_realizado_en,
    p_client_local_id
  )
  RETURNING id INTO v_reporte_id;

  -- Mediciones (desde JSON)
  FOR v_medicion IN
    SELECT *
    FROM json_to_recordset(p_mediciones)
      AS x(medicion_tipo_id INT, valor_decimal NUMERIC, valor_entero INT, valor_enum VARCHAR(50))
  LOOP
    -- Ignorar mediciones de estado_piscina (tipo_id=6) si llegan
    IF v_medicion.medicion_tipo_id = 6 THEN
      CONTINUE;
    END IF;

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

  -- Tareas (desde JSON)
  FOR v_tarea IN
    SELECT *
    FROM json_to_recordset(p_tareas)
      AS x(tarea_id INT, observacion TEXT)
  LOOP
    INSERT INTO pileteria.reporte_tareas (
      reporte_id,
      tarea_id
    ) VALUES (
      v_reporte_id,
      v_tarea.tarea_id
    );

    v_tareas_count := v_tareas_count + 1;
  END LOOP;

  -- Items/Productos (desde JSON)
  FOR v_item IN
    SELECT *
    FROM json_to_recordset(p_items)
      AS x(item_id INT, cantidad NUMERIC, precio_unitario NUMERIC, marca_snapshot TEXT)
  LOOP
    INSERT INTO pileteria.reporte_items (
      reporte_id,
      item_id,
      cantidad_usada
    ) VALUES (
      v_reporte_id,
      v_item.item_id,
      v_item.cantidad
    );

    v_items_count := v_items_count + 1;
  END LOOP;

  -- Imágenes (desde JSON)
  FOR v_imagen IN
    SELECT *
    FROM json_to_recordset(p_imagenes)
      AS x(url TEXT)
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

  RETURN json_build_object(
    'success', true,
    'reporte_id', v_reporte_id,
    'already_exists', false,
    'counts', json_build_object(
      'mediciones', v_mediciones_count,
      'tareas', v_tareas_count,
      'items', v_items_count,
      'imagenes', v_imagenes_count
    )
  );

EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object(
    'success', false,
    'error', SQLERRM,
    'detail', SQLSTATE
  );
END;
$$;
