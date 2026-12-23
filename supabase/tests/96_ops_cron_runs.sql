-- pgTAP: registro de corridas de cron en ops.cron_runs (issue #16, G-19).
-- pg_net no está en la base de pruebas: se simula net.http_post y net._http_response dentro de la transacción.
BEGIN;
SELECT plan(34);

CREATE SCHEMA net;
CREATE TABLE net.capturas (id serial PRIMARY KEY, url text);
CREATE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                              headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE sql AS
$$ INSERT INTO net.capturas (url) VALUES (url) RETURNING id::bigint + 1000 $$;
-- Forma de la tabla de respuestas de pg_net.
CREATE TABLE net._http_response (id bigint, status_code integer, content_type text, headers jsonb,
                                 content text, timed_out boolean, error_msg text, created timestamptz DEFAULT now());

-- ----- Estructura y permisos -----
SELECT has_schema('ops', 'existe el schema ops');
SELECT has_table('ops', 'cron_runs', 'existe ops.cron_runs');
SELECT is((SELECT relrowsecurity FROM pg_class WHERE oid = 'ops.cron_runs'::regclass), true, 'ops.cron_runs tiene RLS');
SELECT is((SELECT count(*)::int FROM pg_policy WHERE polrelid = 'ops.cron_runs'::regclass AND polpermissive), 1, 'ops.cron_runs tiene una política (solo lectura)');
SELECT is_empty(
  $$SELECT p FROM unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p
    WHERE has_table_privilege('authenticated', 'ops.cron_runs', p) OR has_table_privilege('anon', 'ops.cron_runs', p)$$,
  'ni anon ni authenticated escriben en ops.cron_runs');
SELECT is(has_table_privilege('anon', 'ops.cron_runs', 'SELECT'), false, 'anon no lee ops.cron_runs');
SELECT is(has_schema_privilege('anon', 'ops', 'USAGE'), false, 'anon no tiene USAGE sobre ops');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['ops.registrar_cron_run(text,text,text,bigint)', 'ops.reconciliar_cron_runs()']) f
           WHERE has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')),
  0, 'las funciones de ops no son ejecutables por la API');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid IN ('ops.registrar_cron_run(text,text,text,bigint)'::regprocedure, 'ops.reconciliar_cron_runs()'::regprocedure)
             AND a.grantee = 0),
  0, 'PUBLIC no ejecuta las funciones de ops');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'ops' AND p.prosecdef AND p.proconfig = ARRAY['search_path=""']),
  3, 'las tres funciones de ops son SECURITY DEFINER con search_path vacío');
SELECT is((SELECT count(*)::int FROM cron.job WHERE jobname = 'ops-reconciliar-cron-runs'), 1,
  'pg_cron reconcilia las corridas');

-- ----- Los invocadores registran -----
SELECT set_config('app.settings.supabase_url', 'http://backend.test', true);
SELECT set_config('app.settings.service_role_key', 'service-role-de-prueba', true);

SELECT notifications.invoke_check_overdue_tasks();
SELECT is((SELECT estado FROM ops.cron_runs WHERE job = 'check-overdue-tasks' ORDER BY id DESC LIMIT 1), 'encolado',
  'check-overdue-tasks queda encolado');
SELECT ok((SELECT request_id FROM ops.cron_runs WHERE job = 'check-overdue-tasks' ORDER BY id DESC LIMIT 1) > 1000,
  'check-overdue-tasks guarda el id del pedido de pg_net');

SELECT notifications.invoke_check_overdue_visits();
SELECT is((SELECT estado FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), 'encolado',
  'check-overdue-visits queda encolado');

-- Omitida: sin service role no se invoca nada, pero el cron fallido queda registrado.
SELECT set_config('app.settings.service_role_key', '', true);
SELECT notifications.invoke_check_overdue_visits();
SELECT is((SELECT estado FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), 'error',
  'check-overdue-visits sin service role queda en error');
SELECT matches((SELECT error FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), 'service_role_key',
  'el error dice qué falta');
SELECT is((SELECT request_id FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), NULL,
  'una corrida omitida no tiene pedido');

-- Omitida: sin URL.
SELECT set_config('app.settings.service_role_key', 'service-role-de-prueba', true);
SELECT set_config('app.settings.supabase_url', '', true);
SELECT notifications.invoke_check_overdue_visits();
SELECT matches((SELECT error FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), 'URL del backend',
  'check-overdue-visits sin URL queda en error y lo dice');
SELECT set_config('app.settings.supabase_url', 'http://backend.test', true);

-- Excepción al llamar a pg_net: antes un WARNING perdido, ahora una fila.
CREATE OR REPLACE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                                         headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'pg_net caído'; END $$;
SELECT notifications.invoke_check_overdue_tasks();
SELECT is((SELECT estado FROM ops.cron_runs WHERE job = 'check-overdue-tasks' ORDER BY id DESC LIMIT 1), 'error',
  'una excepción de pg_net deja la corrida en error (check-overdue-tasks)');
SELECT matches((SELECT error FROM ops.cron_runs WHERE job = 'check-overdue-tasks' ORDER BY id DESC LIMIT 1), 'pg_net caído',
  'la fila trae el mensaje de la excepción');
SELECT notifications.invoke_check_overdue_visits();
SELECT matches((SELECT error FROM ops.cron_runs WHERE job = 'check-overdue-visits' ORDER BY id DESC LIMIT 1), 'pg_net caído',
  'idem en check-overdue-visits');

-- ----- Reconciliación con la respuesta de pg_net -----
DELETE FROM ops.cron_runs;
INSERT INTO ops.cron_runs (job, estado, request_id, started_at) VALUES
  ('check-overdue-tasks', 'encolado', 2001, now()),                         -- 200
  ('check-overdue-tasks', 'encolado', 2002, now()),                         -- 500
  ('check-overdue-visits', 'encolado', 2003, now()),                        -- 207
  ('check-overdue-visits', 'encolado', 2004, now()),                        -- timeout
  ('check-overdue-visits', 'encolado', 2005, now()),                        -- sin respuesta y reciente: sigue encolado
  ('check-overdue-visits', 'encolado', 2006, now() - interval '2 hours');   -- sin respuesta y vencida
INSERT INTO net._http_response (id, status_code, content, timed_out, error_msg) VALUES
  (2001, 200, '{"success":true}', false, NULL),
  (2002, 500, '{"success":false,"error":"boom"}', false, NULL),
  (2003, 207, '{"success":false,"errors":["x"]}', false, NULL),
  (2004, NULL, NULL, true, 'Timeout of 5000 ms reached');

SELECT is(ops.reconciliar_cron_runs(), 5, 'reconcilia 5 corridas (4 con respuesta y 1 vencida)');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 2001), 'ok', '200 -> ok');
SELECT is((SELECT status_code FROM ops.cron_runs WHERE request_id = 2001), 200, 'guarda el código de estado');
SELECT is((SELECT error FROM ops.cron_runs WHERE request_id = 2001), NULL, 'una corrida ok no tiene error');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 2002), 'error', '500 -> error');
SELECT matches((SELECT error FROM ops.cron_runs WHERE request_id = 2002), '^HTTP 500: ', 'el error lleva el código y el cuerpo');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 2003), 'error', '207 (parcial) -> error');
SELECT is((SELECT estado || ' / ' || error FROM ops.cron_runs WHERE request_id = 2004), 'error / timeout de pg_net', 'timeout -> error');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 2005), 'encolado', 'sin respuesta y reciente: sigue encolado');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 2006), 'error', 'sin respuesta tras 1 hora: error');
SELECT is(ops.reconciliar_cron_runs(), 0, 'la reconciliación es idempotente');

-- ----- RLS: solo admin lee -----
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'Sup');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'),
    ('00000000-0000-0000-0000-0000000000b2', 'supervisor_pileteria')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;

CREATE TEMP TABLE res (quien text, n int);
GRANT ALL ON res TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true);
INSERT INTO res SELECT 'admin', count(*)::int FROM ops.cron_runs;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true);
INSERT INTO res SELECT 'supervisor', count(*)::int FROM ops.cron_runs;
RESET ROLE;
SELECT is((SELECT n FROM res WHERE quien = 'admin'), 6, 'admin ve las corridas');
SELECT is((SELECT n FROM res WHERE quien = 'supervisor'), 0, 'un supervisor no ve ninguna');

SELECT * FROM finish();
ROLLBACK;
