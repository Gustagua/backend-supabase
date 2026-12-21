-- pgTAP: invocador del archivado del histórico de fotos (issue #27, R2-08).
-- La migración NO programa nada: el cron lo crea Cristian a mano (docs/archivado-historico.md). pg_net no está en la base de
-- pruebas: se simula net.http_post dentro de la transacción (se revierte al final).
BEGIN;
SELECT plan(35);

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


-- ----- Lo que lee el job: pileteria.historico_fotos_a_archivar y pileteria.historico_filas_con_objeto -----
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['pileteria.historico_fotos_a_archivar(integer,timestamptz)', 'pileteria.historico_filas_con_objeto(text)']) f
           WHERE has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')),
  0, 'la API no ejecuta las funciones de lectura del job');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['pileteria.historico_fotos_a_archivar(integer,timestamptz)', 'pileteria.historico_filas_con_objeto(text)']) f
           WHERE has_function_privilege('service_role', f, 'EXECUTE')), 2, 'service_role sí');
SELECT is((SELECT count(*)::int FROM pg_proc p
           WHERE p.oid IN ('pileteria.historico_fotos_a_archivar(integer,timestamptz)'::regprocedure, 'pileteria.historico_filas_con_objeto(text)'::regprocedure)
             AND p.prosecdef AND p.proconfig = ARRAY['search_path=""']),
  2, 'son SECURITY DEFINER con search_path vacío');

-- Datos: dos piscinas con dos semanas completas de más de 90 días cada una (hoy simulado: 2027-06-30).
INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000000a9');
INSERT INTO worker.profiles (id, nombre) VALUES ('00000000-0000-0000-0000-0000000000a9', 'PileteroArchivo');
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-0000000000a9', 'Cuenta Archivo');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE
  SELECT n, '10000000-0000-0000-0000-0000000000a9', 'Pisc ' || n FROM generate_series(9801, 9802) n;
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado, realizado_en, created_at) OVERRIDING SYSTEM VALUE
SELECT v.id, v.piscina, '00000000-0000-0000-0000-0000000000a9', 'bueno'::pileteria.estado_piscina, v.realizado, v.realizado + interval '1 hour'
FROM (VALUES (8801, 9801, '2027-03-23 10:00-03'::timestamptz), (8802, 9801, '2027-03-25 10:00-03'),
             (8811, 9802, '2027-03-23 10:00-03'), (8812, 9802, '2027-03-25 10:00-03')) AS v(id, piscina, realizado);
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, clave) OVERRIDING SYSTEM VALUE VALUES
  (7801, 8801, 'https://cdn.test/reportes/u1/a b.jpg', NULL),
  (7802, 8802, 'https://cdn.test/reportes/u1/b.jpg', NULL),
  (7811, 8811, 'https://cdn.test/reportes/u2/c.jpg', 'reportes/u2/c.jpg'),
  (7812, 8812, 'https://cdn.test/reportes/u2/d.jpg', 'reportes/u2/d.jpg');

SELECT is((SELECT array_agg(imagen_id ORDER BY imagen_id) FROM pileteria.historico_fotos_a_archivar(100, '2027-06-30 15:00+00')), ARRAY[7801::bigint, 7811],
  'historico_fotos_a_archivar devuelve solo las filas archivar del plan (la más vieja de cada semana)');
SELECT is((SELECT array_agg(DISTINCT accion) FROM pileteria.historico_fotos_a_archivar(100, '2027-06-30 15:00+00')), ARRAY['archivar'], 'nunca una fila conservar');
SELECT is((SELECT count(*)::int FROM pileteria.historico_fotos_a_archivar(1, '2027-06-30 15:00+00')), 1, 'respeta el límite');
SELECT is((SELECT count(*)::int FROM pileteria.historico_fotos_a_archivar(NULL, '2027-06-30 15:00+00')), 2, 'sin límite usa el tope por defecto');

-- Una semana omitida entera (la conservada no está en R2) deja de salir.
INSERT INTO pileteria.foto_historico_log (imagen_id, accion, resultado, detalle)
  VALUES (7802, 'verificar_conservada', 'omitida', '{"piscina_id": 9801, "semana": "2027-03-22", "motivo": "conservada_ausente_en_r2"}');
SELECT is((SELECT array_agg(imagen_id) FROM pileteria.historico_fotos_a_archivar(100, '2027-06-30 15:00+00')), ARRAY[7811::bigint],
  'una semana omitida no vuelve a salir');
-- Una foto omitida (de otro origen, objeto ausente o compartido) deja de salir.
INSERT INTO pileteria.foto_historico_log (imagen_id, accion, resultado, detalle)
  VALUES (7811, 'archivar', 'omitida', '{"motivo": "objeto_compartido"}');
SELECT is((SELECT count(*)::int FROM pileteria.historico_fotos_a_archivar(100, '2027-06-30 15:00+00')), 0, 'una foto omitida no vuelve a salir');
-- Lo que no es «omitida» sigue (un error de R2 se reintenta).
UPDATE pileteria.foto_historico_log SET resultado = 'error' WHERE imagen_id = 7811;
SELECT is((SELECT array_agg(imagen_id) FROM pileteria.historico_fotos_a_archivar(100, '2027-06-30 15:00+00')), ARRAY[7811::bigint], 'un error se reintenta');
-- Es de solo lectura.
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE estado_archivo <> 'activa'), 0, 'no archivó nada');

-- historico_filas_con_objeto: por clave, por url (también con espacios codificados) y nada para vacío.
SELECT is((SELECT array_agg(id ORDER BY id) FROM pileteria.historico_filas_con_objeto('reportes/u2/c.jpg')), ARRAY[7811::bigint], 'por clave (y por la url que la contiene)');
SELECT is((SELECT array_agg(id) FROM pileteria.historico_filas_con_objeto('reportes/u1/b.jpg')), ARRAY[7802::bigint], 'por url');
SELECT is((SELECT array_agg(id) FROM pileteria.historico_filas_con_objeto('reportes/u1/a b.jpg')), ARRAY[7801::bigint], 'por url con el espacio tal cual');
SELECT is((SELECT count(*)::int FROM pileteria.historico_filas_con_objeto('')), 0, 'una clave vacía no devuelve nada');
SELECT is((SELECT count(*)::int FROM pileteria.historico_filas_con_objeto('reportes/u9/no-existe.jpg')), 0, 'una clave sin filas no devuelve nada');

SELECT * FROM finish();
ROLLBACK;
