-- pgTAP: issue #37 (SYNC-09, D-21 y D-19 parcial; test T-19, parte del servidor).
-- add_product_to_report suma una sola vez por p_client_local_id (reporte revisado o sin revisar)
-- y ultima_ejecucion de la tarea solo avanza.
BEGIN;
SELECT plan(22);

-- ---- Fixtures: piletero P (dueño), piletero Q (otro), supervisor S (revisor)
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000095a1'), ('00000000-0000-0000-0000-0000000095b2'), ('00000000-0000-0000-0000-0000000095c3');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000095a1', 'P'), ('00000000-0000-0000-0000-0000000095b2', 'Q'), ('00000000-0000-0000-0000-0000000095c3', 'S');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000095a1', 'piletero'), ('00000000-0000-0000-0000-0000000095b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000095c3', 'supervisor_pileteria')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-000000000951', 'Cuenta 95');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000095a1', '10000000-0000-0000-0000-000000000951'),
  ('00000000-0000-0000-0000-0000000095b2', '10000000-0000-0000-0000-000000000951');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9951, '10000000-0000-0000-0000-000000000951', 'Pisc 95');
INSERT INTO stock.categorias (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9951, 'Cat 95');
INSERT INTO stock.items (id, categoria_id, nombre) OVERRIDING SYSTEM VALUE VALUES (9951, 9951, 'Cloro 95');
-- Dos reportes de P: R1 sin revisar, R2 ya revisado por S.
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, client_local_id, estado, realizado_en, revisor_id, revisado_en)
  OVERRIDING SYSTEM VALUE VALUES
  (9951, 9951, '00000000-0000-0000-0000-0000000095a1', 'rep-95-1', 'bueno', now() - interval '1 hour', NULL, NULL),
  (9952, 9951, '00000000-0000-0000-0000-0000000095a1', 'rep-95-2', 'bueno', now() - interval '1 hour',
   '00000000-0000-0000-0000-0000000095c3', now());

-- ---- D-21: reporte sin revisar
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000095a1', true);
CREATE TEMP TABLE res (n INT, r JSONB);
GRANT ALL ON res TO authenticated;
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 1, pileteria.add_product_to_report(9951, 9951, 2, 'Cloro 95', 'M', now(), 'op-95-1');
INSERT INTO res SELECT 2, pileteria.add_product_to_report(9951, 9951, 2, 'Cloro 95', 'M', now(), 'op-95-1');
INSERT INTO res SELECT 3, pileteria.add_product_to_report(9951, 9951, 2, 'Cloro 95', 'M', now(), 'op-95-1');
RESET ROLE;
SELECT is((SELECT (r->>'success')::boolean FROM res WHERE n = 1), true, 'la primera llamada sobre un reporte sin revisar tiene éxito');
SELECT is((SELECT (r->>'idempotent')::boolean FROM res WHERE n = 1), false, 'la primera llamada no es idempotente');
SELECT is((SELECT (r->>'idempotent')::boolean FROM res WHERE n = 2), true, 'el reintento se marca idempotente');
SELECT is((SELECT (r->>'success')::boolean FROM res WHERE n = 3), true, 'el segundo reintento también responde success');
SELECT is((SELECT cantidad_usada FROM pileteria.reporte_items WHERE reporte_id = 9951 AND item_id = 9951), 2::numeric,
  'sin revisar: tres llamadas con el mismo p_client_local_id suman una sola vez');
SELECT is((SELECT r->>'reporte_id' FROM res WHERE n = 2), '9951', 'el reintento devuelve el resultado original');

-- ---- Otro id sí suma
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000095a1', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.add_product_to_report(9951, 9951, 1, 'Cloro 95', 'M', now(), 'op-95-2'))->>'idempotent', 'false',
  'otro p_client_local_id es otra operación');
RESET ROLE;
SELECT is((SELECT cantidad_usada FROM pileteria.reporte_items WHERE reporte_id = 9951 AND item_id = 9951), 3::numeric,
  'otro p_client_local_id suma una vez más');

-- ---- D-21: reporte revisado (limpia la revisión una vez y no suma en el reintento)
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 4, pileteria.add_product_to_report(9952, 9951, 5, 'Cloro 95', 'M', now(), 'op-95-3');
INSERT INTO res SELECT 5, pileteria.add_product_to_report(9952, 9951, 5, 'Cloro 95', 'M', now(), 'op-95-3');
RESET ROLE;
SELECT is((SELECT (r->>'revision_cleared')::boolean FROM res WHERE n = 4), true, 'revisado: la primera llamada limpia la revisión');
SELECT is((SELECT (r->>'idempotent')::boolean FROM res WHERE n = 5), true, 'revisado: el reintento es idempotente');
SELECT is((SELECT cantidad_usada FROM pileteria.reporte_items WHERE reporte_id = 9952 AND item_id = 9951), 5::numeric,
  'revisado: dos llamadas con el mismo p_client_local_id suman una sola vez');
SELECT is((SELECT revisor_id FROM pileteria.reportes WHERE id = 9952), NULL, 'revisado: la revisión quedó limpia');

-- ---- La idempotencia sobrevive a que el reporte ya no se pueda editar (respuesta perdida pasadas las 24 h)
UPDATE pileteria.reportes SET realizado_en = now() - interval '30 hours' WHERE id = 9951;
SET LOCAL ROLE authenticated;
SELECT is((pileteria.add_product_to_report(9951, 9951, 2, 'Cloro 95', 'M', now(), 'op-95-1'))->>'idempotent', 'true',
  'un reintento pasadas las 24 h termina en «ya estaba», no en EXPIRED');
SELECT is((pileteria.add_product_to_report(9951, 9951, 2, 'Cloro 95', 'M', now(), 'op-95-nuevo'))->>'error', 'EXPIRED',
  'una operación nueva pasadas las 24 h sigue siendo EXPIRED');
RESET ROLE;

-- ---- La clave es por piletero: el mismo id de otro piletero no lo pisa ni lo lee
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000095b2', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.add_product_to_report(9952, 9951, 1, 'Cloro 95', 'M', now(), 'op-95-3'))->>'error', 'NOT_OWNER',
  'otro piletero con el mismo id no hereda el resultado ajeno: el reporte no es suyo');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_item_ops), 0, 'RLS: un piletero no ve las operaciones de otro');
SELECT throws_ok($$INSERT INTO pileteria.reporte_item_ops (piletero_id, client_local_id, reporte_id, item_id, resultado)
  VALUES ('00000000-0000-0000-0000-0000000095b2', 'x', 9952, 9951, '{}'::jsonb)$$, '42501', NULL,
  'authenticated no escribe directo en reporte_item_ops');
RESET ROLE;

-- ---- Un fallo no deja la operación registrada (se puede reintentar tras corregir)
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000095a1', true);
SET LOCAL ROLE authenticated;
SELECT is((pileteria.add_product_to_report(9952, -1, 1, 'x', 'y', now(), 'op-95-fk'))->>'error', 'INVALID_ITEM',
  'un item inexistente responde INVALID_ITEM');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reporte_item_ops WHERE client_local_id = 'op-95-fk'), 0,
  'un fallo no deja la operación registrada');

-- ---- D-19: ultima_ejecucion solo avanza
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9951, 'Tarea 95');
INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (9951, 9951);
-- Reporte nuevo (hoy) con la tarea, y después uno más viejo que llega tarde.
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, client_local_id, estado, realizado_en) OVERRIDING SYSTEM VALUE VALUES
  (9953, 9951, '00000000-0000-0000-0000-0000000095a1', 'rep-95-3', 'bueno', '2026-12-10 12:00:00+00'),
  (9954, 9951, '00000000-0000-0000-0000-0000000095a1', 'rep-95-4', 'bueno', '2026-12-05 12:00:00+00'),
  (9955, 9951, '00000000-0000-0000-0000-0000000095a1', 'rep-95-5', 'bueno', '2026-12-15 12:00:00+00');
INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id) VALUES (9953, 9951);
SELECT is((SELECT ultima_ejecucion FROM pileteria.tareas_piscina WHERE tarea_id = 9951 AND piscina_id = 9951),
  '2026-12-10 12:00:00+00'::timestamptz, 'la primera tarea fija ultima_ejecucion');
INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id) VALUES (9954, 9951);
SELECT is((SELECT ultima_ejecucion FROM pileteria.tareas_piscina WHERE tarea_id = 9951 AND piscina_id = 9951),
  '2026-12-10 12:00:00+00'::timestamptz, 'un reporte con fecha anterior no hace retroceder ultima_ejecucion');
INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id) VALUES (9955, 9951);
SELECT is((SELECT ultima_ejecucion FROM pileteria.tareas_piscina WHERE tarea_id = 9951 AND piscina_id = 9951),
  '2026-12-15 12:00:00+00'::timestamptz, 'un reporte más nuevo sí la avanza');

SELECT * FROM finish();
ROLLBACK;
