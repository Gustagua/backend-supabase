-- pgTAP: task_presets y task_preset_items solo editables por admin (G-05 / SEC-06).
BEGIN;
SELECT plan(17);

-- Fixtures (como postgres; la transacción se revierte al final).
-- A: admin, B: piletero, D: supervisor de pileteria.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000d4');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'Piletero'),
  ('00000000-0000-0000-0000-0000000000d4', 'Supervisor');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000d4', 'supervisor_pileteria')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9501, 'Preset prueba');
INSERT INTO pileteria.task_preset_items (id, preset_id, tarea_id) OVERRIDING SYSTEM VALUE
  SELECT 9601, 9501, id FROM pileteria.tareas ORDER BY id LIMIT 1;

SELECT is((SELECT count(*)::int FROM pg_policies
           WHERE schemaname = 'pileteria' AND tablename IN ('task_presets', 'task_preset_items')
             AND (qual = 'true' OR with_check = 'true') AND cmd <> 'SELECT'),
  0, 'ninguna política de escritura de presets es USING (true)');

-- Piletero: lee, no escribe
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.task_presets), '>', 0, 'piletero lee task_presets');
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.task_preset_items), '>', 0, 'piletero lee task_preset_items');
SELECT throws_ok($$INSERT INTO pileteria.task_presets (nombre) VALUES ('Hack')$$,
  '42501', NULL, 'piletero no inserta task_presets');
SELECT throws_ok(
  $$INSERT INTO pileteria.task_preset_items (preset_id, tarea_id) SELECT 9501, id FROM pileteria.tareas ORDER BY id OFFSET 1 LIMIT 1$$,
  '42501', NULL, 'piletero no inserta task_preset_items');
UPDATE pileteria.task_presets SET nombre = 'Hack' WHERE id = 9501;
UPDATE pileteria.task_preset_items SET obligatorio = true WHERE id = 9601;
DELETE FROM pileteria.task_preset_items WHERE id = 9601;
DELETE FROM pileteria.task_presets WHERE id = 9501;
RESET ROLE;
SELECT is((SELECT nombre FROM pileteria.task_presets WHERE id = 9501), 'Preset prueba',
  'piletero no modifica ni borra task_presets');
SELECT is((SELECT obligatorio FROM pileteria.task_preset_items WHERE id = 9601), false,
  'piletero no modifica ni borra task_preset_items');

-- Supervisor: tampoco escribe. Cristian decidió el 21/12/2026 que el supervisor edita los presets de sus cuentas, pero
-- `task_presets` no está atada a una cuenta: el alcance es una pendiente §3 de #74 y mientras tanto la escritura es solo del admin.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true);
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.task_presets), '>', 0, 'supervisor lee task_presets');
SELECT throws_ok($$INSERT INTO pileteria.task_presets (nombre) VALUES ('Hack sup')$$,
  '42501', NULL, 'supervisor no inserta task_presets');
UPDATE pileteria.task_presets SET nombre = 'Hack' WHERE id = 9501;
RESET ROLE;
SELECT is((SELECT nombre FROM pileteria.task_presets WHERE id = 9501), 'Preset prueba',
  'supervisor no modifica task_presets');

-- Admin: CRUD completo
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
SELECT lives_ok($$INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9502, 'Admin nuevo')$$,
  'admin inserta task_presets');
SELECT lives_ok(
  $$INSERT INTO pileteria.task_preset_items (id, preset_id, tarea_id) OVERRIDING SYSTEM VALUE
    SELECT 9602, 9502, id FROM pileteria.tareas ORDER BY id LIMIT 1$$,
  'admin inserta task_preset_items');
UPDATE pileteria.task_presets SET descripcion = 'editado' WHERE id = 9502;
UPDATE pileteria.task_preset_items SET obligatorio = true WHERE id = 9602;
SELECT is((SELECT descripcion FROM pileteria.task_presets WHERE id = 9502), 'editado', 'admin modifica task_presets');
SELECT is((SELECT obligatorio FROM pileteria.task_preset_items WHERE id = 9602), true, 'admin modifica task_preset_items');
DELETE FROM pileteria.task_preset_items WHERE id = 9602;
DELETE FROM pileteria.task_presets WHERE id = 9502;
SELECT is((SELECT count(*)::int FROM pileteria.task_presets WHERE id = 9502), 0, 'admin borra task_presets');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.task_preset_items WHERE id = 9602), 0, 'admin borra task_preset_items');
SELECT is((SELECT count(*)::int FROM pileteria.task_presets WHERE id = 9501), 1, 'los presets sembrados siguen intactos');

SELECT * FROM finish();
ROLLBACK;
