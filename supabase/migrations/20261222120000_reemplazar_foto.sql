-- =============================================================================
-- #100: el servidor reemplaza una foto declarada por otra del mismo reporte (sign-upload v3, acción «reemplazar»)
-- =============================================================================
-- Decisión de Cristian (22/12/2026): «El servidor reemplaza». La foto vieja deja de esperarse sin contar como «no se pudo
-- enviar», la nueva queda declarada y se vincula al confirmarse. Contrato: docs/sign-upload-v3.md.
--
-- La vieja queda en el registro como `descartada` con `reemplazada_por` (sin constancia en el reporte): así ni se vuelve a
-- firmar ni se confirma ni cuenta como huérfana, con las reglas que ya tienen las funciones fotos_*. En el reporte, su
-- fila pendiente pasa a ser la de la nueva. Si el reporte todavía no llegó, el disparador hace ese cambio al declararla.
--
-- Aditivo: una columna, una restricción, un índice, dos funciones nuevas y el disparador vincular_foto_declarada actualizado.
-- =============================================================================

ALTER TABLE pileteria.fotos_subidas ADD COLUMN IF NOT EXISTS reemplazada_por UUID;
ALTER TABLE pileteria.fotos_subidas
  ADD CONSTRAINT fotos_subidas_reemplazo_check
    CHECK (reemplazada_por IS NULL OR (estado = 'descartada' AND reemplazada_por <> foto_id));

COMMENT ON COLUMN pileteria.fotos_subidas.reemplazada_por IS
  'Id de la foto que la reemplazó (estado `descartada` sin constancia en el reporte: la nueva ocupa su lugar).';

-- Para saber de qué reporte es una foto sin recorrer la tabla.
CREATE INDEX IF NOT EXISTS idx_reporte_imagenes_foto
  ON pileteria.reporte_imagenes (foto_id) WHERE foto_id IS NOT NULL;

-- 1. Aplicar en un reporte el reemplazo que dice el registro. Interna: la usan fotos_reemplazar y el disparador, que ya
-- tienen el candado del piletero. Sigue la cadena (una foto reemplazada dos veces) hasta la última.
CREATE OR REPLACE FUNCTION pileteria.aplicar_reemplazo_foto(p_piletero_id UUID, p_reporte_id BIGINT, p_foto_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_destino UUID := p_foto_id;
  v_sigue   UUID;
  v_local   TEXT;
  v_f       pileteria.fotos_subidas%ROWTYPE;
BEGIN
  LOOP
    SELECT f.reemplazada_por INTO v_sigue FROM pileteria.fotos_subidas f
    WHERE f.piletero_id = p_piletero_id AND f.foto_id = v_destino;
    EXIT WHEN v_sigue IS NULL;
    v_destino := v_sigue;
  END LOOP;
  IF v_destino = p_foto_id THEN
    RETURN;
  END IF;

  -- La vieja deja de esperarse: su fila pasa a ser la de la nueva (o sobra, si el reporte ya declaraba la nueva). Si el
  -- reporte no tenía ninguna de las dos, la nueva se declara.
  IF EXISTS (SELECT 1 FROM pileteria.reporte_imagenes ri WHERE ri.reporte_id = p_reporte_id AND ri.foto_id = v_destino) THEN
    DELETE FROM pileteria.reporte_imagenes
    WHERE reporte_id = p_reporte_id AND foto_id = p_foto_id AND estado_foto = 'pendiente';
  ELSE
    UPDATE pileteria.reporte_imagenes SET foto_id = v_destino
    WHERE reporte_id = p_reporte_id AND foto_id = p_foto_id AND estado_foto = 'pendiente';
    IF NOT FOUND THEN
      INSERT INTO pileteria.reporte_imagenes (reporte_id, foto_id, estado_foto)
      VALUES (p_reporte_id, v_destino, 'pendiente');
    END IF;
  END IF;

  -- La nueva puede estar ya subida (se vincula en el acto) o descartada (queda con constancia).
  SELECT * INTO v_f FROM pileteria.fotos_subidas WHERE piletero_id = p_piletero_id AND foto_id = v_destino;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  SELECT r.client_local_id INTO v_local FROM pileteria.reportes r WHERE r.id = p_reporte_id;

  IF v_f.estado = 'descartada' THEN
    UPDATE pileteria.reporte_imagenes SET estado_foto = 'descartada'
    WHERE reporte_id = p_reporte_id AND foto_id = v_destino AND estado_foto = 'pendiente';
  ELSIF v_f.estado IN ('subida', 'vinculada') AND v_f.reporte_local_id IS NOT DISTINCT FROM v_local THEN
    UPDATE pileteria.reporte_imagenes SET url = v_f.url, clave = v_f.clave, estado_foto = 'vinculada'
    WHERE reporte_id = p_reporte_id AND foto_id = v_destino AND estado_foto = 'pendiente';
    UPDATE pileteria.fotos_subidas SET estado = 'vinculada', vinculada_en = COALESCE(vinculada_en, now())
    WHERE piletero_id = p_piletero_id AND foto_id = v_destino AND estado <> 'vinculada';
  END IF;
END;
$$;

-- 2. Reemplazar. Idempotente y en cualquier orden respecto de la subida de la nueva y de la llegada del reporte. El
-- reporte es (piletero del token, p_reporte_local_id): nadie toca el de otro.
-- Devuelve {resultado: reemplazada|vinculada|descartada|conflicto|sin_acceso, clave} (clave: la del objeto de la vieja,
-- para que la Edge Function lo borre).
--   vinculada  = la vieja ya llegó y está en el reporte: no se toca.
--   descartada = la vieja se había descartado con constancia: no se toca.
--   conflicto  = alguna de las dos es de otro reporte, o la vieja ya se reemplazó por otra (o se armaría un ciclo).
--   sin_acceso = la foto está declarada en el reporte de otro usuario.
CREATE OR REPLACE FUNCTION pileteria.fotos_reemplazar(
  p_piletero_id      UUID,
  p_foto_id          UUID,
  p_foto_nueva_id    UUID,
  p_reporte_local_id TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_vieja      pileteria.fotos_subidas%ROWTYPE;
  v_reporte_id BIGINT;
  v_estado     TEXT;   -- estado de la vieja en el reporte, si ya la declaró
  v_cadena     UUID := p_foto_nueva_id;
BEGIN
  IF p_foto_id = p_foto_nueva_id OR p_reporte_local_id IS NULL THEN
    RETURN jsonb_build_object('resultado', 'conflicto', 'clave', NULL);
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('fotos_subidas:' || p_piletero_id::TEXT, 0));

  SELECT * INTO v_vieja FROM pileteria.fotos_subidas
  WHERE piletero_id = p_piletero_id AND foto_id = p_foto_id
  FOR UPDATE;

  -- Dueño: una foto que quien pide no conoce y está en el reporte de otro.
  IF v_vieja.foto_id IS NULL
     AND NOT EXISTS (SELECT 1 FROM pileteria.reporte_imagenes ri JOIN pileteria.reportes r ON r.id = ri.reporte_id
                     WHERE ri.foto_id = p_foto_id AND r.piletero_id = p_piletero_id)
     AND EXISTS (SELECT 1 FROM pileteria.reporte_imagenes ri WHERE ri.foto_id = p_foto_id) THEN
    RETURN jsonb_build_object('resultado', 'sin_acceso', 'clave', NULL);
  END IF;

  -- Las dos tienen que ser de este reporte.
  IF EXISTS (SELECT 1 FROM pileteria.fotos_subidas f
             WHERE f.piletero_id = p_piletero_id AND f.foto_id IN (p_foto_id, p_foto_nueva_id)
               AND f.reporte_local_id <> p_reporte_local_id)
     OR EXISTS (SELECT 1 FROM pileteria.reporte_imagenes ri JOIN pileteria.reportes r ON r.id = ri.reporte_id
                WHERE r.piletero_id = p_piletero_id AND ri.foto_id IN (p_foto_id, p_foto_nueva_id)
                  AND r.client_local_id IS DISTINCT FROM p_reporte_local_id) THEN
    RETURN jsonb_build_object('resultado', 'conflicto', 'clave', NULL);
  END IF;

  SELECT r.id INTO v_reporte_id FROM pileteria.reportes r
  WHERE r.piletero_id = p_piletero_id AND r.client_local_id = p_reporte_local_id;
  SELECT ri.estado_foto INTO v_estado FROM pileteria.reporte_imagenes ri
  WHERE ri.reporte_id = v_reporte_id AND ri.foto_id = p_foto_id;

  IF v_vieja.reemplazada_por IS NOT NULL THEN
    IF v_vieja.reemplazada_por <> p_foto_nueva_id THEN
      RETURN jsonb_build_object('resultado', 'conflicto', 'clave', NULL);
    END IF;
    -- Repetición del mismo pedido: se vuelve a aplicar (no cambia nada si ya estaba) y da lo mismo.
  ELSIF v_vieja.estado = 'vinculada' OR v_estado = 'vinculada' THEN
    RETURN jsonb_build_object('resultado', 'vinculada', 'clave', NULL);
  ELSIF v_vieja.estado = 'descartada' OR v_estado = 'descartada' THEN
    RETURN jsonb_build_object('resultado', 'descartada', 'clave', NULL);
  ELSE
    LOOP
      SELECT f.reemplazada_por INTO v_cadena FROM pileteria.fotos_subidas f
      WHERE f.piletero_id = p_piletero_id AND f.foto_id = v_cadena;
      EXIT WHEN v_cadena IS NULL;
      IF v_cadena = p_foto_id THEN
        RETURN jsonb_build_object('resultado', 'conflicto', 'clave', NULL);
      END IF;
    END LOOP;

    INSERT INTO pileteria.fotos_subidas AS f
      (piletero_id, foto_id, reporte_local_id, estado, descartada_en, reemplazada_por)
    VALUES (p_piletero_id, p_foto_id, p_reporte_local_id, 'descartada', now(), p_foto_nueva_id)
    ON CONFLICT (piletero_id, foto_id) DO UPDATE
      SET estado = 'descartada', descartada_en = now(), reemplazada_por = p_foto_nueva_id,
          reporte_local_id = p_reporte_local_id;
  END IF;

  IF v_reporte_id IS NOT NULL THEN
    PERFORM pileteria.aplicar_reemplazo_foto(p_piletero_id, v_reporte_id, p_foto_id);
  END IF;

  RETURN jsonb_build_object('resultado', 'reemplazada', 'clave', v_vieja.clave);
END;
$$;

-- 3. El disparador suma un caso: el reporte declara una foto que ya se reemplazó (llegó después del reemplazo, o se
-- reenvió con la lista vieja). El resto es igual a 20261220140000.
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

  IF v_f.reemplazada_por IS NOT NULL AND v_f.reporte_local_id IS NOT DISTINCT FROM v_local THEN
    PERFORM pileteria.aplicar_reemplazo_foto(v_piletero, NEW.reporte_id, NEW.foto_id);
  ELSIF v_f.estado = 'descartada' THEN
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

REVOKE EXECUTE ON FUNCTION pileteria.aplicar_reemplazo_foto(UUID, BIGINT, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.fotos_reemplazar(UUID, UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.vincular_foto_declarada() FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.aplicar_reemplazo_foto(UUID, BIGINT, UUID) TO service_role;
GRANT  EXECUTE ON FUNCTION pileteria.fotos_reemplazar(UUID, UUID, UUID, TEXT) TO service_role;
GRANT  EXECUTE ON FUNCTION pileteria.vincular_foto_declarada() TO service_role;
