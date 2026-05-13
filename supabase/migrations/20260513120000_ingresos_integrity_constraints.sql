-- =============================================================================
-- Migración: Constraints de integridad para pileteria.ingresos
-- Fecha: 2026-05-13
-- Descripción:
--   1. Idempotencia offline: UNIQUE (visita_id, tipo) → impide duplicar
--      entrada o salida para la misma visita, aunque la cola reintente.
--   2. Hotel-match: la salida hereda cuenta_id de la entrada vía trigger
--      (no puede insertarse una salida con cuenta_id distinto de la entrada).
--   3. CHECK temporal: salida.timestamp >= entrada.timestamp (vía trigger).
--   4. Índice compuesto para getVisitaActiva().
--   5. RLS supervisor: ven SOLO ingresos de cuentas asignadas en worker.user_cuentas.
-- =============================================================================

-- ============================================================================
-- PARTE 1: LIMPIEZA PRE-CONSTRAINT (datos corruptos en producción)
-- ============================================================================
-- El usuario aceptó pérdida de datos corruptos: es preferible borrar registros
-- inválidos que mantener inconsistencia. Los corruptos no son recuperables
-- de forma confiable porque violan invariantes de negocio que ahora se imponen.
--
-- Orden:
--   1.1  Deduplicar (visita_id, tipo): conservar el más antiguo.
--   1.2  Borrar salidas huérfanas (sin entrada con mismo visita_id).
--   1.3  Borrar salidas con cuenta_id distinto al de la entrada (hotel mismatch).
--   1.4  Borrar salidas con piletero_id distinto al de la entrada.
--   1.5  Borrar salidas con timestamp anterior al de la entrada.
--
-- Log de auditoría: cada DELETE va precedido por un INSERT en pg_temp si se
-- desea recuperar (deshabilitado por simplicidad; los logs de Postgres ya
-- registran la migración). Se usan RAISE NOTICE para contar las filas borradas.

-- 1.1 — Deduplicar pares (visita_id, tipo).
DO $$
DECLARE
  v_deleted_count INTEGER;
BEGIN
  WITH duplicados AS (
    SELECT id,
           ROW_NUMBER() OVER (
             PARTITION BY visita_id, tipo
             ORDER BY created_at ASC, id ASC
           ) AS rn
    FROM pileteria.ingresos
  )
  DELETE FROM pileteria.ingresos
  WHERE id IN (SELECT id FROM duplicados WHERE rn > 1);

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RAISE NOTICE '[MIGRACIÓN] Duplicados eliminados (visita_id, tipo): %', v_deleted_count;
END $$;

-- 1.2 — Borrar salidas huérfanas (sin entrada correspondiente).
DO $$
DECLARE
  v_deleted_count INTEGER;
BEGIN
  DELETE FROM pileteria.ingresos s
  WHERE s.tipo = 'salida'
    AND NOT EXISTS (
      SELECT 1 FROM pileteria.ingresos e
      WHERE e.visita_id = s.visita_id
        AND e.tipo = 'entrada'
    );

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RAISE NOTICE '[MIGRACIÓN] Salidas huérfanas eliminadas: %', v_deleted_count;
END $$;

-- 1.3 — Borrar salidas con cuenta_id mismatch respecto a su entrada.
DO $$
DECLARE
  v_deleted_count INTEGER;
BEGIN
  DELETE FROM pileteria.ingresos s
  USING pileteria.ingresos e
  WHERE s.tipo = 'salida'
    AND e.tipo = 'entrada'
    AND s.visita_id = e.visita_id
    AND s.cuenta_id <> e.cuenta_id;

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RAISE NOTICE '[MIGRACIÓN] Salidas con cuenta_id mismatch eliminadas: %', v_deleted_count;
END $$;

-- 1.4 — Borrar salidas con piletero_id mismatch respecto a su entrada.
DO $$
DECLARE
  v_deleted_count INTEGER;
BEGIN
  DELETE FROM pileteria.ingresos s
  USING pileteria.ingresos e
  WHERE s.tipo = 'salida'
    AND e.tipo = 'entrada'
    AND s.visita_id = e.visita_id
    AND s.piletero_id <> e.piletero_id;

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RAISE NOTICE '[MIGRACIÓN] Salidas con piletero_id mismatch eliminadas: %', v_deleted_count;
END $$;

-- 1.5 — Borrar salidas con timestamp anterior a su entrada (orden inválido).
DO $$
DECLARE
  v_deleted_count INTEGER;
BEGIN
  DELETE FROM pileteria.ingresos s
  USING pileteria.ingresos e
  WHERE s.tipo = 'salida'
    AND e.tipo = 'entrada'
    AND s.visita_id = e.visita_id
    AND s."timestamp" < e."timestamp";

  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
  RAISE NOTICE '[MIGRACIÓN] Salidas con timestamp anterior a entrada eliminadas: %', v_deleted_count;
END $$;

-- ============================================================================
-- PARTE 2: UNIQUE constraint (visita_id, tipo)
-- ============================================================================
-- Garantiza paridad 1:1 entre entrada y salida por visita.
-- También previene doble-INSERT desde retries de la cola offline.

ALTER TABLE pileteria.ingresos
  ADD CONSTRAINT uq_ingresos_visita_tipo UNIQUE (visita_id, tipo);

COMMENT ON CONSTRAINT uq_ingresos_visita_tipo ON pileteria.ingresos IS
'Garantiza que cada visita tiene como máximo 1 entrada y 1 salida.
Previene duplicados por reintentos de cola offline y data corruption.';

-- ============================================================================
-- PARTE 3: índice compuesto para getVisitaActiva
-- ============================================================================
-- Query frecuente: WHERE piletero_id = ? AND tipo = 'entrada' ORDER BY timestamp DESC.

CREATE INDEX IF NOT EXISTS idx_ingresos_piletero_tipo_ts
  ON pileteria.ingresos (piletero_id, tipo, timestamp DESC);

-- Índice para resolver salida-por-entrada (LEFT JOIN s.visita_id = e.visita_id AND s.tipo='salida').
CREATE INDEX IF NOT EXISTS idx_ingresos_visita_tipo
  ON pileteria.ingresos (visita_id, tipo);

-- ============================================================================
-- PARTE 4: trigger BEFORE INSERT — hereda y valida cuenta_id en salida + orden temporal
-- ============================================================================
-- En la salida:
--   - Si cuenta_id viene NULL: hereda el de la entrada con mismo visita_id.
--   - Si cuenta_id viene seteado: debe coincidir con el de la entrada (rechaza mismatch de hotel).
--   - timestamp debe ser >= entrada.timestamp.
--   - La entrada DEBE existir.

CREATE OR REPLACE FUNCTION pileteria.validate_ingreso_pair()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
  v_entrada_cuenta_id UUID;
  v_entrada_piletero_id UUID;
  v_entrada_timestamp TIMESTAMPTZ;
BEGIN
  IF NEW.tipo = 'salida' THEN
    SELECT cuenta_id, piletero_id, "timestamp"
      INTO v_entrada_cuenta_id, v_entrada_piletero_id, v_entrada_timestamp
    FROM pileteria.ingresos
    WHERE visita_id = NEW.visita_id
      AND tipo = 'entrada'
    LIMIT 1;

    IF v_entrada_cuenta_id IS NULL THEN
      RAISE EXCEPTION
        'No existe entrada para visita_id=%; no se puede registrar salida sin entrada.',
        NEW.visita_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    -- Hotel-match: salida debe ser del mismo hotel que la entrada.
    IF NEW.cuenta_id IS NULL THEN
      NEW.cuenta_id := v_entrada_cuenta_id;
    ELSIF NEW.cuenta_id <> v_entrada_cuenta_id THEN
      RAISE EXCEPTION
        'cuenta_id de salida (%) no coincide con entrada (%) para visita_id=%.',
        NEW.cuenta_id, v_entrada_cuenta_id, NEW.visita_id
        USING ERRCODE = 'check_violation';
    END IF;

    -- Piletero-match: salida debe ser del mismo piletero.
    IF NEW.piletero_id <> v_entrada_piletero_id THEN
      RAISE EXCEPTION
        'piletero_id de salida (%) no coincide con entrada (%) para visita_id=%.',
        NEW.piletero_id, v_entrada_piletero_id, NEW.visita_id
        USING ERRCODE = 'check_violation';
    END IF;

    -- Orden temporal: la salida no puede ser anterior a la entrada.
    IF NEW."timestamp" < v_entrada_timestamp THEN
      RAISE EXCEPTION
        'timestamp de salida (%) anterior a entrada (%) para visita_id=%.',
        NEW."timestamp", v_entrada_timestamp, NEW.visita_id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION pileteria.validate_ingreso_pair() IS
'Valida invariantes de negocio para entrada/salida:
- La salida exige entrada previa (mismo visita_id).
- cuenta_id y piletero_id de la salida deben coincidir con los de la entrada.
- timestamp de salida >= timestamp de entrada.';

DROP TRIGGER IF EXISTS trg_validate_ingreso_pair ON pileteria.ingresos;
CREATE TRIGGER trg_validate_ingreso_pair
  BEFORE INSERT ON pileteria.ingresos
  FOR EACH ROW
  EXECUTE FUNCTION pileteria.validate_ingreso_pair();

-- ============================================================================
-- PARTE 5: RLS supervisor por cuenta asignada (no global)
-- ============================================================================
-- Antes: cualquier supervisor_pileteria podía ver TODOS los ingresos.
-- Ahora: solo los de cuentas en worker.user_cuentas (o admin = todos).

DROP POLICY IF EXISTS pileteria_ingresos_select_supervisor ON pileteria.ingresos;

CREATE POLICY pileteria_ingresos_select_supervisor
ON pileteria.ingresos FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR (
    public.is_supervisor_pileteria()
    AND cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

COMMENT ON POLICY pileteria_ingresos_select_supervisor ON pileteria.ingresos IS
'Supervisores ven ingresos solo de cuentas asignadas (worker.user_cuentas). Admin ve todo.';
