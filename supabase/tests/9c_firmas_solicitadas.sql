-- pgTAP: issue #21 (R2-03 / SEC-13). Límite de firmas de sign-upload v1 y v2 por solicitudes de firma:
-- pileteria.firmas_solicitadas y pileteria.firmas_solicitar (la ejecuta solo la Edge Function con la service_role).
-- Cuenta lo firmado aunque nunca se envíe un reporte (no mira reporte_imagenes), no deja pasar dos pedidos a la vez
-- de más y purga lo viejo.
BEGIN;
SELECT plan(22);

INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000009c1'), ('00000000-0000-0000-0000-0000000009d2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000009c1', 'P'), ('00000000-0000-0000-0000-0000000009d2', 'Q');
CREATE TEMP TABLE res (n INT PRIMARY KEY, r JSONB);
GRANT ALL ON res TO authenticated;

-- ---- La tabla y sus privilegios
SELECT has_table('pileteria', 'firmas_solicitadas', 'existe pileteria.firmas_solicitadas');
SELECT is((SELECT relrowsecurity FROM pg_class WHERE oid = 'pileteria.firmas_solicitadas'::regclass), true, 'con RLS activa');
SELECT is((SELECT count(*)::int FROM pg_policies WHERE schemaname = 'pileteria' AND tablename = 'firmas_solicitadas'), 1,
  'con una política explícita (SELECT propias)');
SELECT is(has_table_privilege('authenticated', 'pileteria.firmas_solicitadas', 'INSERT')
       OR has_table_privilege('authenticated', 'pileteria.firmas_solicitadas', 'UPDATE')
       OR has_table_privilege('authenticated', 'pileteria.firmas_solicitadas', 'DELETE'), false, 'authenticated no escribe directo');
SELECT is(has_table_privilege('anon', 'pileteria.firmas_solicitadas', 'SELECT'), false, 'anon no lee');

-- ---- La función: SECURITY DEFINER, search_path vacío y solo service_role
SELECT is((SELECT prosecdef AND proconfig = ARRAY['search_path=""']
           FROM pg_proc WHERE oid = 'pileteria.firmas_solicitar(uuid,int,int,interval)'::regprocedure),
  true, 'firmas_solicitar es SECURITY DEFINER con search_path vacío');
SELECT is(has_function_privilege('anon', 'pileteria.firmas_solicitar(uuid,int,int,interval)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'pileteria.firmas_solicitar(uuid,int,int,interval)', 'EXECUTE'),
  false, 'anon y authenticated no ejecutan firmas_solicitar');
SELECT is(has_function_privilege('service_role', 'pileteria.firmas_solicitar(uuid,int,int,interval)', 'EXECUTE'),
  true, 'service_role sí');

-- ---- Cuenta pedidos y archivos; no mira reporte_imagenes
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 2, 5)->>'resultado', 'ok', 'un pedido de 2 archivos dentro del límite: ok');
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 3, 5)->>'resultado', 'ok', 'otro de 3: justo llega al límite (5)');
SELECT is((SELECT sum(cantidad)::int FROM pileteria.firmas_solicitadas WHERE piletero_id = '00000000-0000-0000-0000-0000000009c1'),
  5, 'quedaron registrados los 5 archivos, sin que exista ningún reporte');
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 1, 5)->>'resultado', 'limite', 'un archivo más pasa del límite');
SELECT is((SELECT sum(cantidad)::int FROM pileteria.firmas_solicitadas WHERE piletero_id = '00000000-0000-0000-0000-0000000009c1'),
  5, 'un pedido rechazado no se registra');
SELECT ok((pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 1, 5)->>'retry_after')::int BETWEEN 1 AND 3600,
  'dice en cuántos segundos reintentar (entre 1 y 3600)');

-- ---- Un pedido que por sí solo pasa del límite no se reintenta
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009d2', 6, 5)->>'resultado', 'excede', 'un pedido mayor que el límite: excede');
SELECT is((SELECT count(*)::int FROM pileteria.firmas_solicitadas WHERE piletero_id = '00000000-0000-0000-0000-0000000009d2'),
  0, 'y no se registra');

-- ---- Cada piletero tiene su propio cupo
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009d2', 5, 5)->>'resultado', 'ok', 'otro usuario no se ve afectado por el cupo del primero');

-- ---- La ventana: lo viejo deja de contar
UPDATE pileteria.firmas_solicitadas SET creada_en = now() - interval '61 minutes' WHERE piletero_id = '00000000-0000-0000-0000-0000000009c1';
SELECT is(pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 5, 5)->>'resultado', 'ok', 'pasada la hora el cupo vuelve');

-- ---- Se purga lo de más de un día del mismo piletero
INSERT INTO pileteria.firmas_solicitadas (piletero_id, cantidad, creada_en)
  VALUES ('00000000-0000-0000-0000-0000000009c1', 1, now() - interval '3 days');
SELECT pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 1, 50);
SELECT is((SELECT count(*)::int FROM pileteria.firmas_solicitadas WHERE piletero_id = '00000000-0000-0000-0000-0000000009c1' AND creada_en < now() - interval '1 day'),
  0, 'las solicitudes de más de un día se purgan');

-- ---- Argumentos inválidos: falla (el límite no se salta con un 0 ni un null)
SELECT throws_ok($$SELECT pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 0, 5)$$, '22023', NULL, 'cantidad 0: error');
SELECT throws_ok($$SELECT pileteria.firmas_solicitar('00000000-0000-0000-0000-0000000009c1', 1, NULL)$$, '22023', NULL, 'límite null: error');

-- ---- El piletero solo ve las suyas (RLS)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009d2', true);
SELECT is((SELECT count(*)::int FROM pileteria.firmas_solicitadas), 1, 'el piletero Q solo ve sus solicitudes');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
