-- pgTAP: issue #93. Un token de notificaciones queda registrado para un solo usuario: si B registra el token T que
-- tenía A (mismo teléfono), el servidor se lo quita a A. Se prueba por el wrapper público, como authenticated.
BEGIN;
SELECT plan(18);

-- ---- Fixtures (como postgres; la transacción se revierte al final)
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000093a1'), ('00000000-0000-0000-0000-0000000093b1'),
  ('00000000-0000-0000-0000-0000000093c1');

-- ---- Privilegios: la función interna sigue siendo solo de service_role y con search_path vacío
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'notifications.register_push_token(uuid,text,jsonb)'::regprocedure),
  ARRAY['search_path=""'], 'register_push_token (interna) fija search_path vacío');
SELECT is(has_function_privilege('authenticated', 'notifications.register_push_token(uuid,text,jsonb)', 'EXECUTE'), false,
  'authenticated no ejecuta la función interna');
SELECT is(has_function_privilege('anon', 'public.register_push_token(text,jsonb)', 'EXECUTE'), false,
  'anon no ejecuta el wrapper público');

-- ---- A registra T1 y T2 (dos teléfonos), C registra T3
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093a1', true);
SET LOCAL ROLE authenticated;
SELECT public.register_push_token('tok-93-t1', '{"platform":"android"}'::jsonb);
SELECT public.register_push_token('tok-93-t2', '{"platform":"android"}'::jsonb);
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093c1', true);
SET LOCAL ROLE authenticated;
SELECT public.register_push_token('tok-93-t3', '{}'::jsonb);
RESET ROLE;

SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093a1'),
  ARRAY['tok-93-t2', 'tok-93-t1'], 'A tiene T1 y T2');

-- ---- B registra T1 (el teléfono de A): A deja de tenerlo
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093b1', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.register_push_token('tok-93-t1', '{"platform":"ios"}'::jsonb)$$, 'B registra el token T1');
RESET ROLE;

SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  ARRAY['tok-93-t1'], 'B quedó con T1');
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  'tok-93-t1', 'T1 es el token principal de B');
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093a1'),
  ARRAY['tok-93-t2'], 'A ya no tiene T1 en su arreglo, y conserva T2');
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093a1'),
  'tok-93-t2', 'el token principal de A (T2, el último que registró) no se toca');
SELECT is((SELECT count(*)::int FROM notifications.user_preferences
            WHERE push_token = 'tok-93-t1' OR 'tok-93-t1' = ANY (push_tokens)), 1, 'T1 queda en un solo usuario');
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093c1'),
  ARRAY['tok-93-t3'], 'el token de otro usuario (C) no se toca');

-- ---- A vuelve a tomar T1 (el teléfono cambió de manos otra vez): B lo pierde y su arreglo queda NULL
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093a1', true);
SET LOCAL ROLE authenticated;
SELECT public.register_push_token('tok-93-t1', '{}'::jsonb);
RESET ROLE;
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  NULL, 'B se quedó sin tokens: el arreglo queda NULL, no vacío');
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  NULL, 'B se quedó sin token principal');
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093a1'),
  'tok-93-t1', 'A tiene T1 como principal');

-- ---- Registrar de nuevo el propio token no lo pierde ni lo duplica
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093a1', true);
SET LOCAL ROLE authenticated;
SELECT public.register_push_token('tok-93-t1', '{}'::jsonb);
RESET ROLE;
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093a1'),
  ARRAY['tok-93-t1', 'tok-93-t2'], 'registrar el propio token otra vez no lo duplica');

-- ---- Un token que ningún otro tenía se registra igual (usuario sin fila previa)
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000093b1', true);
SET LOCAL ROLE authenticated;
SELECT public.register_push_token('tok-93-t4', '{}'::jsonb);
RESET ROLE;
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  ARRAY['tok-93-t4'], 'B registra un token nuevo sin afectar a nadie');

-- ---- Token vacío: no registra nada ni quita nada
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.register_push_token('', '{}'::jsonb)$$, 'un token vacío no falla');
RESET ROLE;
SELECT is((SELECT push_tokens FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000093b1'),
  ARRAY['tok-93-t4'], 'un token vacío no registra ni quita nada');

SELECT * FROM finish();
ROLLBACK;
