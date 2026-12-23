-- pgTAP: issues #51 y #82. pileteria.get_tareas_atrasadas() evalúa el atraso solo con notifications.task_notification_config
-- (frecuencia duplicada por trigger) y respeta cada tipo: diaria, cada_x_dias, semanal, cada_x_semanas, mensual,
-- cada_x_meses y el viejo bisemanal (= cada_x_semanas con intervalo 2). En cada tipo se prueba el borde: el último
-- día que todavía no está atrasada y el primero en que sí lo está.
-- #82: dias_atraso = días pasados desde que la tarea venció = hoy − (última ejecución + período). Una diaria
-- vence el día siguiente a su última ejecución (hecha ayer → 0 días y no figura; anteayer → 1). Una tarea figura
-- desde 1 día de atraso; nunca hecha figura con 999.
-- Los timestamps se arman con CURRENT_DATE (la transacción de la prueba) y 14:00 del día, para no depender de la fecha de hoy.
-- #100: «hoy» y el día de la última ejecución son los de Argentina, sea cual sea la zona de la sesión. Los datos se arman
-- con la sesión en esa zona y al final se vuelve a consultar desde otras dos.
-- Los casos mensuales parten del día 1 de un mes (sin el recorte de fin de mes de «+ 1 mes») para no depender de la fecha de hoy.
BEGIN;
SET LOCAL timezone = 'America/Argentina/Buenos_Aires';
SELECT plan(43);

-- ---- Fixtures: un hotel con un piletero asignado y una piscina; una tarea por caso
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000051a1');
INSERT INTO worker.profiles (id, nombre) VALUES ('00000000-0000-0000-0000-0000000051a1', 'Piletero 51');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT '00000000-0000-0000-0000-0000000051a1'::uuid, id FROM worker.roles WHERE codigo = 'piletero';
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-000000005101', 'Hotel 51');
INSERT INTO worker.user_cuentas (user_id, cuenta_id)
  VALUES ('00000000-0000-0000-0000-0000000051a1', '10000000-0000-0000-0000-000000005101');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE
  VALUES (99600, '10000000-0000-0000-0000-000000005101', 'Pileta 51');

-- (id de tarea, tipo, intervalo, día de la última ejecución; NULL = nunca, días de atraso esperados; -1 = no figura).
-- `primero` = día 1 del mes en curso: los casos de meses parten de un día 1 para que «+ N meses» no se recorte a fin de mes.
CREATE TEMP TABLE caso (tarea_id bigint PRIMARY KEY, tipo text, intervalo int, ultima_dia date, esperado int, descripcion text);
INSERT INTO caso VALUES
  (99601, 'diaria',         1, CURRENT_DATE,     -1, 'diaria hecha hoy: no figura'),
  (99602, 'diaria',         1, CURRENT_DATE - 1, -1, 'diaria hecha ayer: vence hoy (0 días), no figura'),
  (99619, 'diaria',         1, CURRENT_DATE - 2,  1, 'diaria hecha anteayer: 1 día de atraso'),
  (99620, 'diaria',         1, CURRENT_DATE - 5,  4, 'diaria hecha hace 5 días: 4 días de atraso'),
  (99603, 'cada_x_dias',    3, CURRENT_DATE - 3, -1, 'cada 3 días, hecha hace 3: vence hoy, no figura'),
  (99604, 'cada_x_dias',    3, CURRENT_DATE - 4,  1, 'cada 3 días, hecha hace 4: 1 día de atraso'),
  (99626, 'cada_x_dias',    3, CURRENT_DATE - 10, 7, 'cada 3 días, hecha hace 10: 7 días de atraso'),
  (99605, 'semanal',        1, CURRENT_DATE - 7, -1, 'semanal, hecha hace 7: vence hoy, no figura'),
  (99606, 'semanal',        1, CURRENT_DATE - 8,  1, 'semanal, hecha hace 8: 1 día de atraso'),
  (99621, 'semanal',        1, CURRENT_DATE - 14, 7, 'semanal, hecha hace 14: 7 días de atraso'),
  (99607, 'cada_x_semanas', 2, CURRENT_DATE - 14, -1, 'cada 2 semanas, hecha hace 14: vence hoy, no figura'),
  (99608, 'cada_x_semanas', 2, CURRENT_DATE - 15,  1, 'cada 2 semanas, hecha hace 15: 1 día de atraso'),
  (99623, 'cada_x_semanas', 2, CURRENT_DATE - 20,  6, 'cada 2 semanas, hecha hace 20: 6 días de atraso'),
  (99613, 'bisemanal',      1, CURRENT_DATE - 14, -1, 'bisemanal (deprecado), hecha hace 14: vence hoy, no figura'),
  (99614, 'bisemanal',      1, CURRENT_DATE - 15,  1, 'bisemanal (deprecado), hecha hace 15: 1 día de atraso'),
  (99625, 'bisemanal',      1, CURRENT_DATE - 21,  7, 'bisemanal (deprecado), hecha hace 21: 7 días de atraso'),
  -- Meses: el día 1 del mes en curso vence el día 1 del mes próximo; el día 1 del mes pasado venció el día 1 de este mes
  -- (atraso = día de hoy − 1, y si hoy es día 1 son 0 días y no figura); el día 10 de hace 2 meses venció el 10 del mes pasado.
  (99609, 'mensual',        1, date_trunc('month', CURRENT_DATE)::date, -1,
    'mensual, hecha el día 1 de este mes: vence el mes próximo, no figura'),
  (99610, 'mensual',        1, (date_trunc('month', CURRENT_DATE) - interval '1 month')::date,
    CASE WHEN extract(day FROM CURRENT_DATE) = 1 THEN -1 ELSE extract(day FROM CURRENT_DATE)::int - 1 END,
    'mensual, hecha el día 1 del mes pasado: venció el día 1 de este mes'),
  (99627, 'mensual',        1, (date_trunc('month', CURRENT_DATE) - interval '2 months' + interval '9 days')::date,
    CURRENT_DATE - (date_trunc('month', CURRENT_DATE) - interval '1 month' + interval '9 days')::date,
    'mensual, hecha el 10 de hace 2 meses: venció el 10 del mes pasado'),
  (99611, 'cada_x_meses',   2, (date_trunc('month', CURRENT_DATE) - interval '1 month')::date, -1,
    'cada 2 meses, hecha el día 1 del mes pasado: vence el mes próximo, no figura'),
  (99612, 'cada_x_meses',   2, (date_trunc('month', CURRENT_DATE) - interval '2 months')::date,
    CASE WHEN extract(day FROM CURRENT_DATE) = 1 THEN -1 ELSE extract(day FROM CURRENT_DATE)::int - 1 END,
    'cada 2 meses, hecha el día 1 de hace 2 meses: venció el día 1 de este mes'),
  (99615, 'cada_x_dias',    5, NULL, 999, 'nunca hecha: atrasada con 999 días');
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE SELECT tarea_id, 'Tarea 51 ' || descripcion FROM caso;
-- Más tareas: sin frecuencia (99616), con la config apagada (99617) y con la asignación inactiva (99618).
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (99616, 'Tarea 51 sin frecuencia'), (99617, 'Tarea 51 config apagada'), (99618, 'Tarea 51 asignación inactiva');

-- La frecuencia entra por tareas_piscina: el trigger de alta crea task_notification_config con la frecuencia duplicada.
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo, ultima_ejecucion)
  SELECT tarea_id, 99600, tipo::pileteria.tipo_frecuencia, intervalo, (ultima_dia + time '14:00')::timestamptz
  FROM caso WHERE ultima_dia IS NOT NULL;
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo)
  SELECT tarea_id, 99600, tipo::pileteria.tipo_frecuencia, intervalo FROM caso WHERE ultima_dia IS NULL;
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (99616, 99600);
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo)
  VALUES (99617, 99600, 'diaria', 1);
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo, activo)
  VALUES (99618, 99600, 'diaria', 1, false);
UPDATE notifications.task_notification_config SET enabled = false
  WHERE tarea_piscina_id = (SELECT id FROM pileteria.tareas_piscina WHERE tarea_id = 99617);

-- ---- La frecuencia llega a task_notification_config por trigger (la función no hace join para evaluarla)
SELECT is((SELECT tipo_frecuencia || '/' || intervalo FROM notifications.task_notification_config
           WHERE tarea_piscina_id = (SELECT id FROM pileteria.tareas_piscina WHERE tarea_id = 99608)),
  'cada_x_semanas/2', 'la frecuencia y el intervalo se duplican en task_notification_config');
SELECT is((SELECT ultima_ejecucion FROM notifications.task_notification_config
           WHERE tarea_piscina_id = (SELECT id FROM pileteria.tareas_piscina WHERE tarea_id = 99608)),
  (SELECT ultima_ejecucion FROM pileteria.tareas_piscina WHERE tarea_id = 99608),
  'la última ejecución se duplica en task_notification_config');

CREATE TEMP TABLE atrasadas AS
  SELECT * FROM pileteria.get_tareas_atrasadas() WHERE cuenta_id = '10000000-0000-0000-0000-000000005101';

-- ---- Cada caso: los días de atraso desde que venció (-1 = no figura entre las atrasadas)
SELECT is(coalesce(a.dias_atraso, -1), c.esperado, c.descripcion)
FROM caso c LEFT JOIN atrasadas a ON a.tarea_id = c.tarea_id
ORDER BY c.tarea_id;

-- ---- Sin frecuencia, config apagada y asignación inactiva
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99616), 0, 'sin frecuencia: nunca está atrasada');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99617), 0, 'con la config de alertas apagada: no se lista');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99618), 0, 'con la asignación inactiva: no se lista');

-- ---- Resumen: exactamente las atrasadas esperadas, nada más, de la más atrasada a la menos
SELECT is((SELECT array_agg(tarea_id ORDER BY tarea_id) FROM atrasadas),
  (SELECT array_agg(tarea_id ORDER BY tarea_id) FROM caso WHERE esperado >= 0),
  'solo las tareas que ya vencieron figuran como atrasadas');
SELECT is((SELECT tipo_frecuencia FROM atrasadas WHERE tarea_id = 99612), 'cada_x_meses', 'devuelve el tipo de frecuencia');

-- ---- Reglas y destinatarios
SELECT is((SELECT jsonb_array_length(notificacion_reglas) FROM atrasadas WHERE tarea_id = 99604), 3,
  'devuelve las reglas de escalamiento de la config (las 3 por defecto)');
SELECT is((SELECT piletero_ids FROM atrasadas WHERE tarea_id = 99604), ARRAY['00000000-0000-0000-0000-0000000051a1']::uuid[],
  'devuelve los pileteros asignados al hotel');
SELECT is((SELECT supervisor_ids FROM atrasadas WHERE tarea_id = 99604), '{}'::uuid[], 'sin supervisores asignados devuelve una lista vacía');

-- repetir_cada_horas viaja dentro de cada regla (null = avisar una sola vez)
UPDATE notifications.task_notification_config
SET reglas = '[
  {"dias_atraso_min": 1, "dias_atraso_max": 6, "destinatarios": ["piletero"], "canales": ["inapp"], "repetir_cada_horas": 12},
  {"dias_atraso_min": 7, "dias_atraso_max": null, "destinatarios": ["piletero", "admin"], "canales": ["inapp", "email"], "repetir_cada_horas": null}
]'::jsonb
WHERE tarea_piscina_id = (SELECT id FROM pileteria.tareas_piscina WHERE tarea_id = 99604);
SELECT is((SELECT (r.notificacion_reglas->0->>'repetir_cada_horas')::int
           FROM pileteria.get_tareas_atrasadas() r WHERE r.tarea_id = 99604), 12, 'la regla trae su repetir_cada_horas');
SELECT is((SELECT r.notificacion_reglas->1->'repetir_cada_horas'
           FROM pileteria.get_tareas_atrasadas() r WHERE r.tarea_id = 99604), 'null'::jsonb,
  'repetir_cada_horas en null (solo una vez) llega como null');

-- ---- Cambiar la frecuencia de la tarea se propaga por trigger y cambia el resultado
UPDATE pileteria.tareas_piscina SET tipo_frecuencia = 'cada_x_semanas', intervalo = 1 WHERE tarea_id = 99604;
SELECT is((SELECT count(*)::int FROM pileteria.get_tareas_atrasadas() r WHERE r.tarea_id = 99604), 0,
  'pasar de cada 3 días a cada semana (hecha hace 4) saca la tarea de las atrasadas');
UPDATE pileteria.tareas_piscina SET intervalo = 2, tipo_frecuencia = 'cada_x_dias' WHERE tarea_id = 99604;
SELECT is((SELECT dias_atraso FROM pileteria.get_tareas_atrasadas() r WHERE r.tarea_id = 99604), 2,
  'pasar a cada 2 días (hecha hace 4) la vuelve a listar, con 2 días de atraso desde que venció');

-- ---- Hora de Argentina (#100): el resultado no cambia con la zona de la sesión. Entre las dos zonas cubren todo el día:
-- siempre al menos una tiene otra fecha que Argentina, así un CURRENT_DATE en la función se nota a cualquier hora.
CREATE TEMP TABLE en_argentina AS SELECT tarea_id, dias_atraso FROM pileteria.get_tareas_atrasadas();
SET LOCAL timezone = 'Etc/GMT+12';
SELECT set_eq('SELECT tarea_id, dias_atraso FROM pileteria.get_tareas_atrasadas()', 'SELECT * FROM en_argentina',
  'con la sesión en UTC-12 da los mismos atrasos');
SET LOCAL timezone = 'Pacific/Kiritimati';
SELECT set_eq('SELECT tarea_id, dias_atraso FROM pileteria.get_tareas_atrasadas()', 'SELECT * FROM en_argentina',
  'con la sesión en UTC+14 da los mismos atrasos');
SET LOCAL timezone = 'UTC';
SELECT set_eq('SELECT tarea_id, dias_atraso FROM pileteria.get_tareas_atrasadas()', 'SELECT * FROM en_argentina',
  'con la sesión en UTC (como en Supabase) da los mismos atrasos');

-- ---- Seguridad: la función sigue siendo del servidor
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'pileteria.get_tareas_atrasadas()'::regprocedure), ARRAY['search_path=""'],
  'conserva search_path vacío');
SELECT is(has_function_privilege('service_role', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), true, 'service_role la ejecuta');
SELECT is(has_function_privilege('authenticated', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), false, 'authenticated no la ejecuta');
SELECT is(has_function_privilege('anon', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), false, 'anon no la ejecuta');

SELECT * FROM finish();
ROLLBACK;
