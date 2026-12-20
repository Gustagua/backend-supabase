-- pgTAP: issue #39 (SYNC-13; defectos D-17, D-18 y D-19 parcial; contrato docs/contrato-sync.md §5).
-- pileteria.registrar_ingreso: idempotente por (visita_id, tipo) con «ya estaba», salida sin entrada =
-- `entrada_pendiente` (reintentable), hotel no asignado rechazado, hora con zona.
BEGIN;
SELECT plan(47);

-- Devuelve {sqlstate, message, hint} del error de una llamada (o NULL si no falla).
CREATE FUNCTION pg_temp.err(p_sql TEXT) RETURNS TEXT[] LANGUAGE plpgsql AS $$
DECLARE s TEXT; m TEXT; h TEXT;
BEGIN
  EXECUTE p_sql;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT, h = PG_EXCEPTION_HINT;
  RETURN ARRAY[s, m, h];
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.err(TEXT) TO authenticated, anon;

-- ---- Fixtures: pileteros P (hotel H1) y Q (hotel H2); H3 no está asignado a nadie
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000098a1'), ('00000000-0000-0000-0000-0000000098b2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000098a1', 'P'), ('00000000-0000-0000-0000-0000000098b2', 'Q');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000098a1', 'piletero'), ('00000000-0000-0000-0000-0000000098b2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-000000009801', 'Hotel 98-1'),
  ('10000000-0000-0000-0000-000000009802', 'Hotel 98-2'),
  ('10000000-0000-0000-0000-000000009803', 'Hotel 98-3');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000098a1', '10000000-0000-0000-0000-000000009801'),
  ('00000000-0000-0000-0000-0000000098a1', '10000000-0000-0000-0000-000000009802'),
  ('00000000-0000-0000-0000-0000000098b2', '10000000-0000-0000-0000-000000009802');

-- ---- La función y sus privilegios
SELECT has_function('pileteria', 'registrar_ingreso',
  ARRAY['uuid', 'text', 'uuid', 'timestamp with time zone', 'numeric', 'numeric', 'boolean'],
  'existe pileteria.registrar_ingreso');
SELECT is((SELECT p.prosecdef FROM pg_proc p WHERE p.oid = 'pileteria.registrar_ingreso(uuid,text,uuid,timestamptz,numeric,numeric,boolean)'::regprocedure),
  true, 'es SECURITY DEFINER');
SELECT is((SELECT p.proconfig FROM pg_proc p WHERE p.oid = 'pileteria.registrar_ingreso(uuid,text,uuid,timestamptz,numeric,numeric,boolean)'::regprocedure),
  ARRAY['search_path=""'], 'con search_path vacío');
SELECT is(has_function_privilege('anon', 'pileteria.registrar_ingreso(uuid,text,uuid,timestamptz,numeric,numeric,boolean)', 'EXECUTE'),
  false, 'anon no puede ejecutarla');
SELECT is(has_function_privilege('authenticated', 'pileteria.registrar_ingreso(uuid,text,uuid,timestamptz,numeric,numeric,boolean)', 'EXECUTE'),
  true, 'authenticated sí');

-- ---- Entrada: se registra con la hora y la marca que mandó el teléfono
CREATE TEMP TABLE res (n INT PRIMARY KEY, r JSONB);
GRANT ALL ON res TO authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 1, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000981', 'entrada', '10000000-0000-0000-0000-000000009801',
  '2026-12-20 10:00:00+00', -34.6037, -58.3816, true);
-- Reintentos: mismo (visita, tipo) con otra hora y otras marcas (la respuesta anterior se perdió).
INSERT INTO res SELECT 2, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000981', 'entrada', '10000000-0000-0000-0000-000000009801',
  '2026-12-20 10:00:00+00', -34.6037, -58.3816, true);
INSERT INTO res SELECT 3, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000981', 'entrada', '10000000-0000-0000-0000-000000009802',
  '2026-12-20 11:30:00+00', NULL, NULL, false);
RESET ROLE;
SELECT is((SELECT r->>'estado' FROM res WHERE n = 1), 'registrado', 'la entrada se registra');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 1), false, 'la primera llamada no es «ya estaba»');
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000981'), 1,
  'queda una sola fila');
SELECT is((SELECT "timestamp" FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000981' AND tipo = 'entrada'),
  '2026-12-20 10:00:00+00'::timestamptz, 'guarda la hora con zona que mandó el teléfono (D-19)');
SELECT is((SELECT registrado_offline FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000981' AND tipo = 'entrada'),
  true, 'guarda la marca «registrado sin conexión»');
SELECT is((SELECT piletero_id FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000981' AND tipo = 'entrada'),
  '00000000-0000-0000-0000-0000000098a1'::uuid, 'el piletero es el del token, no un parámetro');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 2), true, 'repetir la entrada responde «ya estaba»');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 2), 'ya_estaba', 'el estado dice ya_estaba');
SELECT is((SELECT r->>'ingreso_id' FROM res WHERE n = 2), (SELECT r->>'ingreso_id' FROM res WHERE n = 1),
  '«ya estaba» devuelve la misma fila');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 3), true,
  'repetir con otros datos también es «ya estaba»');
SELECT is((SELECT "timestamp" || '|' || cuenta_id || '|' || registrado_offline FROM pileteria.ingresos
  WHERE visita_id = '20000000-0000-0000-0000-000000000981' AND tipo = 'entrada'),
  '2026-12-20 10:00:00+00|10000000-0000-0000-0000-000000009801|true',
  'repetir no cambia lo ya guardado');
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000981'), 1,
  'tres llamadas, una sola fila');

-- ---- D-18: la salida sin entrada responde `entrada_pendiente` (reintentable), no una clave foránea
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098a1', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000982', 'salida',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 12:00:00+00')$$,
  'PT409', 'entrada_pendiente', 'una salida sin entrada da el código «entrada pendiente»');
SELECT is((pg_temp.err($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000982', 'salida',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 12:00:00+00')$$))[3] IS NOT NULL, true,
  '«entrada pendiente» trae un texto para el piletero');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000982'), 0,
  'la salida sin entrada no deja nada guardado');

-- ---- La entrada llega después: ahora la misma salida sí se registra, y repetirla es «ya estaba»
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 4, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000982', 'entrada', '10000000-0000-0000-0000-000000009801', '2026-12-20 11:00:00+00');
INSERT INTO res SELECT 5, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000982', 'salida', '10000000-0000-0000-0000-000000009801',
  '2026-12-20 12:00:00+00', NULL, NULL, true);
INSERT INTO res SELECT 6, pileteria.registrar_ingreso(
  '20000000-0000-0000-0000-000000000982', 'salida', '10000000-0000-0000-0000-000000009801', '2026-12-20 12:05:00+00');
RESET ROLE;
SELECT is((SELECT r->>'estado' FROM res WHERE n = 4), 'registrado', 'la entrada que llegó tarde se registra');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 5), 'registrado', 'con su entrada, la salida se registra');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 6), true, 'repetir la salida responde «ya estaba»');
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000982'), 2,
  'quedan una entrada y una salida');
SELECT is((SELECT "timestamp" FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000982' AND tipo = 'salida'),
  '2026-12-20 12:00:00+00'::timestamptz, 'la salida guarda la hora de la pantalla, no la de la llegada ni la del reintento');

-- ---- Hotel no asignado
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000983', 'entrada',
  '10000000-0000-0000-0000-000000009803', '2026-12-20 10:00:00+00')$$,
  'PT422', 'hotel_no_asignado', 'una entrada a un hotel no asignado se rechaza');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000983', 'salida',
  '10000000-0000-0000-0000-000000009803', '2026-12-20 10:00:00+00')$$,
  'PT422', 'hotel_no_asignado', 'una salida sin entrada a un hotel no asignado también (esperar no lo arregla)');
-- El hotel H1 es de P pero no de Q.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098b2', true);
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000984', 'entrada',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 10:00:00+00')$$,
  'PT422', 'hotel_no_asignado', 'el hotel de otro piletero tampoco vale');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id IN
  ('20000000-0000-0000-0000-000000000983', '20000000-0000-0000-0000-000000000984')), 0,
  'ninguna de las rechazadas dejó una fila');

-- ---- La idempotencia sobrevive a que le quiten el hotel al piletero (respuesta perdida)
DELETE FROM worker.user_cuentas
  WHERE user_id = '00000000-0000-0000-0000-0000000098a1' AND cuenta_id = '10000000-0000-0000-0000-000000009801';
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098a1', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000981', 'entrada',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 10:00:00+00'))->>'estado', 'ya_estaba',
  'un reintento después de perder el hotel termina en «ya estaba»');
-- Y la salida de una visita ya abierta no queda trabada por el mismo motivo.
SELECT is((pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000981', 'salida',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 10:30:00+00'))->>'estado', 'registrado',
  'la salida de una visita ya abierta se registra aunque le hayan quitado el hotel');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000985', 'entrada',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 10:00:00+00')$$,
  'PT422', 'hotel_no_asignado', 'una entrada nueva a ese hotel ya se rechaza');
RESET ROLE;

-- ---- La salida tiene que ser del mismo hotel y no anterior a su entrada
SET LOCAL ROLE authenticated;
SELECT is((pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000986', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00'))->>'estado', 'registrado', 'entrada en H2');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000986', 'salida',
  '10000000-0000-0000-0000-000000009801', '2026-12-20 11:00:00+00')$$,
  'PT422', 'valor_fuera_de_rango', 'una salida de otro hotel que su entrada es inválida');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000986', 'salida',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 09:00:00+00')$$,
  'PT422', 'valor_fuera_de_rango', 'una salida anterior a su entrada es inválida');
RESET ROLE;

-- ---- Otro piletero no puede usar ni leer una visita ajena
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098b2', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000986', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00')$$,
  'PT409', 'dato_repetido', 'repetir la entrada de la visita de otro piletero no devuelve «ya estaba»');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000986', 'salida',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 12:00:00+00')$$,
  'PT409', 'dato_repetido', 'ni registra una salida en la visita de otro');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000986'), 1,
  'la visita ajena quedó intacta');

-- ---- Argumentos inválidos y sesión
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098a1', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000987', 'paso',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00')$$,
  'PT422', 'valor_fuera_de_rango', 'un tipo que no es entrada ni salida es inválido');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000987', 'entrada',
  '10000000-0000-0000-0000-000000009802', NULL)$$,
  'PT422', 'valor_fuera_de_rango', 'sin hora es inválido');
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000987', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00', 91, 0)$$,
  'PT422', 'valor_fuera_de_rango', 'una latitud fuera de rango es inválida');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000987', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00')$$,
  'PT401', 'sin_sesion', 'sin usuario responde «sin sesión»');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000987', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00')$$,
  '42501', NULL, 'anon no puede ejecutarla');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE visita_id = '20000000-0000-0000-0000-000000000987'), 0,
  'ningún argumento inválido dejó una fila');

-- ---- La vía vieja (insert directo) sigue funcionando para las apps viejas
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000098a1', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, "timestamp")
  VALUES ('20000000-0000-0000-0000-000000000988', '00000000-0000-0000-0000-0000000098a1',
          '10000000-0000-0000-0000-000000009802', 'entrada', '2026-12-20 10:00:00+00')$$,
  'el insert directo de las apps viejas sigue andando');
-- Una entrada puesta por la vía vieja también cuenta para «ya estaba» y para la salida.
SELECT is((pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000988', 'entrada',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:00:00+00'))->>'estado', 'ya_estaba',
  'una entrada de la vía vieja es «ya estaba» en la nueva');
SELECT is((pileteria.registrar_ingreso('20000000-0000-0000-0000-000000000988', 'salida',
  '10000000-0000-0000-0000-000000009802', '2026-12-20 10:20:00+00'))->>'estado', 'registrado',
  'y su salida se registra por la vía nueva');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
