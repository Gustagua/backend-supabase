-- pgTAP: desactivar un perfil revoca sus worker_tokens (G-09 / SEC-11).
BEGIN;
SELECT plan(12);

-- A: admin, B: piletero a desactivar, C: otro piletero.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'PileteroB'),
  ('00000000-0000-0000-0000-0000000000c3', 'PileteroC');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000c3', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO public.worker_tokens (id, user_id, token_hash, expires_at, revoked_at) VALUES
  ('90000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000b2', 'h1', now() + interval '90 days', NULL),
  ('90000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-0000000000b2', 'h2', now() + interval '90 days', NULL),
  ('90000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-0000000000b2', 'h3', now() + interval '90 days', '2026-01-01T00:00:00Z'),
  ('90000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-0000000000c3', 'h4', now() + interval '90 days', NULL);

-- Estructura
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'worker.revocar_worker_tokens_al_desactivar()'::regprocedure),
  ARRAY['search_path=""'], 'la función del trigger fija search_path vacío');
SELECT is(has_function_privilege('authenticated', 'worker.revocar_worker_tokens_al_desactivar()', 'EXECUTE'), false,
  'authenticated no ejecuta la función del trigger');
SELECT is((SELECT count(*)::int FROM pg_trigger WHERE tgname = 'trg_revocar_worker_tokens_al_desactivar' AND NOT tgisinternal),
  1, 'existe el trigger en worker.profiles');

-- Cambios que NO revocan
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"nombre":"Otro nombre"}');
SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"activo":true}');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.worker_tokens WHERE user_id = '00000000-0000-0000-0000-0000000000b2' AND revoked_at IS NULL),
  2, 'editar el perfil o dejarlo activo no revoca tokens');

-- Desactivar vía update_worker_profile (admin)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"activo":false}');
RESET ROLE;
SELECT is((SELECT activo FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000000b2'), false, 'el perfil quedó inactivo');
SELECT is((SELECT count(*)::int FROM public.worker_tokens WHERE user_id = '00000000-0000-0000-0000-0000000000b2' AND revoked_at IS NULL),
  0, 'todos los tokens vigentes del usuario quedan revocados');
SELECT is((SELECT revoked_at FROM public.worker_tokens WHERE id = '90000000-0000-0000-0000-000000000003'),
  '2026-01-01T00:00:00Z'::timestamptz, 'un token ya revocado conserva su revoked_at original');
SELECT is((SELECT count(*)::int FROM public.worker_tokens WHERE user_id = '00000000-0000-0000-0000-0000000000c3' AND revoked_at IS NULL),
  1, 'los tokens de otros usuarios no se tocan');

-- Reactivar no revive tokens
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2', '{"activo":true}');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.worker_tokens WHERE user_id = '00000000-0000-0000-0000-0000000000b2' AND revoked_at IS NULL),
  0, 'reactivar el perfil no revive los tokens revocados');

-- Un token emitido luego se revoca en la próxima baja
INSERT INTO public.worker_tokens (id, user_id, token_hash, expires_at)
  VALUES ('90000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-0000000000b2', 'h5', now() + interval '90 days');
UPDATE worker.profiles SET activo = false WHERE id = '00000000-0000-0000-0000-0000000000b2';
SELECT isnt((SELECT revoked_at FROM public.worker_tokens WHERE id = '90000000-0000-0000-0000-000000000005'), NULL,
  'una edición directa (service role / postgres) también revoca');

-- El canje: un token revocado deja de ser canjeable (la Edge Function responde 401 «Token revoked»)
SELECT is((SELECT count(*)::int FROM public.worker_tokens
           WHERE user_id = '00000000-0000-0000-0000-0000000000b2' AND revoked_at IS NULL AND expires_at > now()),
  0, 'el usuario dado de baja no tiene ningún token canjeable');

-- Un usuario sin tokens se desactiva sin error
SELECT lives_ok($$UPDATE worker.profiles SET activo = false WHERE id = '00000000-0000-0000-0000-0000000000a1'$$,
  'desactivar un usuario sin tokens no falla');

SELECT * FROM finish();
ROLLBACK;
