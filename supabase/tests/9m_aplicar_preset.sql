-- pgTAP: #100. pileteria.aplicar_preset(preset, piscina): el admin en cualquier piscina y el supervisor de piletería en las de
-- sus cuentas (Decisión de Cristian del 22/12/2026); el resto, rechazado. Atómica: reemplaza las tareas de la piscina por las
-- del preset (frecuencia, prioridad y reglas de alerta) sin abrirle al supervisor la escritura directa de tareas_piscina.
-- La tarea que ya estaba y sigue en el preset conserva su última ejecución y sus alertas apagadas (decisión del PR #101).
BEGIN;
SELECT plan(31);

-- ---- Fixtures: A admin · D supervisor de la cuenta 1 · F supervisor de la cuenta 2 · B piletero de la cuenta 1 · E gestor.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-000000009ea1'), ('00000000-0000-0000-0000-000000009eb2'),
  ('00000000-0000-0000-0000-000000009ed4'), ('00000000-0000-0000-0000-000000009ef6'),
  ('00000000-0000-0000-0000-000000009ee5');
INSERT INTO worker.profiles (id, nombre)
  SELECT id, 'u9m' FROM auth.users WHERE id::text LIKE '00000000-0000-0000-0000-000000009e%';
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-000000009ea1', 'admin'), ('00000000-0000-0000-0000-000000009eb2', 'piletero'),
    ('00000000-0000-0000-0000-000000009ed4', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-000000009ef6', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-000000009ee5', 'gestor_stock')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-000000009e01', 'Hotel 9m-1'), ('10000000-0000-0000-0000-000000009e02', 'Hotel 9m-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-000000009ed4', '10000000-0000-0000-0000-000000009e01'),
  ('00000000-0000-0000-0000-000000009eb2', '10000000-0000-0000-0000-000000009e01'),
  ('00000000-0000-0000-0000-000000009ef6', '10000000-0000-0000-0000-000000009e02');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9901, '10000000-0000-0000-0000-000000009e01', 'Pisc 9m-1'), (9902, '10000000-0000-0000-0000-000000009e02', 'Pisc 9m-2');
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (99901, '9m vieja'), (99902, '9m semanal'), (99903, '9m sin frecuencia');
INSERT INTO notifications.alert_presets (id, nombre, reglas) OVERRIDING SYSTEM VALUE VALUES
  (99901, '9m alertas', '[{"dias_atraso_min": 2, "dias_atraso_max": null, "destinatarios": ["admin"], "canales": ["inapp"]}]');
INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (99901, '9m preset'), (99902, '9m vacío');
INSERT INTO pileteria.task_preset_items
  (preset_id, tarea_id, obligatorio, orden, tipo_frecuencia, dias_semana, intervalo, dia_del_mes, prioridad, alert_preset_id) VALUES
  (99901, 99902, true, 1, 'cada_x_semanas', '{1,4}', 2, NULL, 1, 99901),
  (99901, 99903, false, 2, NULL, NULL, NULL, NULL, NULL, NULL);
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (99901, 9901), (99901, 9902);

CREATE FUNCTION pg_temp.como(p_sufijo TEXT) RETURNS text LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000009' || p_sufijo, true) $$;
CREATE FUNCTION pg_temp.tareas(p_piscina BIGINT) RETURNS bigint[] LANGUAGE sql AS $$
  SELECT array_agg(tarea_id ORDER BY tarea_id) FROM pileteria.tareas_piscina WHERE piscina_id = p_piscina $$;

-- ---- Seguridad de la función
SELECT is((SELECT prosecdef FROM pg_proc WHERE oid = 'pileteria.aplicar_preset(bigint,bigint)'::regprocedure), true, 'SECURITY DEFINER');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'pileteria.aplicar_preset(bigint,bigint)'::regprocedure), ARRAY['search_path=""'], 'search_path vacío');
SELECT is(has_function_privilege('anon', 'pileteria.aplicar_preset(bigint,bigint)', 'EXECUTE'), false, 'anon no la ejecuta');

-- ---- Anónimo, piletero, gestor de stock y supervisor de otra cuenta: rechazados, y no cambia nada
SET LOCAL ROLE anon;
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 9901)', '42501', NULL, 'anónimo: rechazado');
SET LOCAL ROLE authenticated;
SELECT pg_temp.como('eb2');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 9901)', '42501', NULL, 'piletero (aun de la cuenta): rechazado');
SELECT pg_temp.como('ee5');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 9901)', '42501', NULL, 'gestor de stock: rechazado');
SELECT pg_temp.como('ef6');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 9901)', '42501', NULL, 'supervisor de otra cuenta: rechazado');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 999999)', '42501', NULL, 'supervisor: una piscina que no existe da el mismo rechazo');
RESET ROLE;
SELECT is(pg_temp.tareas(9901), ARRAY[99901]::bigint[], 'los rechazos no tocaron la piscina');

-- ---- Supervisor de la cuenta
SET LOCAL ROLE authenticated;
SELECT pg_temp.como('ed4');
SELECT is(pileteria.aplicar_preset(99901, 9901), 2, 'supervisor de la cuenta: aplica y devuelve cuántas tareas quedaron');
SELECT throws_ok($$INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (99901, 9901)$$, '42501', NULL,
  'y sigue sin poder editar tareas sueltas');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99999, 9901)', 'PT404', 'preset_inexistente', 'preset inexistente: PT404');
RESET ROLE;
SELECT is(pg_temp.tareas(9901), ARRAY[99902, 99903]::bigint[], 'reemplaza las tareas por las del preset (un preset inexistente no borra)');
SELECT results_eq(
  $$SELECT obligatorio, tipo_frecuencia::text, dias_semana, intervalo, prioridad FROM pileteria.tareas_piscina
    WHERE piscina_id = 9901 ORDER BY tarea_id$$,
  $$VALUES (true, 'cada_x_semanas', '{1,4}'::smallint[], 2, 1::smallint), (false, NULL, NULL, 1, NULL)$$,
  'copia obligatorio, frecuencia, días, intervalo (1 si no tiene) y prioridad');
SELECT results_eq(
  $$SELECT c.alert_preset_id, jsonb_array_length(c.reglas), c.tipo_frecuencia, c.intervalo
    FROM notifications.task_notification_config c JOIN pileteria.tareas_piscina tp ON tp.id = c.tarea_piscina_id
    WHERE tp.piscina_id = 9901 ORDER BY tp.tarea_id$$,
  $$VALUES (99901::bigint, 1, 'cada_x_semanas', 2), (NULL::bigint, 3, NULL, 1)$$,
  'copia las reglas del preset de alertas; sin preset de alertas quedan las reglas por defecto');
SELECT is(pg_temp.tareas(9902), ARRAY[99901]::bigint[], 'no toca otras piscinas');

-- ---- Atómica: si falla a mitad (acá, al copiar las reglas de alerta), la piscina queda como estaba
CREATE FUNCTION pg_temp.romper() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'corte a mitad' USING ERRCODE = 'PT599'; END $$;
CREATE TRIGGER trg_9m_romper BEFORE UPDATE ON notifications.task_notification_config FOR EACH ROW EXECUTE FUNCTION pg_temp.romper();
DELETE FROM pileteria.tareas_piscina WHERE piscina_id = 9901;
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (99901, 9901);
SET LOCAL ROLE authenticated;
SELECT pg_temp.como('ed4');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 9901)', 'PT599', 'corte a mitad', 'un error a mitad se propaga');
RESET ROLE;
SELECT is(pg_temp.tareas(9901), ARRAY[99901]::bigint[], 'y la piscina conserva sus tareas');
DROP TRIGGER trg_9m_romper ON notifications.task_notification_config;

-- ---- Admin: cualquier piscina
SET LOCAL ROLE authenticated;
SELECT pg_temp.como('ea1');
SELECT is(pileteria.aplicar_preset(99901, 9902), 2, 'admin: aplica en una piscina de cualquier cuenta');
SELECT throws_ok('SELECT pileteria.aplicar_preset(99901, 999999)', 'PT404', 'piscina_inexistente', 'admin: piscina inexistente PT404');
SELECT is(pileteria.aplicar_preset(99901, 9902), 2, 'aplicarlo dos veces da lo mismo (no duplica)');
SELECT is(pileteria.aplicar_preset(99902, 9902), 0, 'un preset vacío deja la piscina sin tareas (como hacía la web)');
RESET ROLE;
SELECT is(pg_temp.tareas(9902), NULL::bigint[], 'sin tareas');

-- ---- Lo que se conserva en una tarea que ya estaba y sigue en el preset. Piscina 9901: 99902 hecha ayer, 99903 con las
-- alertas apagadas y reglas a mano, 99901 (no está en el preset) hecha ayer. 99904 es nueva para la piscina.
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES (99904, '9m nueva');
INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (99903, '9m semanal'), (99904, '9m cada 3 días');
INSERT INTO pileteria.task_preset_items (preset_id, tarea_id, tipo_frecuencia, intervalo) VALUES
  (99903, 99902, 'semanal', 1), (99903, 99903, 'diaria', 1), (99903, 99904, 'semanal', 1),
  (99904, 99902, 'cada_x_dias', 3);
DELETE FROM pileteria.tareas_piscina WHERE piscina_id = 9901;
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, ultima_ejecucion, activo) VALUES
  (99901, 9901, 'diaria', now() - interval '1 day', true),
  (99902, 9901, 'diaria', now() - interval '1 day', false),
  (99903, 9901, 'diaria', now() - interval '5 days', true);
UPDATE notifications.task_notification_config c SET enabled = false, reglas = '[]'
  FROM pileteria.tareas_piscina tp WHERE tp.id = c.tarea_piscina_id AND tp.piscina_id = 9901 AND tp.tarea_id = 99903;
CREATE TEMP TABLE antes AS SELECT id, tarea_id, ultima_ejecucion FROM pileteria.tareas_piscina WHERE piscina_id = 9901;
CREATE FUNCTION pg_temp.atraso(p_tarea BIGINT) RETURNS int LANGUAGE sql AS $$
  SELECT dias_atraso FROM pileteria.get_tareas_atrasadas() WHERE piscina_id = 9901 AND tarea_id = p_tarea $$;

SET LOCAL ROLE authenticated;
SELECT pg_temp.como('ed4');
SELECT is(pileteria.aplicar_preset(99903, 9901), 3, 'preset sobre una piscina con historia: 3 tareas');
RESET ROLE;
SELECT is(pg_temp.tareas(9901), ARRAY[99902, 99903, 99904]::bigint[], 'sale la que no está en el preset y entra la nueva');
SELECT results_eq(
  $$SELECT tp.id, tp.ultima_ejecucion, c.ultima_ejecucion FROM pileteria.tareas_piscina tp
    JOIN notifications.task_notification_config c ON c.tarea_piscina_id = tp.id
    WHERE tp.piscina_id = 9901 AND tp.tarea_id IN (99902, 99903) ORDER BY tp.tarea_id$$,
  $$SELECT id, ultima_ejecucion, ultima_ejecucion FROM antes WHERE tarea_id IN (99902, 99903) ORDER BY tarea_id$$,
  'las que siguen conservan la última ejecución (también en la configuración de alertas)');
SELECT is(pg_temp.atraso(99902), NULL::int, 'la hecha ayer no figura atrasada con la frecuencia semanal del preset');
SELECT is(pg_temp.atraso(99904), 999, 'la nueva figura como nunca hecha');
SELECT results_eq(
  $$SELECT c.enabled, jsonb_array_length(c.reglas), c.tipo_frecuencia, tp.activo FROM pileteria.tareas_piscina tp
    JOIN notifications.task_notification_config c ON c.tarea_piscina_id = tp.id
    WHERE tp.piscina_id = 9901 ORDER BY tp.tarea_id$$,
  $$VALUES (true, 3, 'semanal', true), (false, 3, 'diaria', true), (true, 3, 'semanal', true)$$,
  'las alertas apagadas siguen apagadas, las reglas son las del preset (acá, por defecto) y la inactiva vuelve');

UPDATE pileteria.tareas_piscina SET ultima_ejecucion = now() - interval '10 days' WHERE piscina_id = 9901 AND tarea_id = 99902;
SET LOCAL ROLE authenticated;
SELECT pg_temp.como('ed4');
SELECT is(pileteria.aplicar_preset(99904, 9901), 1, 'otra frecuencia sobre la misma tarea');
RESET ROLE;
SELECT is(pg_temp.atraso(99902), 7, 'la frecuencia nueva se cuenta desde la última ejecución (hecha hace 10, cada 3 días)');

SELECT * FROM finish();
ROLLBACK;
