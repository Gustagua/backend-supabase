-- =============================================================================
-- Migración: add_product_to_report idempotente y ultima_ejecucion que solo avanza
-- Issue #37 (SYNC-09; defectos D-21 y D-19 parcial)
--
-- 1. D-21: la marca de idempotencia de add_product_to_report vivía en un UPDATE
--    condicional (solo si el reporte estaba revisado), así que un reintento sobre
--    un reporte sin revisar volvía a sumar la cantidad. Ahora cada operación
--    aplicada queda registrada en pileteria.reporte_item_ops con clave
--    (piletero_id, client_local_id): un reintento devuelve el resultado anterior
--    sin sumar, haya estado el reporte revisado o no.
-- 2. D-19 (parcial): el disparador de reporte_tareas pisaba ultima_ejecucion con
--    la fecha del reporte que llega, aunque fuera más vieja. Ahora solo avanza.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Operaciones de "agregar producto" ya aplicadas
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS pileteria.reporte_item_ops (
  piletero_id     UUID        NOT NULL REFERENCES worker.profiles(id) ON DELETE CASCADE,
  client_local_id TEXT        NOT NULL,
  reporte_id      BIGINT      NOT NULL REFERENCES pileteria.reportes(id) ON DELETE CASCADE,
  item_id         BIGINT      NOT NULL,
  resultado       JSONB       NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (piletero_id, client_local_id)
);

CREATE INDEX IF NOT EXISTS idx_reporte_item_ops_reporte
  ON pileteria.reporte_item_ops (reporte_id);

COMMENT ON TABLE pileteria.reporte_item_ops IS
  'Operaciones add_product_to_report ya aplicadas, por (piletero_id, client_local_id). Garantiza que un reintento no vuelva a sumar. Solo la escribe la RPC (SECURITY DEFINER).';

ALTER TABLE pileteria.reporte_item_ops ENABLE ROW LEVEL SECURITY;

-- Nadie escribe directo: ni anon ni authenticated tienen DML. El piletero solo puede leer las suyas.
REVOKE ALL ON pileteria.reporte_item_ops FROM PUBLIC, anon, authenticated;
GRANT SELECT ON pileteria.reporte_item_ops TO authenticated;

DROP POLICY IF EXISTS reporte_item_ops_select_propias ON pileteria.reporte_item_ops;
CREATE POLICY reporte_item_ops_select_propias ON pileteria.reporte_item_ops
  FOR SELECT TO authenticated
  USING (piletero_id = (SELECT public.current_uid()));

-- -----------------------------------------------------------------------------
-- 2. add_product_to_report idempotente por (piletero, p_client_local_id)
-- -----------------------------------------------------------------------------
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
SET search_path = ''
AS $$
DECLARE
  v_reporte RECORD;
  v_user_id UUID;
  v_previo JSONB;
  v_result JSONB;
  v_insertada INT;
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

  -- Idempotencia: si esta operación ya se aplicó, devolver el resultado anterior sin sumar.
  -- Va antes de las demás validaciones: un reintento cuya respuesta se perdió tiene que
  -- terminar en «ya estaba» aunque en el medio hayan pasado las 24 horas.
  IF p_client_local_id IS NOT NULL THEN
    SELECT o.resultado INTO v_previo
    FROM pileteria.reporte_item_ops o
    WHERE o.piletero_id = v_user_id
      AND o.client_local_id = p_client_local_id;

    IF v_previo IS NOT NULL THEN
      RETURN v_previo || jsonb_build_object(
        'idempotent', true,
        'message', 'Producto ya agregado (idempotente)'
      );
    END IF;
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

  v_result := jsonb_build_object(
    'success', true,
    'idempotent', false,
    'message', 'Producto agregado correctamente',
    'reporte_id', p_reporte_id,
    'item_id', p_item_id,
    'cantidad_usada', p_cantidad_usada,
    'added_at', p_added_at,
    'revision_cleared', v_reporte.revisor_id IS NOT NULL
  );

  -- Registrar la operación antes de sumar. La clave primaria serializa dos llamadas
  -- concurrentes con el mismo id: la segunda espera, no inserta y devuelve el resultado
  -- de la primera. Si la suma falla, el bloque EXCEPTION deshace también este registro.
  IF p_client_local_id IS NOT NULL THEN
    INSERT INTO pileteria.reporte_item_ops (piletero_id, client_local_id, reporte_id, item_id, resultado)
    VALUES (v_user_id, p_client_local_id, p_reporte_id, p_item_id, v_result)
    ON CONFLICT (piletero_id, client_local_id) DO NOTHING;
    GET DIAGNOSTICS v_insertada = ROW_COUNT;

    IF v_insertada = 0 THEN
      SELECT o.resultado INTO v_previo
      FROM pileteria.reporte_item_ops o
      WHERE o.piletero_id = v_user_id
        AND o.client_local_id = p_client_local_id;

      RETURN v_previo || jsonb_build_object(
        'idempotent', true,
        'message', 'Producto ya agregado (idempotente)'
      );
    END IF;
  END IF;

  -- Insertar o sumar el producto (ON CONFLICT para manejar si el item ya está en el reporte)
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
    updated_at = NOW()
  WHERE id = p_reporte_id
    AND revisor_id IS NOT NULL; -- Solo si estaba revisado

  RETURN v_result;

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
- Idempotente por (piletero, p_client_local_id), con el reporte revisado o sin revisar: un reintento devuelve el resultado anterior (idempotent=true) sin volver a sumar';

-- Los privilegios no cambian con CREATE OR REPLACE; se reafirman por claridad.
REVOKE EXECUTE ON FUNCTION pileteria.add_product_to_report(bigint, bigint, numeric, text, text, timestamptz, text) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.add_product_to_report(bigint, bigint, numeric, text, text, timestamptz, text) TO authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 3. ultima_ejecucion solo avanza (un reporte con fecha anterior no la hace retroceder)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pileteria.trg_update_ultima_ejecucion()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  UPDATE pileteria.tareas_piscina tp
  SET ultima_ejecucion = r.realizado_en
  FROM pileteria.reportes r
  WHERE tp.tarea_id = NEW.tarea_id
    AND tp.piscina_id = r.piscina_id
    AND r.id = NEW.reporte_id
    AND (tp.ultima_ejecucion IS NULL OR tp.ultima_ejecucion < r.realizado_en);

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION pileteria.trg_update_ultima_ejecucion() IS
  'Actualiza ultima_ejecucion en tareas_piscina cuando se registra una tarea en un reporte. Solo avanza: un reporte con fecha anterior no la hace retroceder.';
