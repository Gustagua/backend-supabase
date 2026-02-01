-- =============================================================================
-- MIGRACIÓN: Cambiar estado_reporte a estado de piscina
-- =============================================================================
-- El campo `estado` en reportes debe guardar el estado de la piscina
-- (muy_malo, malo, regular, bueno, excelente), NO el ciclo de vida del reporte.
-- 
-- El ciclo de vida (borrador, enviado, etc.) solo tiene sentido localmente.
-- En el servidor, si el reporte existe, ya fue "enviado".
-- =============================================================================

-- 1. Crear nuevo enum para estado de piscina
CREATE TYPE pileteria.estado_piscina AS ENUM (
  'muy_malo',
  'malo', 
  'regular',
  'bueno',
  'excelente'
);

-- 2. Agregar columna temporal con nuevo tipo
ALTER TABLE pileteria.reportes 
  ADD COLUMN estado_nuevo pileteria.estado_piscina;

-- 3. Migrar datos existentes (todos los reportes existentes van a 'regular' por defecto)
-- Si hay datos en reporte_mediciones con estado_piscina (tipo_id=6), usarlos
UPDATE pileteria.reportes r
SET estado_nuevo = COALESCE(
  (
    SELECT rm.valor_enum::pileteria.estado_piscina
    FROM pileteria.reporte_mediciones rm
    WHERE rm.reporte_id = r.id 
      AND rm.medicion_tipo_id = 6  -- estado_piscina
      AND rm.valor_enum IS NOT NULL
    LIMIT 1
  ),
  'regular'::pileteria.estado_piscina
);

-- 4. Eliminar políticas que dependen de la columna estado antes de dropearla
DROP POLICY IF EXISTS "Supervisor actualiza estado de reportes" ON pileteria.reportes;
DROP POLICY IF EXISTS "pileteria_reportes_update_authenticated" ON pileteria.reportes;

-- 5. Eliminar columna vieja y renombrar nueva
ALTER TABLE pileteria.reportes DROP COLUMN estado;
ALTER TABLE pileteria.reportes RENAME COLUMN estado_nuevo TO estado;

-- 6. Hacer NOT NULL con default
ALTER TABLE pileteria.reportes 
  ALTER COLUMN estado SET NOT NULL,
  ALTER COLUMN estado SET DEFAULT 'regular'::pileteria.estado_piscina;

-- 7. Recrear política de update para supervisores (ya no depende del valor de estado)
CREATE POLICY "Supervisor actualiza reportes"
ON pileteria.reportes FOR UPDATE TO authenticated
USING (
  public.is_supervisor_pileteria()
  AND piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

-- 8. Eliminar el enum viejo (estado_reporte)
DROP TYPE IF EXISTS pileteria.estado_reporte;

-- 7. Eliminar la medición tipo estado_piscina (ya no se usa como medición)
DELETE FROM pileteria.propiedad_mediciones 
WHERE medicion_tipo_id = (SELECT id FROM pileteria.medicion_tipos WHERE codigo = 'estado_piscina');

DELETE FROM pileteria.reporte_mediciones 
WHERE medicion_tipo_id = (SELECT id FROM pileteria.medicion_tipos WHERE codigo = 'estado_piscina');

DELETE FROM pileteria.medicion_tipos WHERE codigo = 'estado_piscina';

-- =============================================================================
-- ACTUALIZAR FUNCIÓN submit_reporte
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
  -- Obtener el piletero_id del usuario autenticado
  v_piletero_id := auth.uid();
  
  IF v_piletero_id IS NULL THEN
    RAISE EXCEPTION 'Usuario no autenticado';
  END IF;

  -- Validar y convertir estado
  BEGIN
    v_estado := p_estado::pileteria.estado_piscina;
  EXCEPTION WHEN invalid_text_representation THEN
    -- Si no es válido, usar 'regular' por defecto
    v_estado := 'regular'::pileteria.estado_piscina;
  END;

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
    v_estado,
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
      cantidad_usada
    ) VALUES (
      v_reporte_id,
      v_item.item_id,
      v_item.cantidad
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
  -- RETURN: Resultado exitoso
  -- ==========================================================================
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

-- Comentarios
COMMENT ON TYPE pileteria.estado_piscina IS 
  'Estado visual/calidad de la piscina según evaluación del piletero';

COMMENT ON COLUMN pileteria.reportes.estado IS 
  'Estado de la piscina: muy_malo, malo, regular, bueno, excelente';
