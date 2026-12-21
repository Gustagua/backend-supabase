-- pgTAP: task_presets y task_preset_items (G-05 / SEC-06, y backend-supabase#90).
-- Lectura: cualquier usuario autenticado. Escritura: admin y cualquier supervisor_pileteria (presets comunes, sin alcance por cuenta,
-- decisión de Cristian del 21/12/2026); piletero, gestor de stock y anónimo no escriben.
BEGIN;
SELECT plan(23);

-- Fixtures (como postgres; la transacción se revierte al final).
-- A: admin, B: piletero, D: supervisor de pileteria, E: gestor de stock.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000d4'), ('00000000-0000-0000-0000-0000000000e5');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'Piletero'),
  ('00000000-0000-0000-0000-0000000000d4', 'Supervisor'), ('00000000-0000-0000-0000-0000000000e5', 'GestorStock');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000d4', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000000e5', 'gestor_stock')) AS u(id, rol)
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

-- Supervisor: escribe los presets (comunes, sin alcance por cuenta: no hay cuenta en estas tablas)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true);
SELECT cmp_ok((SELECT count(*)::int FROM pileteria.task_presets), '>', 0, 'supervisor lee task_presets');
SELECT lives_ok($$INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9503, 'Supervisor nuevo')$$,
  'supervisor inserta task_presets');
SELECT lives_ok(
  $$INSERT INTO pileteria.task_preset_items (id, preset_id, tarea_id) OVERRIDING SYSTEM VALUE
    SELECT 9603, 9503, id FROM pileteria.tareas ORDER BY id LIMIT 1$$,
  'supervisor inserta task_preset_items');
UPDATE pileteria.task_presets SET descripcion = 'editado por supervisor' WHERE id = 9503;
UPDATE pileteria.task_preset_items SET obligatorio = true WHERE id = 9603;
SELECT is((SELECT descripcion FROM pileteria.task_presets WHERE id = 9503), 'editado por supervisor', 'supervisor modifica task_presets');
SELECT is((SELECT obligatorio FROM pileteria.task_preset_items WHERE id = 9603), true, 'supervisor modifica task_preset_items');
DELETE FROM pileteria.task_preset_items WHERE id = 9603;
DELETE FROM pileteria.task_presets WHERE id = 9503;
SELECT is((SELECT count(*)::int FROM pileteria.task_preset_items WHERE id = 9603), 0, 'supervisor borra task_preset_items');
SELECT is((SELECT count(*)::int FROM pileteria.task_presets WHERE id = 9503), 0, 'supervisor borra task_presets');
RESET ROLE;

-- Gestor de stock: lee, no escribe
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e5', true);
SELECT throws_ok($$INSERT INTO pileteria.task_presets (nombre) VALUES ('Hack gestor')$$,
  '42501', NULL, 'gestor de stock no inserta task_presets');
UPDATE pileteria.task_presets SET nombre = 'Hack' WHERE id = 9501;
RESET ROLE;
SELECT is((SELECT nombre FROM pileteria.task_presets WHERE id = 9501), 'Preset prueba',
  'gestor de stock no modifica task_presets');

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
