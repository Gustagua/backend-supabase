-- =============================================================================
-- Migración: Añadir productos a reportes existentes
-- Fecha: 2026-02-05
-- Descripción: Permite que un piletero añada productos a un reporte ya subido
--              dentro de las primeras 24 horas.
-- =============================================================================

-- 1. Agregar campo added_at a reporte_items
-- Si es NULL, el producto fue agregado con el reporte original.
-- Si tiene valor, fue agregado posteriormente.
ALTER TABLE pileteria.reporte_items
  ADD COLUMN IF NOT EXISTS added_at TIMESTAMPTZ DEFAULT NULL;

COMMENT ON COLUMN pileteria.reporte_items.added_at IS 
  'Timestamp de cuando se agregó el producto posteriormente. NULL = agregado con el reporte original.';

-- 2. Crear índice para queries de items añadidos posteriormente
CREATE INDEX IF NOT EXISTS idx_reporte_items_added_at
  ON pileteria.reporte_items (reporte_id)
  WHERE added_at IS NOT NULL;

-- =============================================================================
-- 3. Función RPC para añadir producto a reporte existente
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.add_product_to_report(
  p_reporte_id BIGINT,
  p_item_id BIGINT,
  p_cantidad_usada NUMERIC,
  p_nombre_snapshot TEXT,
  p_marca_snapshot TEXT,
  p_added_at TIMESTAMPTZ,
  p_client_local_id TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pileteria, stock, worker, public
AS $$
DECLARE
  v_reporte RECORD;
  v_user_id UUID;
  v_existing_item RECORD;
  v_result JSONB;
BEGIN
  -- Obtener el usuario actual
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'NOT_AUTHENTICATED',
      'message', 'Usuario no autenticado'
    );
  END IF;

  -- Obtener el reporte y verificar permisos
  SELECT 
    r.id, 
    r.piletero_id, 
    r.realizado_en,
    r.revisor_id,
    r.revisado_en
  INTO v_reporte
  FROM pileteria.reportes r
  WHERE r.id = p_reporte_id;

  IF v_reporte IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'REPORT_NOT_FOUND',
      'message', 'Reporte no encontrado'
    );
  END IF;

  -- Verificar que el reporte pertenece al piletero actual
  IF v_reporte.piletero_id != v_user_id THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'NOT_OWNER',
      'message', 'Solo el piletero que creó el reporte puede agregar productos'
    );
  END IF;

  -- Verificar que no han pasado más de 24 horas desde la creación
  IF (NOW() - v_reporte.realizado_en) > INTERVAL '24 hours' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'EXPIRED',
      'message', 'Han pasado más de 24 horas desde la creación del reporte'
    );
  END IF;

  -- Verificar idempotencia si se proporciona client_local_id
  IF p_client_local_id IS NOT NULL THEN
    SELECT * INTO v_existing_item
    FROM pileteria.reporte_items ri
    WHERE ri.reporte_id = p_reporte_id
      AND ri.item_id = p_item_id
      AND ri.added_at IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM pileteria.reportes r 
        WHERE r.id = ri.reporte_id 
        AND r.metadata->>'last_add_product_local_id' = p_client_local_id
      );
    
    IF v_existing_item IS NOT NULL THEN
      RETURN jsonb_build_object(
        'success', true,
        'idempotent', true,
        'message', 'Producto ya agregado (idempotente)',
        'item', row_to_json(v_existing_item)
      );
    END IF;
  END IF;

  -- Insertar o actualizar el producto (ON CONFLICT para manejar si ya existe el item)
  INSERT INTO pileteria.reporte_items (
    reporte_id,
    item_id,
    cantidad_usada,
    nombre_snapshot,
    marca_snapshot,
    added_at
  )
  VALUES (
    p_reporte_id,
    p_item_id,
    p_cantidad_usada,
    p_nombre_snapshot,
    p_marca_snapshot,
    p_added_at
  )
  ON CONFLICT (reporte_id, item_id) DO UPDATE SET
    cantidad_usada = COALESCE(pileteria.reporte_items.cantidad_usada, 0) + p_cantidad_usada,
    added_at = COALESCE(pileteria.reporte_items.added_at, p_added_at);

  -- Marcar el reporte como no revisado (limpiar revisión previa)
  UPDATE pileteria.reportes
  SET 
    revisor_id = NULL,
    revisado_en = NULL,
    updated_at = NOW(),
    metadata = metadata || jsonb_build_object('last_add_product_local_id', p_client_local_id)
  WHERE id = p_reporte_id
    AND revisor_id IS NOT NULL; -- Solo si estaba revisado

  -- Retornar éxito
  RETURN jsonb_build_object(
    'success', true,
    'idempotent', false,
    'message', 'Producto agregado correctamente',
    'reporte_id', p_reporte_id,
    'item_id', p_item_id,
    'cantidad_usada', p_cantidad_usada,
    'added_at', p_added_at,
    'revision_cleared', v_reporte.revisor_id IS NOT NULL
  );

EXCEPTION
  WHEN foreign_key_violation THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INVALID_ITEM',
      'message', 'El producto especificado no existe'
    );
  WHEN OTHERS THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'INTERNAL_ERROR',
      'message', SQLERRM
    );
END;
$$;

COMMENT ON FUNCTION pileteria.add_product_to_report IS 
'Añade un producto a un reporte existente. Validaciones:
- Solo el piletero dueño puede agregar
- Máximo 24 horas desde creación del reporte
- Limpia la revisión si el reporte estaba revisado
- Idempotente via client_local_id';

-- Grants
GRANT EXECUTE ON FUNCTION pileteria.add_product_to_report TO authenticated;

-- =============================================================================
-- 4. Función helper para verificar si se puede agregar producto
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.can_add_product_to_report(p_reporte_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pileteria, worker, public
AS $$
DECLARE
  v_reporte RECORD;
  v_user_id UUID;
  v_hours_remaining NUMERIC;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object(
      'can_add', false,
      'reason', 'NOT_AUTHENTICATED'
    );
  END IF;

  SELECT 
    r.id, 
    r.piletero_id, 
    r.realizado_en,
    EXTRACT(EPOCH FROM (INTERVAL '24 hours' - (NOW() - r.realizado_en))) / 3600 AS hours_left
  INTO v_reporte
  FROM pileteria.reportes r
  WHERE r.id = p_reporte_id;

  IF v_reporte IS NULL THEN
    RETURN jsonb_build_object(
      'can_add', false,
      'reason', 'REPORT_NOT_FOUND'
    );
  END IF;

  IF v_reporte.piletero_id != v_user_id THEN
    RETURN jsonb_build_object(
      'can_add', false,
      'reason', 'NOT_OWNER'
    );
  END IF;

  IF v_reporte.hours_left <= 0 THEN
    RETURN jsonb_build_object(
      'can_add', false,
      'reason', 'EXPIRED',
      'hours_ago', ABS(v_reporte.hours_left)
    );
  END IF;

  RETURN jsonb_build_object(
    'can_add', true,
    'hours_remaining', ROUND(v_reporte.hours_left::numeric, 1),
    'deadline', v_reporte.realizado_en + INTERVAL '24 hours'
  );
END;
$$;

COMMENT ON FUNCTION pileteria.can_add_product_to_report IS 
'Verifica si el usuario actual puede agregar productos al reporte. Retorna horas restantes.';

GRANT EXECUTE ON FUNCTION pileteria.can_add_product_to_report TO authenticated;
