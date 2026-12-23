-- pgTAP: #68. pileteria.tarea_vencida(tipo, intervalo, ultima_ejecucion, hoy) es la única regla SQL de «atrasada»:
-- días de atraso (>= 1), 999 si nunca se hizo, NULL si no está atrasada. Es el par de `TaskSchedule.overdueOn` de
-- lib-core (lib-core#3, G-22): la tabla de casos es la MISMA que test/scheduling/task_schedule_test.dart, con las
-- mismas fechas absolutas (hoy = 22/12/2026) y los mismos resultados. Si se cambia un caso, se cambia en las dos.
-- La hora de la última ejecución no cuenta (se toma el día). `esperado`: NULL = no figura; 999 = nunca hecha.
-- #100 (y lib-core#17): la columna `ultima` es la hora de Argentina y el día se cuenta en esa zona, sea cual sea la de la
-- sesión. Al final, los bordes (20:59, 21:00, 23:59, cambio de mes y de año) con la sesión en UTC y en otra zona.
BEGIN;
SELECT plan(60);

CREATE TEMP TABLE caso (n int PRIMARY KEY, descripcion text, tipo text, intervalo int, ultima timestamp, hoy date, esperado int);
INSERT INTO caso VALUES
  -- diaria: vence el día siguiente a su última ejecución
  (1,  'diaria hecha hoy: no figura',                       'diaria', 1, '2026-12-22 14:00', '2026-12-22', NULL),
  (2,  'diaria hecha ayer: vence hoy (0 días), no figura',  'diaria', 1, '2026-12-21 14:00', '2026-12-22', NULL),
  (3,  'diaria hecha anteayer: 1 día de atraso',            'diaria', 1, '2026-12-20 14:00', '2026-12-22', 1),
  (4,  'diaria hecha hace 5 días: 4 días de atraso',        'diaria', 1, '2026-12-17 14:00', '2026-12-22', 4),
  -- cada_x_dias
  (5,  'cada 3 días, hecha hace 3: vence hoy, no figura',   'cada_x_dias', 3, '2026-12-19 14:00', '2026-12-22', NULL),
  (6,  'cada 3 días, hecha hace 4: 1 día de atraso',        'cada_x_dias', 3, '2026-12-18 14:00', '2026-12-22', 1),
  (7,  'cada 3 días, hecha hace 10: 7 días de atraso',      'cada_x_dias', 3, '2026-12-12 14:00', '2026-12-22', 7),
  -- semanal
  (8,  'semanal, hecha hace 7: vence hoy, no figura',       'semanal', 1, '2026-12-15 14:00', '2026-12-22', NULL),
  (9,  'semanal, hecha hace 8: 1 día de atraso',            'semanal', 1, '2026-12-14 14:00', '2026-12-22', 1),
  (10, 'semanal, hecha hace 14: 7 días de atraso',          'semanal', 1, '2026-12-08 14:00', '2026-12-22', 7),
  -- cada_x_semanas
  (11, 'cada 2 semanas, hecha hace 14: vence hoy, no figura', 'cada_x_semanas', 2, '2026-12-08 14:00', '2026-12-22', NULL),
  (12, 'cada 2 semanas, hecha hace 15: 1 día de atraso',    'cada_x_semanas', 2, '2026-12-07 14:00', '2026-12-22', 1),
  (13, 'cada 2 semanas, hecha hace 20: 6 días de atraso',   'cada_x_semanas', 2, '2026-12-02 14:00', '2026-12-22', 6),
  -- bisemanal (deprecado): intervalo × 14 días
  (14, 'bisemanal, hecha hace 14: vence hoy, no figura',    'bisemanal', 1, '2026-12-08 14:00', '2026-12-22', NULL),
  (15, 'bisemanal, hecha hace 15: 1 día de atraso',         'bisemanal', 1, '2026-12-07 14:00', '2026-12-22', 1),
  (16, 'bisemanal, hecha hace 21: 7 días de atraso',        'bisemanal', 1, '2026-12-01 14:00', '2026-12-22', 7),
  -- mensual
  (17, 'mensual, hecha el 1/12: vence el 1/1, no figura',   'mensual', 1, '2026-12-01 00:00', '2026-12-22', NULL),
  (18, 'mensual, hecha el 1/11: venció el 1/12, 21 días',   'mensual', 1, '2026-11-01 00:00', '2026-12-22', 21),
  (19, 'mensual, hecha el 10/10: venció el 10/11, 42 días', 'mensual', 1, '2026-10-10 00:00', '2026-12-22', 42),
  -- cada_x_meses
  (20, 'cada 2 meses, hecha el 1/11: vence el 1/1, no figura', 'cada_x_meses', 2, '2026-11-01 00:00', '2026-12-22', NULL),
  (21, 'cada 2 meses, hecha el 1/10: venció el 1/12, 21 días', 'cada_x_meses', 2, '2026-10-01 00:00', '2026-12-22', 21),
  -- nunca hecha
  (22, 'nunca hecha: atrasada sin número de días (999)',    'cada_x_dias', 5, NULL, '2026-12-22', 999),
  -- fin de mes: si el mes de llegada no tiene ese día, vence el último
  (23, 'mensual, hecha el 31/1/2026: vence el 28/2; el 1/3 lleva 1 día', 'mensual', 1, '2026-01-31 00:00', '2026-03-01', 1),
  (24, 'mensual, hecha el 31/1/2026: el 28/2 vence hoy, no figura',      'mensual', 1, '2026-01-31 00:00', '2026-02-28', NULL),
  (25, 'mensual, hecha el 31/1/2024 (bisiesto): vence el 29/2; el 2/3 lleva 2 días', 'mensual', 1, '2024-01-31 00:00', '2024-03-02', 2),
  (26, 'cada 3 meses, hecha el 30/11/2026: vence el 28/2/2027',          'cada_x_meses', 3, '2026-11-30 00:00', '2027-02-28', NULL),
  (27, 'cada 12 meses, hecha el 31/12/2025: vence el 31/12/2026',        'cada_x_meses', 12, '2025-12-31 00:00', '2027-01-02', 2),
  -- cambio de año y días de calendario
  (28, 'diaria hecha el 31/12: vence el 1/1; el 3/1 lleva 2 días',       'diaria', 1, '2026-12-31 23:59', '2027-01-03', 2),
  (29, 'la hora de la última ejecución no cuenta: 20/12 23:59 y hoy 22/12 = 1 día', 'diaria', 1, '2026-12-20 23:59', '2026-12-22', 1),
  -- sin frecuencia, hecha en el futuro, intervalo nulo
  (30, 'sin frecuencia (opcional), nunca hecha: nunca está atrasada', NULL, 1, NULL, '2026-12-22', NULL),
  (31, 'sin frecuencia (opcional), hecha hace mucho: nunca está atrasada', NULL, 1, '2020-01-01 14:00', '2026-12-22', NULL),
  (32, 'tipo desconocido, nunca hecha: no figura',            'por_visita', 1, NULL, '2026-12-22', NULL),
  (33, 'hecha en el futuro (reloj adelantado): no está atrasada', 'diaria', 1, '2026-12-25 14:00', '2026-12-22', NULL),
  (34, 'intervalo nulo se toma como 1 (cada_x_dias hecha hace 3: 2 días)', 'cada_x_dias', NULL, '2026-12-19 14:00', '2026-12-22', 2);

-- ---- Cada caso de la tabla
SELECT is(pileteria.tarea_vencida(c.tipo, c.intervalo, c.ultima AT TIME ZONE 'America/Argentina/Buenos_Aires', c.hoy), c.esperado,
  c.descripcion)
FROM caso c ORDER BY c.n;

-- ---- Vencimiento
SELECT is(pileteria.tarea_vence_el('semanal', 1, '2026-12-01 18:30'), '2026-12-08'::date, 'tarea_vence_el: semanal = día de la última ejecución + 7 (sin hora)');
SELECT is(pileteria.tarea_vence_el('diaria', 1, NULL), NULL::date, 'tarea_vence_el: nunca hecha no tiene vencimiento');
SELECT is(pileteria.tarea_vence_el(NULL, 1, '2026-12-01 18:30'), NULL::date, 'tarea_vence_el: sin frecuencia no tiene vencimiento');

-- ---- Hora de Argentina: instantes con su desfase (-03). Una diaria hecha el día D vence D+1 y el D+2 lleva 1 día.
CREATE TEMP TABLE borde (n int PRIMARY KEY, descripcion text, ultima timestamptz, vence date);
INSERT INTO borde VALUES
  (1, '20:59 de Argentina: cuenta ese día',                      '2026-12-20 20:59-03', '2026-12-21'),
  (2, '21:00 de Argentina (00:00 UTC del día siguiente)',        '2026-12-20 21:00-03', '2026-12-21'),
  (3, '23:59 de Argentina (02:59 UTC del día siguiente)',        '2026-12-20 23:59-03', '2026-12-21'),
  (4, '00:00 de Argentina: ya es el día siguiente',              '2026-12-21 00:00-03', '2026-12-22'),
  (5, 'cambio de mes: 30/11 a las 23:59 sigue siendo noviembre', '2026-11-30 23:59-03', '2026-12-01'),
  (6, 'cambio de año: 31/12 a las 23:59 sigue siendo 2026',      '2026-12-31 23:59-03', '2027-01-01');

SET LOCAL timezone = 'UTC';
SELECT is(pileteria.tarea_vence_el('diaria', 1, b.ultima), b.vence, 'sesión en UTC: ' || b.descripcion) FROM borde b ORDER BY b.n;
SET LOCAL timezone = 'Asia/Tokyo';
SELECT is(pileteria.tarea_vence_el('diaria', 1, b.ultima), b.vence, 'sesión en Tokio: ' || b.descripcion) FROM borde b ORDER BY b.n;
SELECT is(pileteria.tarea_vencida('diaria', 1, '2026-12-20 21:00-03', '2026-12-22'), 1,
  'diaria hecha el 20 a las 21:00: el 22 lleva 1 día (en UTC parecía hecha el 21)');
SELECT is(pileteria.tarea_vencida('mensual', 1, '2026-11-30 23:59-03', '2026-12-31'), 1,
  'mensual hecha el 30/11 a las 23:59: venció el 30/12');
SET LOCAL timezone = 'UTC';

-- ---- Una sola regla: get_tareas_atrasadas() la usa y no repite lógica de frecuencia
SELECT is((SELECT prosrc LIKE '%pileteria.tarea_vencida(%' FROM pg_proc WHERE oid = 'pileteria.get_tareas_atrasadas()'::regprocedure), true,
  'get_tareas_atrasadas() usa pileteria.tarea_vencida');
SELECT is((SELECT prosrc ~ '(cada_x_|diaria|semanal|mensual|INTERVAL)' FROM pg_proc WHERE oid = 'pileteria.get_tareas_atrasadas()'::regprocedure), false,
  'get_tareas_atrasadas() no tiene lógica de frecuencia propia');

-- ---- Seguridad: puras, search_path vacío, solo del servidor
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'pileteria.tarea_vencida(text,integer,timestamptz,date)'::regprocedure), ARRAY['search_path=""'],
  'tarea_vencida: search_path vacío');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'pileteria.tarea_vence_el(text,integer,timestamptz)'::regprocedure), ARRAY['search_path=""'],
  'tarea_vence_el: search_path vacío');
SELECT is(has_function_privilege('service_role', 'pileteria.tarea_vencida(text,integer,timestamptz,date)', 'EXECUTE'), true, 'service_role ejecuta tarea_vencida');
SELECT is(has_function_privilege('authenticated', 'pileteria.tarea_vencida(text,integer,timestamptz,date)', 'EXECUTE'), false, 'authenticated no ejecuta tarea_vencida');
SELECT is(has_function_privilege('anon', 'pileteria.tarea_vencida(text,integer,timestamptz,date)', 'EXECUTE'), false, 'anon no ejecuta tarea_vencida');
SELECT is(has_function_privilege('authenticated', 'pileteria.tarea_vence_el(text,integer,timestamptz)', 'EXECUTE'), false, 'authenticated no ejecuta tarea_vence_el');
SELECT is(has_function_privilege('anon', 'pileteria.tarea_vence_el(text,integer,timestamptz)', 'EXECUTE'), false, 'anon no ejecuta tarea_vence_el');

SELECT * FROM finish();
ROLLBACK;
