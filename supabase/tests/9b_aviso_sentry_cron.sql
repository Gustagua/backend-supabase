-- pgTAP: aviso a Sentry cuando una corrida de cron queda en error (issue #57, seguimiento de #16).
-- pg_net no está en la base de pruebas: se simula net.http_post (captura url, headers y body) y net._http_response.
BEGIN;
SELECT plan(32);

CREATE SCHEMA net;
CREATE TABLE net.capturas (id serial PRIMARY KEY, url text, headers jsonb, body jsonb);
CREATE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                              headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE sql AS
$$ INSERT INTO net.capturas (url, headers, body) VALUES (url, headers, body) RETURNING id::bigint + 1000 $$;
CREATE TABLE net._http_response (id bigint, status_code integer, content_type text, headers jsonb,
                                 content text, timed_out boolean, error_msg text, created timestamptz DEFAULT now());

-- ----- Estructura y permisos -----
SELECT has_column('ops', 'cron_runs', 'aviso_sentry_at', 'ops.cron_runs guarda cuándo se avisó la corrida');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['ops.avisar_cron_errores()']) f
           WHERE has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')),
  0, 'ops.avisar_cron_errores no es ejecutable por la API');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'ops.avisar_cron_errores()'::regprocedure AND a.grantee = 0),
  0, 'PUBLIC no ejecuta ops.avisar_cron_errores');
SELECT is((SELECT prosecdef AND proconfig = ARRAY['search_path=""'] FROM pg_proc WHERE oid = 'ops.avisar_cron_errores()'::regprocedure),
  true, 'ops.avisar_cron_errores es SECURITY DEFINER con search_path vacío');

-- ----- Sin DSN: no se manda nada y el registro queda igual -----
DELETE FROM ops.cron_runs;
INSERT INTO ops.cron_runs (job, estado, request_id, started_at) VALUES ('check-overdue-tasks', 'encolado', 3001, now());
INSERT INTO net._http_response (id, status_code, content) VALUES (3001, 500, '{"success":false,"error":"boom"}');

SELECT is(ops.reconciliar_cron_runs(), 1, 'sin DSN la reconciliación sigue andando');
SELECT is((SELECT estado FROM ops.cron_runs WHERE request_id = 3001), 'error', 'sin DSN la corrida queda registrada en error');
SELECT is((SELECT count(*)::int FROM net.capturas), 0, 'sin DSN no se envía nada a Sentry');
SELECT is((SELECT aviso_sentry_at FROM ops.cron_runs WHERE request_id = 3001), NULL, 'sin DSN la corrida queda sin avisar');

-- DSN inválido: tampoco se envía y nada falla.
SELECT set_config('app.settings.sentry_dsn', 'esto-no-es-un-dsn', true);
SELECT is(ops.avisar_cron_errores(), 0, 'un DSN inválido no avisa ni falla');
SELECT is((SELECT count(*)::int FROM net.capturas), 0, 'un DSN inválido no envía nada');

-- ----- Con DSN: exactamente un envío por corrida en error -----
SELECT set_config('app.settings.sentry_dsn', 'https://clavepublica123@o1.ingest.sentry.io/4500', true);
SELECT set_config('app.settings.sentry_environment', 'staging', true);

SELECT is(ops.reconciliar_cron_runs(), 0, 'la reconciliación no cuenta el aviso');
SELECT is((SELECT count(*)::int FROM net.capturas), 1, 'una corrida en error genera exactamente un envío');
SELECT is((SELECT url FROM net.capturas), 'https://o1.ingest.sentry.io/api/4500/store/', 'va a la API de ingesta del proyecto del DSN');
SELECT is((SELECT headers->>'X-Sentry-Auth' FROM net.capturas),
  'Sentry sentry_version=7, sentry_client=gustagua-pg/1.0, sentry_key=clavepublica123', 'se autentica con la clave pública del DSN');
SELECT is((SELECT body->>'message' FROM net.capturas), 'Corrida de cron en error: check-overdue-tasks', 'el evento dice qué cron falló');
SELECT is((SELECT body->'tags'->>'cron' FROM net.capturas), 'check-overdue-tasks', 'tag con el nombre del cron');
SELECT is((SELECT body->>'environment' FROM net.capturas), 'staging', 'lleva el entorno');
SELECT is((SELECT body->>'level' FROM net.capturas), 'error', 'nivel error');
SELECT matches((SELECT body->'extra'->>'error' FROM net.capturas), '^HTTP 500: ', 'lleva el error de la corrida');
SELECT is((SELECT body->'extra'->>'status_code' FROM net.capturas), '500', 'lleva el estado HTTP');
SELECT ok((SELECT aviso_sentry_at FROM ops.cron_runs WHERE request_id = 3001) IS NOT NULL, 'la corrida queda marcada como avisada');
SELECT is((SELECT count(*)::int FROM ops.cron_runs WHERE error LIKE '%clavepublica123%'), 0, 'el DSN no queda en ops.cron_runs');

-- Una segunda y tercera reconciliación no repiten el aviso.
SELECT ops.reconciliar_cron_runs();
SELECT ops.avisar_cron_errores();
SELECT is((SELECT count(*)::int FROM net.capturas), 1, 'no se avisa dos veces la misma corrida');

-- ----- Qué NO se avisa -----
INSERT INTO ops.cron_runs (job, estado, finished_at, started_at) VALUES
  ('check-overdue-visits', 'ok', now(), now()),
  ('check-overdue-visits', 'encolado', NULL, now()),
  ('check-overdue-visits', 'error', now() - interval '2 days', now() - interval '2 days');
SELECT is(ops.avisar_cron_errores(), 0, 'no se avisan corridas ok, encoladas ni errores de hace más de 24 h');
SELECT is((SELECT count(*)::int FROM net.capturas), 1, 'no hubo envíos nuevos');

-- ----- Corrida en error registrada directo por el invocador, con un correo en el error -----
SELECT ops.registrar_cron_run('check-overdue-visits', 'error', 'falló para juan.perez@example.com al notificar');
SELECT is(ops.avisar_cron_errores(), 1, 'una corrida registrada ya en error también se avisa');
SELECT is((SELECT body->'extra'->>'error' FROM net.capturas ORDER BY id DESC LIMIT 1), 'falló para [email] al notificar',
  'el aviso no lleva correos');

-- ----- DSN con puerto, prefijo de ruta y http (Sentry propio) -----
SELECT set_config('app.settings.sentry_dsn', 'http://k9@sentry.local:9000/prefijo/7', true);
SELECT ops.registrar_cron_run('check-overdue-tasks', 'error', 'otra falla');
SELECT is(ops.avisar_cron_errores(), 1, 'avisa con un DSN de Sentry propio');
SELECT is((SELECT url FROM net.capturas ORDER BY id DESC LIMIT 1), 'http://sentry.local:9000/prefijo/api/7/store/',
  'arma la URL con host, puerto y prefijo del DSN');

-- ----- Si pg_net falla, el cron sigue y se reintenta -----
CREATE OR REPLACE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                                         headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'pg_net caído'; END $$;
SELECT ops.registrar_cron_run('check-overdue-tasks', 'error', 'falla con pg_net caído');
SELECT is(ops.avisar_cron_errores(), 0, 'si pg_net falla no se propaga el error');
SELECT lives_ok($$SELECT ops.reconciliar_cron_runs()$$, 'la reconciliación sigue andando si el aviso falla');
SELECT is((SELECT count(*)::int FROM ops.cron_runs WHERE estado = 'error' AND aviso_sentry_at IS NULL AND error = 'falla con pg_net caído'),
  1, 'la corrida sin avisar queda para reintentar');

SELECT * FROM finish();
ROLLBACK;
