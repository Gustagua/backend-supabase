-- =============================================================================
-- MIGRACIÓN: Hacer submit_reporte compatible con JSON (PostgREST/Supabase)
-- =============================================================================
-- PostgREST no puede convertir arrays JSON a tipos composite de Postgres.
-- Esta migración crea una versión de la RPC que acepta JSON y hace la
-- conversión internamente.
-- =============================================================================

-- Eliminar versión anterior
DROP FUNCTION IF EXISTS pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ,
  pileteria.medicion_input[], pileteria.tarea_input[], 
  pileteria.item_input[], pileteria.imagen_input[]
);

-- Nueva versión que acepta JSON
CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id INT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'enviado',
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
  -- INSERT PRINCIPAL: Reporte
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
  -- INSERT: Mediciones (desde JSON)
  -- ==========================================================================
  FOR v_medicion IN SELECT * FROM json_to_recordset(p_mediciones) 
    AS x(medicion_tipo_id INT, valor_decimal NUMERIC, valor_entero INT, valor_enum VARCHAR(50))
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

  -- ==========================================================================
  -- INSERT: Tareas (desde JSON)
  -- ==========================================================================
  FOR v_tarea IN SELECT * FROM json_to_recordset(p_tareas)
    AS x(tarea_id INT, observacion TEXT)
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

  -- ==========================================================================
  -- INSERT: Items/Productos (desde JSON)
  -- ==========================================================================
  FOR v_item IN SELECT * FROM json_to_recordset(p_items)
    AS x(item_id INT, cantidad NUMERIC, precio_unitario NUMERIC, marca_snapshot TEXT)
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

  -- ==========================================================================
  -- INSERT: Imágenes (desde JSON)
  -- ==========================================================================
  FOR v_imagen IN SELECT * FROM json_to_recordset(p_imagenes)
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

-- Permisos
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) TO authenticated;

COMMENT ON FUNCTION pileteria.submit_reporte IS 
  'Inserta un reporte completo atómicamente. Acepta JSON para compatibilidad con PostgREST.';
