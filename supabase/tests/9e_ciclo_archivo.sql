-- pgTAP: ciclo de archivo de las fotos (issue #66, parte B-23a de #23 / R2-04).
-- Prueba: columnas y valores por defecto, restricciones, y que solo el servidor o un admin escriban las columnas nuevas
-- (un piletero, no), sin romper lo que ya hacían.
BEGIN;
SELECT plan(23);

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
  (9201, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9202, '10000000-0000-0000-0000-00000000000b', 'Pisc B');
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado) OVERRIDING SYSTEM VALUE VALUES
  (8201, 9201, '00000000-0000-0000-0000-0000000000b2', 'bueno'),
  (8202, 9202, '00000000-0000-0000-0000-0000000000c3', 'bueno');
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
-- Una foto «vieja» insertada como lo hacían las apps instaladas (sin tocar las columnas nuevas).
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url) OVERRIDING SYSTEM VALUE VALUES
  (7201, 8201, 'http://sb.test/storage/v1/object/public/reportes/viejo/a.jpg');

-- 1. Estructura y valores por defecto -----------------------------------------------------------------------------
SELECT col_type_is('pileteria', 'reporte_imagenes', 'estado_archivo', 'text', 'estado_archivo es texto');
SELECT col_not_null('pileteria', 'reporte_imagenes', 'estado_archivo', 'estado_archivo no admite NULL');
SELECT col_default_is('pileteria', 'reporte_imagenes', 'estado_archivo', 'activa', 'estado_archivo arranca en activa');
SELECT col_type_is('pileteria', 'reporte_imagenes', 'archivada_en', 'timestamp with time zone', 'archivada_en es timestamptz');
SELECT col_is_null('pileteria', 'reporte_imagenes', 'bytes_original', 'bytes_original admite NULL (hasta el backfill)');
SELECT col_is_null('pileteria', 'reporte_imagenes', 'bytes_actual', 'bytes_actual admite NULL (hasta el backfill)');
SELECT hasnt_column('pileteria', 'reporte_imagenes', 'destacada', 'no hay columna destacada (Q4 no eligió «marcada por el piletero»)');
SELECT is((SELECT row(estado_archivo, archivada_en, bytes_original, bytes_actual)::text FROM pileteria.reporte_imagenes WHERE id = 7201),
  '(activa,,,)', 'una foto insertada como antes queda activa y sin métricas');

-- 2. Restricciones (como el dueño de las tablas, para ver solo el CHECK) --------------------------------------------
SELECT throws_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'borrada' WHERE id = 7201$$,
  '23514', NULL, 'estado_archivo solo admite activa, recomprimida o archivada');
SELECT throws_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'archivada' WHERE id = 7201$$,
  '23514', NULL, 'una foto archivada exige archivada_en');
SELECT throws_ok($$UPDATE pileteria.reporte_imagenes SET bytes_actual = -1 WHERE id = 7201$$,
  '23514', NULL, 'los bytes no son negativos');
SELECT lives_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'recomprimida', bytes_original = 4000000, bytes_actual = 900000 WHERE id = 7201$$,
  'el servidor (dueño de la tabla) marca una foto recomprimida con sus tamaños');
SELECT lives_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'archivada', archivada_en = now() WHERE id = 7201$$,
  'y la archiva con su fecha');
SELECT lives_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'activa', archivada_en = NULL, bytes_original = NULL, bytes_actual = NULL WHERE id = 7201$$,
  'y la deja como estaba');

-- 3. Piletero B (dueño del reporte 8201): no escribe las columnas nuevas, pero lo de siempre sigue andando --------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (8201, 'http://sb.test/storage/v1/object/public/reportes/b.jpg')$$,
  'el piletero inserta una foto como antes (sin columnas nuevas)');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url, estado_archivo, archivada_en) VALUES (8201, 'http://sb.test/storage/v1/object/public/reportes/c.jpg', 'archivada', now())$$,
  '42501', 'El ciclo de archivo de la foto lo fija el servidor', 'el piletero no se inserta una foto archivada');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url, bytes_original) VALUES (8201, 'http://sb.test/storage/v1/object/public/reportes/d.jpg', 10)$$,
  '42501', 'El ciclo de archivo de la foto lo fija el servidor', 'ni con los bytes cargados');
RESET ROLE;

-- 4. Piletero C (otra cuenta): no ve las filas de A
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true);
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE id = 8201), 0, 'el piletero de otra cuenta no ve el reporte de A');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = 8201), 0, 'ni las fotos de A con su ciclo de archivo');
RESET ROLE;

-- 5. Admin ------------------------------------------------------------------------------------------------
-- El admin maneja el ciclo de archivo de las fotos por la API (política ALL).
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT lives_ok($$UPDATE pileteria.reporte_imagenes SET estado_archivo = 'archivada', archivada_en = now() WHERE id = 7201$$,
  'el admin cambia el ciclo de archivo de una foto');
RESET ROLE;
SELECT is((SELECT estado_archivo FROM pileteria.reporte_imagenes WHERE id = 7201), 'archivada', 'y el cambio quedó');

-- 6. Permisos de las funciones de protección -----------------------------------------------------------------------------
SELECT is((SELECT bool_or(has_function_privilege(r, f, 'EXECUTE'))
             FROM unnest(ARRAY['anon', 'authenticated']) r,
                  unnest(ARRAY['pileteria.proteger_ciclo_archivo_imagen()']) f),
  false, 'anon y authenticated no ejecutan la función de protección');
SELECT is((SELECT count(*)::int FROM pg_trigger
            WHERE tgname = 'trg_proteger_ciclo_archivo_imagen' AND NOT tgisinternal),
  1, 'el disparador existe');

SELECT * FROM finish();
ROLLBACK;
