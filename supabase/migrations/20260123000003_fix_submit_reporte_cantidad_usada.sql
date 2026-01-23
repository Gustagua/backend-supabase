-- Fix: Corregir nombre de columna cantidad -> cantidad_usada en submit_reporte RPC
-- El RPC usaba 'cantidad' pero la tabla tiene 'cantidad_usada'
-- También elimina overloads anteriores para evitar PGRST203 (ambiguity)

-- Eliminar TODAS las versiones de la función
DROP FUNCTION IF EXISTS pileteria.submit_reporte(
  BIGINT, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, INTEGER, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
);

-- Eliminar versión con tipos custom (de migraciones 20260123000001 y 20260123000002)
DROP FUNCTION IF EXISTS pileteria.submit_reporte(
  INTEGER, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, INTEGER, TEXT, TIMESTAMPTZ,
  pileteria.medicion_input[], pileteria.tarea_input[], pileteria.item_input[], pileteria.imagen_input[]
);

CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id BIGINT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'enviado',
  p_reactivo_ph NUMERIC DEFAULT NULL,
  p_reactivo_cloro NUMERIC DEFAULT NULL,
  p_sal_ppm NUMERIC DEFAULT NULL,
  p_temperatura NUMERIC DEFAULT NULL,
  p_porcentaje_produccion INTEGER DEFAULT NULL,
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
SET search_path = pileteria, pg_temp
AS $$
DECLARE
  v_piletero_id UUID;
  v_reporte_id BIGINT;
  v_existing_id BIGINT;
  v_medicion RECORD;
  v_tarea RECORD;
  v_item RECORD;
  v_imagen RECORD;
  v_mediciones_count INT := 0;
  v_tareas_count INT := 0;
  v_items_count INT := 0;
  v_imagenes_count INT := 0;
BEGIN
  -- Obtener UUID del usuario autenticado
  v_piletero_id := auth.uid();
  IF v_piletero_id IS NULL THEN
    RAISE EXCEPTION 'Usuario no autenticado';
  END IF;

  -- ==========================================================================
  -- IDEMPOTENCIA: Verificar si ya existe un reporte con este client_local_id
  -- ==========================================================================
  IF p_client_local_id IS NOT NULL THEN
    SELECT id INTO v_existing_id 
    FROM pileteria.reportes 
    WHERE client_local_id = p_client_local_id;
    
    IF v_existing_id IS NOT NULL THEN
      -- Ya existe, retornar el ID existente
      RETURN json_build_object(
        'reporte_id', v_existing_id,
        'created', false,
        'message', 'Reporte ya existía (idempotente)'
      );
    END IF;
  END IF;

  -- ==========================================================================
  -- INSERT PRINCIPAL: Reporte
  -- ==========================================================================
  BEGIN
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
      p_estado::pileteria.estado_reporte,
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
  EXCEPTION
    WHEN others THEN
      RAISE EXCEPTION 'Error al insertar reporte: %', SQLERRM;
  END;

  -- ==========================================================================
  -- INSERT: Mediciones
  -- ==========================================================================
  IF json_array_length(p_mediciones) > 0 THEN
    BEGIN
      FOR v_medicion IN SELECT * FROM json_to_recordset(p_mediciones) AS x(
        medicion_tipo_id BIGINT,
        valor_decimal NUMERIC,
        valor_entero INTEGER,
        valor_enum TEXT
      )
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
    EXCEPTION
      WHEN others THEN
        RAISE EXCEPTION 'Error al insertar mediciones: %', SQLERRM;
    END;
  END IF;

  -- ==========================================================================
  -- INSERT: Tareas
  -- ==========================================================================
  IF json_array_length(p_tareas) > 0 THEN
    BEGIN
      FOR v_tarea IN SELECT * FROM json_to_recordset(p_tareas) AS x(
        tarea_id BIGINT,
        observacion TEXT
      )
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
    EXCEPTION
      WHEN others THEN
        RAISE EXCEPTION 'Error al insertar tareas: %', SQLERRM;
    END;
  END IF;

  -- ==========================================================================
  -- INSERT: Items (productos usados) - FIX: usar cantidad_usada
  -- ==========================================================================
  IF json_array_length(p_items) > 0 THEN
    BEGIN
      FOR v_item IN SELECT * FROM json_to_recordset(p_items) AS x(
        item_id BIGINT,
        cantidad NUMERIC,
        precio_unitario NUMERIC,
        marca_snapshot TEXT
      )
      LOOP
        INSERT INTO pileteria.reporte_items (
          reporte_id,
          item_id,
          cantidad_usada,  -- FIX: columna correcta
          marca_snapshot
        ) VALUES (
          v_reporte_id,
          v_item.item_id,
          v_item.cantidad,  -- El JSON sigue usando 'cantidad' por compatibilidad
          v_item.marca_snapshot
        );
        v_items_count := v_items_count + 1;
      END LOOP;
    EXCEPTION
      WHEN others THEN
        RAISE EXCEPTION 'Error al insertar items: %', SQLERRM;
    END;
  END IF;

  -- ==========================================================================
  -- INSERT: Imágenes
  -- ==========================================================================
  IF json_array_length(p_imagenes) > 0 THEN
    BEGIN
      FOR v_imagen IN SELECT * FROM json_to_recordset(p_imagenes) AS x(url TEXT)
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
    EXCEPTION
      WHEN others THEN
        RAISE EXCEPTION 'Error al insertar imágenes: %', SQLERRM;
    END;
  END IF;

  -- ==========================================================================
  -- RETORNO: Resultado exitoso
  -- ==========================================================================
  RETURN json_build_object(
    'reporte_id', v_reporte_id,
    'created', true,
    'mediciones_count', v_mediciones_count,
    'tareas_count', v_tareas_count,
    'items_count', v_items_count,
    'imagenes_count', v_imagenes_count
  );
END;
$$;

-- Permisos (especificar firma completa)
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte(
  BIGINT, TEXT, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, INTEGER, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) TO authenticated;
