-- pgTAP: la política INSERT de reporte_imagenes valida la URL de la imagen (issue #34, G-07).
BEGIN;
SELECT plan(14);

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
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado) OVERRIDING SYSTEM VALUE VALUES
  (8001, 9001, '00000000-0000-0000-0000-0000000000b2', 'bueno'),
  (8002, 9002, '00000000-0000-0000-0000-0000000000c3', 'bueno');

SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
SELECT set_config('app.settings.imagenes_hosts_permitidos', 'cdn.test.com', true);

-- Estructura
SELECT is(has_function_privilege('authenticated', 'pileteria.imagen_url_valida(text)', 'EXECUTE'), true,
  'authenticated ejecuta el wrapper booleano');
SELECT is(has_function_privilege('anon', 'pileteria.imagen_url_valida(text)', 'EXECUTE'), false,
  'anon no ejecuta el wrapper');
SELECT is(has_function_privilege('authenticated', 'pileteria.imagen_url_permitida(text)', 'EXECUTE'), false,
  'el validador interno sigue sin EXECUTE para authenticated');

-- Piletero B (dueño del reporte 8001)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'https://evil.com/x.jpg')$$,
  '42501', NULL, 'piletero no inserta una imagen con host ajeno por insert directo');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'https://cdn.test.com.evil.com/x.jpg')$$,
  '42501', NULL, 'ni con un host que solo empieza igual que el permitido');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'http://sb.test/rest/v1/otra-cosa')$$,
  '42501', NULL, 'ni con el host de Supabase fuera de /storage');
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'https://cdn.test.com/reportes/9001/a.jpg')$$,
  'piletero inserta una imagen con host permitido');
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'http://sb.test/storage/v1/object/public/reportes/b.jpg')$$,
  'piletero inserta una imagen del Storage propio');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8002, 'https://cdn.test.com/reportes/9002/a.jpg')$$,
  '42501', NULL, 'sigue sin insertar imágenes en el reporte de otro piletero (aunque la URL sea válida)');
RESET ROLE;

-- Admin: también valida la URL
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8002, 'https://evil.com/x.jpg')$$,
  '42501', NULL, 'admin tampoco inserta una URL de host ajeno');
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8002, 'https://cdn.test.com/reportes/9002/b.jpg')$$,
  'admin inserta con host permitido en cualquier reporte');
RESET ROLE;

-- Sin hosts configurados el CDN no vale (falla cerrado), el Storage propio sí
SELECT set_config('app.settings.imagenes_hosts_permitidos', '', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'https://cdn.test.com/reportes/9001/c.jpg')$$,
  '42501', NULL, 'sin hosts configurados el CDN no se acepta');
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8001, 'http://sb.test/storage/v1/object/public/reportes/c.jpg')$$,
  'sin hosts configurados el Storage propio sigue valiendo');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes), 4,
  'solo quedaron las 4 imágenes válidas');

SELECT * FROM finish();
ROLLBACK;
