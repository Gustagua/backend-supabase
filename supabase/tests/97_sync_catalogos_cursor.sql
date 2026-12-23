-- pgTAP: issue #38 (SYNC-14; defectos D-23 y D-24).
-- Hoteles y asignaciones en el registro de cambios, lectura paginada con cursor del servidor
-- (pileteria.get_catalog_changes) y «bajá todo» ante un cursor más viejo que la retención.
--
-- La base de pruebas corre todo en UNA transacción: lo que se escribe acá lleva xmin_w = la transacción de
-- la prueba, que está en curso, y la lectura lo retiene a propósito (está por encima del horizonte). Para
-- simular «ya confirmó» se baja su xmin_w a un valor chico con pg_temp.confirmar().
BEGIN;
SELECT plan(65);

DELETE FROM pileteria.sync_changes;   -- (se revierte al final) para contar solo lo de esta prueba

CREATE FUNCTION pg_temp.confirmar() RETURNS void LANGUAGE sql AS $$
  UPDATE pileteria.sync_changes SET xmin_w = (3 + id)::text::xid8
  WHERE xmin_w >= pg_snapshot_xmin(pg_current_snapshot());
$$;
-- Posición de la última fila registrada, como cursor.
CREATE FUNCTION pg_temp.ultimo_cursor() RETURNS text LANGUAGE sql AS $$
  SELECT coalesce((SELECT xmin_w::text || ':' || id FROM pileteria.sync_changes ORDER BY xmin_w DESC, id DESC LIMIT 1), '3:0');
$$;
-- (tipo_entidad:accion:entidad_id) de lo que devolvió una llamada, ordenado.
CREATE FUNCTION pg_temp.resumen(p jsonb) RETURNS text[] LANGUAGE sql AS $$
  SELECT coalesce(array_agg(c->>'tipo_entidad' || ':' || (c->>'accion') || ':' || (c->>'entidad_id') ORDER BY ord), '{}')
  FROM jsonb_array_elements(p->'cambios') WITH ORDINALITY AS t(c, ord);
$$;

CREATE TEMP TABLE r (n INT PRIMARY KEY, j JSONB);
GRANT ALL ON r TO authenticated, anon;

-- ---- Fixtures: admin A, pileteros P, Q (sin hotel), R; hoteles H1 y H2
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000097a1'), ('00000000-0000-0000-0000-0000000097b2'),
  ('00000000-0000-0000-0000-0000000097c3'), ('00000000-0000-0000-0000-0000000097d4');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000097a1', 'A'), ('00000000-0000-0000-0000-0000000097b2', 'P'),
  ('00000000-0000-0000-0000-0000000097c3', 'Q'), ('00000000-0000-0000-0000-0000000097d4', 'R');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, ro.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000097a1', 'admin'), ('00000000-0000-0000-0000-0000000097b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000097c3', 'piletero'), ('00000000-0000-0000-0000-0000000097d4', 'piletero')) AS u(id, rol)
  JOIN worker.roles ro ON ro.codigo = u.rol;

SELECT is((SELECT count(*)::int FROM pileteria.sync_changes), 0, 'arranca sin cambios registrados (los roles y perfiles no son catálogo)');
CREATE TEMP TABLE ver AS SELECT version AS v0 FROM pileteria.catalog_versions WHERE catalog = 'cuentas';

INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-000000009701', 'Hotel 97-1'), ('10000000-0000-0000-0000-000000009702', 'Hotel 97-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000097b2', '10000000-0000-0000-0000-000000009701'),   -- P en H1
  ('00000000-0000-0000-0000-0000000097d4', '10000000-0000-0000-0000-000000009702');   -- R en H2

-- ---- Los triggers registran hoteles y asignaciones
SELECT is((SELECT count(*)::int FROM pileteria.sync_changes WHERE tipo_entidad = 'cuentas' AND accion = 'I'), 2,
  'un hotel nuevo queda en el registro de cambios (tipo cuentas, alta)');
SELECT is((SELECT count(*)::int FROM pileteria.sync_changes WHERE tipo_entidad = 'user_cuentas' AND accion = 'I'), 2,
  'una asignación nueva queda en el registro de cambios (tipo user_cuentas, alta)');
SELECT is((SELECT user_id FROM pileteria.sync_changes WHERE entidad_id = '00000000-0000-0000-0000-0000000097b2:10000000-0000-0000-0000-000000009701'),
  '00000000-0000-0000-0000-0000000097b2'::uuid, 'la asignación va dirigida al piletero asignado');
SELECT is((SELECT cuenta_id FROM pileteria.sync_changes WHERE tipo_entidad = 'cuentas' AND entidad_id = '10000000-0000-0000-0000-000000009701'),
  '10000000-0000-0000-0000-000000009701'::uuid, 'el cambio del hotel lleva el propio hotel como cuenta_id');
SELECT cmp_ok((SELECT version FROM pileteria.catalog_versions WHERE catalog = 'cuentas'), '>', (SELECT v0 FROM ver),
  'la versión del catálogo cuentas sube (D-24: antes quedaba fija en 1)');
SELECT ok((SELECT bool_and(xmin_w = pg_current_xact_id()) FROM pileteria.sync_changes),
  'xmin_w lo fija el servidor con la transacción que escribe');

-- ---- Lo escrito por una transacción en curso no se entrega (queda por encima del horizonte)
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097a1', true);
INSERT INTO r SELECT 1, pileteria.get_catalog_changes('3:0', 100);
RESET ROLE;
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 1)), 0,
  'lo de una transacción todavía abierta no se entrega (el cursor no puede saltearlo después)');
SELECT is((SELECT j->>'cursor' FROM r WHERE n = 1), pg_snapshot_xmin(pg_current_snapshot())::text || ':0',
  'sin novedades el cursor avanza hasta el horizonte (xmin_w:0)');
SELECT ok((SELECT (xmin_w, id) > (split_part(r.j->>'cursor', ':', 1)::xid8, split_part(r.j->>'cursor', ':', 2)::bigint)
           FROM pileteria.sync_changes, r WHERE r.n = 1 ORDER BY id LIMIT 1),
  'y ese cursor queda por debajo de la fila retenida: cuando confirme saldrá en la lectura siguiente');

SELECT pg_temp.confirmar();

-- ---- Cada uno ve lo suyo (RLS), con cursor del servidor
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097b2', true);   -- P
INSERT INTO r SELECT 2, pileteria.get_catalog_changes('3:0');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097d4', true);   -- R
INSERT INTO r SELECT 3, pileteria.get_catalog_changes('3:0');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097a1', true);   -- A
INSERT INTO r SELECT 4, pileteria.get_catalog_changes('3:0');
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 2)),
  ARRAY['cuentas:I:10000000-0000-0000-0000-000000009701',
        'user_cuentas:I:00000000-0000-0000-0000-0000000097b2:10000000-0000-0000-0000-000000009701'],
  'P ve su hotel y su asignación, y nada de H2 ni de la asignación de R');
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 3)),
  ARRAY['cuentas:I:10000000-0000-0000-0000-000000009702',
        'user_cuentas:I:00000000-0000-0000-0000-0000000097d4:10000000-0000-0000-0000-000000009702'],
  'R ve su hotel y su asignación');
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 4)), 4, 'un admin ve los cuatro cambios');
SELECT is((SELECT (j->>'bajar_todo')::boolean FROM r WHERE n = 2), false, 'con cursor válido no pide bajar todo');
SELECT is((SELECT j->>'hay_mas' FROM r WHERE n = 2), 'false', 'una sola página: hay_mas = false');
SELECT ok((SELECT j->'cambios'->0 ? 'datos' AND j->'cambios'->0 ? 'created_at' AND NOT (j->'cambios'->0 ? 'xmin_w')
           FROM r WHERE n = 2), 'cada cambio trae id, tipo, entidad, acción, datos, cuenta y fecha, sin la maquinaria del cursor');

-- ---- D-24 / criterio de aceptación: asignar un hotel a un piletero produce un cambio visible para ese piletero
CREATE TEMP TABLE cur AS SELECT pg_temp.ultimo_cursor() AS c1;
GRANT SELECT ON cur TO authenticated;
INSERT INTO worker.user_cuentas (user_id, cuenta_id)
  VALUES ('00000000-0000-0000-0000-0000000097c3', '10000000-0000-0000-0000-000000009702');   -- Q entra a H2
SELECT pg_temp.confirmar();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097c3', true);   -- Q
INSERT INTO r SELECT 5, pileteria.get_catalog_changes((SELECT c1 FROM cur));
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097b2', true);   -- P
INSERT INTO r SELECT 6, pileteria.get_catalog_changes((SELECT c1 FROM cur));
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097d4', true);   -- R (mismo hotel que Q)
INSERT INTO r SELECT 7, pileteria.get_catalog_changes((SELECT c1 FROM cur));
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 5)),
  ARRAY['user_cuentas:I:00000000-0000-0000-0000-0000000097c3:10000000-0000-0000-0000-000000009702'],
  'asignar un hotel a un piletero produce un cambio visible para ese piletero');
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 6)), '{}'::text[], 'otro piletero de otro hotel no lo ve');
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 7)), '{}'::text[], 'ni un compañero del mismo hotel: la asignación va dirigida');
SELECT is((SELECT j->'cambios'->0->'datos'->>'cuenta_id' FROM r WHERE n = 5), '10000000-0000-0000-0000-000000009702',
  'el cambio dice qué hotel es');

-- ---- Quitar la asignación también llega a ese piletero, aunque ya no pertenezca al hotel
UPDATE cur SET c1 = pg_temp.ultimo_cursor();
DELETE FROM worker.user_cuentas
  WHERE user_id = '00000000-0000-0000-0000-0000000097c3' AND cuenta_id = '10000000-0000-0000-0000-000000009702';
SELECT pg_temp.confirmar();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097c3', true);
SELECT is((SELECT count(*)::int FROM public.my_cuenta_ids()), 0, 'Q ya no tiene hoteles');
INSERT INTO r SELECT 8, pileteria.get_catalog_changes((SELECT c1 FROM cur));
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 8)),
  ARRAY['user_cuentas:D:00000000-0000-0000-0000-0000000097c3:10000000-0000-0000-0000-000000009702'],
  'la baja de la asignación llega al piletero (lápida), no se pierde');

-- ---- Cambios y borrado del hotel
UPDATE cur SET c1 = pg_temp.ultimo_cursor();
UPDATE clients.cuentas SET nombre = 'Hotel 97-2 renombrado' WHERE id = '10000000-0000-0000-0000-000000009702';
SELECT pg_temp.confirmar();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097d4', true);   -- R
INSERT INTO r SELECT 9, pileteria.get_catalog_changes((SELECT c1 FROM cur));
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097b2', true);   -- P
INSERT INTO r SELECT 10, pileteria.get_catalog_changes((SELECT c1 FROM cur));
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 9)), ARRAY['cuentas:U:10000000-0000-0000-0000-000000009702'],
  'una modificación del hotel llega a quien lo tiene asignado');
SELECT is((SELECT j->'cambios'->0->'datos'->>'nombre' FROM r WHERE n = 9), 'Hotel 97-2 renombrado', 'con el dato nuevo');
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 10)), '{}'::text[], 'y no a quien no lo tiene');

UPDATE cur SET c1 = pg_temp.ultimo_cursor();
DELETE FROM clients.cuentas WHERE id = '10000000-0000-0000-0000-000000009702';   -- arrastra la asignación de R (ON DELETE CASCADE)
SELECT pg_temp.confirmar();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097d4', true);
INSERT INTO r SELECT 11, pileteria.get_catalog_changes((SELECT c1 FROM cur));
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097a1', true);
INSERT INTO r SELECT 12, pileteria.get_catalog_changes((SELECT c1 FROM cur));
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 11)),
  ARRAY['user_cuentas:D:00000000-0000-0000-0000-0000000097d4:10000000-0000-0000-0000-000000009702'],
  'borrado el hotel, quien lo tenía asignado recibe la baja de su asignación y puede sacarlo del teléfono');
SELECT ok(pg_temp.resumen((SELECT j FROM r WHERE n = 12)) @> ARRAY['cuentas:D:10000000-0000-0000-0000-000000009702'],
  'el borrado del hotel queda registrado (lo ven los admin)');

-- ---- Lectura paginada: páginas con cursor, sin repetir ni saltear
UPDATE cur SET c1 = pg_temp.ultimo_cursor();
INSERT INTO clients.cuentas (id, nombre)
  SELECT ('10000000-0000-0000-0000-00000000971' || n)::uuid, 'Hotel 97-p' || n FROM generate_series(1, 5) n;
SELECT pg_temp.confirmar();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097a1', true);
INSERT INTO r SELECT 21, pileteria.get_catalog_changes((SELECT c1 FROM cur), 2);
INSERT INTO r SELECT 22, pileteria.get_catalog_changes((SELECT j->>'cursor' FROM r WHERE n = 21), 2);
INSERT INTO r SELECT 23, pileteria.get_catalog_changes((SELECT j->>'cursor' FROM r WHERE n = 22), 2);
INSERT INTO r SELECT 24, pileteria.get_catalog_changes((SELECT j->>'cursor' FROM r WHERE n = 23), 2);
RESET ROLE;
SELECT is((SELECT array_agg(jsonb_array_length(j->'cambios') ORDER BY n) FROM r WHERE n BETWEEN 21 AND 24), ARRAY[2, 2, 1, 0],
  'cinco cambios con límite 2: páginas de 2, 2, 1 y una vacía');
SELECT is((SELECT array_agg((j->>'hay_mas')::boolean ORDER BY n) FROM r WHERE n BETWEEN 21 AND 24), ARRAY[true, true, false, false],
  'hay_mas = true mientras quedan páginas');
SELECT is((SELECT count(DISTINCT c->>'id')::int FROM r, jsonb_array_elements(r.j->'cambios') c WHERE r.n BETWEEN 21 AND 24), 5,
  'entre las páginas salen los cinco cambios, sin repetir');
SELECT is((SELECT array_agg((c->>'entidad_id') ORDER BY r.n, ord) FROM r, jsonb_array_elements(r.j->'cambios') WITH ORDINALITY t(c, ord) WHERE r.n BETWEEN 21 AND 24),
  (SELECT array_agg(entidad_id ORDER BY xmin_w, id) FROM pileteria.sync_changes WHERE tipo_entidad = 'cuentas' AND entidad_id LIKE '10000000-0000-0000-0000-00000000971%'),
  'en el orden del registro');
SELECT is((SELECT j->>'cursor' FROM r WHERE n = 23), pg_snapshot_xmin(pg_current_snapshot())::text || ':0',
  'la última página deja el cursor en el horizonte');
SELECT matches((SELECT j->>'cursor' FROM r WHERE n = 21), '^[0-9]+:[0-9]+$', 'el cursor es texto xmin_w:id');

-- ---- Un límite fuera de rango se acota
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097a1', true);
INSERT INTO r SELECT 25, pileteria.get_catalog_changes((SELECT c1 FROM cur), 0);
INSERT INTO r SELECT 26, pileteria.get_catalog_changes((SELECT c1 FROM cur), NULL);
INSERT INTO r SELECT 27, pileteria.get_catalog_changes((SELECT c1 FROM cur), -5);
RESET ROLE;
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 25)), 1, 'límite 0 se trata como 1');
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 27)), 1, 'límite negativo se trata como 1');
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 26)), 5, 'límite nulo usa el de por defecto');

-- ---- Cursor seguro ante confirmaciones fuera de orden: se ordena por transacción, no por id
DELETE FROM pileteria.sync_changes;
CREATE TEMP TABLE hz AS SELECT pg_snapshot_xmin(pg_current_snapshot())::text::bigint AS h;
GRANT SELECT ON hz TO authenticated;
-- id menor pero confirmó DESPUÉS (xmin_w mayor); id mayor que confirmó ANTES; y uno todavía abierto (xmin_w = horizonte).
INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, xmin_w) VALUES
  ('fx', 'tarde',   'I', ((SELECT h FROM hz) - 1)::text::xid8),
  ('fx', 'temprano', 'I', ((SELECT h FROM hz) - 5)::text::xid8),
  ('fx', 'abierto', 'I', ((SELECT h FROM hz))::text::xid8);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097b2', true);
INSERT INTO r SELECT 31, pileteria.get_catalog_changes(((SELECT h FROM hz) - 10)::text || ':0');
RESET ROLE;
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 31)), ARRAY['fx:I:temprano', 'fx:I:tarde'],
  'se entrega por orden de transacción, no de id, y se retiene lo que todavía no cerró');
SELECT ok((SELECT (xmin_w, id) > (split_part(r.j->>'cursor', ':', 1)::xid8, split_part(r.j->>'cursor', ':', 2)::bigint)
           FROM pileteria.sync_changes s, r WHERE r.n = 31 AND s.entidad_id = 'abierto'),
  'el cursor devuelto no pasa por encima de lo retenido');

-- ---- Retención: un cursor más viejo que lo purgado responde «bajá todo»
DELETE FROM pileteria.sync_changes;
INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, xmin_w, created_at) VALUES
  ('fx', 'vieja-1', 'I', ((SELECT h FROM hz) - 30)::text::xid8, now() - interval '100 days'),
  ('fx', 'vieja-2', 'I', ((SELECT h FROM hz) - 20)::text::xid8, now() - interval '95 days'),
  ('fx', 'nueva-1', 'I', ((SELECT h FROM hz) - 10)::text::xid8, now() - interval '1 day');
SELECT is(pileteria.purgar_sync_changes(interval '500 days'), 0::bigint, 'purgar con una retención larga no borra nada');
SELECT is((SELECT purgado_hasta::text FROM pileteria.sync_retencion), '0', 'y no mueve la marca de retención');
SELECT is(pileteria.purgar_sync_changes(), 2::bigint, 'purgar con 90 días borra solo lo más viejo');
SELECT is((SELECT array_agg(entidad_id) FROM pileteria.sync_changes), ARRAY['nueva-1'], 'queda lo reciente');
SELECT is((SELECT purgado_hasta::text FROM pileteria.sync_retencion), ((SELECT h FROM hz) - 20)::text,
  'se anota hasta qué transacción se purgó');
SELECT is(pileteria.purgar_sync_changes(), 0::bigint, 'purgar de nuevo no borra nada');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000097b2', true);
INSERT INTO r SELECT 41, pileteria.get_catalog_changes(((SELECT h FROM hz) - 25)::text || ':3');     -- anterior a lo purgado
INSERT INTO r SELECT 42, pileteria.get_catalog_changes(((SELECT h FROM hz) - 20)::text || ':999');   -- justo en el límite: falta lo purgado
INSERT INTO r SELECT 43, pileteria.get_catalog_changes(((SELECT h FROM hz) - 19)::text || ':0');     -- posterior: sigue valiendo
INSERT INTO r SELECT 44, pileteria.get_catalog_changes(NULL);
INSERT INTO r SELECT 45, pileteria.get_catalog_changes('basura');
INSERT INTO r SELECT 46, pileteria.get_catalog_changes('99999999999999:0');
RESET ROLE;
SELECT is((SELECT j->>'motivo' FROM r WHERE n = 41), 'cursor_antiguo', 'un cursor más viejo que la retención responde bajá todo (cursor_antiguo)');
SELECT is((SELECT (j->>'bajar_todo')::boolean FROM r WHERE n = 41), true, 'con bajar_todo = true');
SELECT is(jsonb_array_length((SELECT j->'cambios' FROM r WHERE n = 41)), 0, 'y sin cambios sueltos');
SELECT ok((SELECT (j->>'cursor') ~ '^[0-9]+:0$' FROM r WHERE n = 41), 'más un cursor desde el cual seguir después de bajar todo');
SELECT is((SELECT j->>'motivo' FROM r WHERE n = 42), 'cursor_antiguo', 'un cursor en el límite exacto de lo purgado también baja todo');
SELECT is((SELECT (j->>'bajar_todo')::boolean FROM r WHERE n = 43), false, 'un cursor posterior a lo purgado se sigue sirviendo');
SELECT is(pg_temp.resumen((SELECT j FROM r WHERE n = 43)), ARRAY['fx:I:nueva-1'], 'con lo que corresponde');
SELECT is((SELECT j->>'motivo' FROM r WHERE n = 44), 'sin_cursor', 'sin cursor (primera vez) baja todo');
SELECT is((SELECT j->>'motivo' FROM r WHERE n = 45), 'cursor_invalido', 'un cursor que no se entiende baja todo');
SELECT is((SELECT j->>'motivo' FROM r WHERE n = 46), 'cursor_invalido', 'un cursor del futuro baja todo');

-- ---- Permisos
SELECT is(has_function_privilege('anon', 'pileteria.get_catalog_changes(text,integer)', 'EXECUTE'), false, 'anon no ejecuta get_catalog_changes');
SELECT is(has_function_privilege('authenticated', 'pileteria.get_catalog_changes(text,integer)', 'EXECUTE'), true, 'authenticated sí');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'pileteria.get_catalog_changes(text,integer)'::regprocedure AND a.grantee = 0), 0, 'PUBLIC no la ejecuta');
SELECT is((SELECT count(*)::int FROM unnest(ARRAY['pileteria.purgar_sync_changes(interval)', 'pileteria.track_cuenta_change()', 'pileteria.track_user_cuenta_change()']) f
           WHERE has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE')), 0,
  'la purga y los triggers no son ejecutables por la API');
SELECT is((SELECT count(*)::int FROM pg_proc WHERE oid = 'pileteria.get_catalog_changes(text,integer)'::regprocedure AND NOT prosecdef), 1,
  'get_catalog_changes es SECURITY INVOKER: manda la RLS');
SELECT is((SELECT count(*)::int FROM pg_proc WHERE oid IN ('pileteria.track_cuenta_change()'::regprocedure, 'pileteria.track_user_cuenta_change()'::regprocedure)
           AND prosecdef AND proconfig = ARRAY['search_path=""']), 2, 'los dos triggers son SECURITY DEFINER con search_path vacío');
SELECT is((SELECT count(*)::int FROM pg_policy WHERE polrelid = 'pileteria.sync_retencion'::regclass AND polpermissive), 1, 'sync_retencion tiene RLS con una política');
SELECT is(has_table_privilege('anon', 'pileteria.sync_retencion', 'SELECT'), false, 'anon no lee sync_retencion');
SELECT is_empty($$SELECT p FROM unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p WHERE has_table_privilege('authenticated', 'pileteria.sync_retencion', p)$$,
  'authenticated no escribe sync_retencion');
SELECT is((SELECT count(*)::int FROM cron.job WHERE jobname = 'pileteria-purgar-sync-changes'), 1, 'pg_cron purga el registro');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '', true);
SELECT throws_ok($$SELECT pileteria.get_catalog_changes('3:0')$$, '42501', NULL, 'sin usuario autenticado responde 42501');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
