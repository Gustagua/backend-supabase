-- pgTAP: update_worker_profile solo para admin y sin EXECUTE público (G-01).
BEGIN;
SELECT plan(9);

-- Fixtures (como postgres/superusuario; la transacción se revierte al final).
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3');
INSERT INTO worker.profiles (id, nombre, apellido, telefono) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin', 'Uno', '111111'),
  ('00000000-0000-0000-0000-0000000000b2', 'Piletero', 'Dos', '222222'),
  ('00000000-0000-0000-0000-0000000000c3', 'Supervisor', 'Tres', '333333');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT '00000000-0000-0000-0000-0000000000a1', id FROM worker.roles WHERE codigo = 'admin';
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT '00000000-0000-0000-0000-0000000000b2', id FROM worker.roles WHERE codigo = 'piletero';
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT '00000000-0000-0000-0000-0000000000c3', id FROM worker.roles WHERE codigo = 'supervisor_pileteria';

-- Privilegios
SELECT is(has_function_privilege('anon', 'public.update_worker_profile(uuid, jsonb)', 'EXECUTE'), false,
  'anon no tiene EXECUTE');
SELECT is(has_function_privilege('authenticated', 'public.update_worker_profile(uuid, jsonb)', 'EXECUTE'), true,
  'authenticated conserva EXECUTE');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'public.update_worker_profile(uuid, jsonb)'::regprocedure AND a.grantee = 0),
  0, 'PUBLIC no tiene EXECUTE');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'public.update_worker_profile(uuid, jsonb)'::regprocedure),
  ARRAY['search_path=""'], 'search_path vacío');

-- Piletero (authenticated sin rol admin): rechazado
-- (auth.uid() de esta imagen lee request.jwt.claim.sub)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT throws_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"nombre":"Hack"}'::jsonb)$$,
  '42501', 'forbidden', 'authenticated sin rol admin recibe forbidden');

-- Supervisor sin cuentas en común con el piletero: tampoco (el supervisor con cuenta en común edita: ver 9h_)
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT throws_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"nombre":"Hack"}'::jsonb)$$,
  '42501', 'forbidden', 'supervisor sin cuenta en común recibe forbidden');

-- Admin: puede editar
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT lives_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2',
    '{"nombre":"Nuevo","telefono":"999999","activo":false}'::jsonb)$$,
  'admin puede editar');

RESET ROLE;
SELECT is((SELECT nombre || '|' || telefono || '|' || activo::text || '|' || apellido
           FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000000b2'),
  'Nuevo|999999|false|Dos', 'el update del admin se aplicó y conservó los campos no enviados');

-- anon (sin sesión): rechazado por privilegios
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"nombre":"Hack"}'::jsonb)$$,
  '42501', NULL, 'anon no puede invocarla');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
