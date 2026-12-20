-- =============================================================================
-- Migración: RPC pileteria.submit_reporte_v2 con contrato de errores, ids de foto e idempotencia por usuario
-- Issue #40 (SYNC-11; defectos D-07, D-08 y D-19 parcial). Contrato: docs-organizacion
-- docs/contrato-sync.md §2.1 y §3; ADR-006 y ADR-007. Decisión de Cristian (18/12/2026), «Rep. y fotos»:
-- primero el reporte y después las fotos.
--
-- `pileteria.submit_reporte` (la actual) NO cambia: las apps instaladas siguen con ella. Esta función es la vía
-- nueva del motor de sincronización:
--   1. Errores reales, con código del contrato (D-07). Forma (contrato §2.1): RAISE EXCEPTION con SQLSTATE
--      propio `PTnnn` (PostgREST responde con el estado HTTP nnn), MESSAGE = código y HINT = texto para el
--      piletero; DETAIL nombra el dato. Nunca `success:false` con HTTP 200.
--   2. Idempotencia por (piletero, client_local_id) (D-08): repetir el envío devuelve el mismo reporte sin
--      cambiar sus datos. Las fotos declaradas que el reporte no conocía se suman; las que ya tenía no se duplican.
--   3. Fotos: el reporte declara los ids de sus fotos (`p_fotos`) y NO espera a que estén subidas. Cada una queda
--      como fila `pendiente` de `pileteria.reporte_imagenes` (sin URL) hasta que sign-upload v3 (#41) la vincule.
--      La respuesta trae el estado de cada foto declarada del reporte.
--   4. Hora del reporte con zona (timestamptz; el teléfono envía UTC) (D-19 parcial).
--   5. La pileta tiene que ser de una cuenta del piletero (o ser admin): `pileta_no_asignada`.
-- =============================================================================

-- 1. reporte_imagenes: id de la foto, clave del objeto y estado de su envío.
--    `url` pasa a admitir NULL solo mientras la foto está pendiente o descartada (una vinculada siempre la tiene).
--    Las filas existentes quedan `vinculada` con su URL: el comportamiento de las apps instaladas no cambia.
ALTER TABLE pileteria.reporte_imagenes
  ADD COLUMN IF NOT EXISTS foto_id     UUID,
  ADD COLUMN IF NOT EXISTS clave       TEXT,
  ADD COLUMN IF NOT EXISTS estado_foto TEXT NOT NULL DEFAULT 'vinculada';

ALTER TABLE pileteria.reporte_imagenes ALTER COLUMN url DROP NOT NULL;

ALTER TABLE pileteria.reporte_imagenes
  ADD CONSTRAINT reporte_imagenes_estado_foto_check
    CHECK (estado_foto IN ('pendiente', 'vinculada', 'descartada')),
  ADD CONSTRAINT reporte_imagenes_url_segun_estado_check
    CHECK (estado_foto <> 'vinculada' OR url IS NOT NULL),
  ADD CONSTRAINT reporte_imagenes_pendiente_con_foto_id_check
    CHECK (estado_foto <> 'pendiente' OR foto_id IS NOT NULL),
  ADD CONSTRAINT reporte_imagenes_reporte_foto_key UNIQUE (reporte_id, foto_id);

COMMENT ON COLUMN pileteria.reporte_imagenes.foto_id IS
  'Id de la foto, generado en el teléfono al capturarla (UUID). NULL en las fotos viejas, que llegaron por URL.';
COMMENT ON COLUMN pileteria.reporte_imagenes.clave IS
  'Clave del objeto en el almacenamiento, armada por el servidor al vincular la foto (sign-upload v3). NULL mientras está pendiente.';
COMMENT ON COLUMN pileteria.reporte_imagenes.estado_foto IS
  'Estado del envío de la foto: pendiente (declarada por el reporte, todavía no llegó; sin URL), vinculada (el servidor la tiene y la unió al reporte) o descartada (el piletero la descartó con constancia).';

-- 1b. Política INSERT: la vía directa del cliente es solo la vieja (foto con URL permitida, ya vinculada y sin id ni
--     clave). foto_id, clave y estado_foto los fija el servidor (submit_reporte_v2 y sign-upload v3, SECURITY DEFINER o
--     service_role): si no, el piletero se insertaría una foto «descartada», «vinculada» sin pasar por el servidor o con
--     la clave de un objeto de otro usuario.
DROP POLICY IF EXISTS pileteria_reporte_imagenes_insert_authenticated ON pileteria.reporte_imagenes;

CREATE POLICY pileteria_reporte_imagenes_insert_authenticated
ON pileteria.reporte_imagenes FOR INSERT TO authenticated
WITH CHECK (
  (
    public.is_admin()
    OR reporte_id IN (
      SELECT id FROM pileteria.reportes
      WHERE piletero_id = (SELECT public.current_uid())
    )
  )
  AND pileteria.imagen_url_valida(url)
  AND foto_id IS NULL
  AND clave IS NULL
  AND estado_foto = 'vinculada'
);

-- 2. La función.
CREATE OR REPLACE FUNCTION pileteria.submit_reporte_v2(
  p_piscina_id      BIGINT,
  p_client_local_id TEXT,
  p_estado          TEXT        DEFAULT 'regular',
  p_observaciones   TEXT        DEFAULT NULL,
  p_realizado_en    TIMESTAMPTZ DEFAULT NULL,
  p_mediciones      JSONB       DEFAULT '[]'::JSONB,
  p_tareas          JSONB       DEFAULT '[]'::JSONB,
  p_items           JSONB       DEFAULT '[]'::JSONB,
  p_fotos           JSONB       DEFAULT '[]'::JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid          UUID := auth.uid();
  v_estado       pileteria.estado_piscina;
  v_reporte_id   BIGINT;
  v_ya_estaba    BOOLEAN := false;
  v_realizado_en TIMESTAMPTZ := COALESCE(p_realizado_en, now());
  v_fotos        UUID[] := '{}';
  v_foto_txt     TEXT;
  v_med          RECORD;
  v_tipo         RECORD;
  v_valor        NUMERIC;
  v_tarea        RECORD;
  v_item         RECORD;
  v_dup          TEXT;
  v_mediciones   INT := 0;
  v_tareas       INT := 0;
  v_items        INT := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'sin_sesion',
      HINT = 'Tu sesión venció. Iniciá sesión de nuevo para enviar lo pendiente.';
  END IF;

  -- ---- Forma de los argumentos: un valor que el servidor nunca va a aceptar es «inválido», no un error interno.
  IF p_piscina_id IS NULL OR p_client_local_id IS NULL OR btrim(p_client_local_id) = '' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
      DETAIL = CASE WHEN p_piscina_id IS NULL THEN 'piscina_id' ELSE 'client_local_id' END,
      HINT = 'Al reporte le falta un dato obligatorio (pileta o clave del reporte). Avisá a soporte.';
  END IF;

  IF p_estado IS NULL OR p_estado NOT IN (
       SELECT e.enumlabel FROM pg_enum e
       WHERE e.enumtypid = 'pileteria.estado_piscina'::regtype) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
      DETAIL = 'estado=' || COALESCE(p_estado, 'NULL'),
      HINT = 'El estado de la pileta del reporte no es válido. Avisá a soporte.';
  END IF;
  v_estado := p_estado::pileteria.estado_piscina;

  IF jsonb_typeof(COALESCE(p_mediciones, 'null'::JSONB)) IS DISTINCT FROM 'array'
     OR jsonb_typeof(COALESCE(p_tareas, 'null'::JSONB)) IS DISTINCT FROM 'array'
     OR jsonb_typeof(COALESCE(p_items, 'null'::JSONB)) IS DISTINCT FROM 'array'
     OR jsonb_typeof(COALESCE(p_fotos, 'null'::JSONB)) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
      DETAIL = 'mediciones, tareas, items y fotos deben ser listas',
      HINT = 'El reporte tiene un dato con formato inválido. Avisá a soporte.';
  END IF;

  -- Ids de fotos: UUID en texto, sin repetir (un id repetido en la misma lista es la misma foto).
  FOR v_foto_txt IN SELECT jsonb_array_elements(p_fotos)::TEXT
  LOOP
    BEGIN
      v_foto_txt := (v_foto_txt::JSONB #>> '{}');
      IF v_foto_txt IS NULL THEN  -- un null de JSON no es un id
        RAISE invalid_text_representation;
      END IF;
      IF NOT (v_foto_txt::UUID = ANY (v_fotos)) THEN
        v_fotos := v_fotos || v_foto_txt::UUID;
      END IF;
    EXCEPTION WHEN invalid_text_representation OR data_exception THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
        DETAIL = 'foto_id=' || left(COALESCE(v_foto_txt, 'NULL'), 60),
        HINT = 'Una foto del reporte tiene un identificador inválido. Avisá a soporte.';
    END;
  END LOOP;

  -- ---- Idempotencia: solo entre reportes del propio piletero. Va antes de las validaciones de contenido para que un
  -- reintento cuya respuesta se perdió termine en «ya estaba» aunque en el medio se haya borrado un producto o se le haya
  -- sacado la pileta. Devuelve el reporte tal como quedó: no cambia sus datos; solo suma las fotos declaradas nuevas.
  SELECT r.id INTO v_reporte_id
  FROM pileteria.reportes r
  WHERE r.piletero_id = v_uid AND r.client_local_id = p_client_local_id;
  v_ya_estaba := FOUND;

  IF NOT v_ya_estaba THEN
    -- ---- La pileta tiene que ser de una cuenta del piletero (o ser admin). Una inexistente responde igual que una ajena.
    IF NOT (
      public.is_admin()
      OR EXISTS (
        SELECT 1 FROM pileteria.piscinas p
        WHERE p.id = p_piscina_id AND p.cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    ) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'pileta_no_asignada',
        DETAIL = 'piscina_id=' || p_piscina_id,
        HINT = 'Esta pileta no está asignada a tu usuario. Pedile a tu supervisor que te la asigne.';
    END IF;

    -- ---- Datos repetidos dentro del reporte (rompen la clave primaria): se nombra cuál.
    SELECT 'tarea_id=' || x.tarea_id INTO v_dup
    FROM jsonb_to_recordset(p_tareas) AS x(tarea_id BIGINT)
    GROUP BY x.tarea_id HAVING count(*) > 1 LIMIT 1;
    IF v_dup IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'dato_repetido', DETAIL = v_dup,
        HINT = 'El reporte tiene una tarea repetida. Avisá a soporte.';
    END IF;
    SELECT 'item_id=' || x.item_id INTO v_dup
    FROM jsonb_to_recordset(p_items) AS x(item_id BIGINT)
    GROUP BY x.item_id HAVING count(*) > 1 LIMIT 1;
    IF v_dup IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'dato_repetido', DETAIL = v_dup,
        HINT = 'El reporte tiene un producto repetido. Avisá a soporte.';
    END IF;
    SELECT 'medicion_tipo_id=' || x.medicion_tipo_id INTO v_dup
    FROM jsonb_to_recordset(p_mediciones) AS x(medicion_tipo_id INT)
    WHERE x.medicion_tipo_id IS DISTINCT FROM 6
    GROUP BY x.medicion_tipo_id HAVING count(*) > 1 LIMIT 1;
    IF v_dup IS NOT NULL THEN
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'dato_repetido', DETAIL = v_dup,
        HINT = 'El reporte tiene una medición repetida. Avisá a soporte.';
    END IF;

    -- ---- Productos y tareas que ya no existen: el error nombra cuál.
    FOR v_item IN
      SELECT x.item_id, x.cantidad
      FROM jsonb_to_recordset(p_items) AS x(item_id BIGINT, cantidad NUMERIC)
    LOOP
      IF v_item.item_id IS NULL
         OR NOT EXISTS (SELECT 1 FROM stock.items i WHERE i.id = v_item.item_id) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'producto_inexistente',
          DETAIL = 'item_id=' || COALESCE(v_item.item_id::TEXT, 'NULL'),
          HINT = 'Un producto del reporte ya no existe en el catálogo (código ' || COALESCE(v_item.item_id::TEXT, 'sin código')
                 || '). Quitalo del reporte y enviá de nuevo.';
      END IF;
      IF v_item.cantidad IS NOT NULL AND v_item.cantidad < 0 THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
          DETAIL = 'cantidad del item_id=' || v_item.item_id,
          HINT = 'La cantidad usada de un producto es negativa (código ' || v_item.item_id || '). Corregila y enviá de nuevo.';
      END IF;
    END LOOP;

    FOR v_tarea IN
      SELECT x.tarea_id FROM jsonb_to_recordset(p_tareas) AS x(tarea_id BIGINT)
    LOOP
      IF v_tarea.tarea_id IS NULL
         OR NOT EXISTS (SELECT 1 FROM pileteria.tareas t WHERE t.id = v_tarea.tarea_id) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'tarea_inexistente',
          DETAIL = 'tarea_id=' || COALESCE(v_tarea.tarea_id::TEXT, 'NULL'),
          HINT = 'Una tarea del reporte ya no existe en el catálogo (código ' || COALESCE(v_tarea.tarea_id::TEXT, 'sin código')
                 || '). Quitala del reporte y enviá de nuevo.';
      END IF;
    END LOOP;

    -- ---- Mediciones: el tipo existe y el valor está dentro de sus límites absolutos.
    FOR v_med IN
      SELECT x.medicion_tipo_id, x.valor_decimal, x.valor_entero, x.valor_enum
      FROM jsonb_to_recordset(p_mediciones)
        AS x(medicion_tipo_id INT, valor_decimal NUMERIC, valor_entero INT, valor_enum VARCHAR(50))
    LOOP
      CONTINUE WHEN v_med.medicion_tipo_id = 6;  -- estado_piscina: viaja en p_estado (igual que submit_reporte)

      SELECT mt.valor_min, mt.valor_max INTO v_tipo
      FROM pileteria.medicion_tipos mt WHERE mt.id = v_med.medicion_tipo_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
          DETAIL = 'medicion_tipo_id=' || COALESCE(v_med.medicion_tipo_id::TEXT, 'NULL'),
          HINT = 'Una medición del reporte es de un tipo que no existe (código ' || COALESCE(v_med.medicion_tipo_id::TEXT, 'sin código')
                 || '). Avisá a soporte.';
      END IF;

      v_valor := COALESCE(v_med.valor_decimal, v_med.valor_entero::NUMERIC);
      IF v_valor IS NOT NULL
         AND ((v_tipo.valor_min IS NOT NULL AND v_valor < v_tipo.valor_min)
              OR (v_tipo.valor_max IS NOT NULL AND v_valor > v_tipo.valor_max)) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
          DETAIL = 'medicion_tipo_id=' || v_med.medicion_tipo_id || ', valor=' || v_valor,
          HINT = 'Una medición está fuera de su rango posible (tipo ' || v_med.medicion_tipo_id || ', valor ' || v_valor
                 || '). Corregila y enviá de nuevo.';
      END IF;
    END LOOP;

    -- ---- INSERT principal. Si otro envío simultáneo del mismo piletero ganó la carrera (el índice único espera a que
    -- confirme), no inserta y se toma el reporte existente como «ya estaba».
    INSERT INTO pileteria.reportes (
      piscina_id, piletero_id, estado, observaciones, realizado_en, client_local_id
    ) VALUES (
      p_piscina_id, v_uid, v_estado, p_observaciones, v_realizado_en, p_client_local_id
    )
    ON CONFLICT (piletero_id, client_local_id) WHERE client_local_id IS NOT NULL
    DO NOTHING
    RETURNING id INTO v_reporte_id;

    IF v_reporte_id IS NULL THEN
      SELECT r.id INTO v_reporte_id
      FROM pileteria.reportes r
      WHERE r.piletero_id = v_uid AND r.client_local_id = p_client_local_id;
      v_ya_estaba := true;
    ELSE
      INSERT INTO pileteria.reporte_mediciones (
        reporte_id, medicion_tipo_id, valor_decimal, valor_entero, valor_enum
      )
      SELECT v_reporte_id, x.medicion_tipo_id, x.valor_decimal, x.valor_entero, x.valor_enum
      FROM jsonb_to_recordset(p_mediciones)
        AS x(medicion_tipo_id INT, valor_decimal NUMERIC, valor_entero INT, valor_enum VARCHAR(50))
      WHERE x.medicion_tipo_id IS DISTINCT FROM 6;
      GET DIAGNOSTICS v_mediciones = ROW_COUNT;

      -- La columna `observacion` de reporte_tareas se eliminó a propósito (20260202210001): se acepta y se ignora.
      INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id)
      SELECT v_reporte_id, x.tarea_id
      FROM jsonb_to_recordset(p_tareas) AS x(tarea_id BIGINT);
      GET DIAGNOSTICS v_tareas = ROW_COUNT;

      INSERT INTO pileteria.reporte_items (reporte_id, item_id, cantidad_usada, marca_snapshot)
      SELECT v_reporte_id, x.item_id, x.cantidad, x.marca_snapshot
      FROM jsonb_to_recordset(p_items) AS x(item_id BIGINT, cantidad NUMERIC, marca_snapshot TEXT);
      GET DIAGNOSTICS v_items = ROW_COUNT;
    END IF;
  END IF;

  -- ---- Fotos declaradas: se suman las que el reporte no conocía; las que ya tiene no se duplican ni cambian de estado.
  IF cardinality(v_fotos) > 0 THEN
    INSERT INTO pileteria.reporte_imagenes (reporte_id, foto_id, estado_foto)
    SELECT v_reporte_id, f, 'pendiente'
    FROM unnest(v_fotos) AS f
    ON CONFLICT (reporte_id, foto_id) DO NOTHING;
  END IF;

  RETURN jsonb_build_object(
    'estado', CASE WHEN v_ya_estaba THEN 'ya_estaba' ELSE 'registrado' END,
    'ya_estaba', v_ya_estaba,
    'reporte_id', v_reporte_id,
    'counts', CASE WHEN v_ya_estaba THEN NULL ELSE jsonb_build_object(
      'mediciones', v_mediciones, 'tareas', v_tareas, 'items', v_items, 'fotos', cardinality(v_fotos)) END,
    'fotos', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('foto_id', ri.foto_id, 'estado', ri.estado_foto) ORDER BY ri.id)
      FROM pileteria.reporte_imagenes ri
      WHERE ri.reporte_id = v_reporte_id AND ri.foto_id IS NOT NULL
    ), '[]'::JSONB),
    'fotos_pendientes', (
      SELECT count(*)::INT FROM pileteria.reporte_imagenes ri
      WHERE ri.reporte_id = v_reporte_id AND ri.foto_id IS NOT NULL AND ri.estado_foto = 'pendiente'
    )
  );
END;
$$;

COMMENT ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) IS
'Crea un reporte completo atómicamente (contrato docs/contrato-sync.md §2.1 y §3; submit_reporte no cambia).
- Idempotente por (piletero, client_local_id): repetir devuelve el mismo reporte sin cambiar sus datos y suma las fotos declaradas nuevas.
- p_fotos: ids (UUID) de las fotos del reporte; el reporte no espera a que estén subidas. La respuesta trae el estado de cada foto (pendiente, vinculada, descartada).
- Errores: SQLSTATE PTnnn, MESSAGE = código del contrato (pileta_no_asignada, producto_inexistente, tarea_inexistente, dato_repetido, valor_fuera_de_rango, sin_sesion), DETAIL = el dato, HINT = texto para el piletero.
- Hora con zona (timestamptz).';

REVOKE EXECUTE ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) TO authenticated, service_role;
