-- pgTAP: get_cuenta_ingresos_stats promedia las horas en hora de Argentina (issue #106).
-- Los instantes son fijos y en UTC; Argentina es UTC-3 todo el año.
BEGIN;
SELECT plan(5);

INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000000a1');
INSERT INTO worker.profiles (id, nombre) VALUES ('00000000-0000-0000-0000-0000000000a1', 'Admin');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT '00000000-0000-0000-0000-0000000000a1', id FROM worker.roles WHERE codigo = 'admin';
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Cuenta A'),
  ('10000000-0000-0000-0000-00000000000b', 'Cuenta B'),
  ('10000000-0000-0000-0000-00000000000c', 'Cuenta C');
INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, "timestamp")
SELECT ('20000000-0000-0000-0000-00000000000' || v.visita)::uuid, '00000000-0000-0000-0000-0000000000a1',
       ('10000000-0000-0000-0000-00000000000' || v.cuenta)::uuid, v.tipo, v.momento::timestamptz
  FROM (VALUES
    -- A: entradas 09:00 y 10:00, salidas 11:00 y 12:30 (hora de Argentina).
    ('1', 'a', 'entrada', '2026-03-10 12:00+00'), ('1', 'a', 'salida', '2026-03-10 14:00+00'),
    ('2', 'a', 'entrada', '2026-03-11 13:00+00'), ('2', 'a', 'salida', '2026-03-11 15:30+00'),
    -- B: de noche, ya es el día siguiente en UTC: 22:30 a 23:30 en Argentina.
    ('3', 'b', 'entrada', '2026-03-12 01:30+00'), ('3', 'b', 'salida', '2026-03-12 02:30+00'),
    -- C: entrada sin salida, 08:15 en Argentina.
    ('4', 'c', 'entrada', '2026-03-10 11:15+00')
  ) AS v(visita, cuenta, tipo, momento);

-- El resultado no depende de la zona de la sesión.
SET LOCAL timezone = 'Asia/Tokyo';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);

SELECT results_eq(
  $$SELECT promedio_hora_entrada, promedio_hora_salida, promedio_duracion_minutos
      FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', '2026-03-01+00', '2026-03-31+00')$$,
  $$VALUES ('09:30'::text, '11:45'::text, 135)$$,
  'los promedios de entrada y salida están en hora de Argentina');
SELECT results_eq(
  $$SELECT promedio_hora_entrada, promedio_hora_salida
      FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000b', '2026-03-01+00', '2026-03-31+00')$$,
  $$VALUES ('22:30'::text, '23:30'::text)$$,
  'una visita de noche (día siguiente en UTC) mantiene la hora de Argentina');
SELECT results_eq(
  $$SELECT total_visitas, visitas_completas, promedio_hora_entrada, promedio_hora_salida
      FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000c', '2026-03-01+00', '2026-03-31+00')$$,
  $$VALUES (1::bigint, 0::bigint, '08:15'::text, NULL::text)$$,
  'sin salidas, el promedio de salida queda vacío');
SELECT results_eq(
  $$SELECT total_visitas, promedio_hora_entrada, promedio_hora_salida
      FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', '2025-01-01+00', '2025-01-31+00')$$,
  $$VALUES (0::bigint, NULL::text, NULL::text)$$,
  'un período sin visitas no devuelve promedios');
SELECT results_eq(
  $$SELECT promedio_hora_entrada, promedio_hora_salida
      FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', '2026-03-01+00', '2026-03-31+00')$$,
  $$SELECT promedio_hora_entrada, promedio_hora_salida
      FROM pileteria.get_ingresos_summary('2026-03-01+00', '2026-03-31+00', NULL, '10000000-0000-0000-0000-00000000000a')$$,
  'coincide con get_ingresos_summary');

SELECT * FROM finish();
ROLLBACK;
