-- =============================================================================
-- Migración: permisos y ajustes decididos por Cristian el 21/12/2026 (issue #74)
-- Ninguna cambia quién crea trabajadores ni da roles: eso sigue siendo solo del admin.
--
--   1. «Sup. edita» (origen docs-organizacion#3): el supervisor de piletería edita el perfil
--      (nombre, teléfono, activo) de los pileteros de sus cuentas con `update_worker_profile`.
--      Los presets de tareas NO se tocan: `task_presets` no está atada a una cuenta y el alcance
--      lo decide Cristian (pendiente §3; la política de escritura sigue siendo solo admin).
--   2. «Ingresos» (H1, origen #12): solo un piletero registra entradas y salidas, y solo en hoteles
--      de sus cuentas; el admin, en cualquiera. Vale para la política INSERT de `pileteria.ingresos`
--      y para `pileteria.registrar_ingreso`.
--   3. «Reportar» (H2, origen #12): también el supervisor de la cuenta envía reportes. `submit_reporte`
--      y `submit_reporte_v2` aceptan piletero o supervisor de una cuenta de la piscina, más el admin
--      (un usuario con otro rol, aunque tenga la cuenta, no); el INSERT directo en `pileteria.reportes`
--      acepta lo mismo.
--   4. «Huérfanas» (origen #41): el plazo por defecto de `pileteria.fotos_subidas_huerfanas` pasa de
--      30 a 3 días («3 días, alto flujo»). Sigue solo listando: el borrado real necesita OK de Cristian.
--
-- Los datos existentes no se tocan. Solo cambian reglas (políticas y funciones).
-- =============================================================================

-- 1. update_worker_profile: admin (todo, como hasta ahora) o supervisor de piletería (solo pileteros de sus cuentas).
CREATE OR REPLACE FUNCTION public.update_worker_profile(
  worker_id uuid,
  worker_data jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF COALESCE(public.is_admin(), false) THEN
    UPDATE worker.profiles AS p
    SET
      nombre = COALESCE(worker_data->>'nombre', p.nombre),
      apellido = COALESCE(worker_data->>'apellido', p.apellido),
      telefono = COALESCE(worker_data->>'telefono', p.telefono),
      activo = COALESCE((worker_data->>'activo')::boolean, p.activo),
      updated_at = pg_catalog.now()
    WHERE p.id = worker_id;
    RETURN;
  END IF;

  -- Supervisor de piletería: solo a un piletero que comparte una de sus cuentas. No a sí mismo (su
  -- auto-edición es la de la tabla: nombre, apellido, teléfono y avatar), ni a otro supervisor ni a un admin.
  IF NOT COALESCE(public.has_role('supervisor_pileteria'), false)
     OR worker_id IS NULL
     OR worker_id = auth.uid()
     OR NOT EXISTS (
       SELECT 1
       FROM worker.user_roles ur
       JOIN worker.roles r ON r.id = ur.role_id
       WHERE ur.user_id = worker_id AND r.codigo = 'piletero' AND r.activo = true
     )
     OR EXISTS (
       SELECT 1
       FROM worker.user_roles ur
       JOIN worker.roles r ON r.id = ur.role_id
       WHERE ur.user_id = worker_id AND r.codigo IN ('admin', 'supervisor_pileteria')
     )
     OR NOT EXISTS (
       SELECT 1
       FROM worker.user_cuentas uc
       WHERE uc.user_id = worker_id
         AND uc.cuenta_id IN (SELECT public.my_cuenta_ids())
     ) THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  -- El supervisor cambia nombre, teléfono y activo. El apellido y lo demás no se tocan (una clave «apellido» en
  -- worker_data se ignora).
  UPDATE worker.profiles AS p
  SET
    nombre = COALESCE(worker_data->>'nombre', p.nombre),
    telefono = COALESCE(worker_data->>'telefono', p.telefono),
    activo = COALESCE((worker_data->>'activo')::boolean, p.activo),
    updated_at = pg_catalog.now()
  WHERE p.id = worker_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.update_worker_profile(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_worker_profile(uuid, jsonb) TO authenticated;

COMMENT ON FUNCTION public.update_worker_profile(uuid, jsonb) IS
  'Actualiza el perfil de un trabajador. Admin: nombre, apellido, teléfono y activo de cualquiera. Supervisor de piletería: nombre, teléfono y activo de los pileteros de sus cuentas (no de sí mismo, de otro supervisor ni de un admin). Cualquier otro: forbidden (42501). Workaround para bug de schema en supabase-dart.';

-- 2. Ingresos: la política INSERT exige piletero con el hotel en sus cuentas (o admin, libre).
DROP POLICY IF EXISTS pileteria_ingresos_insert_piletero ON pileteria.ingresos;

CREATE POLICY pileteria_ingresos_insert_piletero_o_admin
ON pileteria.ingresos FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR (
    public.is_piletero()
    AND piletero_id = (SELECT public.current_uid())
    AND cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

COMMENT ON POLICY pileteria_ingresos_insert_piletero_o_admin ON pileteria.ingresos IS
'Solo un piletero registra entradas y salidas, a su nombre y en hoteles de sus cuentas (decisión de Cristian, 21/12/2026). El admin, en cualquiera.';

-- 3. Reportes: el INSERT directo acepta piletero o supervisor con la piscina en sus cuentas, a su nombre; el admin, libre.
DROP POLICY IF EXISTS pileteria_reportes_insert_authenticated ON pileteria.reportes;

CREATE POLICY pileteria_reportes_insert_authenticated
ON pileteria.reportes FOR INSERT TO authenticated
WITH CHECK (
  piletero_id = (SELECT public.current_uid())
  AND (
    public.is_admin()
    OR (
      (public.is_piletero() OR public.is_supervisor_pileteria())
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

-- 3b. submit_reporte (vía vieja, misma firma y mismo formato de respuesta): rol piletero, supervisor o admin.
CREATE OR REPLACE FUNCTION pileteria.submit_reporte(
  p_piscina_id INT,
  p_client_local_id TEXT,
  p_estado TEXT DEFAULT 'regular',
  p_observaciones TEXT DEFAULT NULL,
  p_realizado_en TIMESTAMPTZ DEFAULT NOW(),
  p_mediciones JSON DEFAULT '[]'::JSON,
  p_tareas JSON DEFAULT '[]'::JSON,
  p_items JSON DEFAULT '[]'::JSON,
  p_imagenes JSON DEFAULT '[]'::JSON
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_reporte_id BIGINT;
  v_existing_id BIGINT;
  v_piletero_id UUID;
  v_medicion RECORD;
  v_tarea RECORD;
  v_item RECORD;
  v_imagen RECORD;
  v_mediciones_count INT := 0;
  v_tareas_count INT := 0;
  v_items_count INT := 0;
  v_imagenes_count INT := 0;
  v_estado pileteria.estado_piscina;
BEGIN
  v_piletero_id := auth.uid();

  IF v_piletero_id IS NULL THEN
    RAISE EXCEPTION 'Usuario no autenticado';
  END IF;

  -- Validar y convertir estado
  BEGIN
    v_estado := p_estado::pileteria.estado_piscina;
  EXCEPTION WHEN invalid_text_representation THEN
    v_estado := 'regular'::pileteria.estado_piscina;
  END;

  -- IDEMPOTENCIA: solo entre reportes del propio piletero. Va antes de la
  -- verificación de piscina para que un reintento de la cola de un reporte ya
  -- aceptado siga respondiendo ok (no revela nada: es su propio reporte).
  IF p_client_local_id IS NOT NULL THEN
    SELECT id INTO v_existing_id
    FROM pileteria.reportes
    WHERE piletero_id = v_piletero_id
      AND client_local_id = p_client_local_id;

    IF v_existing_id IS NOT NULL THEN
      RETURN json_build_object(
        'success', true,
        'reporte_id', v_existing_id,
        'already_exists', true,
        'message', 'Reporte ya existía'
      );
    END IF;
  END IF;

  -- Solo piletero, supervisor de piletería o admin envían reportes (decisión de Cristian, 21/12/2026, «Reportar»).
  IF NOT public.has_any_role(ARRAY['admin', 'piletero', 'supervisor_pileteria']) THEN
    RAISE EXCEPTION 'Rol no autorizado' USING ERRCODE = '42501';
  END IF;

  -- La piscina tiene que ser de una cuenta del usuario (o ser admin).
  IF NOT (
    public.is_admin()
    OR EXISTS (
      SELECT 1
      FROM pileteria.piscinas p
      WHERE p.id = p_piscina_id
        AND p.cuenta_id IN (SELECT public.my_cuenta_ids())
    )
  ) THEN
    RAISE EXCEPTION 'Piscina no autorizada' USING ERRCODE = '42501';
  END IF;

  -- Las URLs de imágenes tienen que ser del Storage propio o del CDN de R2.
  FOR v_imagen IN
    SELECT *
    FROM json_to_recordset(p_imagenes)
      AS x(url TEXT)
  LOOP
    IF NOT pileteria.imagen_url_permitida(v_imagen.url) THEN
      RAISE EXCEPTION 'URL de imagen no permitida' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  -- INSERT PRINCIPAL (si otro envío simultáneo del mismo piletero ganó la
  -- carrera, no inserta y se devuelve el existente).
  INSERT INTO pileteria.reportes (
    piscina_id,
    piletero_id,
    estado,
    observaciones,
    realizado_en,
    client_local_id
  ) VALUES (
    p_piscina_id,
    v_piletero_id,
    v_estado,
    p_observaciones,
    p_realizado_en,
    p_client_local_id
  )
  ON CONFLICT (piletero_id, client_local_id) WHERE client_local_id IS NOT NULL
  DO NOTHING
  RETURNING id INTO v_reporte_id;

  IF v_reporte_id IS NULL THEN
    SELECT id INTO v_existing_id
    FROM pileteria.reportes
    WHERE piletero_id = v_piletero_id
      AND client_local_id = p_client_local_id;

    RETURN json_build_object(
      'success', true,
      'reporte_id', v_existing_id,
      'already_exists', true,
      'message', 'Reporte ya existía'
    );
  END IF;

  -- Mediciones (desde JSON)
  FOR v_medicion IN
    SELECT *
    FROM json_to_recordset(p_mediciones)
      AS x(medicion_tipo_id INT, valor_decimal NUMERIC, valor_entero INT, valor_enum VARCHAR(50))
  LOOP
    -- Ignorar mediciones de estado_piscina (tipo_id=6) si llegan
    IF v_medicion.medicion_tipo_id = 6 THEN
      CONTINUE;
    END IF;

    INSERT INTO pileteria.reporte_mediciones (
      reporte_id,
      medicion_tipo_id,
      valor_decimal,
      valor_entero,
      valor_enum
    ) VALUES (
      v_reporte_id,
      v_medicion.medicion_tipo_id,
      v_medicion.valor_decimal,
      v_medicion.valor_entero,
      v_medicion.valor_enum
    );

    v_mediciones_count := v_mediciones_count + 1;
  END LOOP;

  -- Tareas (desde JSON)
  FOR v_tarea IN
    SELECT *
    FROM json_to_recordset(p_tareas)
      AS x(tarea_id INT, observacion TEXT)
  LOOP
    INSERT INTO pileteria.reporte_tareas (
      reporte_id,
      tarea_id
    ) VALUES (
      v_reporte_id,
      v_tarea.tarea_id
    );

    v_tareas_count := v_tareas_count + 1;
  END LOOP;

  -- Items/Productos (desde JSON)
  FOR v_item IN
    SELECT *
    FROM json_to_recordset(p_items)
      AS x(item_id INT, cantidad NUMERIC, precio_unitario NUMERIC, marca_snapshot TEXT)
  LOOP
    INSERT INTO pileteria.reporte_items (
      reporte_id,
      item_id,
      cantidad_usada
    ) VALUES (
      v_reporte_id,
      v_item.item_id,
      v_item.cantidad
    );

    v_items_count := v_items_count + 1;
  END LOOP;

  -- Imágenes (desde JSON; ya validadas arriba)
  FOR v_imagen IN
    SELECT *
    FROM json_to_recordset(p_imagenes)
      AS x(url TEXT)
  LOOP
    INSERT INTO pileteria.reporte_imagenes (
      reporte_id,
      url
    ) VALUES (
      v_reporte_id,
      btrim(v_imagen.url)
    );

    v_imagenes_count := v_imagenes_count + 1;
  END LOOP;

  RETURN json_build_object(
    'success', true,
    'reporte_id', v_reporte_id,
    'already_exists', false,
    'counts', json_build_object(
      'mediciones', v_mediciones_count,
      'tareas', v_tareas_count,
      'items', v_items_count,
      'imagenes', v_imagenes_count
    )
  );

EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object(
    'success', false,
    'error', SQLERRM,
    'detail', SQLSTATE
  );
END;
$$;

REVOKE ALL ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) TO authenticated, service_role;

COMMENT ON FUNCTION pileteria.submit_reporte IS
  'Inserta un reporte completo atómicamente. Acepta JSON para compatibilidad con PostgREST. Exige rol piletero, supervisor de piletería o admin; verifica que la piscina sea de las cuentas del usuario (o admin), es idempotente por (piletero, client_local_id) y valida las URLs de imágenes (Storage propio o imagenes_hosts_permitidos).';

-- 3c. submit_reporte_v2: rol piletero, supervisor o admin.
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

COMMENT ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) IS
'Crea un reporte completo atómicamente (contrato docs/contrato-sync.md §2.1 y §3; submit_reporte no cambia).
- Lo envía un piletero o un supervisor de piletería con la pileta en sus cuentas, o un admin; otro rol: forbidden (42501, 403).
- Idempotente por (piletero, client_local_id): repetir devuelve el mismo reporte sin cambiar sus datos y suma las fotos declaradas nuevas.
- p_fotos: ids (UUID) de las fotos del reporte; el reporte no espera a que estén subidas. La respuesta trae el estado de cada foto (pendiente, vinculada, descartada).
- Errores: SQLSTATE PTnnn, MESSAGE = código del contrato (pileta_no_asignada, producto_inexistente, tarea_inexistente, dato_repetido, valor_fuera_de_rango, sin_sesion), DETAIL = el dato, HINT = texto para el piletero.
- Hora con zona (timestamptz).';

REVOKE EXECUTE ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.submit_reporte_v2(BIGINT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSONB, JSONB, JSONB, JSONB) TO authenticated, service_role;

-- 2b. registrar_ingreso: solo piletero (o admin), con el hotel en sus cuentas (el admin, en cualquiera).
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

COMMENT ON FUNCTION pileteria.registrar_ingreso(uuid, text, uuid, timestamptz, numeric, numeric, boolean) IS
'Registra la entrada o la salida de un piletero en un hotel (contrato docs/contrato-sync.md §5).
- Solo un piletero (o un admin) la usa; otro rol: forbidden (42501, 403). El hotel tiene que ser de sus cuentas (el admin, cualquiera).
- Idempotente por (visita_id, tipo): repetir responde ya_estaba=true sin cambiar lo guardado.
- Salida sin entrada: error entrada_pendiente (clase reintentar). Hotel no asignado: hotel_no_asignado (inválido).
- Errores: SQLSTATE PTnnn, MESSAGE = código del contrato, HINT = texto para el piletero.
- Hora con zona; registrado_offline marca lo hecho sin conexión.';

REVOKE EXECUTE ON FUNCTION pileteria.registrar_ingreso(uuid, text, uuid, timestamptz, numeric, numeric, boolean) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.registrar_ingreso(uuid, text, uuid, timestamptz, numeric, numeric, boolean) TO authenticated, service_role;

-- 4. Plazo de huérfanas: 3 días por defecto. Misma firma y mismo cuerpo; solo cambia el valor por defecto.
-- Los permisos (solo service_role) se conservan con CREATE OR REPLACE; se vuelven a fijar por claridad.
CREATE OR REPLACE FUNCTION pileteria.fotos_subidas_huerfanas(p_plazo INTERVAL DEFAULT INTERVAL '3 days')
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

REVOKE EXECUTE ON FUNCTION pileteria.fotos_subidas_huerfanas(INTERVAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.fotos_subidas_huerfanas(INTERVAL) TO service_role;

COMMENT ON FUNCTION pileteria.fotos_subidas_huerfanas(INTERVAL) IS
  'Lista las fotos subidas y sin vincular pasado el plazo (3 días por defecto: decisión de Cristian, 21/12/2026), nunca si ya existe un reporte con su clave. Solo lista; no borra ni cambia nada.';
