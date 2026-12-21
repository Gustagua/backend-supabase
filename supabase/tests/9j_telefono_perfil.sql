-- pgTAP: issue #94. El teléfono del perfil solo tiene dígitos, espacios, +, - y paréntesis (6 a 20 caracteres; vacío o NULL permitido).
-- La regla es un disparador de worker.profiles, así que vale para update_worker_profile, la auto-edición y los INSERT.
-- Los datos que ya existen no se tocan: un teléfono viejo inválido no impide editar el resto del perfil.
BEGIN;
SELECT plan(32);

-- ---- Fixtures (como postgres; la transacción se revierte al final)
-- a1 admin · s1 supervisor de C1 · p1 piletero de C1 · p2 piletero de C1 con un teléfono viejo inválido
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000094a1'), ('00000000-0000-0000-0000-0000000094b1'),
  ('00000000-0000-0000-0000-0000000094c1'), ('00000000-0000-0000-0000-0000000094c2'),
  ('00000000-0000-0000-0000-0000000094d1'), ('00000000-0000-0000-0000-0000000094d2');
INSERT INTO worker.profiles (id, nombre, apellido, telefono) VALUES
  ('00000000-0000-0000-0000-0000000094a1', 'Admin', 'A', '1111111'),
  ('00000000-0000-0000-0000-0000000094b1', 'Sup', 'S', '2222222'),
  ('00000000-0000-0000-0000-0000000094c1', 'Pil1', 'Uno', '3333333');
-- Dato viejo: se inserta con el disparador apagado (como si ya existiera antes de la migración).
ALTER TABLE worker.profiles DISABLE TRIGGER trg_validar_telefono_perfil;
INSERT INTO worker.profiles (id, nombre, apellido, telefono) VALUES
  ('00000000-0000-0000-0000-0000000094c2', 'Pil2', 'Dos', 'llamar a Juan');
ALTER TABLE worker.profiles ENABLE TRIGGER trg_validar_telefono_perfil;
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000094a1', 'admin'),
    ('00000000-0000-0000-0000-0000000094b1', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000094c1', 'piletero'),
    ('00000000-0000-0000-0000-0000000094c2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-000000009401', 'Hotel 94');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000094b1', '10000000-0000-0000-0000-000000009401'),
  ('00000000-0000-0000-0000-0000000094c1', '10000000-0000-0000-0000-000000009401'),
  ('00000000-0000-0000-0000-0000000094c2', '10000000-0000-0000-0000-000000009401');

-- ---- El disparador existe y es seguro
SELECT is((SELECT count(*)::int FROM pg_trigger WHERE tgname = 'trg_validar_telefono_perfil' AND NOT tgisinternal
           AND tgrelid = 'worker.profiles'::regclass), 1, 'el disparador de validación existe en worker.profiles');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'worker.validar_telefono_perfil()'::regprocedure),
  ARRAY['search_path=""'], 'la función del disparador tiene search_path vacío');
SELECT is(has_function_privilege('authenticated', 'worker.validar_telefono_perfil()', 'EXECUTE')
       OR has_function_privilege('anon', 'worker.validar_telefono_perfil()', 'EXECUTE'), false,
  'ni anon ni authenticated pueden llamar a la función del disparador');

-- ---- update_worker_profile como admin: válidos
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000094a1', true);
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"+54 (11) 4567-8901"}'::jsonb)$$,
  'admin: teléfono con +, paréntesis, guiones y espacios');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"123456"}'::jsonb)$$,
  'admin: 6 caracteres (mínimo)');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"12345678901234567890"}'::jsonb)$$,
  'admin: 20 caracteres (máximo)');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":""}'::jsonb)$$,
  'admin: vacío permitido');
RESET ROLE;
SELECT is((SELECT telefono FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000094c1'), '',
  'el vacío quedó guardado');

-- ---- update_worker_profile como admin: inválidos (mensaje claro, 23514, y el valor anterior no cambia)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000094a1', true);
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"llamar mañana"}'::jsonb)$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', 'letras: rechazado con el mensaje');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', jsonb_build_object('telefono', convert_from('\xf09f93ae313233343536', 'UTF8')))$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', 'emoji: rechazado');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', jsonb_build_object('telefono', repeat('1', 500)))$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', '500 caracteres: rechazado');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"12345"}'::jsonb)$$,
  '23514', NULL, '5 caracteres: rechazado (menos que el mínimo)');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"123456789012345678901"}'::jsonb)$$,
  '23514', NULL, '21 caracteres: rechazado (más que el máximo)');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"12345.67"}'::jsonb)$$,
  '23514', NULL, 'punto: rechazado');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', jsonb_build_object('telefono', E'123456\n'))$$,
  '23514', NULL, 'salto de línea: rechazado');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"123456; DROP TABLE x"}'::jsonb)$$,
  '23514', NULL, 'texto con SQL: rechazado');
RESET ROLE;
SELECT is((SELECT telefono FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000094c1'), '',
  'tras los rechazos el teléfono guardado no cambió');

-- ---- update_worker_profile como supervisor de la cuenta
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000094b1', true);
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"(011) 555-1234"}'::jsonb)$$,
  'supervisor: teléfono válido');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"telefono":"abcdefgh"}'::jsonb)$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', 'supervisor: letras rechazadas');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c1', '{"nombre":"Otro"}'::jsonb)$$,
  'sin clave telefono no se valida nada y se edita lo demás');
RESET ROLE;
SELECT is((SELECT telefono || '|' || nombre FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000094c1'),
  '(011) 555-1234|Otro', 'quedó el último teléfono válido y el nombre nuevo');

-- ---- Auto-edición del perfil (UPDATE directo con el GRANT por columna)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000094c1', true);
SELECT lives_ok($$UPDATE worker.profiles SET telefono = '+54 9 11 1234-5678' WHERE id = '00000000-0000-0000-0000-0000000094c1'$$,
  'el usuario se pone un teléfono válido');
SELECT throws_ok($$UPDATE worker.profiles SET telefono = 'mi número' WHERE id = '00000000-0000-0000-0000-0000000094c1'$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', 'el usuario no se pone un teléfono inválido');
RESET ROLE;

-- ---- Alta (INSERT, como hace create-worker con service_role / postgres)
SELECT throws_ok($$INSERT INTO worker.profiles (id, nombre, telefono) VALUES ('00000000-0000-0000-0000-0000000094d1', 'Nuevo', '12ab34')$$,
  '23514', 'El teléfono solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20).', 'INSERT con teléfono inválido: rechazado');
SELECT lives_ok($$INSERT INTO worker.profiles (id, nombre, telefono) VALUES ('00000000-0000-0000-0000-0000000094d1', 'Nuevo', NULL)$$,
  'INSERT sin teléfono (NULL): permitido');
SELECT lives_ok($$INSERT INTO worker.profiles (id, nombre, telefono) VALUES ('00000000-0000-0000-0000-0000000094d2', 'Nuevo2', '+5491112345678')$$,
  'INSERT con teléfono válido: permitido');

-- ---- Datos que ya existen: no se tocan
SELECT is((SELECT telefono FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000094c2'), 'llamar a Juan',
  'el teléfono viejo inválido sigue como estaba');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000094b1', true);
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c2', '{"activo":false}'::jsonb)$$,
  'se puede desactivar a quien tiene un teléfono viejo inválido');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c2', '{"nombre":"Pil2 editado"}'::jsonb)$$,
  'se puede editar el nombre de quien tiene un teléfono viejo inválido');
SELECT throws_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c2', '{"telefono":"otro texto"}'::jsonb)$$,
  '23514', NULL, 'cambiarle el teléfono por otro inválido sí se rechaza');
SELECT lives_ok($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000094c2', '{"telefono":"5551234"}'::jsonb)$$,
  'corregirle el teléfono con uno válido funciona');
RESET ROLE;
SELECT is((SELECT telefono || '|' || activo::text FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000094c2'),
  '5551234|false', 'quedó el teléfono corregido y desactivado');

SELECT * FROM finish();
ROLLBACK;
