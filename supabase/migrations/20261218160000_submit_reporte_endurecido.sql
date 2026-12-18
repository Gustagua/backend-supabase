-- =============================================================================
-- Migración: endurecer submit_reporte y la política INSERT de reportes (G-07 / SEC-07, SEC-08)
-- Fecha: 2026-12-18
-- Descripción:
--   1. pileteria.submit_reporte (SECURITY DEFINER):
--      - SET search_path = '' (todo calificado con schema).
--      - Verifica que p_piscina_id sea de una cuenta de my_cuenta_ids() (o que el
--        usuario sea admin). Una piscina ajena (o inexistente) responde
--        success=false, detail=42501, sin revelar si existe.
--      - Idempotencia por (piletero_id, client_local_id): un client_local_id de
--        otro piletero NO devuelve su reporte; cada piletero tiene el suyo.
--        El índice único global pasa a ser compuesto y el INSERT usa
--        ON CONFLICT para resolver la carrera de dos envíos simultáneos.
--      - Valida las URLs de imágenes (ver pileteria.imagen_url_permitida).
--      El formato de respuesta NO cambia (success / reporte_id / already_exists /
--      counts / error / detail): la cola del mobile sigue igual.
--   2. pileteria.imagen_url_permitida(text): una URL es válida si es del Storage
--      propio (<supabase_url>/storage/v1/object/...) o de un host/base listado en
--      `imagenes_hosts_permitidos` (GUC app.settings.imagenes_hosts_permitidos o
--      secret de Vault `imagenes_hosts_permitidos`; lista separada por comas, p. ej.
--      `cdn.gustagua.com,media.gustagua.com`; una entrada sin esquema es https://).
--      Sin configurar, solo vale el Storage propio (falla cerrado).
--      Alta de la configuración: ver README.md, sección «Imágenes de reportes».
--   3. Política INSERT de pileteria.reportes: piletero_id = auth.uid() para todos
--      (también admin); además admin, o piletero con piscina de sus cuentas.
-- =============================================================================

-- 1. Idempotencia por piletero: índice único compuesto en lugar del global.
CREATE UNIQUE INDEX IF NOT EXISTS pileteria_reportes_piletero_local_id_idx
  ON pileteria.reportes (piletero_id, client_local_id)
  WHERE client_local_id IS NOT NULL;

DROP INDEX IF EXISTS pileteria.pileteria_reportes_local_id_idx;

-- 2. Validador de URLs de imágenes. Interno: solo lo llama submit_reporte.
CREATE OR REPLACE FUNCTION pileteria.imagen_url_permitida(p_url TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_supabase_url TEXT;
  v_hosts TEXT;
  v_entrada TEXT;
  v_prefijo TEXT;
BEGIN
  v_url := lower(btrim(coalesce(p_url, '')));

  -- Vacía, con espacios/caracteres de control o con barra invertida: no.
  IF v_url = '' OR v_url ~ '[[:space:][:cntrl:]\\]' THEN
    RETURN false;
  END IF;

  -- Storage propio del proyecto.
  v_supabase_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );
  IF v_supabase_url IS NOT NULL THEN
    v_prefijo := lower(regexp_replace(btrim(v_supabase_url), '/+$', '')) || '/storage/v1/object/';
    IF starts_with(v_url, v_prefijo) THEN
      RETURN true;
    END IF;
  END IF;

  -- Hosts del CDN de R2 (configuración del servidor).
  v_hosts := notifications.server_secret(
    'app.settings.imagenes_hosts_permitidos', 'imagenes_hosts_permitidos');
  IF v_hosts IS NOT NULL THEN
    FOREACH v_entrada IN ARRAY string_to_array(v_hosts, ',')
    LOOP
      v_entrada := lower(regexp_replace(btrim(v_entrada), '/+$', ''));
      CONTINUE WHEN v_entrada = '';
      IF v_entrada !~ '^https?://' THEN
        v_entrada := 'https://' || v_entrada;
      END IF;
      -- El prefijo termina en '/': el host tiene que coincidir entero
      -- (rechaza cdn.x.com.evil.com y cdn.x.com@evil.com).
      IF starts_with(v_url, v_entrada || '/') THEN
        RETURN true;
      END IF;
    END LOOP;
  END IF;

  RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION pileteria.imagen_url_permitida(TEXT) FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION pileteria.imagen_url_permitida(TEXT) IS
  'Valida que una URL de imagen sea del Storage propio o de un host de imagenes_hosts_permitidos. Interna (la usa submit_reporte).';

-- 3. submit_reporte endurecido. Misma firma y mismo formato de respuesta.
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

-- Solo usuarios con sesión (y el servidor): anon y PUBLIC no ejecutan.
REVOKE ALL ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.submit_reporte(
  INT, TEXT, TEXT, TEXT, TIMESTAMPTZ, JSON, JSON, JSON, JSON
) TO authenticated, service_role;

COMMENT ON FUNCTION pileteria.submit_reporte IS
  'Inserta un reporte completo atómicamente. Acepta JSON para compatibilidad con PostgREST. Verifica que la piscina sea de las cuentas del usuario (o admin), es idempotente por (piletero, client_local_id) y valida las URLs de imágenes (Storage propio o imagenes_hosts_permitidos).';

-- 4. Política INSERT de reportes: nadie crea reportes a nombre de otro.
DROP POLICY IF EXISTS pileteria_reportes_insert_authenticated ON pileteria.reportes;

CREATE POLICY pileteria_reportes_insert_authenticated
ON pileteria.reportes FOR INSERT TO authenticated
WITH CHECK (
  piletero_id = (SELECT public.current_uid())
  AND (
    public.is_admin()
    OR (
      public.is_piletero()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);
