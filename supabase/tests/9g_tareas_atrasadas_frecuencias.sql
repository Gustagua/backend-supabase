-- pgTAP: issue #51. pileteria.get_tareas_atrasadas() evalúa el atraso solo con notifications.task_notification_config
-- (frecuencia duplicada por trigger) y respeta cada tipo: diaria, cada_x_dias, semanal, cada_x_semanas, mensual,
-- cada_x_meses y el viejo bisemanal (= cada_x_semanas con intervalo 2). En cada tipo se prueba el borde: el último
-- día que todavía no está atrasada y el primero en que sí lo está.
-- Los timestamps se arman con CURRENT_DATE (la transacción de la prueba) y 14:00 del día, para no depender de la fecha de hoy.
BEGIN;
SELECT plan(33);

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

-- (id de tarea, tipo, intervalo, hace cuántos días se hizo por última vez; NULL = nunca) y, aparte, el desplazamiento en meses.
CREATE TEMP TABLE caso (tarea_id bigint PRIMARY KEY, tipo text, intervalo int, hace_dias int, hace_meses int, descripcion text);
INSERT INTO caso VALUES
  (99601, 'diaria',         1, 0,    NULL, 'diaria hecha hoy'),
  (99602, 'diaria',         1, 1,    NULL, 'diaria hecha ayer'),
  (99603, 'cada_x_dias',    3, 3,    NULL, 'cada 3 días, hecha hace 3'),
  (99604, 'cada_x_dias',    3, 4,    NULL, 'cada 3 días, hecha hace 4'),
  (99605, 'semanal',        1, 7,    NULL, 'semanal, hecha hace 7'),
  (99606, 'semanal',        1, 8,    NULL, 'semanal, hecha hace 8'),
  (99607, 'cada_x_semanas', 2, 14,   NULL, 'cada 2 semanas, hecha hace 14'),
  (99608, 'cada_x_semanas', 2, 15,   NULL, 'cada 2 semanas, hecha hace 15'),
  (99609, 'mensual',        1, NULL, 1,    'mensual, hecha hace 1 mes'),
  (99610, 'mensual',        1, 1,    1,    'mensual, hecha hace 1 mes y 1 día'),
  (99611, 'cada_x_meses',   2, NULL, 2,    'cada 2 meses, hecha hace 2 meses'),
  (99612, 'cada_x_meses',   2, 1,    2,    'cada 2 meses, hecha hace 2 meses y 1 día'),
  (99613, 'bisemanal',      1, 14,   NULL, 'bisemanal, hecha hace 14'),
  (99614, 'bisemanal',      1, 15,   NULL, 'bisemanal, hecha hace 15'),
  (99615, 'cada_x_dias',    5, NULL, NULL, 'cada 5 días, nunca hecha');
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE SELECT tarea_id, 'Tarea 51 ' || descripcion FROM caso;
-- Más tareas: sin frecuencia (99616), con la config apagada (99617) y con la asignación inactiva (99618).
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (99616, 'Tarea 51 sin frecuencia'), (99617, 'Tarea 51 config apagada'), (99618, 'Tarea 51 asignación inactiva');

-- La frecuencia entra por tareas_piscina: el trigger de alta crea task_notification_config con la frecuencia duplicada.
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo, ultima_ejecucion)
  SELECT tarea_id, 99600, tipo::pileteria.tipo_frecuencia, intervalo,
         ((CURRENT_DATE - coalesce(hace_meses, 0) * interval '1 month' - coalesce(hace_dias, 0) * interval '1 day')::timestamp
           + time '14:00')::timestamptz
  FROM caso WHERE NOT (hace_dias IS NULL AND hace_meses IS NULL);
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, tipo_frecuencia, intervalo)
  SELECT tarea_id, 99600, tipo::pileteria.tipo_frecuencia, intervalo FROM caso WHERE hace_dias IS NULL AND hace_meses IS NULL;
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

-- ---- Un caso en el borde que todavía no está atrasado y otro que sí, por tipo
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99601), 0, 'diaria: hecha hoy no está atrasada');
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99602), 1, 'diaria: hecha ayer está atrasada (1 día)');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99603), 0, 'cada_x_dias: hecha hace 3 con intervalo 3 no está atrasada');
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99604), 4, 'cada_x_dias: hecha hace 4 con intervalo 3 está atrasada');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99605), 0, 'semanal: hecha hace 7 días no está atrasada');
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99606), 8, 'semanal: hecha hace 8 días está atrasada');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99607), 0, 'cada_x_semanas: hecha hace 14 días con intervalo 2 no está atrasada');
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99608), 15, 'cada_x_semanas: hecha hace 15 días con intervalo 2 está atrasada');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99609), 0, 'mensual: hecha hace 1 mes no está atrasada');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99610), 1, 'mensual: hecha hace 1 mes y 1 día está atrasada');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99611), 0, 'cada_x_meses: hecha hace 2 meses con intervalo 2 no está atrasada');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99612), 1, 'cada_x_meses: hecha hace 2 meses y 1 día con intervalo 2 está atrasada');

SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99613), 0,
  'bisemanal (deprecado): hecha hace 14 días no está atrasada (intervalo 1 = 2 semanas)');
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99614), 15, 'bisemanal (deprecado): hecha hace 15 días está atrasada');

-- ---- Nunca hecha, sin frecuencia, config apagada y asignación inactiva
SELECT is((SELECT dias_atraso FROM atrasadas WHERE tarea_id = 99615), 999, 'nunca hecha: atrasada con 999 días');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99616), 0, 'sin frecuencia: nunca está atrasada');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99617), 0, 'con la config de alertas apagada: no se lista');
SELECT is((SELECT count(*)::int FROM atrasadas WHERE tarea_id = 99618), 0, 'con la asignación inactiva: no se lista');

-- ---- Resumen: exactamente las atrasadas esperadas, nada más
SELECT is((SELECT array_agg(tarea_id ORDER BY tarea_id) FROM atrasadas),
  ARRAY[99602, 99604, 99606, 99608, 99610, 99612, 99614, 99615]::bigint[],
  'solo las tareas pasadas de su período figuran como atrasadas');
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
SELECT is((SELECT dias_atraso FROM pileteria.get_tareas_atrasadas() r WHERE r.tarea_id = 99604), 4,
  'pasar a cada 2 días (hecha hace 4) la vuelve a listar');

-- ---- Seguridad: la función sigue siendo del servidor
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'pileteria.get_tareas_atrasadas()'::regprocedure), ARRAY['search_path=""'],
  'conserva search_path vacío');
SELECT is(has_function_privilege('service_role', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), true, 'service_role la ejecuta');
SELECT is(has_function_privilege('authenticated', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), false, 'authenticated no la ejecuta');
SELECT is(has_function_privilege('anon', 'pileteria.get_tareas_atrasadas()', 'EXECUTE'), false, 'anon no la ejecuta');

SELECT * FROM finish();
ROLLBACK;
