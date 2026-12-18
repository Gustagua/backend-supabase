-- pgTAP: issue #9 (G-08). Privilegios y search_path de las SECURITY DEFINER, y que siguen funcionando
-- con search_path vacío (los cuerpos de plpgsql se resuelven al ejecutar: hay que correrlos).
BEGIN;
SELECT plan(36);

-- ---- Privilegios (consultas puntuales; el invariante general está en 00_esquema.sql)
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'public.current_uid()','public.has_role(text)','public.has_any_role(text[])','public.is_admin()',
    'public.is_piletero()','public.is_supervisor_pileteria()','public.my_cuenta_ids()',
    'public.register_push_token(text,jsonb)','public.unregister_push_token(text)',
    'pileteria.add_product_to_report(bigint,bigint,numeric,text,text,timestamptz,text)',
    'pileteria.can_add_product_to_report(bigint)']) f
  WHERE has_function_privilege('anon', f, 'EXECUTE')), 0, 'anon no ejecuta helpers de RLS ni RPCs del piletero');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'public.current_uid()','public.has_role(text)','public.has_any_role(text[])','public.is_admin()',
    'public.is_piletero()','public.is_supervisor_pileteria()','public.my_cuenta_ids()',
    'public.register_push_token(text,jsonb)','public.unregister_push_token(text)',
    'pileteria.add_product_to_report(bigint,bigint,numeric,text,text,timestamptz,text)',
    'pileteria.can_add_product_to_report(bigint)']) f
  WHERE has_function_privilege('authenticated', f, 'EXECUTE')), 11, 'authenticated conserva EXECUTE sobre los 11 helpers y RPCs del piletero');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'notifications.register_push_token(uuid,text,jsonb)','notifications.unregister_push_token(uuid,text)',
    'pileteria.get_tareas_atrasadas()','pileteria.get_visitas_prolongadas(integer)',
    'pileteria.log_reporte_change()','pileteria.track_catalog_change()',
    'notifications.invoke_check_overdue_tasks()','notifications.invoke_check_overdue_visits()',
    'notifications.notify_ingreso_supervisors()']) f
  WHERE has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')), 0,
  'las funciones internas (cron, triggers, user_id arbitrario) no son ejecutables por anon ni authenticated');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'notifications.register_push_token(uuid,text,jsonb)','notifications.unregister_push_token(uuid,text)',
    'pileteria.get_tareas_atrasadas()','pileteria.get_visitas_prolongadas(integer)',
    'notifications.invoke_check_overdue_tasks()','notifications.invoke_check_overdue_visits()']) f
  WHERE has_function_privilege('service_role', f, 'EXECUTE')), 6, 'service_role ejecuta las funciones internas que usan las Edge Functions');

-- ---- Fixtures: A admin, B supervisor de cuenta, C piletero de la cuenta
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000009a1'), ('00000000-0000-0000-0000-0000000009b2'), ('00000000-0000-0000-0000-0000000009c3');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000009a1', 'Admin'), ('00000000-0000-0000-0000-0000000009b2', 'Sup'), ('00000000-0000-0000-0000-0000000009c3', 'Piletero');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000009a1', 'admin'), ('00000000-0000-0000-0000-0000000009b2', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000009c3', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-000000000901', 'Cuenta 9');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000009b2', '10000000-0000-0000-0000-000000000901'),
  ('00000000-0000-0000-0000-0000000009c3', '10000000-0000-0000-0000-000000000901');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9901, '10000000-0000-0000-0000-000000000901', 'Pisc 9');

-- ---- Helpers de RLS con search_path vacío, como authenticated
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009a1', true);
SET LOCAL ROLE authenticated;
SELECT is(public.current_uid(), '00000000-0000-0000-0000-0000000009a1'::uuid, 'current_uid() devuelve el usuario del JWT');
SELECT is(public.is_admin(), true, 'is_admin() es true para el admin');
SELECT is(public.has_role('admin'), true, 'has_role(admin) es true para el admin');
SELECT is(public.is_piletero(), false, 'is_piletero() es false para el admin');
SELECT is(public.is_supervisor_pileteria(), true, 'is_supervisor_pileteria() incluye al admin');
SELECT is(public.has_any_role(ARRAY['piletero','admin']), true, 'has_any_role() encuentra el rol admin');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009b2', true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.my_cuenta_ids()), 1, 'my_cuenta_ids() devuelve la cuenta del supervisor');
SELECT is(public.is_admin(), false, 'is_admin() es false para el supervisor');
RESET ROLE;

-- ---- Wrappers de push token (public -> notifications) con search_path vacío
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009c3', true);
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.register_push_token('tok-9-a', '{"platform":"test"}'::jsonb)$$, 'register_push_token (wrapper) funciona');
RESET ROLE;
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000009c3'), 'tok-9-a',
  'el wrapper registró el token del usuario del JWT');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT public.unregister_push_token('tok-9-a')$$, 'unregister_push_token (wrapper) funciona');
RESET ROLE;
SELECT is((SELECT push_token FROM notifications.user_preferences WHERE user_id = '00000000-0000-0000-0000-0000000009c3'), NULL,
  'el wrapper quitó el token');

-- ---- Un cliente no puede registrar tokens a nombre de otro usuario
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT notifications.register_push_token('00000000-0000-0000-0000-0000000009a1', 'tok-x', '{}'::jsonb)$$,
  '42501', NULL, 'authenticated no puede llamar notifications.register_push_token con un user_id ajeno');
RESET ROLE;

-- ---- Funciones del cron y RPCs del piletero, como service_role / authenticated
SET LOCAL ROLE service_role;
SELECT lives_ok($$SELECT * FROM pileteria.get_tareas_atrasadas()$$, 'get_tareas_atrasadas() corre como service_role con search_path vacío');
SELECT lives_ok($$SELECT * FROM pileteria.get_visitas_prolongadas(6)$$, 'get_visitas_prolongadas() corre como service_role con search_path vacío');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009c3', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.can_add_product_to_report(-1))->>'reason', 'REPORT_NOT_FOUND', 'can_add_product_to_report() corre con search_path vacío');
RESET ROLE;

-- ---- Triggers (log_reporte_change y track_catalog_change) disparan con search_path vacío
SELECT lives_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, client_local_id, estado, realizado_en)
  VALUES (9901, '00000000-0000-0000-0000-0000000009c3', 'cli-9-1', 'bueno', now())$$, 'insertar un reporte dispara log_reporte_change');
SELECT is((SELECT count(*)::int FROM audit.reporte_log WHERE datos->>'client_local_id' = 'cli-9-1'), 1, 'log_reporte_change registró el evento');
SELECT lives_ok($$UPDATE pileteria.piscinas SET nombre = 'Pisc 9b' WHERE id = 9901$$, 'actualizar una piscina dispara track_catalog_change');

-- ---- RPC del piletero que escribe (add_product_to_report) con search_path vacío: llega al INSERT
-- y el FK de un item inexistente se traduce en INVALID_ITEM (no en INTERNAL_ERROR por un nombre sin resolver).
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009c3', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.add_product_to_report(
    (SELECT id FROM pileteria.reportes WHERE client_local_id = 'cli-9-1'), -1, 1, 'x', 'y', now(), 'k-9-1'))->>'error',
  'INVALID_ITEM', 'add_product_to_report() llega al INSERT con search_path vacío');
RESET ROLE;

-- ---- issue_worker_token (service_role) con search_path vacío
SET LOCAL ROLE service_role;
SELECT is((SELECT count(*)::int FROM public.issue_worker_token(
    '00000000-0000-0000-0000-0000000009c3', 'hash-9-1', now() + interval '1 day', 'dev', 5)), 1, 'issue_worker_token() emite un token');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM public.worker_tokens WHERE token_hash = 'hash-9-1'), 1, 'el token quedó guardado');

-- ---- Funciones invoker que también quedaron con search_path vacío
SELECT is(array_length(worker.get_admins(), 1), 1, 'worker.get_admins() devuelve el admin');
SELECT is(worker.get_users_by_role_for_cuenta('10000000-0000-0000-0000-000000000901', 'piletero'),
  ARRAY['00000000-0000-0000-0000-0000000009c3']::uuid[], 'worker.get_users_by_role_for_cuenta() devuelve el piletero de la cuenta');
SELECT is(pileteria.calcular_estado_medicion(-1, 1), 'sin_rango', 'calcular_estado_medicion() resuelve sus tablas');
SELECT is(notifications.mark_as_read(-1, '00000000-0000-0000-0000-0000000009c3'), false, 'notifications.mark_as_read() corre');
SELECT is((SELECT count(*)::int FROM notifications.get_unread('00000000-0000-0000-0000-0000000009c3')), 0, 'notifications.get_unread() corre');
SELECT is(notifications.mark_all_as_read('00000000-0000-0000-0000-0000000009c3'), 0, 'notifications.mark_all_as_read() corre');
SELECT is(notifications.delete_read_notifications('00000000-0000-0000-0000-0000000009c3'), 0, 'notifications.delete_read_notifications() corre');
SELECT is(notifications.delete_all_notifications('00000000-0000-0000-0000-0000000009c3'), 0, 'notifications.delete_all_notifications() corre');
SELECT throws_ok($$SELECT notifications.create_from_template('no-existe-9', '00000000-0000-0000-0000-0000000009c3')$$,
  'P0001', 'Template not found: no-existe-9', 'notifications.create_from_template() corre y valida el template');
SELECT throws_ok($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
  VALUES ('20000000-0000-0000-0000-000000000901', '00000000-0000-0000-0000-0000000009c3', '10000000-0000-0000-0000-000000000901', 'salida')$$,
  '23503', NULL, 'el trigger validate_ingreso_pair() corre y rechaza una salida sin entrada');

SELECT * FROM finish();
ROLLBACK;
