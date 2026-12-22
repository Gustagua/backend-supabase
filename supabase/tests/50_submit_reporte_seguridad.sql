-- pgTAP: política INSERT de reportes y validador de URLs de imágenes (G-07 / SEC-07, SEC-08). La RPC submit_reporte
-- (vía anterior) se retiró en #43: este archivo ya no la llama.
BEGIN;
SELECT plan(32);

-- Fixtures (como postgres; la transacción se revierte al final).
-- A: admin, B: piletero cuenta A, C: piletero cuenta B.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'PileteroA'),
  ('00000000-0000-0000-0000-0000000000c3', 'PileteroB');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000c3', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Cuenta A'), ('10000000-0000-0000-0000-00000000000b', 'Cuenta B');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9001, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9002, '10000000-0000-0000-0000-00000000000b', 'Pisc B');

-- Config de servidor por GUC: Storage propio y hosts de R2.
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
SELECT set_config('app.settings.imagenes_hosts_permitidos', 'cdn.test.com, https://media.test.com/', true);

-- Estructura
SELECT hasnt_function('pileteria', 'submit_reporte',
  ARRAY['integer', 'text', 'text', 'text', 'timestamp with time zone', 'json', 'json', 'json', 'json'],
  'la RPC anterior submit_reporte se retiró (#43); la vía es submit_reporte_v2');
SELECT is(has_function_privilege('authenticated', 'pileteria.imagen_url_permitida(text)', 'EXECUTE'),
  false, 'authenticated no ejecuta el validador interno de URLs');
SELECT is((SELECT count(*)::int FROM pg_indexes WHERE schemaname = 'pileteria' AND indexname = 'pileteria_reportes_local_id_idx'),
  0, 'ya no hay índice único global por client_local_id');
SELECT is((SELECT indexdef LIKE '%UNIQUE%(piletero_id, client_local_id)%' FROM pg_indexes
           WHERE schemaname = 'pileteria' AND indexname = 'pileteria_reportes_piletero_local_id_idx'),
  true, 'índice único compuesto (piletero_id, client_local_id)');

-- Validador de URLs (como postgres)
SELECT is(pileteria.imagen_url_permitida('http://sb.test/storage/v1/object/public/reportes/a.jpg'), true, 'URL del Storage propio: ok');
SELECT is(pileteria.imagen_url_permitida('https://cdn.test.com/reportes/1/a.jpg'), true, 'host R2 configurado: ok');
SELECT is(pileteria.imagen_url_permitida('HTTPS://CDN.TEST.COM/reportes/a.jpg'), true, 'host R2: sin distinguir mayúsculas');
SELECT is(pileteria.imagen_url_permitida('https://media.test.com/a.jpg'), true, 'entrada configurada como URL con barra final: ok');
SELECT is(pileteria.imagen_url_permitida('https://evil.com/a.jpg'), false, 'host ajeno: no');
SELECT is(pileteria.imagen_url_permitida('https://cdn.test.com.evil.com/a.jpg'), false, 'host con sufijo ajeno: no');
SELECT is(pileteria.imagen_url_permitida('https://cdn.test.com@evil.com/a.jpg'), false, 'userinfo que simula el host: no');
SELECT is(pileteria.imagen_url_permitida('http://cdn.test.com/a.jpg'), false, 'host de R2 por http: no');
SELECT is(pileteria.imagen_url_permitida('http://sb.test/rest/v1/otra-cosa'), false, 'mismo host de Supabase pero fuera de /storage: no');
SELECT is(pileteria.imagen_url_permitida('https://cdn.test.com/a b.jpg'), false, 'URL con espacio: no');
SELECT is(pileteria.imagen_url_permitida(''), false, 'URL vacía: no');
SELECT is(pileteria.imagen_url_permitida(NULL), false, 'URL nula: no');
SELECT set_config('app.settings.imagenes_hosts_permitidos', '', true);
SELECT is(pileteria.imagen_url_permitida('https://cdn.test.com/a.jpg'), false, 'sin hosts configurados el CDN no vale (falla cerrado)');
SELECT is(pileteria.imagen_url_permitida('http://sb.test/storage/v1/object/public/reportes/a.jpg'), true, 'sin hosts configurados el Storage propio sigue valiendo');
SELECT set_config('app.settings.imagenes_hosts_permitidos', 'cdn.test.com, https://media.test.com/', true);

-- Piletero B (cuenta A): el INSERT directo en pileteria.reportes sigue protegido por su política
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT lives_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'local-1')$$,
  'piletero reporta una piscina de su cuenta');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9002, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'local-2')$$,
  '42501', NULL, 'piletero no reporta una piscina de otra cuenta');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (987654, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'local-3')$$,
  '42501', NULL, 'una piscina inexistente responde igual que una ajena');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'local-1')$$,
  '23505', NULL, 'repetir el client_local_id propio choca con el índice único');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000c3', 'bueno', 'directo-1')$$,
  '42501', NULL, 'piletero no inserta un reporte a nombre de otro');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9002, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'directo-2')$$,
  '42501', NULL, 'piletero no inserta un reporte en una piscina ajena');
SELECT lives_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'directo-3')$$,
  'piletero sí inserta su propio reporte en su piscina');
RESET ROLE;

-- Piletero C (cuenta B): el mismo client_local_id que B no choca
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT lives_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9002, '00000000-0000-0000-0000-0000000000c3', 'bueno', 'local-1')$$,
  'un client_local_id ajeno no choca: la unicidad es por piletero');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000c3', 'bueno', 'local-9')$$,
  '42501', NULL, 'piletero B no reporta una piscina de la cuenta A');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id = 'local-1'), 2,
  'cada piletero tiene su reporte con ese client_local_id');
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id IN ('local-2', 'local-3', 'local-9')), 0,
  'los intentos rechazados no dejan reportes');

-- Admin: puede reportar cualquier piscina, pero a su nombre
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT lives_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9002, '00000000-0000-0000-0000-0000000000a1', 'bueno', 'local-A')$$,
  'admin reporta cualquier piscina');
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'directo-4')$$,
  '42501', NULL, 'ni admin inserta un reporte a nombre de otro');
RESET ROLE;

-- Sin sesión
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);
SELECT throws_ok($$INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, client_local_id)
  VALUES (9001, '00000000-0000-0000-0000-0000000000b2', 'bueno', 'local-Z')$$,
  '42501', NULL, 'sin sesión no se reporta');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
