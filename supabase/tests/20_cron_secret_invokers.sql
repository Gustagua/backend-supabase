-- pgTAP: los invocadores de las Edge Functions server-only mandan x-cron-secret desde Vault (G-03).
-- pg_net no está en la base de pruebas: se simula net.http_post dentro de la transacción (se revierte al final).
BEGIN;
SELECT plan(23);

CREATE SCHEMA net;
CREATE TABLE net.capturas (id serial PRIMARY KEY, url text, headers jsonb, body jsonb);
CREATE FUNCTION net.http_post(url text, body jsonb DEFAULT '{}', params jsonb DEFAULT '{}',
                              headers jsonb DEFAULT '{}', timeout_milliseconds int DEFAULT 5000)
RETURNS bigint LANGUAGE sql AS
$$ INSERT INTO net.capturas (url, headers, body) VALUES (url, headers, body) RETURNING id::bigint $$;

-- server_secret devuelve secretos descifrados: nadie de la API lo puede ejecutar.
SELECT is(has_function_privilege('anon', 'notifications.server_secret(text, text)', 'EXECUTE'), false,
  'anon no puede ejecutar server_secret');
SELECT is(has_function_privilege('authenticated', 'notifications.server_secret(text, text)', 'EXECUTE'), false,
  'authenticated no puede ejecutar server_secret');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'notifications.server_secret(text, text)'::regprocedure AND a.grantee = 0),
  0, 'PUBLIC no puede ejecutar server_secret');

-- Los invocadores mandan la service role y el secreto de cron: la API no los puede ejecutar.
SELECT is(has_function_privilege(r, f, 'EXECUTE'), false, format('%s no puede ejecutar %s', r, f))
FROM unnest(ARRAY['notifications.invoke_check_overdue_tasks()', 'notifications.invoke_check_overdue_visits()',
                  'notifications.notify_ingreso_supervisors()']) AS f,
     unnest(ARRAY['anon', 'authenticated']) AS r;
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = f::regprocedure AND a.grantee = 0),
  0, format('PUBLIC no puede ejecutar %s', f))
FROM unnest(ARRAY['notifications.invoke_check_overdue_tasks()', 'notifications.invoke_check_overdue_visits()',
                  'notifications.notify_ingreso_supervisors()']) AS f;

-- Config de servidor por GUC (como en local): URL y service role.
SELECT set_config('app.settings.supabase_url', 'http://backend.test', true);
SELECT set_config('app.settings.service_role_key', 'service-role-de-prueba', true);

-- Sin cron_secret: sigue funcionando con la service role sola (compatibilidad).
SELECT notifications.invoke_check_overdue_tasks();
SELECT is((SELECT headers FROM net.capturas ORDER BY id DESC LIMIT 1),
  '{"Authorization": "Bearer service-role-de-prueba", "Content-Type": "application/json"}'::jsonb,
  'check-overdue-tasks sin cron_secret manda solo la service role');
SELECT is((SELECT url FROM net.capturas ORDER BY id DESC LIMIT 1),
  'http://backend.test/functions/v1/check-overdue-tasks', 'URL de check-overdue-tasks');

-- Con cron_secret en Vault: los tres invocadores lo mandan.
SELECT vault.create_secret('secreto-de-cron-de-prueba', 'cron_secret');

SELECT notifications.invoke_check_overdue_tasks();
SELECT is((SELECT headers->>'x-cron-secret' FROM net.capturas ORDER BY id DESC LIMIT 1),
  'secreto-de-cron-de-prueba', 'check-overdue-tasks manda x-cron-secret leído de Vault');
SELECT is((SELECT headers->>'Authorization' FROM net.capturas ORDER BY id DESC LIMIT 1),
  'Bearer service-role-de-prueba', 'check-overdue-tasks sigue mandando la service role');

SELECT notifications.invoke_check_overdue_visits();
SELECT is((SELECT headers->>'x-cron-secret' FROM net.capturas ORDER BY id DESC LIMIT 1),
  'secreto-de-cron-de-prueba', 'check-overdue-visits manda x-cron-secret leído de Vault');
SELECT is((SELECT url FROM net.capturas ORDER BY id DESC LIMIT 1),
  'http://backend.test/functions/v1/check-overdue-visits', 'URL de check-overdue-visits');

-- Trigger de ingresos (fixtures; la transacción se revierte).
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000000d4');
INSERT INTO worker.profiles (id, nombre, apellido, telefono)
  VALUES ('00000000-0000-0000-0000-0000000000d4', 'Pi', 'Letero', '444444');
INSERT INTO clients.cuentas (id, nombre) VALUES ('00000000-0000-0000-0000-0000000000e5', 'Hotel Prueba');
INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
  VALUES ('00000000-0000-0000-0000-0000000000f6', '00000000-0000-0000-0000-0000000000d4',
          '00000000-0000-0000-0000-0000000000e5', 'entrada');
SELECT is((SELECT headers->>'x-cron-secret' FROM net.capturas WHERE url LIKE '%notify-ingreso' ORDER BY id DESC LIMIT 1),
  'secreto-de-cron-de-prueba', 'el trigger de ingresos manda x-cron-secret leído de Vault');
SELECT is((SELECT headers->>'Authorization' FROM net.capturas WHERE url LIKE '%notify-ingreso' ORDER BY id DESC LIMIT 1),
  'Bearer service-role-de-prueba', 'el trigger de ingresos sigue mandando la service role');
SELECT is((SELECT body->>'piletero_nombre' FROM net.capturas WHERE url LIKE '%notify-ingreso' ORDER BY id DESC LIMIT 1),
  'Pi Letero', 'el trigger de ingresos manda el payload de siempre');

-- El GUC pisa a Vault (desarrollo local).
SELECT set_config('app.settings.cron_secret', 'secreto-local', true);
SELECT notifications.invoke_check_overdue_visits();
SELECT is((SELECT headers->>'x-cron-secret' FROM net.capturas ORDER BY id DESC LIMIT 1),
  'secreto-local', 'app.settings.cron_secret tiene prioridad sobre Vault');

-- Sin service role no se invoca nada (como antes).
SELECT set_config('app.settings.service_role_key', '', true);
DELETE FROM net.capturas;
SELECT notifications.invoke_check_overdue_visits();
SELECT is((SELECT count(*)::int FROM net.capturas), 0, 'sin service_role_key en GUC ni Vault, check-overdue-visits no invoca');

SELECT * FROM finish();
ROLLBACK;
