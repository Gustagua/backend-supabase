-- =============================================================================
-- SYNC-14 (issue #38; defectos D-23 y D-24 de la auditoría de sincronización)
--
--   1. Los hoteles (clients.cuentas) y las asignaciones de piletero (worker.user_cuentas) entran en el
--      registro de cambios (pileteria.sync_changes): asignar un hotel a un piletero produce un cambio
--      visible para ese piletero, y quitarlo (o borrar el hotel) también.
--   2. Lectura paginada con cursor del servidor: pileteria.get_catalog_changes(p_cursor, p_limit).
--   3. Retención del registro y respuesta «bajá todo» (bajar_todo) para un cursor más viejo que la retención.
--
-- El cursor NO es un reloj. sync_changes.created_at vale now(), la hora de INICIO de la transacción: dos
-- escritores concurrentes confirman en un orden distinto al de sus marcas de tiempo, y la fila que
-- confirmó tarde quedaría detrás de una marca que ya avanzó (subida y jamás entregada). El cursor es
-- (xmin_w, id): xmin_w es el id de la transacción que escribió el cambio, y la lectura solo sirve lo que
-- está por debajo de pg_snapshot_xmin(pg_current_snapshot()), es decir, lo de transacciones ya terminadas.
-- Una fila que confirma tarde no se saltea: espera y sale en la lectura siguiente. (Misma técnica que el
-- delta de Colportores, 0002_sync_infra.sql.)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Columnas nuevas de sync_changes
-- -----------------------------------------------------------------------------
-- xmin_w: transacción que escribió el cambio (lo pone el DEFAULT dentro del trigger, en la transacción del escritor).
-- user_id: destinatario. NULL = según cuenta_id (como hasta ahora). Con valor, el cambio lo ve solo ese usuario
--          (y los admin): lo necesitan las asignaciones, porque al quitar una asignación el piletero ya no
--          pertenece a la cuenta y por cuenta_id no vería su propia baja.
ALTER TABLE pileteria.sync_changes
  ADD COLUMN xmin_w xid8 NOT NULL DEFAULT pg_current_xact_id(),
  ADD COLUMN user_id UUID;

COMMENT ON COLUMN pileteria.sync_changes.xmin_w IS
  'Transacción que escribió el cambio: es la mitad del cursor del servidor (xmin_w, id). Ver get_catalog_changes.';
COMMENT ON COLUMN pileteria.sync_changes.user_id IS
  'Destinatario del cambio: si no es NULL, solo ese usuario (y los admin) lo ven; si es NULL, se filtra por cuenta_id.';

CREATE INDEX pileteria_sync_changes_cursor_idx ON pileteria.sync_changes (xmin_w, id);

-- Quién ve qué: lo de siempre (global o de sus cuentas) más lo dirigido a uno mismo; lo dirigido a otro no.
DROP POLICY IF EXISTS pileteria_sync_changes_select_authenticated ON pileteria.sync_changes;
CREATE POLICY pileteria_sync_changes_select_authenticated
ON pileteria.sync_changes FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR (user_id IS NULL AND (cuenta_id IS NULL OR cuenta_id IN (SELECT public.my_cuenta_ids())))
  OR user_id = (SELECT public.current_uid())
);

-- -----------------------------------------------------------------------------
-- 2. Retención: hasta qué transacción se purgó el registro
-- -----------------------------------------------------------------------------
CREATE TABLE pileteria.sync_retencion (
  id BOOLEAN PRIMARY KEY DEFAULT true CHECK (id),   -- una sola fila
  purgado_hasta xid8 NOT NULL DEFAULT '0',
  purgado_en TIMESTAMPTZ
);
COMMENT ON TABLE pileteria.sync_retencion IS
  'Una fila: la transacción más nueva cuyos cambios de sync_changes ya se purgaron. Un cursor que no está por encima de ella no se puede continuar: bajar_todo.';
INSERT INTO pileteria.sync_retencion (id) VALUES (true);

ALTER TABLE pileteria.sync_retencion ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE pileteria.sync_retencion FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE pileteria.sync_retencion TO authenticated;
CREATE POLICY pileteria_sync_retencion_select_authenticated
ON pileteria.sync_retencion FOR SELECT TO authenticated
USING (true);

-- Purga: borra el registro más viejo que p_retener y anota hasta dónde. Corre por pg_cron (abajo); nadie más la ejecuta.
-- Se corta por transacción (xmin_w) y no por fecha: así todo lo que tenga un xmin_w <= purgado_hasta ya no está,
-- y la regla «cursor <= purgado_hasta => bajar_todo» es exacta aunque dos transacciones hayan confirmado fuera de orden.
CREATE OR REPLACE FUNCTION pileteria.purgar_sync_changes(p_retener interval DEFAULT interval '90 days')
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hasta xid8;
  v_borradas bigint;
BEGIN
  SELECT max(sc.xmin_w) INTO v_hasta
  FROM pileteria.sync_changes sc
  WHERE sc.created_at < now() - p_retener
    AND sc.xmin_w < pg_snapshot_xmin(pg_current_snapshot());
  IF v_hasta IS NULL THEN
    RETURN 0;
  END IF;

  UPDATE pileteria.sync_retencion
     SET purgado_hasta = greatest(purgado_hasta, v_hasta), purgado_en = now();
  DELETE FROM pileteria.sync_changes WHERE xmin_w <= v_hasta;
  GET DIAGNOSTICS v_borradas = ROW_COUNT;
  RETURN v_borradas;
END;
$$;
COMMENT ON FUNCTION pileteria.purgar_sync_changes(interval) IS
  'Purga el registro de cambios más viejo que p_retener (90 días por defecto) y anota hasta qué transacción. La corre pg_cron.';
REVOKE EXECUTE ON FUNCTION pileteria.purgar_sync_changes(interval) FROM PUBLIC, anon, authenticated;

SELECT cron.unschedule('pileteria-purgar-sync-changes')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'pileteria-purgar-sync-changes');
SELECT cron.schedule(
  'pileteria-purgar-sync-changes',
  '30 3 * * *',
  $$SELECT pileteria.purgar_sync_changes()$$
);

-- -----------------------------------------------------------------------------
-- 3. Hoteles y asignaciones en el registro de cambios
-- -----------------------------------------------------------------------------
-- Los dos registran bajo el catálogo `cuentas` (el que ya existe en catalog_versions desde 20260121120000 y
-- que nada incrementaba). La función genérica track_catalog_change no sirve: usa el nombre de la tabla como
-- catálogo y espera una columna cuenta_id.

-- Hoteles: tipo_entidad 'cuentas', entidad_id = id, cuenta_id = el propio hotel (lo ven quienes lo tienen asignado y los admin).
CREATE OR REPLACE FUNCTION pileteria.track_cuenta_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row JSONB;
  v_accion CHAR(1);
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_accion := 'D'; v_row := to_jsonb(OLD);
  ELSIF TG_OP = 'INSERT' THEN
    v_accion := 'I'; v_row := to_jsonb(NEW);
  ELSE
    v_accion := 'U'; v_row := to_jsonb(NEW);
  END IF;

  INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, datos, cuenta_id)
  VALUES ('cuentas', v_row->>'id', v_accion, v_row, (v_row->>'id')::UUID);

  UPDATE pileteria.catalog_versions SET version = version + 1, updated_at = now() WHERE catalog = 'cuentas';
  IF NOT FOUND THEN
    INSERT INTO pileteria.catalog_versions (catalog, version) VALUES ('cuentas', 1)
    ON CONFLICT (catalog) DO UPDATE SET version = pileteria.catalog_versions.version + 1, updated_at = now();
  END IF;

  PERFORM pg_notify('catalog_changes', json_build_object(
    'table', 'cuentas', 'action', v_accion, 'id', v_row->>'id', 'cuenta_id', v_row->>'id')::text);

  RETURN COALESCE(NEW, OLD);
END;
$$;
COMMENT ON FUNCTION pileteria.track_cuenta_change() IS
  'Trigger de clients.cuentas: registra el hotel en sync_changes (catálogo cuentas) y sube la versión del catálogo.';

-- Asignaciones: tipo_entidad 'user_cuentas', entidad_id = 'user_id:cuenta_id', dirigido al piletero asignado
-- (user_id), así ve tanto el alta como la baja de su asignación. Sube también la versión del catálogo `cuentas`:
-- para el teléfono, su lista de hoteles cambió.
CREATE OR REPLACE FUNCTION pileteria.track_user_cuenta_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row JSONB;
  v_accion CHAR(1);
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_accion := 'D'; v_row := to_jsonb(OLD);
  ELSIF TG_OP = 'INSERT' THEN
    v_accion := 'I'; v_row := to_jsonb(NEW);
  ELSE
    v_accion := 'U'; v_row := to_jsonb(NEW);
  END IF;

  INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, datos, cuenta_id, user_id)
  VALUES ('user_cuentas', (v_row->>'user_id') || ':' || (v_row->>'cuenta_id'), v_accion, v_row,
          (v_row->>'cuenta_id')::UUID, (v_row->>'user_id')::UUID);

  UPDATE pileteria.catalog_versions SET version = version + 1, updated_at = now() WHERE catalog = 'cuentas';
  IF NOT FOUND THEN
    INSERT INTO pileteria.catalog_versions (catalog, version) VALUES ('cuentas', 1)
    ON CONFLICT (catalog) DO UPDATE SET version = pileteria.catalog_versions.version + 1, updated_at = now();
  END IF;

  PERFORM pg_notify('catalog_changes', json_build_object(
    'table', 'user_cuentas', 'action', v_accion, 'id', (v_row->>'user_id') || ':' || (v_row->>'cuenta_id'),
    'cuenta_id', v_row->>'cuenta_id')::text);

  RETURN COALESCE(NEW, OLD);
END;
$$;
COMMENT ON FUNCTION pileteria.track_user_cuenta_change() IS
  'Trigger de worker.user_cuentas: registra la asignación (alta, cambio o baja) dirigida al piletero y sube la versión del catálogo cuentas.';

-- Triggers: Postgres chequea EXECUTE al crearlos, no al dispararlos; nadie los invoca a mano.
REVOKE EXECUTE ON FUNCTION pileteria.track_cuenta_change()      FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.track_user_cuenta_change() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS track_changes_cuentas ON clients.cuentas;
CREATE TRIGGER track_changes_cuentas
AFTER INSERT OR UPDATE OR DELETE ON clients.cuentas
FOR EACH ROW EXECUTE FUNCTION pileteria.track_cuenta_change();

DROP TRIGGER IF EXISTS track_changes_user_cuentas ON worker.user_cuentas;
CREATE TRIGGER track_changes_user_cuentas
AFTER INSERT OR UPDATE OR DELETE ON worker.user_cuentas
FOR EACH ROW EXECUTE FUNCTION pileteria.track_user_cuenta_change();

-- -----------------------------------------------------------------------------
-- 4. Lectura paginada con cursor del servidor
-- -----------------------------------------------------------------------------
-- SECURITY INVOKER: lee sync_changes con los permisos de quien llama, así que la RLS decide qué ve cada uno
-- (la función no filtra ni recibe el usuario por parámetro).
--
-- Respuesta (jsonb):
--   bajar_todo  true => el teléfono tiene que bajar todo el catálogo y seguir desde `cursor`. Pasa si no manda
--               cursor (primera vez), si el cursor es más viejo que la retención, si no se entiende o si es
--               de un futuro que este servidor no tiene. `motivo` dice cuál. `cambios` viene vacío.
--   cambios     [{id, tipo_entidad, entidad_id, accion, datos, cuenta_id, created_at}] en orden de cursor.
--   hay_mas     true => pedir de nuevo con el `cursor` devuelto, sin esperar.
--   cursor      guardarlo (solo si la bajada se aplicó entera) y mandarlo en el próximo pedido.
-- Aplicar un cambio dos veces es inocuo (alta/modificación = upsert, baja = borrar si existe): un cambio puede
-- repetirse después de un «bajá todo».
CREATE OR REPLACE FUNCTION pileteria.get_catalog_changes(p_cursor TEXT DEFAULT NULL, p_limit INTEGER DEFAULT 500)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
DECLARE
  v_horizonte xid8 := pg_snapshot_xmin(pg_current_snapshot());
  v_limite INTEGER := least(greatest(coalesce(p_limit, 500), 1), 1000);
  v_xw xid8;
  v_id BIGINT;
  v_purgado xid8;
  v_motivo TEXT;
  v_cambios JSONB;
  v_cursores TEXT[];
  v_hay_mas BOOLEAN;
  v_n INTEGER;
BEGIN
  IF (SELECT public.current_uid()) IS NULL THEN
    RAISE EXCEPTION 'get_catalog_changes requiere un usuario autenticado' USING ERRCODE = '42501';
  END IF;

  SELECT purgado_hasta INTO v_purgado FROM pileteria.sync_retencion;

  IF p_cursor IS NULL THEN
    v_motivo := 'sin_cursor';
  ELSIF p_cursor !~ '^[0-9]{1,18}:[0-9]{1,18}$' THEN
    v_motivo := 'cursor_invalido';
  ELSE
    v_xw := split_part(p_cursor, ':', 1)::xid8;
    v_id := split_part(p_cursor, ':', 2)::BIGINT;
    IF v_xw > v_horizonte THEN
      v_motivo := 'cursor_invalido';          -- de otra base o del futuro: ante la duda, bajar todo
    ELSIF v_xw <= v_purgado THEN
      v_motivo := 'cursor_antiguo';           -- más viejo que la retención: puede faltar lo purgado
    END IF;
  END IF;

  IF v_motivo IS NOT NULL THEN
    RETURN jsonb_build_object(
      'bajar_todo', true, 'motivo', v_motivo, 'cambios', '[]'::jsonb, 'hay_mas', false,
      'cursor', v_horizonte::TEXT || ':0');
  END IF;

  -- Una fila de más para saber si hay otra página.
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', p.id, 'tipo_entidad', p.tipo_entidad, 'entidad_id', p.entidad_id, 'accion', p.accion,
           'datos', p.datos, 'cuenta_id', p.cuenta_id, 'created_at', p.created_at) ORDER BY p.xmin_w, p.id)
         FILTER (WHERE p.rn <= v_limite), '[]'::jsonb),
         coalesce(array_agg(p.xmin_w::TEXT || ':' || p.id ORDER BY p.xmin_w, p.id) FILTER (WHERE p.rn <= v_limite), '{}'),
         coalesce(bool_or(p.rn > v_limite), false)
    INTO v_cambios, v_cursores, v_hay_mas
  FROM (
    SELECT sc.*, row_number() OVER (ORDER BY sc.xmin_w, sc.id) AS rn
    FROM (
      SELECT * FROM pileteria.sync_changes s
      WHERE s.xmin_w < v_horizonte AND (s.xmin_w, s.id) > (v_xw, v_id)
      ORDER BY s.xmin_w, s.id
      LIMIT v_limite + 1
    ) sc
  ) p;

  v_n := coalesce(cardinality(v_cursores), 0);
  RETURN jsonb_build_object(
    'bajar_todo', false,
    'cambios', v_cambios,
    'hay_mas', v_hay_mas,
    -- Con más páginas, el cursor es el de la última fila entregada. En la última, todo lo anterior al
    -- horizonte ya está entregado (o no lo ve este usuario): el cursor puede saltar hasta ahí.
    'cursor', CASE WHEN v_hay_mas THEN v_cursores[v_n] ELSE v_horizonte::TEXT || ':0' END);
END;
$$;
COMMENT ON FUNCTION pileteria.get_catalog_changes(TEXT, INTEGER) IS
  'Cambios de catálogo posteriores a un cursor del servidor (xmin_w:id), paginados y filtrados por RLS. Cursor ausente o más viejo que la retención: bajar_todo = true. Ver docs/sync-catalogos.md.';

REVOKE EXECUTE ON FUNCTION pileteria.get_catalog_changes(TEXT, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.get_catalog_changes(TEXT, INTEGER) TO authenticated;
