-- pgTAP: autorización en las 7 RPCs de estadísticas (issue #7, G-06).
-- Decisión de Cristian (18/12/2026): solo admin y supervisor de piletería; el supervisor
-- ve únicamente sus cuentas (worker.user_cuentas); admin ve todo; piletero y anon, nada.
BEGIN;
SELECT plan(36);

-- A: admin, B: supervisor de cuenta A, C: piletero de cuenta A, D: supervisor sin cuentas.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3'), ('00000000-0000-0000-0000-0000000000d4');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'SupA'),
  ('00000000-0000-0000-0000-0000000000c3', 'PileteroA'), ('00000000-0000-0000-0000-0000000000d4', 'SupSinCuentas');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000000c3', 'piletero'), ('00000000-0000-0000-0000-0000000000d4', 'supervisor_pileteria')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Cuenta A'), ('10000000-0000-0000-0000-00000000000b', 'Cuenta B');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000a');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9001, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9002, '10000000-0000-0000-0000-00000000000b', 'Pisc B');
-- Una visita completa (entrada + salida) en cada cuenta, hecha por el piletero C.
INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, "timestamp") VALUES
  ('20000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000a', 'entrada', now() - interval '26 hours'),
  ('20000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000a', 'salida',  now() - interval '24 hours'),
  ('20000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b', 'entrada', now() - interval '26 hours'),
  ('20000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b', 'salida',  now() - interval '24 hours');

-- Estructura: privilegios y search_path
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'pileteria.get_cuenta_piscinas_stats(uuid,timestamptz,timestamptz)',
    'pileteria.get_cuenta_productos_resumen(uuid,timestamptz,timestamptz)',
    'pileteria.get_cuenta_ingresos_stats(uuid,timestamptz,timestamptz)',
    'pileteria.get_hotel_productos_usados_dia(uuid,date)',
    'pileteria.get_visitas_timeline(timestamptz,timestamptz,uuid,uuid)',
    'pileteria.get_ingresos_stats_by_group(timestamptz,timestamptz,text,uuid,uuid)',
    'pileteria.get_ingresos_summary(timestamptz,timestamptz,uuid,uuid)']) AS f
  WHERE has_function_privilege('anon', f, 'EXECUTE')), 0, 'anon no ejecuta ninguna de las 7 RPCs');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY[
    'pileteria.get_cuenta_piscinas_stats(uuid,timestamptz,timestamptz)',
    'pileteria.get_cuenta_productos_resumen(uuid,timestamptz,timestamptz)',
    'pileteria.get_cuenta_ingresos_stats(uuid,timestamptz,timestamptz)',
    'pileteria.get_hotel_productos_usados_dia(uuid,date)',
    'pileteria.get_visitas_timeline(timestamptz,timestamptz,uuid,uuid)',
    'pileteria.get_ingresos_stats_by_group(timestamptz,timestamptz,text,uuid,uuid)',
    'pileteria.get_ingresos_summary(timestamptz,timestamptz,uuid,uuid)']) AS f
  WHERE has_function_privilege('authenticated', f, 'EXECUTE')), 7, 'authenticated ejecuta las 7 RPCs (la autorización va adentro)');
SELECT is(has_function_privilege('authenticated', 'pileteria.stats_autorizar(uuid)', 'EXECUTE'), false,
  'el validador interno no es ejecutable por authenticated');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'pileteria' AND p.prosecdef AND p.proconfig = ARRAY['search_path=""'] AND p.proname IN (
    'get_cuenta_piscinas_stats','get_cuenta_productos_resumen','get_cuenta_ingresos_stats','get_hotel_productos_usados_dia',
    'get_visitas_timeline','get_ingresos_stats_by_group','get_ingresos_summary')), 7,
  'las 7 RPCs son SECURITY DEFINER con search_path vacío');

-- Piletero: ninguna RPC, ni con su propia cuenta
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_cuenta_piscinas_stats');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_cuenta_productos_resumen');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_cuenta_ingresos_stats');
SELECT throws_ok($$SELECT * FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000a', current_date)$$, '42501', NULL, 'piletero: get_hotel_productos_usados_dia');
SELECT throws_ok($$SELECT * FROM pileteria.get_visitas_timeline(now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_visitas_timeline con filtros nulos');
SELECT throws_ok($$SELECT * FROM pileteria.get_ingresos_stats_by_group(now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_ingresos_stats_by_group con filtros nulos');
SELECT throws_ok($$SELECT * FROM pileteria.get_ingresos_summary(now() - interval '7 days', now())$$, '42501', NULL, 'piletero: get_ingresos_summary con filtros nulos');
RESET ROLE;

-- Supervisor de la cuenta A: ve A, nunca B
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT is((SELECT count(*)::int FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())), 1, 'supervisor A: piscinas de su cuenta');
SELECT lives_ok($$SELECT * FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, 'supervisor A: productos de su cuenta');
SELECT lives_ok($$SELECT * FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, 'supervisor A: ingresos de su cuenta');
SELECT lives_ok($$SELECT * FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000a', current_date)$$, 'supervisor A: hotel de su cuenta');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())$$, '42501', NULL, 'supervisor A no ve piscinas de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())$$, '42501', NULL, 'supervisor A no ve productos de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())$$, '42501', NULL, 'supervisor A no ve ingresos de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000b', current_date)$$, '42501', NULL, 'supervisor A no ve el hotel de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_visitas_timeline(now() - interval '7 days', now(), NULL, '10000000-0000-0000-0000-00000000000b')$$, '42501', NULL, 'supervisor A no pide el timeline de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_ingresos_stats_by_group(now() - interval '7 days', now(), 'cuenta', NULL, '10000000-0000-0000-0000-00000000000b')$$, '42501', NULL, 'supervisor A no pide stats de B');
SELECT throws_ok($$SELECT * FROM pileteria.get_ingresos_summary(now() - interval '7 days', now(), NULL, '10000000-0000-0000-0000-00000000000b')$$, '42501', NULL, 'supervisor A no pide el resumen de B');
SELECT is((SELECT count(*)::int FROM pileteria.get_visitas_timeline(now() - interval '7 days', now())), 1, 'supervisor A: timeline sin filtros = solo visitas de su cuenta');
SELECT is((SELECT count(*)::int FROM pileteria.get_ingresos_stats_by_group(now() - interval '7 days', now(), 'cuenta')), 1, 'supervisor A: stats por cuenta sin filtros = solo su cuenta');
SELECT is((SELECT total_entradas FROM pileteria.get_ingresos_summary(now() - interval '7 days', now())), 1::bigint, 'supervisor A: resumen sin filtros = solo entradas de su cuenta');
RESET ROLE;

-- Admin: todo
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT is((SELECT count(*)::int FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())), 1, 'admin: piscinas de B');
SELECT lives_ok($$SELECT * FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())$$, 'admin: productos de B');
SELECT lives_ok($$SELECT * FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000b', now() - interval '7 days', now())$$, 'admin: ingresos de B');
SELECT lives_ok($$SELECT * FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000b', current_date)$$, 'admin: hotel de B');
SELECT is((SELECT count(*)::int FROM pileteria.get_visitas_timeline(now() - interval '7 days', now())), 2, 'admin: timeline de todas las cuentas');
SELECT is((SELECT count(*)::int FROM pileteria.get_ingresos_stats_by_group(now() - interval '7 days', now(), 'cuenta')), 2, 'admin: stats de todas las cuentas');
SELECT is((SELECT total_entradas FROM pileteria.get_ingresos_summary(now() - interval '7 days', now())), 2::bigint, 'admin: resumen de todas las cuentas');
RESET ROLE;

-- Supervisor sin cuentas asignadas: no ve nada
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true);
SELECT is((SELECT count(*)::int FROM pileteria.get_visitas_timeline(now() - interval '7 days', now())), 0, 'supervisor sin cuentas: timeline vacío');
SELECT is((SELECT total_entradas FROM pileteria.get_ingresos_summary(now() - interval '7 days', now())), 0::bigint, 'supervisor sin cuentas: resumen en cero');
SELECT throws_ok($$SELECT * FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000a', now() - interval '7 days', now())$$, '42501', NULL, 'supervisor sin cuentas no ve piscinas de A');
RESET ROLE;

-- authenticated sin usuario (JWT sin sub): sin rol, sin acceso
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);
SELECT throws_ok($$SELECT * FROM pileteria.get_visitas_timeline(now() - interval '7 days', now())$$, '42501', NULL, 'sin usuario identificado no hay estadísticas');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
