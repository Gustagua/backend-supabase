-- pgTAP: issue #74 (decisiones de Cristian del 21/12/2026).
--   «Sup. edita»: el supervisor edita nombre, teléfono y activo de los pileteros de SUS cuentas (update_worker_profile).
--   «Ingresos»: solo un piletero registra entradas y salidas, en hoteles de sus cuentas; el admin, en cualquiera.
--   «Reportar»: piletero o supervisor de la cuenta de la piscina (y el admin) envían reportes.
--   «Huérfanas»: el plazo por defecto de fotos_subidas_huerfanas es de 3 días.
BEGIN;
SELECT plan(50);

-- ---- Fixtures (como postgres; la transacción se revierte al final)
-- a1 admin · s1 supervisor de C1 · s2 supervisor de C2 · s3 supervisor de C1 (otro) · p1 piletero de C1 · p2 piletero de C2
-- d1 piletero y supervisor a la vez, de C1 · g1 gestor_stock con C1 · p3 piletero sin cuentas
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000074a1'), ('00000000-0000-0000-0000-0000000074b1'), ('00000000-0000-0000-0000-0000000074b2'),
  ('00000000-0000-0000-0000-0000000074b3'), ('00000000-0000-0000-0000-0000000074c1'), ('00000000-0000-0000-0000-0000000074c2'),
  ('00000000-0000-0000-0000-0000000074d1'), ('00000000-0000-0000-0000-0000000074e1'), ('00000000-0000-0000-0000-0000000074c3');
INSERT INTO worker.profiles (id, nombre, apellido, telefono) VALUES
  ('00000000-0000-0000-0000-0000000074a1', 'Admin', 'A', '111111'),
  ('00000000-0000-0000-0000-0000000074b1', 'Sup1', 'S', '222222'), ('00000000-0000-0000-0000-0000000074b2', 'Sup2', 'S', '333333'),
  ('00000000-0000-0000-0000-0000000074b3', 'Sup3', 'S', '444444'),
  ('00000000-0000-0000-0000-0000000074c1', 'Pil1', 'Uno', '555555'), ('00000000-0000-0000-0000-0000000074c2', 'Pil2', 'Dos', '666666'),
  ('00000000-0000-0000-0000-0000000074d1', 'Dual', 'D', '777777'), ('00000000-0000-0000-0000-0000000074e1', 'Gestor', 'G', '888888'),
  ('00000000-0000-0000-0000-0000000074c3', 'Pil3', 'Tres', '999999');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000074a1', 'admin'),
    ('00000000-0000-0000-0000-0000000074b1', 'supervisor_pileteria'), ('00000000-0000-0000-0000-0000000074b2', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000074b3', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000074c1', 'piletero'), ('00000000-0000-0000-0000-0000000074c2', 'piletero'),
    ('00000000-0000-0000-0000-0000000074c3', 'piletero'),
    ('00000000-0000-0000-0000-0000000074d1', 'piletero'), ('00000000-0000-0000-0000-0000000074d1', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000074e1', 'gestor_stock')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-000000007401', 'Hotel 74-1'), ('10000000-0000-0000-0000-000000007402', 'Hotel 74-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000074b1', '10000000-0000-0000-0000-000000007401'),
  ('00000000-0000-0000-0000-0000000074b2', '10000000-0000-0000-0000-000000007402'),
  ('00000000-0000-0000-0000-0000000074b3', '10000000-0000-0000-0000-000000007401'),
  ('00000000-0000-0000-0000-0000000074c1', '10000000-0000-0000-0000-000000007401'),
  ('00000000-0000-0000-0000-0000000074c2', '10000000-0000-0000-0000-000000007402'),
  ('00000000-0000-0000-0000-0000000074d1', '10000000-0000-0000-0000-000000007401'),
  ('00000000-0000-0000-0000-0000000074e1', '10000000-0000-0000-0000-000000007401');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (7401, '10000000-0000-0000-0000-000000007401', 'Pisc 74-1'), (7402, '10000000-0000-0000-0000-000000007402', 'Pisc 74-2');

CREATE TEMP TABLE res (n INT PRIMARY KEY, r JSONB);
GRANT ALL ON res TO authenticated;
-- Devuelve el SQLSTATE y el mensaje del error de una llamada (o NULL si no falla).
CREATE FUNCTION pg_temp.err(p_sql TEXT) RETURNS TEXT[] LANGUAGE plpgsql AS $$
DECLARE s TEXT; m TEXT;
BEGIN
  EXECUTE p_sql;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT;
  RETURN ARRAY[s, m];
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.err(TEXT) TO authenticated;

-- ============================ «Sup. edita»: update_worker_profile ============================
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT lives_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c1',
    '{"nombre":"Nuevo","telefono":"5551234","activo":false,"apellido":"Hack"}'::jsonb)$$,
  'supervisor edita a un piletero de su cuenta');
RESET ROLE;
SELECT is((SELECT nombre || '|' || telefono || '|' || activo::text || '|' || apellido FROM worker.profiles
           WHERE id = '00000000-0000-0000-0000-0000000074c1'),
  'Nuevo|5551234|false|Uno', 'cambió nombre, teléfono y activo; el apellido no (el supervisor no lo edita)');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT lives_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c1', '{"activo":true}'::jsonb)$$,
  'supervisor reactiva a su piletero (solo activo)');
RESET ROLE;
SELECT is((SELECT nombre || '|' || activo::text FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000074c1'),
  'Nuevo|true', 'lo no enviado no cambia');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c2', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'supervisor no edita a un piletero de otra cuenta');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c3', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a un piletero sin cuentas');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074b3', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a otro supervisor de su misma cuenta');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074a1', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a un admin');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074d1', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a quien es piletero y también supervisor');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074e1', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a un gestor de stock aunque tenga su cuenta');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074b1', '{"activo":false}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a sí mismo (su auto-edición es la de la tabla)');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-000000000bad', '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni a un id que no existe');
SELECT is(pg_temp.err($$SELECT public.update_worker_profile(NULL, '{"nombre":"X"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'ni con un id nulo');

SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074c1', true);
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c1', '{"nombre":"Y"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'un piletero no usa la función ni para sí mismo');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
SELECT is(pg_temp.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c1', '{"nombre":"Y"}'::jsonb)$$),
  ARRAY['42501', 'forbidden'], 'un gestor de stock con la cuenta tampoco');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074a1', true);
SELECT lives_ok(
  $$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000074c2', '{"nombre":"Adm","apellido":"Nuevo"}'::jsonb)$$,
  'el admin sigue editando a cualquiera, apellido incluido');
RESET ROLE;
SELECT is((SELECT nombre || '|' || apellido FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000074c2'),
  'Adm|Nuevo', 'el update del admin se aplicó');
SELECT is((SELECT nombre FROM worker.profiles WHERE id = '00000000-0000-0000-0000-0000000074b3'), 'Sup3',
  'ningún intento rechazado dejó cambios');

-- ============================ «Ingresos» ============================
-- INSERT directo: piletero con el hotel en sus cuentas; el admin, en cualquiera.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074c1', true);
SELECT lives_ok(
  $$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074c1', '10000000-0000-0000-0000-000000007401', 'entrada')$$,
  'ingresos: un piletero registra en un hotel de sus cuentas');
SELECT is((pg_temp.err($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074c1', '10000000-0000-0000-0000-000000007402', 'entrada')$$))[1],
  '42501', 'ingresos: no en un hotel que no es de sus cuentas');
SELECT is((pg_temp.err($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074c2', '10000000-0000-0000-0000-000000007401', 'entrada')$$))[1],
  '42501', 'ingresos: ni a nombre de otro piletero');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT is((pg_temp.err($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074b1', '10000000-0000-0000-0000-000000007401', 'entrada')$$))[1],
  '42501', 'ingresos: un supervisor no registra, aunque el hotel sea de su cuenta');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
SELECT is((pg_temp.err($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074e1', '10000000-0000-0000-0000-000000007401', 'entrada')$$))[1],
  '42501', 'ingresos: un gestor de stock tampoco');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074a1', true);
SELECT lives_ok(
  $$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), '00000000-0000-0000-0000-0000000074a1', '10000000-0000-0000-0000-000000007402', 'entrada')$$,
  'ingresos: el admin registra en cualquier hotel');

-- registrar_ingreso (la vía nueva del motor de sync): mismas reglas.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT is(pg_temp.err($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007411', 'entrada',
    '10000000-0000-0000-0000-000000007401', now())$$),
  ARRAY['42501', 'forbidden'], 'registrar_ingreso: un supervisor con el hotel en su cuenta no registra');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
SELECT is(pg_temp.err($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007412', 'entrada',
    '10000000-0000-0000-0000-000000007401', now())$$),
  ARRAY['42501', 'forbidden'], 'registrar_ingreso: un gestor de stock tampoco');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074c1', true);
INSERT INTO res SELECT 1, pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007413', 'entrada',
  '10000000-0000-0000-0000-000000007401', now());
SELECT is(pg_temp.err($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007414', 'entrada',
    '10000000-0000-0000-0000-000000007402', now())$$),
  ARRAY['PT422', 'hotel_no_asignado'], 'registrar_ingreso: un piletero no registra en un hotel que no es suyo');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074a1', true);
INSERT INTO res SELECT 2, pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007415', 'entrada',
  '10000000-0000-0000-0000-000000007402', now());
INSERT INTO res SELECT 3, pileteria.registrar_ingreso('20000000-0000-0000-0000-000000007415', 'salida',
  '10000000-0000-0000-0000-000000007402', now() + interval '1 minute');
RESET ROLE;
SELECT is((SELECT r->>'estado' FROM res WHERE n = 1), 'registrado', 'registrar_ingreso: el piletero registra en su hotel');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 2), 'registrado', 'registrar_ingreso: el admin registra la entrada en cualquier hotel');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 3), 'registrado', 'registrar_ingreso: y la salida');

-- ============================ «Reportar» ============================
-- INSERT directo en reportes.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
SELECT lives_ok(
  $$INSERT INTO pileteria.reportes (piscina_id, piletero_id) VALUES (7401, '00000000-0000-0000-0000-0000000074b1')$$,
  'reportes: el supervisor reporta en una piscina de su cuenta (INSERT directo)');
SELECT is((pg_temp.err($$INSERT INTO pileteria.reportes (piscina_id, piletero_id)
    VALUES (7402, '00000000-0000-0000-0000-0000000074b1')$$))[1],
  '42501', 'reportes: no en una piscina de otra cuenta');
SELECT is((pg_temp.err($$INSERT INTO pileteria.reportes (piscina_id, piletero_id)
    VALUES (7401, '00000000-0000-0000-0000-0000000074c1')$$))[1],
  '42501', 'reportes: ni a nombre de un piletero');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
SELECT is((pg_temp.err($$INSERT INTO pileteria.reportes (piscina_id, piletero_id)
    VALUES (7401, '00000000-0000-0000-0000-0000000074e1')$$))[1],
  '42501', 'reportes: un gestor de stock con la cuenta no reporta');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074c1', true);
SELECT lives_ok(
  $$INSERT INTO pileteria.reportes (piscina_id, piletero_id) VALUES (7401, '00000000-0000-0000-0000-0000000074c1')$$,
  'reportes: el piletero sigue reportando en su cuenta');

-- submit_reporte (vía vieja): devuelve JSON con success.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
INSERT INTO res SELECT 11, pileteria.submit_reporte(7401, 'sup-v1-a', 'bueno')::jsonb;
INSERT INTO res SELECT 12, pileteria.submit_reporte(7402, 'sup-v1-b', 'bueno')::jsonb;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
INSERT INTO res SELECT 13, pileteria.submit_reporte(7401, 'ges-v1-a', 'bueno')::jsonb;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074a1', true);
INSERT INTO res SELECT 14, pileteria.submit_reporte(7402, 'adm-v1-a', 'bueno')::jsonb;
-- submit_reporte_v2.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074b1', true);
INSERT INTO res SELECT 21, pileteria.submit_reporte_v2(7401, 'sup-v2-a', 'bueno');
INSERT INTO res SELECT 22, pileteria.submit_reporte_v2(7401, 'sup-v2-a', 'malo');
SELECT is(pg_temp.err($$SELECT pileteria.submit_reporte_v2(7402, 'sup-v2-b', 'bueno')$$),
  ARRAY['PT422', 'pileta_no_asignada'], 'v2: el supervisor no reporta en una piscina de otra cuenta');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074e1', true);
SELECT is(pg_temp.err($$SELECT pileteria.submit_reporte_v2(7401, 'ges-v2-a', 'bueno')$$),
  ARRAY['42501', 'forbidden'], 'v2: un gestor de stock con la cuenta no reporta');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074c1', true);
INSERT INTO res SELECT 23, pileteria.submit_reporte_v2(7401, 'pil-v2-a', 'bueno');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000074a1', true);
INSERT INTO res SELECT 24, pileteria.submit_reporte_v2(7402, 'adm-v2-a', 'bueno');
RESET ROLE;

SELECT is((SELECT r->>'success' FROM res WHERE n = 11), 'true', 'v1: el supervisor reporta en la piscina de su cuenta');
SELECT is((SELECT piletero_id FROM pileteria.reportes WHERE client_local_id = 'sup-v1-a'),
  '00000000-0000-0000-0000-0000000074b1'::uuid, 'v1: el reporte queda a nombre del supervisor que lo envía');
SELECT is((SELECT r->>'detail' FROM res WHERE n = 12), '42501', 'v1: no en una piscina de otra cuenta');
SELECT is((SELECT r->>'detail' FROM res WHERE n = 13), '42501', 'v1: un gestor de stock con la cuenta no reporta');
SELECT is((SELECT r->>'success' FROM res WHERE n = 14), 'true', 'v1: el admin reporta en cualquier piscina');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 21), 'registrado', 'v2: el supervisor reporta en la piscina de su cuenta');
SELECT is((SELECT piletero_id FROM pileteria.reportes WHERE client_local_id = 'sup-v2-a'),
  '00000000-0000-0000-0000-0000000074b1'::uuid, 'v2: el reporte queda a nombre del supervisor que lo envía');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 22), 'ya_estaba', 'v2: reintentar el mismo reporte es idempotente para el supervisor');
SELECT is((SELECT r->>'reporte_id' FROM res WHERE n = 22), (SELECT r->>'reporte_id' FROM res WHERE n = 21), 'v2: y devuelve el mismo reporte');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 23), 'registrado', 'v2: el piletero sigue reportando');
SELECT is((SELECT r->>'estado' FROM res WHERE n = 24), 'registrado', 'v2: el admin reporta en cualquier piscina');

-- ============================ «Huérfanas»: plazo por defecto de 3 días ============================
SELECT is(pg_get_function_arguments('pileteria.fotos_subidas_huerfanas(interval)'::regprocedure) LIKE '%3 days%', true,
  'fotos_subidas_huerfanas: el plazo por defecto es de 3 días');
SELECT is(has_function_privilege('authenticated', 'pileteria.fotos_subidas_huerfanas(interval)', 'EXECUTE'), false,
  'fotos_subidas_huerfanas: sigue solo para el servidor');

SELECT * FROM finish();
ROLLBACK;
