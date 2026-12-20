-- =============================================================================
-- Migración: RPC pileteria.registrar_ingreso, idempotente y con «entrada pendiente» reintentable
-- Issue #39 (SYNC-13; defectos D-17, D-18 y D-19 parcial). Contrato: docs-organizacion
-- docs/contrato-sync.md §2.1 y §5; ADR-007.
--
-- Hoy el teléfono inserta directo en pileteria.ingresos. Esa vía queda como está (las apps
-- viejas la usan); esta función es la vía nueva del motor de sincronización:
--   1. Idempotente por (visita_id, tipo): repetir una entrada o una salida responde «ya estaba»
--      en lugar de una violación de clave duplicada (23505), sin cambiar lo ya guardado.
--   2. Una salida cuya entrada todavía no llegó responde con el código `entrada_pendiente`
--      (clase «reintentar»), no con foreign_key_violation (que el teléfono toma como definitiva).
--   3. Valida que el hotel esté asignado al piletero (hoy la política solo mira piletero_id).
--   4. Hora con zona (timestamptz) y la marca «registrado sin conexión».
--
-- Forma del error (contrato §2.1): RAISE EXCEPTION con SQLSTATE propio, MESSAGE = código del
-- contrato y HINT = texto para el piletero. El SQLSTATE `PTnnn` hace que PostgREST responda con
-- el estado HTTP nnn; el teléfono clasifica por `message`, nunca por el estado ni por el texto.
-- =============================================================================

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

  IF p_tipo = 'entrada' THEN
    IF NOT EXISTS (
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
      IF NOT EXISTS (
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
- Idempotente por (visita_id, tipo): repetir responde ya_estaba=true sin cambiar lo guardado.
- Salida sin entrada: error entrada_pendiente (clase reintentar). Hotel no asignado: hotel_no_asignado (inválido).
- Errores: SQLSTATE PTnnn, MESSAGE = código del contrato, HINT = texto para el piletero.
- Hora con zona; registrado_offline marca lo hecho sin conexión.';

REVOKE EXECUTE ON FUNCTION pileteria.registrar_ingreso(uuid, text, uuid, timestamptz, numeric, numeric, boolean) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.registrar_ingreso(uuid, text, uuid, timestamptz, numeric, numeric, boolean) TO authenticated, service_role;
