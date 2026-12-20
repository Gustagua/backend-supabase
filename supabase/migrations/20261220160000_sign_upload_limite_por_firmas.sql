-- =============================================================================
-- Migración: límite de firmas de sign-upload (versiones 1 y 2) por solicitudes de firma
-- Issue #21 (R2-03, SEC-13). Decisión de Cristian (18/12/2026), «Tope foto»: sin tope de tamaño por foto.
--
-- Problema: el límite de las versiones 1 y 2 contaba filas de pileteria.reporte_imagenes (solo lo ya enviado en un
-- reporte, así que no frenaba lo que se firma y no se envía) y, además, fallaba abierto: la consulta usaba un nombre de
-- tabla mal calificado, daba error y el error se trataba como «no hay límite».
--
-- Qué agrega (aditivo; no toca la versión 3, que ya cuenta sus firmas en pileteria.fotos_subidas):
--   1. Tabla pileteria.firmas_solicitadas: una fila por pedido de firma aceptado (cuántos archivos pidió y cuándo).
--   2. Función pileteria.firmas_solicitar(piletero, cantidad, límite, ventana): cuenta y registra en un solo paso (con
--      candado por piletero), así que dos pedidos a la vez no se saltan el límite. Solo la ejecuta service_role (la
--      Edge Function). Pasada la ventana, las filas viejas del piletero se purgan en la misma llamada.
-- =============================================================================

-- 1. Registro de solicitudes de firma --------------------------------------------
CREATE TABLE IF NOT EXISTS pileteria.firmas_solicitadas (
  id          BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  piletero_id UUID        NOT NULL REFERENCES worker.profiles(id) ON DELETE CASCADE,
  cantidad    INT         NOT NULL CHECK (cantidad > 0),
  creada_en   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_firmas_solicitadas_piletero_creada
  ON pileteria.firmas_solicitadas (piletero_id, creada_en);

COMMENT ON TABLE pileteria.firmas_solicitadas IS
  'Pedidos de firma aceptados de sign-upload v1 y v2 (cantidad de archivos y cuándo), para limitar firmas por usuario y hora. Solo los escribe pileteria.firmas_solicitar (service_role).';

ALTER TABLE pileteria.firmas_solicitadas ENABLE ROW LEVEL SECURITY;

-- Nadie escribe directo: ni anon ni authenticated tienen DML. El piletero solo puede leer las suyas.
REVOKE ALL ON pileteria.firmas_solicitadas FROM PUBLIC, anon, authenticated;
GRANT SELECT ON pileteria.firmas_solicitadas TO authenticated;

DROP POLICY IF EXISTS firmas_solicitadas_select_propias ON pileteria.firmas_solicitadas;
CREATE POLICY firmas_solicitadas_select_propias ON pileteria.firmas_solicitadas
  FOR SELECT TO authenticated
  USING (piletero_id = (SELECT public.current_uid()));

-- 2. Contar y registrar ---------------------------------------------------------
-- Devuelve {resultado: ok | limite | excede, retry_after?}.
--   ok     → se registró el pedido (cantidad de archivos) dentro del límite de la ventana.
--   limite → los archivos pedidos más los ya firmados en la ventana pasan el límite; retry_after = segundos hasta que
--            la solicitud más vieja salga de la ventana. No se registra nada.
--   excede → el pedido por sí solo supera el límite de la ventana: reintentar no sirve, hay que pedir menos archivos.
CREATE OR REPLACE FUNCTION pileteria.firmas_solicitar(
  p_piletero_id UUID,
  p_cantidad    INT,
  p_limite      INT,
  p_ventana     INTERVAL DEFAULT INTERVAL '1 hour'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_usadas    INT;
  v_mas_vieja TIMESTAMPTZ;
BEGIN
  IF p_piletero_id IS NULL OR p_cantidad IS NULL OR p_cantidad < 1 OR p_limite IS NULL OR p_limite < 1 THEN
    RAISE EXCEPTION 'firmas_solicitar: argumentos inválidos' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('firmas_solicitadas:' || p_piletero_id::TEXT, 0));

  -- Lo que ya no cuenta (más viejo que la ventana y que un día) se purga: la tabla no crece sin fin.
  DELETE FROM pileteria.firmas_solicitadas
   WHERE piletero_id = p_piletero_id AND creada_en < now() - GREATEST(p_ventana, INTERVAL '1 day');

  IF p_cantidad > p_limite THEN
    RETURN jsonb_build_object('resultado', 'excede');
  END IF;

  SELECT COALESCE(sum(cantidad), 0)::INT, min(creada_en) INTO v_usadas, v_mas_vieja
  FROM pileteria.firmas_solicitadas
  WHERE piletero_id = p_piletero_id AND creada_en > now() - p_ventana;

  IF v_usadas + p_cantidad > p_limite THEN
    RETURN jsonb_build_object('resultado', 'limite',
      'retry_after', GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_mas_vieja + p_ventana - now())))::INT));
  END IF;

  INSERT INTO pileteria.firmas_solicitadas (piletero_id, cantidad) VALUES (p_piletero_id, p_cantidad);
  RETURN jsonb_build_object('resultado', 'ok');
END;
$$;

-- 3. Permisos: la ejecuta solo la Edge Function (service_role) -------------------------
REVOKE EXECUTE ON FUNCTION pileteria.firmas_solicitar(UUID, INT, INT, INTERVAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.firmas_solicitar(UUID, INT, INT, INTERVAL) TO service_role;
