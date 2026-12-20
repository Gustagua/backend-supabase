-- pgTAP: las fotos de reportes son privadas y se leen por link firmado (issue #44, G-27 / SEC-12).
-- Prueba la parte de base: el bucket `reportes` no es público, no hay lectura sin sesión y un usuario con sesión ve un
-- objeto solo si lo subió o si es de una foto de un reporte que la RLS le deja ver. El link firmado (Edge Function
-- sign-read) se prueba con Deno.
BEGIN;
SELECT plan(13);

-- A: admin · B: piletero de la cuenta A · C: piletero de la cuenta B · D: supervisor de la cuenta A.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3'), ('00000000-0000-0000-0000-0000000000d4');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'PileteroA'),
  ('00000000-0000-0000-0000-0000000000c3', 'PileteroB'), ('00000000-0000-0000-0000-0000000000d4', 'SupervisorA');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000c3', 'piletero'),
    ('00000000-0000-0000-0000-0000000000d4', 'supervisor_pileteria')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Cuenta A'), ('10000000-0000-0000-0000-00000000000b', 'Cuenta B');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b'),
  ('00000000-0000-0000-0000-0000000000d4', '10000000-0000-0000-0000-00000000000a');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9101, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9102, '10000000-0000-0000-0000-00000000000b', 'Pisc B');
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado) OVERRIDING SYSTEM VALUE VALUES
  (8101, 9101, '00000000-0000-0000-0000-0000000000b2', 'bueno'),
  (8102, 9102, '00000000-0000-0000-0000-0000000000c3', 'bueno');

-- Fotos: una vieja del Storage propio (por URL) en el reporte de A, y una nueva de R2 (por clave) en el de B.
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES
  (8101, 'http://sb.test/storage/v1/object/public/reportes/viejo/a.jpg');
INSERT INTO pileteria.reporte_imagenes (reporte_id, url, clave) VALUES
  (8102, 'https://cdn.test/reportes/c3/loc/f.jpg', 'reportes/c3/loc/f.jpg');

-- Ataque: A (piletero de la cuenta A) escribe en su reporte la URL de la foto de C, por sufijo, para «adoptarla».
INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES
  (8101, 'http://sb.test/storage/v1/object/public/reportes/reportes/c3/loc/f.jpg');

-- Objetos del bucket (los crea el Storage; acá, como postgres).
INSERT INTO storage.objects (bucket_id, name, owner) VALUES
  ('reportes', 'viejo/a.jpg', NULL),                                        -- foto vieja del reporte 8101 (solo url: la lee sign-read)
  ('reportes', 'reportes/c3/loc/f.jpg', NULL),                              -- foto del reporte 8102 (cuenta B), por clave
  ('reportes', 'propio/b2.jpg', '00000000-0000-0000-0000-0000000000b2'),   -- lo subió B y todavía no está en un reporte
  ('reportes', 'suelto/huerfano.jpg', NULL),                                -- sin dueño ni reporte
  ('reportes', 'viejo/a.jpg.otro', NULL);                                   -- termina parecido a una foto, pero no lo es

-- El bucket y las políticas
SELECT is((SELECT public FROM storage.buckets WHERE id = 'reportes'), false, 'el bucket reportes no es público');
SELECT is((SELECT count(*)::int FROM pg_policies
            WHERE schemaname = 'storage' AND tablename = 'objects' AND cmd = 'SELECT'
              AND (roles && ARRAY['public', 'anon']::name[])),
  0, 'ninguna política deja leer objetos del Storage sin sesión');

-- Sin sesión: nada
SET LOCAL ROLE anon;
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'reportes'), 0, 'anon no ve ningún objeto');
RESET ROLE;

-- Piletero B (cuenta A): lo suyo y las fotos de sus reportes, nada más
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT is(
  (SELECT array_agg(name ORDER BY name) FROM storage.objects WHERE bucket_id = 'reportes'),
  ARRAY['propio/b2.jpg']::text[],
  'el piletero ve lo que subió; no la de otra cuenta, ni aunque escriba su URL en su reporte, ni los objetos sueltos');
RESET ROLE;

-- Piletero C (cuenta B)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT is(
  (SELECT array_agg(name ORDER BY name) FROM storage.objects WHERE bucket_id = 'reportes'),
  ARRAY['reportes/c3/loc/f.jpg']::text[],
  'el otro piletero ve solo la foto de su reporte (por clave) y no la de la cuenta A');
RESET ROLE;

-- Supervisor de la cuenta A
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true);
SELECT is(
  (SELECT coalesce(array_agg(name ORDER BY name), ARRAY[]::text[]) FROM storage.objects WHERE bucket_id = 'reportes'),
  ARRAY[]::text[],
  'el supervisor no lee fotos viejas por la API de Storage (van por sign-read) ni las de otras cuentas');
RESET ROLE;

-- Admin: todas las fotos de reportes; los objetos que no son de ningún reporte no
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT is(
  (SELECT array_agg(name ORDER BY name) FROM storage.objects WHERE bucket_id = 'reportes'),
  ARRAY['reportes/c3/loc/f.jpg']::text[],
  'el admin ve las fotos con clave de todos los reportes; fotos viejas y objetos sueltos solo los lee el servidor');
RESET ROLE;

-- La subida y el borrado de lo propio siguen como estaban
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT lives_ok($$INSERT INTO storage.objects (bucket_id, name, owner) VALUES ('reportes', 'reportes/nuevo.jpg', '00000000-0000-0000-0000-0000000000b2')$$,
  'el piletero sigue pudiendo subir a la carpeta reportes/');
SELECT throws_ok($$INSERT INTO storage.objects (bucket_id, name, owner) VALUES ('reportes', 'fuera/nuevo.jpg', '00000000-0000-0000-0000-0000000000b2')$$,
  '42501', NULL, 'y no a cualquier carpeta (política de subida sin cambios)');
SELECT is((SELECT count(*)::int FROM storage.objects WHERE name = 'reportes/nuevo.jpg'), 1,
  've lo que acaba de subir (lo comprueba la app con list)');
DELETE FROM storage.objects WHERE name = 'propio/b2.jpg';
SELECT is((SELECT count(*)::int FROM storage.objects WHERE name = 'propio/b2.jpg'), 0, 'borra lo propio');
RESET ROLE;

-- Con la service role (la usa sign-read para el respaldo en Storage) se ve todo: no pasa por RLS
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'reportes' AND name = 'suelto/huerfano.jpg'), 1,
  'el objeto suelto sigue ahí (solo lo lee el servidor)');
SELECT is((SELECT count(*)::int FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects'
            AND policyname = 'Users can view report images'), 1, 'hay una sola política de lectura para usuarios');

SELECT * FROM finish();
ROLLBACK;
