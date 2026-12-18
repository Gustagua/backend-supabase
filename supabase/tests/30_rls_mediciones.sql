-- pgTAP: RLS de las 4 tablas antes exceptuadas (G-04 / SEC-04).
BEGIN;
SELECT plan(23);

-- Fixtures (como postgres; la transacción se revierte al final).
-- A: admin, B: piletero cuenta A, C: piletero cuenta B, D: supervisor cuenta A.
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
  ('00000000-0000-0000-0000-0000000000d4', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9001, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9002, '10000000-0000-0000-0000-00000000000b', 'Pisc B');
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id) OVERRIDING SYSTEM VALUE VALUES
  (9101, 9001, '00000000-0000-0000-0000-0000000000b2'), (9102, 9002, '00000000-0000-0000-0000-0000000000c3');
INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
  SELECT 9101, id, 7.2 FROM pileteria.medicion_tipos WHERE codigo = 'ph';
INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
  SELECT 9102, id, 7.4 FROM pileteria.medicion_tipos WHERE codigo = 'ph';

-- RLS habilitada y anon sin acceso a los catálogos
SELECT is(c.relrowsecurity, true, format('RLS habilitada en %s', c.oid::regclass))
FROM pg_class c WHERE c.oid IN ('pileteria.medicion_tipos'::regclass, 'pileteria.propiedad_mediciones'::regclass,
  'pileteria.reporte_mediciones'::regclass, 'notifications.templates'::regclass)
ORDER BY c.oid::regclass::text;
SELECT is(has_table_privilege('anon', 'pileteria.medicion_tipos', 'SELECT'), false, 'anon no lee medicion_tipos');

-- Piletero de la cuenta A
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT is((SELECT array_agg(reporte_id ORDER BY reporte_id) FROM pileteria.reporte_mediciones), ARRAY[9101],
  'piletero A solo lee las mediciones de su cuenta, no las de la cuenta B');
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.medicion_tipos), '>', 0, 'piletero lee medicion_tipos');
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.propiedad_mediciones), '>', 0, 'piletero lee propiedad_mediciones');
SELECT cmp_ok((SELECT count(*)::int FROM notifications.templates), '>', 0, 'piletero lee notifications.templates');
SELECT lives_ok(
  $$INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
    SELECT 9101, id, 20 FROM pileteria.medicion_tipos WHERE codigo = 'temperatura'$$,
  'piletero inserta una medición en su propio reporte');
SELECT is((SELECT estado FROM pileteria.reporte_mediciones WHERE reporte_id = 9101 AND valor_decimal = 20),
  (SELECT pileteria.calcular_estado_medicion(id, 20) FROM pileteria.medicion_tipos WHERE codigo = 'temperatura'),
  'el trigger de estado sigue calculándose con RLS');
SELECT throws_ok(
  $$INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
    SELECT 9102, id, 20 FROM pileteria.medicion_tipos WHERE codigo = 'temperatura'$$,
  '42501', NULL, 'piletero A no inserta mediciones en el reporte de la cuenta B');
SELECT throws_ok(
  $$INSERT INTO pileteria.medicion_tipos (codigo, nombre, tipo_dato) VALUES ('hack', 'Hack', 'decimal')$$,
  '42501', NULL, 'piletero no inserta en medicion_tipos');
UPDATE pileteria.medicion_tipos SET nombre = 'Hack';
SELECT is((SELECT count(*)::int FROM pileteria.medicion_tipos WHERE nombre = 'Hack'), 0,
  'piletero no modifica medicion_tipos (0 filas)');
DELETE FROM pileteria.propiedad_mediciones;
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.propiedad_mediciones), '>', 0, 'piletero no borra propiedad_mediciones');
UPDATE notifications.templates SET title_template = 'Hack';
SELECT is((SELECT count(*)::int FROM notifications.templates WHERE title_template = 'Hack'), 0,
  'piletero no modifica notifications.templates');
UPDATE pileteria.reporte_mediciones SET valor_decimal = 99;
SELECT is((SELECT count(*)::int FROM pileteria.reporte_mediciones WHERE valor_decimal = 99), 0,
  'piletero no modifica reporte_mediciones');

-- Piletero de la cuenta B: no ve las de A
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT is((SELECT array_agg(reporte_id ORDER BY reporte_id) FROM pileteria.reporte_mediciones), ARRAY[9102],
  'piletero B no lee mediciones de la cuenta A');

-- Supervisor de la cuenta A: ve las de A, no las de B
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true);
SELECT is((SELECT array_agg(DISTINCT reporte_id) FROM pileteria.reporte_mediciones), ARRAY[9101],
  'supervisor de la cuenta A lee solo las mediciones de su cuenta');

-- Admin: lee todo y administra catálogos
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT is((SELECT array_agg(DISTINCT reporte_id) FROM pileteria.reporte_mediciones), ARRAY[9101, 9102],
  'admin lee las mediciones de todas las cuentas');
SELECT lives_ok(
  $$INSERT INTO pileteria.medicion_tipos (codigo, nombre, tipo_dato) VALUES ('prueba_admin', 'Prueba', 'decimal')$$,
  'admin inserta en medicion_tipos');
SELECT lives_ok($$UPDATE notifications.templates SET description = 'ok' WHERE code = 'task_overdue'$$,
  'admin modifica notifications.templates');
RESET ROLE;

-- Default privileges: una tabla nueva no nace con DML para authenticated
SELECT is_empty(
  $$SELECT n.nspname FROM pg_default_acl d JOIN pg_namespace n ON n.oid = d.defaclnamespace,
         aclexplode(d.defaclacl) a
    WHERE d.defaclobjtype = 'r' AND a.grantee = 'authenticated'::regrole
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','notifications')$$,
  'las tablas nuevas no nacen con privilegios para authenticated');

SELECT * FROM finish();
ROLLBACK;
