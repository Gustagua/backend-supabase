-- =============================================================================
-- Migración: ciclo de archivo de las fotos (reporte_imagenes) y marca «retener» en reportes
-- Issue #66 (parte B-23a de #23, R2-04). Decisiones de Cristian del 18/12/2026: Q1 «No hay obligaciones de
-- retención», Q2 «Una foto por pileta y semana», Q4 «Hallazgo o la más reciente» (sin columna `destacada`).
--
-- Solo agrega columnas con valores por defecto: ninguna fila ni ningún cliente actual cambia (las apps no las
-- leen ni las escriben, y los INSERT directos y las RPC `submit_reporte*` siguen funcionando sin tocarlas).
--
--   pileteria.reporte_imagenes
--     estado_archivo  TEXT NOT NULL DEFAULT 'activa'   ciclo de archivo: activa | recomprimida | archivada.
--                                                      NO es `estado_foto` (pendiente | vinculada | descartada,
--                                                      #40), que es el estado del ENVÍO de la foto.
--     archivada_en    TIMESTAMPTZ NULL                 cuándo se archivó (obligatoria si estado_archivo = 'archivada').
--     bytes_original  BIGINT NULL                      tamaño de la foto al subirla (lo carga el backfill de B-23b).
--     bytes_actual    BIGINT NULL                      tamaño actual (distinto de bytes_original si se recomprimió).
--   pileteria.reportes
--     retener         BOOLEAN NOT NULL DEFAULT false   el reporte (evidencia, disputa) nunca entra al archivado.
--
-- RLS de las columnas nuevas (la RLS es la única barrera): las escribe el servidor (service_role, el job de archivado
-- de #27, el backfill de B-23b y las funciones SECURITY DEFINER) o un admin donde su política ya le deja escribir
-- (hoy: reporte_imagenes sí; reportes solo al insertar, no tiene política de UPDATE para admin). Un piletero o un
-- supervisor no las cambian por PostgREST: sin esto un piletero podría insertarse una foto `archivada`, o un supervisor, que ya puede
-- actualizar reportes de sus cuentas, cambiar `retener`. Se lee igual que el resto de la fila (las políticas SELECT
-- ya existentes). Se hace con disparadores BEFORE (que miran el rol de la sesión) y no con otra política, porque las
-- políticas de UPDATE de reportes no filtran por columna.
--
-- Reversión (solo hacia adelante; esto es el SQL para deshacerla a mano, en este orden):
--   DROP TRIGGER IF EXISTS trg_proteger_retener_reporte ON pileteria.reportes;
--   DROP TRIGGER IF EXISTS trg_proteger_ciclo_archivo_imagen ON pileteria.reporte_imagenes;
--   DROP FUNCTION IF EXISTS pileteria.proteger_retener_reporte();
--   DROP FUNCTION IF EXISTS pileteria.proteger_ciclo_archivo_imagen();
--   ALTER TABLE pileteria.reportes DROP COLUMN IF EXISTS retener;
--   ALTER TABLE pileteria.reporte_imagenes
--     DROP CONSTRAINT IF EXISTS reporte_imagenes_estado_archivo_check,
--     DROP CONSTRAINT IF EXISTS reporte_imagenes_archivada_en_check,
--     DROP CONSTRAINT IF EXISTS reporte_imagenes_bytes_check,
--     DROP COLUMN IF EXISTS estado_archivo, DROP COLUMN IF EXISTS archivada_en,
--     DROP COLUMN IF EXISTS bytes_original, DROP COLUMN IF EXISTS bytes_actual;
-- =============================================================================

-- 1. reporte_imagenes ----------------------------------------------------------------------------------------------
ALTER TABLE pileteria.reporte_imagenes
  ADD COLUMN IF NOT EXISTS estado_archivo TEXT NOT NULL DEFAULT 'activa',
  ADD COLUMN IF NOT EXISTS archivada_en   TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS bytes_original BIGINT,
  ADD COLUMN IF NOT EXISTS bytes_actual   BIGINT;

ALTER TABLE pileteria.reporte_imagenes
  ADD CONSTRAINT reporte_imagenes_estado_archivo_check
    CHECK (estado_archivo IN ('activa', 'recomprimida', 'archivada')),
  ADD CONSTRAINT reporte_imagenes_archivada_en_check
    CHECK (estado_archivo <> 'archivada' OR archivada_en IS NOT NULL),
  ADD CONSTRAINT reporte_imagenes_bytes_check
    CHECK ((bytes_original IS NULL OR bytes_original >= 0) AND (bytes_actual IS NULL OR bytes_actual >= 0));

COMMENT ON COLUMN pileteria.reporte_imagenes.estado_archivo IS
  'Ciclo de archivo de la foto: activa (como se subió), recomprimida (se redujo su tamaño) o archivada (el objeto ya no está; se conserva la fila y la url). No es estado_foto, que es el estado del envío.';
COMMENT ON COLUMN pileteria.reporte_imagenes.archivada_en IS
  'Cuándo se archivó la foto. Obligatoria si estado_archivo = ''archivada''; NULL en otro caso.';
COMMENT ON COLUMN pileteria.reporte_imagenes.bytes_original IS
  'Tamaño en bytes de la foto al subirla. NULL hasta el backfill del inventario de R2 (B-23b).';
COMMENT ON COLUMN pileteria.reporte_imagenes.bytes_actual IS
  'Tamaño actual en bytes (distinto de bytes_original si se recomprimió). NULL hasta el backfill.';

-- 2. reportes ------------------------------------------------------------------------------------------------------
ALTER TABLE pileteria.reportes
  ADD COLUMN IF NOT EXISTS retener BOOLEAN NOT NULL DEFAULT false;

COMMENT ON COLUMN pileteria.reportes.retener IS
  'Marca de retención: un reporte con retener = true (disputa, evidencia) nunca entra al archivado del histórico de fotos.';

-- 3. Disparadores de protección ------------------------------------------------------------------------------------
-- Solo ven al cliente (rol `authenticated` o `anon`). Las funciones SECURITY DEFINER (dueño postgres), el service_role
-- y las migraciones corren con otro rol y pasan. Un admin con sesión también puede escribirlas.
CREATE OR REPLACE FUNCTION pileteria.proteger_ciclo_archivo_imagen()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF current_user IN ('authenticated', 'anon') AND NOT public.is_admin() THEN
    IF TG_OP = 'INSERT' THEN
      IF NEW.estado_archivo IS DISTINCT FROM 'activa' OR NEW.archivada_en IS NOT NULL
         OR NEW.bytes_original IS NOT NULL OR NEW.bytes_actual IS NOT NULL THEN
        RAISE EXCEPTION 'El ciclo de archivo de la foto lo fija el servidor' USING ERRCODE = '42501';
      END IF;
    ELSIF NEW.estado_archivo IS DISTINCT FROM OLD.estado_archivo OR NEW.archivada_en IS DISTINCT FROM OLD.archivada_en
       OR NEW.bytes_original IS DISTINCT FROM OLD.bytes_original OR NEW.bytes_actual IS DISTINCT FROM OLD.bytes_actual THEN
      RAISE EXCEPTION 'El ciclo de archivo de la foto lo fija el servidor' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION pileteria.proteger_retener_reporte()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF current_user IN ('authenticated', 'anon') AND NOT public.is_admin() THEN
    IF (TG_OP = 'INSERT' AND NEW.retener)
       OR (TG_OP = 'UPDATE' AND NEW.retener IS DISTINCT FROM OLD.retener) THEN
      RAISE EXCEPTION 'La marca retener del reporte la cambia solo un administrador' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION pileteria.proteger_ciclo_archivo_imagen() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.proteger_retener_reporte() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.proteger_ciclo_archivo_imagen() TO service_role;
GRANT EXECUTE ON FUNCTION pileteria.proteger_retener_reporte() TO service_role;

DROP TRIGGER IF EXISTS trg_proteger_ciclo_archivo_imagen ON pileteria.reporte_imagenes;
CREATE TRIGGER trg_proteger_ciclo_archivo_imagen
  BEFORE INSERT OR UPDATE ON pileteria.reporte_imagenes
  FOR EACH ROW EXECUTE FUNCTION pileteria.proteger_ciclo_archivo_imagen();

DROP TRIGGER IF EXISTS trg_proteger_retener_reporte ON pileteria.reportes;
CREATE TRIGGER trg_proteger_retener_reporte
  BEFORE INSERT OR UPDATE ON pileteria.reportes
  FOR EACH ROW EXECUTE FUNCTION pileteria.proteger_retener_reporte();
