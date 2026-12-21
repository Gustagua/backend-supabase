-- pgTAP: invocador del archivado del histórico de fotos (issue #27, R2-08).
-- La migración NO programa nada: el cron lo crea Cristian a mano (docs/archivado-historico.md). pg_net no está en la base de
-- pruebas: se simula net.http_post dentro de la transacción (se revierte al final).
BEGIN;
SELECT plan(19);

CREATE SCHEMA net;
CREATE TABLE net.capturas (id serial PRIMARY KEY, url text, headers jsonb, body jsonb, timeout_ms int);
CREATE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                              headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE sql AS
$$ INSERT INTO net.capturas (url, headers, body, timeout_ms) VALUES (url, headers, body, timeout_milliseconds) RETURNING id::bigint + 1000 $$;

-- ----- Estructura y permisos -----
SELECT has_function('notifications', 'invoke_archivar_fotos_historico', ARRAY['boolean'], 'existe el invocador');
SELECT is((SELECT prosecdef FROM pg_proc WHERE oid = 'notifications.invoke_archivar_fotos_historico(boolean)'::regprocedure), true,
  'el invocador es SECURITY DEFINER');
SELECT is((SELECT proconfig FROM pg_proc WHERE oid = 'notifications.invoke_archivar_fotos_historico(boolean)'::regprocedure),
  ARRAY['search_path=""'], 'con search_path vacío');
SELECT is(has_function_privilege('anon', 'notifications.invoke_archivar_fotos_historico(boolean)', 'EXECUTE'), false, 'anon no lo ejecuta');
SELECT is(has_function_privilege('authenticated', 'notifications.invoke_archivar_fotos_historico(boolean)', 'EXECUTE'), false, 'authenticated no lo ejecuta');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'notifications.invoke_archivar_fotos_historico(boolean)'::regprocedure AND a.grantee = 0),
  0, 'PUBLIC no lo ejecuta');
SELECT is(has_function_privilege('service_role', 'notifications.invoke_archivar_fotos_historico(boolean)', 'EXECUTE'), true, 'service_role sí');

-- ----- El cron NO está creado: llega a producción solo con la aprobación de Cristian -----
SELECT is((SELECT count(*)::int FROM cron.job WHERE jobname ILIKE '%archiv%' OR command ILIKE '%archivar_fotos_historico%'
                                                  OR command ILIKE '%archivar-fotos-historico%'),
  0, 'ningún cron del archivado está programado');

-- ----- Invocación -----
SELECT set_config('app.settings.supabase_url', 'http://backend.test', true);
SELECT set_config('app.settings.service_role_key', 'service-role-de-prueba', true);
SELECT set_config('app.settings.cron_secret', 'secreto-de-prueba', true);

SELECT notifications.invoke_archivar_fotos_historico();
SELECT is((SELECT body FROM net.capturas ORDER BY id DESC LIMIT 1), '{"dry_run": true}'::jsonb, 'sin argumento es dry_run');
SELECT is((SELECT url FROM net.capturas ORDER BY id DESC LIMIT 1), 'http://backend.test/functions/v1/archivar-fotos-historico',
  'llama a la Edge Function del archivado');
SELECT is((SELECT headers->>'Authorization' FROM net.capturas ORDER BY id DESC LIMIT 1), 'Bearer service-role-de-prueba',
  'con la service role');
SELECT is((SELECT headers->>'x-cron-secret' FROM net.capturas ORDER BY id DESC LIMIT 1), 'secreto-de-prueba', 'y el secreto de cron');
SELECT is((SELECT timeout_ms FROM net.capturas ORDER BY id DESC LIMIT 1), 150000, 'espera hasta 150 s (tope de la Edge Function)');
SELECT is((SELECT estado FROM ops.cron_runs WHERE job = 'archivar-fotos-historico' ORDER BY id DESC LIMIT 1), 'encolado',
  'registra la corrida encolada en ops.cron_runs');

SELECT notifications.invoke_archivar_fotos_historico(NULL);
SELECT is((SELECT body FROM net.capturas ORDER BY id DESC LIMIT 1), '{"dry_run": true}'::jsonb, 'NULL también es dry_run');

SELECT notifications.invoke_archivar_fotos_historico(false);
SELECT is((SELECT body FROM net.capturas ORDER BY id DESC LIMIT 1), '{"dry_run": false}'::jsonb, 'solo false archiva de verdad');

-- Omitida: sin service role no se invoca nada, pero la corrida fallida queda registrada.
SELECT set_config('app.settings.service_role_key', '', true);
SELECT is((SELECT count(*)::int FROM net.capturas), 3, 'tres invocaciones hasta acá');
SELECT notifications.invoke_archivar_fotos_historico(false);
SELECT is((SELECT count(*)::int FROM net.capturas), 3, 'sin service role no sale ningún pedido');
SELECT matches((SELECT error FROM ops.cron_runs WHERE job = 'archivar-fotos-historico' ORDER BY id DESC LIMIT 1), 'service_role_key',
  'y el error dice qué falta');

SELECT * FROM finish();
ROLLBACK;
