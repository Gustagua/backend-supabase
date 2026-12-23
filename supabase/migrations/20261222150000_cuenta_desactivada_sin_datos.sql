-- =============================================================================
-- Migración: una cuenta desactivada no lee ni envía datos (issue #103)
-- =============================================================================
-- Desactivar a un trabajador (worker.profiles.activo = false) no le quitaba nada mientras le durara la sesión: has_role,
-- has_any_role y my_cuenta_ids no miraban la marca. Con esta migración:
--   1. Para el servidor no tiene roles ni cuentas (las tres funciones; la RLS y las RPC las usan).
--   2. Política RESTRICTIVA `solo_cuenta_activa` en toda tabla de negocio y en storage.objects: cubre lo que las políticas
--      permiten sin pasar por esas funciones (filas propias por auth.uid(), catálogos con USING (true), las políticas de
--      ingresos que miran worker.user_roles directo). Solo le queda LEER su propia fila de worker.profiles.
--      TODA TABLA NUEVA con RLS en esos schemas la tiene que sumar (lo verifica supabase/tests/00_esquema.sql).
--   3. submit_reporte_v2, registrar_ingreso y get_catalog_changes fallan con PT403 `cuenta_desactivada` (no reintentable);
--      add_product_to_report y can_add_product_to_report lo dicen en su respuesta, con su forma de siempre.
--   4. No es destinataria de avisos (supervisores de la cuenta, pileteros, visita prolongada; get_admins ya la excluía).
-- Bloquea solo activo = false: un usuario sin fila en worker.profiles (p. ej. del portal de clientes) sigue igual.
--   5. Las llamadas a is_admin() y compañía en las políticas pasan a (SELECT …): una vez por consulta, no por fila.
-- No toca datos: reactivar la cuenta devuelve todo como estaba, sin volver a asignar roles ni hoteles.
-- public.register_push_token no cambia: registrar el token del teléfono sigue sacándoselo al usuario anterior (#93), y a
-- la cuenta desactivada no se le envían avisos.
-- =============================================================================

-- 0. La regla, en una función: falso solo si quien llama tiene activo = false.
CREATE OR REPLACE FUNCTION public.cuenta_activa()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT NOT EXISTS (SELECT 1 FROM worker.profiles p WHERE p.id = auth.uid() AND p.activo = false);
$$;

REVOKE EXECUTE ON FUNCTION public.cuenta_activa() FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.cuenta_activa() TO authenticated, service_role;

COMMENT ON FUNCTION public.cuenta_activa() IS
'Falso solo si el usuario del JWT tiene worker.profiles.activo = false (#103). Sin fila de perfil es verdadero. La usan las políticas solo_cuenta_activa, las RPC del envío y las Edge Functions.';

-- 1. Los ayudantes de las políticas. La condición va escrita acá (no llama a cuenta_activa()) para no sumar otra llamada a
-- función en las políticas que evalúan is_admin() y compañía fila por fila. is_admin, is_piletero e is_supervisor_pileteria
-- pasan por has_role/has_any_role. CREATE OR REPLACE conserva los permisos; se repiten STABLE, SECURITY DEFINER y search_path.
CREATE OR REPLACE FUNCTION public.has_role(role_code TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM worker.user_roles ur
    JOIN worker.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
    AND r.codigo = role_code
    AND r.activo = true
    AND NOT EXISTS (SELECT 1 FROM worker.profiles p WHERE p.id = auth.uid() AND p.activo = false)
  );
$$;

CREATE OR REPLACE FUNCTION public.has_any_role(role_codes TEXT[])
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM worker.user_roles ur
    JOIN worker.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
    AND r.codigo = ANY(role_codes)
    AND r.activo = true
    AND NOT EXISTS (SELECT 1 FROM worker.profiles p WHERE p.id = auth.uid() AND p.activo = false)
  );
$$;

CREATE OR REPLACE FUNCTION public.my_cuenta_ids()
RETURNS SETOF UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT cuenta_id FROM worker.user_cuentas
  WHERE user_id = auth.uid()
  AND NOT EXISTS (SELECT 1 FROM worker.profiles p WHERE p.id = auth.uid() AND p.activo = false);
$$;

-- 2. Política restrictiva: se suma (AND) a las permisivas de cada tabla. El (SELECT …) la evalúa una sola vez por consulta.
DO $$
DECLARE
  t RECORD;
BEGIN
  FOR t IN
    SELECT n.nspname, c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'p') AND c.relrowsecurity
      AND n.nspname IN ('worker', 'clients', 'pileteria', 'stock', 'trabajos', 'audit', 'notifications', 'ops')
      AND (n.nspname, c.relname) <> ('worker', 'profiles')
  LOOP
    EXECUTE format(
      'CREATE POLICY solo_cuenta_activa ON %I.%I AS RESTRICTIVE FOR ALL TO authenticated '
      'USING ((SELECT public.cuenta_activa())) WITH CHECK ((SELECT public.cuenta_activa()))',
      t.nspname, t.relname);
  END LOOP;
END $$;

CREATE POLICY solo_cuenta_activa ON storage.objects AS RESTRICTIVE FOR ALL TO authenticated
USING ((SELECT public.cuenta_activa()))
WITH CHECK ((SELECT public.cuenta_activa()));

-- Su propia fila de perfil se sigue leyendo (con ella la app sabe que la cuenta está desactivada); no la escribe.
CREATE POLICY solo_cuenta_activa ON worker.profiles AS RESTRICTIVE FOR ALL TO authenticated
USING ((SELECT public.cuenta_activa()) OR id = (SELECT public.current_uid()))
WITH CHECK ((SELECT public.cuenta_activa()));

-- 3. RPC SECURITY DEFINER (no pasan por la RLS): mismo cuerpo que la versión anterior más el chequeo de la cuenta.
-- CREATE OR REPLACE conserva permisos y comentarios.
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

  -- Cuenta desactivada (#103): no envía nada, ni el reintento de algo que ya estaba. No reintentable (403 del contrato).
  IF NOT public.cuenta_activa() THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'cuenta_desactivada',
      HINT = 'Tu cuenta está desactivada, así que no se puede enviar. Lo que cargaste sigue en este teléfono. Avisá a tu supervisor.';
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
    -- ---- Solo piletero, supervisor de piletería o admin envían reportes (decisión de Cristian, 21/12/2026, «Reportar»).
    --      Es un 403 del contrato (sesión válida sin permiso): «inválido», y se informa al servicio de errores.
    IF NOT public.has_any_role(ARRAY['admin', 'piletero', 'supervisor_pileteria']) THEN
      RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'forbidden',
        HINT = 'Tu usuario no puede enviar reportes. Avisá a soporte.';
    END IF;

    -- ---- La pileta tiene que ser de una cuenta del piletero o del supervisor (o ser admin). Una inexistente responde igual que una ajena.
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

CREATE OR REPLACE FUNCTION pileteria.registrar_ingreso(
  p_visita_id          UUID,
  p_tipo               TEXT,
  p_cuenta_id          UUID,
  p_timestamp          TIMESTAMPTZ,
  p_latitud            NUMERIC DEFAULT NULL,
  p_longitud           NUMERIC DEFAULT NULL,
  p_registrado_offline BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       UUID := auth.uid();
  v_existente pileteria.ingresos%ROWTYPE;
  v_entrada   pileteria.ingresos%ROWTYPE;
  v_nuevo     pileteria.ingresos%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = 'PT401', MESSAGE = 'sin_sesion',
      HINT = 'Tu sesión venció. Iniciá sesión de nuevo para enviar lo pendiente.';
  END IF;

  -- Cuenta desactivada (#103): no envía nada, ni el reintento de algo que ya estaba. No reintentable (403 del contrato).
  IF NOT public.cuenta_activa() THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'cuenta_desactivada',
      HINT = 'Tu cuenta está desactivada, así que no se puede enviar. Lo que cargaste sigue en este teléfono. Avisá a tu supervisor.';
  END IF;

  -- Argumentos: un valor que el servidor nunca va a aceptar es «inválido», no un error interno.
  IF p_visita_id IS NULL OR p_cuenta_id IS NULL OR p_timestamp IS NULL
     OR p_tipo IS NULL OR p_tipo NOT IN ('entrada', 'salida')
     OR (p_latitud IS NOT NULL AND (p_latitud < -90 OR p_latitud > 90))
     OR (p_longitud IS NOT NULL AND (p_longitud < -180 OR p_longitud > 180)) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
      HINT = 'El registro de la visita tiene un dato inválido (tipo, hotel, hora o ubicación). Avisá a soporte.';
  END IF;

  -- La visita es de este piletero: un visita_id que ya usa otro no se lee ni se pisa.
  IF EXISTS (
    SELECT 1 FROM pileteria.ingresos i
    WHERE i.visita_id = p_visita_id AND i.piletero_id <> v_uid
  ) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'dato_repetido',
      HINT = 'El identificador de esta visita ya está en uso por otro registro. Avisá a soporte.';
  END IF;

  -- Idempotencia: va antes de las demás validaciones. Un reintento cuya respuesta se perdió termina
  -- en «ya estaba» aunque entre medio le hayan sacado el hotel al piletero. No cambia lo guardado.
  SELECT * INTO v_existente
  FROM pileteria.ingresos i
  WHERE i.visita_id = p_visita_id AND i.tipo = p_tipo;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'estado', 'ya_estaba', 'ya_estaba', true,
      'ingreso_id', v_existente.id, 'visita_id', v_existente.visita_id, 'tipo', v_existente.tipo,
      'cuenta_id', v_existente.cuenta_id, 'timestamp', v_existente."timestamp",
      'registrado_offline', v_existente.registrado_offline
    );
  END IF;

  -- Solo un piletero (o el admin) registra entradas y salidas (decisión de Cristian, 21/12/2026, «Ingresos»). Va después de la
  -- idempotencia, igual que la validación del hotel. Es un 403 del contrato (sesión válida sin permiso): «inválido».
  IF NOT public.has_any_role(ARRAY['admin', 'piletero']) THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'forbidden',
      HINT = 'Tu usuario no puede registrar ingresos. Avisá a soporte.';
  END IF;

  IF p_tipo = 'entrada' THEN
    IF NOT public.is_admin() AND NOT EXISTS (
      SELECT 1 FROM worker.user_cuentas uc WHERE uc.user_id = v_uid AND uc.cuenta_id = p_cuenta_id
    ) THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'hotel_no_asignado',
        HINT = 'Este hotel no está asignado a tu usuario. Pedile a tu supervisor que te lo asigne.';
    END IF;
  ELSE
    SELECT * INTO v_entrada
    FROM pileteria.ingresos i
    WHERE i.visita_id = p_visita_id AND i.tipo = 'entrada';

    IF NOT FOUND THEN
      -- Sin entrada y con un hotel que no es suyo, esperar no arregla nada: es inválido.
      IF NOT public.is_admin() AND NOT EXISTS (
        SELECT 1 FROM worker.user_cuentas uc WHERE uc.user_id = v_uid AND uc.cuenta_id = p_cuenta_id
      ) THEN
        RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'hotel_no_asignado',
          HINT = 'Este hotel no está asignado a tu usuario. Pedile a tu supervisor que te lo asigne.';
      END IF;
      -- La entrada todavía no llegó: el teléfono reintenta con espera (clase «reintentar»).
      RAISE EXCEPTION USING ERRCODE = 'PT409', MESSAGE = 'entrada_pendiente',
        HINT = 'La entrada de esta visita todavía no llegó al servidor. Se vuelve a intentar sola.';
    END IF;

    -- La salida es del mismo hotel que la entrada y no puede ser anterior a ella (misma regla que el
    -- disparador validate_ingreso_pair, pero con el código del contrato y no un 23514 crudo).
    IF v_entrada.cuenta_id <> p_cuenta_id OR p_timestamp < v_entrada."timestamp" THEN
      RAISE EXCEPTION USING ERRCODE = 'PT422', MESSAGE = 'valor_fuera_de_rango',
        HINT = 'La salida no coincide con su entrada (hotel u hora anterior a la entrada). Avisá a soporte.';
    END IF;
  END IF;

  -- La clave única (visita_id, tipo) serializa dos llamadas concurrentes con la misma visita: la que
  -- pierde no inserta y devuelve lo de la ganadora como «ya estaba».
  INSERT INTO pileteria.ingresos (
    visita_id, piletero_id, cuenta_id, tipo, "timestamp", latitud, longitud, registrado_offline
  )
  VALUES (
    p_visita_id, v_uid, p_cuenta_id, p_tipo, p_timestamp, p_latitud, p_longitud,
    COALESCE(p_registrado_offline, FALSE)
  )
  ON CONFLICT (visita_id, tipo) DO NOTHING
  RETURNING * INTO v_nuevo;

  IF NOT FOUND THEN
    SELECT * INTO v_existente
    FROM pileteria.ingresos i
    WHERE i.visita_id = p_visita_id AND i.tipo = p_tipo;
    RETURN jsonb_build_object(
      'estado', 'ya_estaba', 'ya_estaba', true,
      'ingreso_id', v_existente.id, 'visita_id', v_existente.visita_id, 'tipo', v_existente.tipo,
      'cuenta_id', v_existente.cuenta_id, 'timestamp', v_existente."timestamp",
      'registrado_offline', v_existente.registrado_offline
    );
  END IF;

  RETURN jsonb_build_object(
    'estado', 'registrado', 'ya_estaba', false,
    'ingreso_id', v_nuevo.id, 'visita_id', v_nuevo.visita_id, 'tipo', v_nuevo.tipo,
    'cuenta_id', v_nuevo.cuenta_id, 'timestamp', v_nuevo."timestamp",
    'registrado_offline', v_nuevo.registrado_offline
  );
END;
$$;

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

  -- Cuenta desactivada (#103): esta función conserva su forma (contrato §6: success=false y el código en `error`).
  IF NOT public.cuenta_activa() THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'cuenta_desactivada',
      'message', 'Tu cuenta está desactivada, así que no se puede enviar. Lo que cargaste sigue en este teléfono. Avisá a tu supervisor.'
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

CREATE OR REPLACE FUNCTION pileteria.can_add_product_to_report(p_reporte_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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

  IF NOT public.cuenta_activa() THEN
    RETURN jsonb_build_object(
      'can_add', false,
      'reason', 'cuenta_desactivada'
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

  -- Cuenta desactivada (#103): falla en vez de responder vacío, así el teléfono no avanza su cursor y al reactivarla
  -- recibe todo lo que cambió mientras tanto.
  IF NOT public.cuenta_activa() THEN
    RAISE EXCEPTION USING ERRCODE = 'PT403', MESSAGE = 'cuenta_desactivada',
      HINT = 'Tu cuenta está desactivada. Avisá a tu supervisor.';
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

-- 4. Avisos: una cuenta desactivada no es destinataria.
CREATE OR REPLACE FUNCTION worker.get_users_by_role_for_cuenta(
  p_cuenta_id UUID,
  p_role_codigo TEXT
)
RETURNS UUID[]
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
DECLARE
  v_user_ids UUID[];
BEGIN
  SELECT ARRAY_AGG(uc.user_id)
  INTO v_user_ids
  FROM worker.user_cuentas uc
  JOIN worker.user_roles ur ON ur.user_id = uc.user_id
  JOIN worker.roles r ON r.id = ur.role_id
  WHERE uc.cuenta_id = p_cuenta_id
    AND r.codigo = p_role_codigo
    AND r.activo = true
    AND NOT EXISTS (SELECT 1 FROM worker.profiles p WHERE p.id = uc.user_id AND p.activo = false);

  RETURN COALESCE(v_user_ids, '{}');
END;
$$;

CREATE OR REPLACE FUNCTION pileteria.get_tareas_atrasadas()
RETURNS TABLE (
  tarea_piscina_id BIGINT,
  piscina_id BIGINT,
  piscina_nombre TEXT,
  cuenta_id UUID,
  cuenta_nombre TEXT,
  tarea_id BIGINT,
  tarea_nombre TEXT,
  tipo_frecuencia TEXT,
  obligatorio BOOLEAN,
  ultima_ejecucion TIMESTAMPTZ,
  dias_atraso INTEGER,
  prioridad SMALLINT,
  notificacion_enabled BOOLEAN,
  notificacion_reglas JSONB,
  piletero_ids UUID[],
  supervisor_ids UUID[],
  admin_ids UUID[]
) AS $$
BEGIN
  RETURN QUERY
  WITH atrasadas AS (
    -- Paso 1: días de atraso de cada tarea según la única regla, pileteria.tarea_vencida (NULL = no está atrasada).
    -- Usa solo task_notification_config (campos de frecuencia duplicados por trigger).
    SELECT
      tnc.tarea_piscina_id,
      tnc.tipo_frecuencia,
      tnc.ultima_ejecucion,
      tnc.enabled AS notificacion_enabled,
      tnc.reglas AS notificacion_reglas,
      pileteria.tarea_vencida(tnc.tipo_frecuencia, tnc.intervalo, tnc.ultima_ejecucion,
        (now() AT TIME ZONE 'America/Argentina/Buenos_Aires')::date) AS dias_atraso
    FROM notifications.task_notification_config tnc
    WHERE tnc.enabled = true
  )
  -- Paso 2: solo para las atrasadas, joins para nombres y destinatarios.
  SELECT
    a.tarea_piscina_id,
    p.id AS piscina_id,
    p.nombre AS piscina_nombre,
    c.id AS cuenta_id,
    c.nombre AS cuenta_nombre,
    t.id AS tarea_id,
    t.nombre AS tarea_nombre,
    a.tipo_frecuencia,
    tp.obligatorio,
    a.ultima_ejecucion,
    a.dias_atraso,
    tp.prioridad,
    a.notificacion_enabled,
    a.notificacion_reglas,
    worker.get_users_by_role_for_cuenta(c.id, 'piletero') AS piletero_ids,
    worker.get_users_by_role_for_cuenta(c.id, 'supervisor_pileteria') AS supervisor_ids,
    worker.get_admins() AS admin_ids
  FROM atrasadas a
  JOIN pileteria.tareas_piscina tp ON tp.id = a.tarea_piscina_id
  JOIN pileteria.tareas t ON t.id = tp.tarea_id
  JOIN pileteria.piscinas p ON p.id = tp.piscina_id
  JOIN clients.cuentas c ON c.id = p.cuenta_id
  WHERE a.dias_atraso IS NOT NULL
    AND tp.activo = true
    AND t.activo = true
    AND p.activo = true
    -- Se lista si la cuenta tiene un piletero asignado, aunque esté desactivado (#103): el aviso al supervisor y al admin
    -- no se pierde; la cuenta desactivada solo deja de estar entre los destinatarios.
    AND EXISTS (
      SELECT 1
      FROM worker.user_cuentas uc
      JOIN worker.user_roles ur ON ur.user_id = uc.user_id
      JOIN worker.roles r ON r.id = ur.role_id
      WHERE uc.cuenta_id = c.id AND r.codigo = 'piletero' AND r.activo = true
    )
  ORDER BY a.dias_atraso DESC, tp.prioridad ASC NULLS LAST;
END;
$$ LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '';

CREATE OR REPLACE FUNCTION pileteria.get_visitas_prolongadas(
  p_horas_minimo INT DEFAULT 6
)
RETURNS TABLE (
  visita_id     UUID,
  piletero_id   UUID,
  cuenta_id     UUID,
  cuenta_nombre TEXT,
  entrada_ts    TIMESTAMPTZ,
  horas_activa  INT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH ultima_entrada_por_piletero AS (
    SELECT DISTINCT ON (e.piletero_id)
      e.visita_id,
      e.piletero_id,
      e.cuenta_id,
      e."timestamp" AS entrada_ts
    FROM pileteria.ingresos e
    WHERE e.tipo = 'entrada'
    ORDER BY e.piletero_id, e."timestamp" DESC
  )
  SELECT
    ue.visita_id,
    ue.piletero_id,
    ue.cuenta_id,
    c.nombre        AS cuenta_nombre,
    ue.entrada_ts,
    (EXTRACT(EPOCH FROM (now() - ue.entrada_ts))::int / 3600) AS horas_activa
  FROM ultima_entrada_por_piletero ue
  LEFT JOIN pileteria.ingresos s
    ON s.visita_id = ue.visita_id
   AND s.tipo = 'salida'
  JOIN clients.cuentas c
    ON c.id = ue.cuenta_id
  WHERE s.id IS NULL                                                  -- última sin salida
    AND ue.entrada_ts < now() - make_interval(hours => p_horas_minimo) -- ≥ N horas
    AND ue.entrada_ts > now() - interval '24 hours'                   -- < 24h (no legacy)
    AND NOT EXISTS (                                                  -- cuenta desactivada: no se le avisa (#103)
      SELECT 1 FROM worker.profiles pr WHERE pr.id = ue.piletero_id AND pr.activo = false
    )
  ORDER BY ue.entrada_ts ASC;
$$;

-- 5. Que las políticas no queden más lentas. Muchas llaman is_admin(), is_piletero(), is_supervisor_pileteria() o
-- has_any_role() fila por fila, y ahora cada llamada mira además el perfil. Se envuelven en (SELECT …), que Postgres evalúa
-- una sola vez por consulta (son STABLE y no reciben columnas de la fila): mismo resultado, muchas menos llamadas.
-- Se reescribe lo que haya al aplicar: primero se desenvuelve lo que ya venía envuelto y después se envuelve todo.
-- Va al final: cambia el search_path de la transacción.
DO $$
DECLARE
  p RECORD;
  v_using TEXT;
  v_check TEXT;
  v_sql TEXT;
BEGIN
  -- Con search_path vacío, pg_policies devuelve las expresiones con todos los nombres calificados.
  SET LOCAL search_path = '';

  FOR p IN
    SELECT schemaname, tablename, policyname, qual, with_check
    FROM pg_catalog.pg_policies
    WHERE schemaname IN ('public', 'worker', 'clients', 'pileteria', 'stock', 'trabajos', 'audit', 'notifications', 'ops')
      AND concat(qual, ' ', with_check) ~ '\m(is_admin|is_piletero|is_supervisor_pileteria|has_any_role)\('
  LOOP
    v_using := p.qual;
    v_check := p.with_check;

    v_using := regexp_replace(v_using, '\( SELECT public\.(is_admin|is_piletero|is_supervisor_pileteria)\(\) AS \w+\)', 'public.\1()', 'g');
    v_check := regexp_replace(v_check, '\( SELECT public\.(is_admin|is_piletero|is_supervisor_pileteria)\(\) AS \w+\)', 'public.\1()', 'g');
    v_using := regexp_replace(v_using, 'public\.(is_admin|is_piletero|is_supervisor_pileteria)\(\)', '(SELECT public.\1())', 'g');
    v_check := regexp_replace(v_check, 'public\.(is_admin|is_piletero|is_supervisor_pileteria)\(\)', '(SELECT public.\1())', 'g');
    v_using := regexp_replace(v_using, 'public\.has_any_role\((ARRAY\[[^]]*\])\)', '(SELECT public.has_any_role(\1))', 'g');
    v_check := regexp_replace(v_check, 'public\.has_any_role\((ARRAY\[[^]]*\])\)', '(SELECT public.has_any_role(\1))', 'g');

    v_sql := format('ALTER POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename);
    IF v_using IS NOT NULL THEN
      v_sql := v_sql || ' USING (' || v_using || ')';
    END IF;
    IF v_check IS NOT NULL THEN
      v_sql := v_sql || ' WITH CHECK (' || v_check || ')';
    END IF;
    EXECUTE v_sql;
  END LOOP;
END $$;
