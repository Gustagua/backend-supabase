-- =============================================================================
-- Migración: registro de subidas de fotos (pileteria.fotos_subidas) para sign-upload versión 3
-- Issue #41 (SYNC-12; defectos D-06 y D-22). Contrato: docs-organizacion docs/contrato-sync.md §4; ADR-006 y ADR-009.
-- Decisiones de Cristian (18/12/2026): sin tope de tamaño por foto («Tope foto») y descartar con constancia («Foto dañada»).
-- Decisión del orquestador (20/12/2026): el estado de cada foto vive en reporte_imagenes.estado_foto (pendiente, vinculada,
-- descartada); `faltante` lo emite sign-upload v3 con el registro de subidas.
--
-- Qué agrega (todo aditivo; sign-upload v1 y v2 y submit_reporte no cambian):
--   1. Tabla pileteria.fotos_subidas, una fila por (piletero, foto): clave del objeto armada por el servidor, tipo y tamaño
--      declarados y ciclo de vida de la subida (firmada, subida, vinculada, descartada, huerfana, borrada). Solo la escriben
--      las funciones de abajo (SECURITY DEFINER, ejecutables solo por service_role = la Edge Function).
--   2. fotos_firmar (idempotente por foto, con el límite de firmas por usuario), fotos_obtener, fotos_confirmar,
--      fotos_descartar y fotos_marcar_faltante.
--   3. Un disparador en reporte_imagenes: si el reporte declara una foto que ya está subida (o descartada), la vincula
--      (o la da por descartada) al insertarla: «llegue primero la que llegue».
--   4. fotos_subidas_huerfanas(plazo): lista de lo subido y sin vincular pasado el plazo (la limpieza de #26 la usa; una foto
--      subida y sin vincular no es huérfana antes del plazo ni si ya existe un reporte con su clave).
-- =============================================================================

-- 1. Registro de subidas -------------------------------------------------------
CREATE TABLE IF NOT EXISTS pileteria.fotos_subidas (
  piletero_id      UUID        NOT NULL REFERENCES worker.profiles(id) ON DELETE CASCADE,
  foto_id          UUID        NOT NULL,
  reporte_local_id TEXT,
  clave            TEXT,
  url              TEXT,
  tipo             TEXT,
  bytes_declarados BIGINT,
  estado           TEXT        NOT NULL DEFAULT 'firmada',
  creada_en        TIMESTAMPTZ NOT NULL DEFAULT now(),
  subida_en        TIMESTAMPTZ,
  vinculada_en     TIMESTAMPTZ,
  descartada_en    TIMESTAMPTZ,
  PRIMARY KEY (piletero_id, foto_id),
  CONSTRAINT fotos_subidas_estado_check
    CHECK (estado IN ('firmada', 'subida', 'vinculada', 'descartada', 'huerfana', 'borrada')),
  -- Una foto descartada antes de pedir su firma no tiene datos de objeto; todas las demás sí.
  CONSTRAINT fotos_subidas_datos_check
    CHECK (estado = 'descartada'
           OR (reporte_local_id IS NOT NULL AND clave IS NOT NULL AND url IS NOT NULL
               AND tipo IS NOT NULL AND bytes_declarados > 0))
);

CREATE INDEX IF NOT EXISTS idx_fotos_subidas_piletero_creada
  ON pileteria.fotos_subidas (piletero_id, creada_en);
CREATE INDEX IF NOT EXISTS idx_fotos_subidas_reporte
  ON pileteria.fotos_subidas (piletero_id, reporte_local_id);

COMMENT ON TABLE pileteria.fotos_subidas IS
  'Registro de subidas de fotos (sign-upload v3): clave determinística del objeto, tipo y tamaño declarados y ciclo de vida. Solo lo escriben las funciones fotos_* (service_role).';
COMMENT ON COLUMN pileteria.fotos_subidas.reporte_local_id IS
  'Misma clave que el reporte envía como client_local_id: con ella se vincula la foto a su reporte, llegue primero quien llegue.';
COMMENT ON COLUMN pileteria.fotos_subidas.estado IS
  'firmada (se firmó la subida, el objeto puede o no existir), subida (el servidor verificó el objeto), vinculada (unida a su reporte), descartada (el piletero la descartó con constancia), huerfana y borrada (las marca la limpieza de R2, backend-supabase#26).';

ALTER TABLE pileteria.fotos_subidas ENABLE ROW LEVEL SECURITY;

-- Nadie escribe directo: ni anon ni authenticated tienen DML. El piletero solo puede leer las suyas.
REVOKE ALL ON pileteria.fotos_subidas FROM PUBLIC, anon, authenticated;
GRANT SELECT ON pileteria.fotos_subidas TO authenticated;

DROP POLICY IF EXISTS fotos_subidas_select_propias ON pileteria.fotos_subidas;
CREATE POLICY fotos_subidas_select_propias ON pileteria.fotos_subidas
  FOR SELECT TO authenticated
  USING (piletero_id = (SELECT public.current_uid()));

-- 2. Funciones (solo service_role) ---------------------------------------------

-- 2a. Firmar la subida de una foto. Idempotente: pedirla de nuevo da la misma clave. Mientras la foto no esté confirmada,
-- un pedido con otro tamaño o tipo reemplaza al declarado (y, si cambia la clave, avisa cuál era la anterior para borrar el
-- objeto). El límite cuenta fotos nuevas firmadas por el usuario en la ventana; reintentar una foto que ya está en el
-- registro no gasta cupo.
-- Devuelve {resultado: firmada|subida|vinculada|descartada|conflicto|limite, ...}.
CREATE OR REPLACE FUNCTION pileteria.fotos_firmar(
  p_piletero_id      UUID,
  p_foto_id          UUID,
  p_reporte_local_id TEXT,
  p_clave            TEXT,
  p_url              TEXT,
  p_tipo             TEXT,
  p_bytes            BIGINT,
  p_limite           INT,
  p_ventana          INTERVAL DEFAULT INTERVAL '1 hour'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_f        pileteria.fotos_subidas%ROWTYPE;
  v_usadas   INT;
  v_mas_vieja TIMESTAMPTZ;
  v_cambio   BOOLEAN;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || p_piletero_id::TEXT, 0));

  SELECT * INTO v_f FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id
  FOR UPDATE;

  IF FOUND THEN
    IF v_f.estado = 'descartada' THEN
      RETURN jsonb_build_object('resultado', 'descartada');
    END IF;
    IF v_f.reporte_local_id IS DISTINCT FROM p_reporte_local_id THEN
      RETURN jsonb_build_object('resultado', 'conflicto');
    END IF;
    IF v_f.estado IN ('subida', 'vinculada') THEN
      RETURN jsonb_build_object('resultado', v_f.estado, 'clave', v_f.clave, 'url', v_f.url,
                                'tipo', v_f.tipo, 'bytes', v_f.bytes_declarados);
    END IF;

    -- firmada (o huerfana/borrada, que vuelve a firmarse): se reemplaza lo declarado.
    v_cambio := v_f.bytes_declarados IS DISTINCT FROM p_bytes OR v_f.tipo IS DISTINCT FROM p_tipo;
    UPDATE pileteria.fotos_subidas
       SET estado = 'firmada', clave = p_clave, url = p_url, tipo = p_tipo, bytes_declarados = p_bytes
     WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id;
    RETURN jsonb_build_object('resultado', 'firmada', 'clave', p_clave, 'url', p_url, 'tipo', p_tipo, 'bytes', p_bytes,
                              'reemplazo', v_cambio,
                              'clave_anterior', CASE WHEN v_f.clave IS DISTINCT FROM p_clave THEN v_f.clave END);
  END IF;

  SELECT count(*)::INT, min(creada_en) INTO v_usadas, v_mas_vieja
  FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND creada_en > now() - p_ventana;

  IF p_limite IS NOT NULL AND v_usadas >= p_limite THEN
    RETURN jsonb_build_object('resultado', 'limite',
      'retry_after', GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_mas_vieja + p_ventana - now())))::INT));
  END IF;

  INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, reporte_local_id, clave, url, tipo, bytes_declarados)
  VALUES (p_piletero_id, p_foto_id, p_reporte_local_id, p_clave, p_url, p_tipo, p_bytes);

  RETURN jsonb_build_object('resultado', 'firmada', 'clave', p_clave, 'url', p_url, 'tipo', p_tipo, 'bytes', p_bytes,
                            'reemplazo', false, 'clave_anterior', NULL);
END;
$$;

-- 2b. Leer el registro de una foto.
CREATE OR REPLACE FUNCTION pileteria.fotos_obtener(p_piletero_id UUID, p_foto_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT jsonb_build_object('estado', f.estado, 'clave', f.clave, 'url', f.url, 'tipo', f.tipo,
                            'bytes', f.bytes_declarados, 'reporte_local_id', f.reporte_local_id)
  FROM pileteria.fotos_subidas f
  WHERE f.piletero_id = p_piletero_id AND f.foto_id = p_foto_id;
$$;

-- 2c. Confirmar una foto: el servidor ya verificó que el objeto existe y pesa lo declarado. La pasa a `subida` y, si su
-- reporte ya llegó y la declaró (fila `pendiente` en reporte_imagenes), a `vinculada`.
-- Devuelve {resultado: subida|vinculada|descartada|no_encontrada}.
CREATE OR REPLACE FUNCTION pileteria.fotos_confirmar(p_piletero_id UUID, p_foto_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_f      pileteria.fotos_subidas%ROWTYPE;
  v_unidas INT;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || p_piletero_id::TEXT, 0));

  SELECT * INTO v_f FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('resultado', 'no_encontrada');
  END IF;
  IF v_f.estado = 'descartada' THEN
    RETURN jsonb_build_object('resultado', 'descartada');
  END IF;

  IF v_f.estado <> 'vinculada' THEN
    UPDATE pileteria.fotos_subidas
       SET estado = 'subida', subida_en = COALESCE(subida_en, now())
     WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id;
    v_f.estado := 'subida';
  END IF;

  UPDATE pileteria.reporte_imagenes ri
     SET url = v_f.url, clave = v_f.clave, estado_foto = 'vinculada'
    FROM pileteria.reportes r
   WHERE ri.reporte_id = r.id
     AND r.piletero_id = p_piletero_id AND r.client_local_id = v_f.reporte_local_id
     AND ri.foto_id = p_foto_id AND ri.estado_foto = 'pendiente';
  GET DIAGNOSTICS v_unidas = ROW_COUNT;

  IF v_unidas > 0 AND v_f.estado <> 'vinculada' THEN
    UPDATE pileteria.fotos_subidas
       SET estado = 'vinculada', vinculada_en = now()
     WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id;
    v_f.estado := 'vinculada';
  END IF;

  RETURN jsonb_build_object('resultado', v_f.estado, 'clave', v_f.clave);
END;
$$;

-- 2d. Descartar una foto con constancia (acción del piletero: ADR-006 punto 6). La foto deja de contar como pendiente en
-- su reporte (estado_foto = 'descartada': la web muestra «1 foto no se pudo enviar») y el servidor deja de esperarla.
-- Una foto que ya está vinculada no se descarta: no se pierde un dato del piletero (resultado 'vinculada').
-- Si la foto no estaba en el registro se anota igual, para que un «subir» posterior no la reviva ni el reporte que llegue
-- después la espere. Devuelve {resultado: descartada|vinculada, clave} (la clave, para que la Edge Function borre el objeto).
CREATE OR REPLACE FUNCTION pileteria.fotos_descartar(p_piletero_id UUID, p_foto_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_f pileteria.fotos_subidas%ROWTYPE;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || p_piletero_id::TEXT, 0));

  SELECT * INTO v_f FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id
  FOR UPDATE;

  IF FOUND AND v_f.estado = 'vinculada' THEN
    RETURN jsonb_build_object('resultado', 'vinculada', 'clave', NULL);
  END IF;

  IF NOT FOUND THEN
    INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, estado, descartada_en)
    VALUES (p_piletero_id, p_foto_id, 'descartada', now());
  ELSIF v_f.estado <> 'descartada' THEN
    UPDATE pileteria.fotos_subidas SET estado = 'descartada', descartada_en = now()
     WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id;
  END IF;

  UPDATE pileteria.reporte_imagenes ri
     SET estado_foto = 'descartada', url = NULL, clave = NULL
    FROM pileteria.reportes r
   WHERE ri.reporte_id = r.id AND r.piletero_id = p_piletero_id
     AND ri.foto_id = p_foto_id AND ri.estado_foto = 'pendiente';

  RETURN jsonb_build_object('resultado', 'descartada', 'clave', v_f.clave);
END;
$$;

-- 2e. El registro dio la foto por subida o vinculada pero su objeto ya no está en el almacenamiento: el contrato la llama
-- `faltante` (decisión del orquestador, 20/12/2026). Vuelve a `firmada` y su fila en el reporte a `pendiente`, para que el
-- teléfono la suba de nuevo y se vincule otra vez. Devuelve {resultado: faltante|sin_cambios}.
CREATE OR REPLACE FUNCTION pileteria.fotos_marcar_faltante(p_piletero_id UUID, p_foto_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_f pileteria.fotos_subidas%ROWTYPE;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || p_piletero_id::TEXT, 0));

  SELECT * INTO v_f FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id
  FOR UPDATE;
  IF NOT FOUND OR v_f.estado NOT IN ('subida', 'vinculada') THEN
    RETURN jsonb_build_object('resultado', 'sin_cambios');
  END IF;

  UPDATE pileteria.fotos_subidas
     SET estado = 'firmada', subida_en = NULL, vinculada_en = NULL
   WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id;

  UPDATE pileteria.reporte_imagenes ri
     SET estado_foto = 'pendiente', url = NULL, clave = NULL
    FROM pileteria.reportes r
   WHERE ri.reporte_id = r.id AND r.piletero_id = p_piletero_id
     AND ri.foto_id = p_foto_id AND ri.estado_foto = 'vinculada';

  RETURN jsonb_build_object('resultado', 'faltante');
END;
$$;

-- 2f. Fotos subidas que nunca se vincularon, para la limpieza de objetos huérfanos (backend-supabase#26). Una foto subida y
-- sin vincular NO es huérfana antes del plazo (su reporte puede tardar días en llegar: el teléfono no se abrió o el reporte
-- necesita atención) y nunca si ya existe un reporte con su clave. El plazo es un parámetro: 30 días es lo que propone el
-- informe de sincronización (§6.1) y lo confirma #26. Solo lista; no borra ni cambia nada.
CREATE OR REPLACE FUNCTION pileteria.fotos_subidas_huerfanas(p_plazo INTERVAL DEFAULT INTERVAL '30 days')
RETURNS SETOF pileteria.fotos_subidas
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT f.*
  FROM pileteria.fotos_subidas f
  WHERE f.estado IN ('firmada', 'subida')
    AND COALESCE(f.subida_en, f.creada_en) < now() - p_plazo
    AND NOT EXISTS (
      SELECT 1 FROM pileteria.reportes r
      WHERE r.piletero_id = f.piletero_id AND r.client_local_id = f.reporte_local_id
    );
$$;

-- 3. Disparador: el reporte declara una foto que el registro ya conoce -----------------------------------------------
-- submit_reporte_v2 inserta la foto como `pendiente`. Si ya está subida, queda vinculada en el acto; si la descartó el
-- piletero antes de que llegara el reporte, queda descartada. Toma el mismo candado que fotos_confirmar: si el reporte y la
-- confirmación corren a la vez, uno espera al otro y la foto se vincula sí o sí.
CREATE OR REPLACE FUNCTION pileteria.vincular_foto_declarada()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_piletero UUID;
  v_local    TEXT;
  v_f        pileteria.fotos_subidas%ROWTYPE;
BEGIN
  SELECT r.piletero_id, r.client_local_id INTO v_piletero, v_local
  FROM pileteria.reportes r WHERE r.id = NEW.reporte_id;
  IF v_piletero IS NULL THEN
    RETURN NULL;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || v_piletero::TEXT, 0));

  SELECT * INTO v_f FROM pileteria.fotos_subidas
  WHERE piletero_id = v_piletero AND foto_id = NEW.foto_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  IF v_f.estado = 'descartada' THEN
    UPDATE pileteria.reporte_imagenes SET estado_foto = 'descartada' WHERE id = NEW.id;
  ELSIF v_f.estado IN ('subida', 'vinculada') AND v_f.reporte_local_id IS NOT DISTINCT FROM v_local THEN
    UPDATE pileteria.reporte_imagenes
       SET url = v_f.url, clave = v_f.clave, estado_foto = 'vinculada'
     WHERE id = NEW.id;
    UPDATE pileteria.fotos_subidas
       SET estado = 'vinculada', vinculada_en = COALESCE(vinculada_en, now())
     WHERE piletero_id = v_piletero AND foto_id = NEW.foto_id AND estado <> 'vinculada';
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_vincular_foto_declarada ON pileteria.reporte_imagenes;
CREATE TRIGGER trg_vincular_foto_declarada
  AFTER INSERT ON pileteria.reporte_imagenes
  FOR EACH ROW
  WHEN (NEW.estado_foto = 'pendiente' AND NEW.foto_id IS NOT NULL)
  EXECUTE FUNCTION pileteria.vincular_foto_declarada();

-- 4. Permisos: las funciones las ejecuta solo la Edge Function (service_role) ------------------------------------------
REVOKE EXECUTE ON FUNCTION pileteria.fotos_firmar(UUID, UUID, TEXT, TEXT, TEXT, TEXT, BIGINT, INT, INTERVAL) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_obtener(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_confirmar(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_descartar(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_marcar_faltante(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_subidas_huerfanas(INTERVAL) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.vincular_foto_declarada() FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION pileteria.fotos_firmar(UUID, UUID, TEXT, TEXT, TEXT, TEXT, BIGINT, INT, INTERVAL) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.fotos_obtener(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.fotos_confirmar(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.fotos_descartar(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.fotos_marcar_faltante(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.fotos_subidas_huerfanas(INTERVAL) TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.vincular_foto_declarada() TO service_role;
