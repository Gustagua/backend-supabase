-- pgTAP: issue #40 (SYNC-11; defectos D-07, D-08 y D-19 parcial; contrato docs/contrato-sync.md §2.1 y §3).
-- pileteria.submit_reporte_v2: errores con código del contrato, idempotencia por (piletero, client_local_id),
-- ids de foto (el reporte no espera a las fotos) y estado de cada foto en la respuesta.
-- La función actual (submit_reporte) no cambia de comportamiento.
BEGIN;
SELECT plan(82);

-- Devuelve {sqlstate, message, detail, hint} del error de una llamada (o NULL si no falla).
CREATE FUNCTION pg_temp.err(p_sql TEXT) RETURNS TEXT[] LANGUAGE plpgsql AS $$
DECLARE s TEXT; m TEXT; d TEXT; h TEXT;
BEGIN
  EXECUTE p_sql;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT, d = PG_EXCEPTION_DETAIL, h = PG_EXCEPTION_HINT;
  RETURN ARRAY[s, m, d, h];
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.err(TEXT) TO authenticated, anon;

-- ---- Fixtures: piletero P (cuenta 1), piletero Q (cuenta 2), admin A. Piscinas 9901 (cuenta 1) y 9902 (cuenta 2).
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000099a1'), ('00000000-0000-0000-0000-0000000099b2'), ('00000000-0000-0000-0000-0000000099c3');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000099a1', 'P'), ('00000000-0000-0000-0000-0000000099b2', 'Q'), ('00000000-0000-0000-0000-0000000099c3', 'A');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000099a1', 'piletero'), ('00000000-0000-0000-0000-0000000099b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000099c3', 'admin')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-000000009901', 'Hotel 99-1'), ('10000000-0000-0000-0000-000000009902', 'Hotel 99-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000099a1', '10000000-0000-0000-0000-000000009901'),
  ('00000000-0000-0000-0000-0000000099b2', '10000000-0000-0000-0000-000000009902');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9901, '10000000-0000-0000-0000-000000009901', 'Pisc 99-1'), (9902, '10000000-0000-0000-0000-000000009902', 'Pisc 99-2');
INSERT INTO stock.categorias (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9901, 'Cat 99');
INSERT INTO stock.items (id, categoria_id, nombre) OVERRIDING SYSTEM VALUE VALUES (9901, 9901, 'Cloro 99'), (9902, 9901, 'Alguicida 99');
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES (9901, 'Tarea 99-1'), (9902, 'Tarea 99-2');
-- Tipo de medición con límites absolutos 0..14 (pH).
CREATE TEMP TABLE fx AS SELECT id AS ph_id FROM pileteria.medicion_tipos WHERE codigo = 'ph';
GRANT SELECT ON fx TO authenticated;

SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
CREATE TEMP TABLE res (n INT PRIMARY KEY, r JSONB);
GRANT ALL ON res TO authenticated;

-- ---- La función y sus privilegios
SELECT has_function('pileteria', 'submit_reporte_v2',
  ARRAY['bigint', 'text', 'text', 'text', 'timestamp with time zone', 'jsonb', 'jsonb', 'jsonb', 'jsonb'],
  'existe pileteria.submit_reporte_v2');
SELECT is((SELECT p.prosecdef FROM pg_proc p WHERE p.oid = 'pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)'::regprocedure),
  true, 'es SECURITY DEFINER');
SELECT is((SELECT p.proconfig FROM pg_proc p WHERE p.oid = 'pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)'::regprocedure),
  ARRAY['search_path=""'], 'con search_path vacío');
SELECT is(has_function_privilege('anon', 'pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)', 'EXECUTE'),
  false, 'anon no puede ejecutarla');
SELECT is((SELECT count(*)::int FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE p.oid = 'pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)'::regprocedure AND a.grantee = 0),
  0, 'PUBLIC no la ejecuta');
SELECT is(has_function_privilege('authenticated', 'pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)', 'EXECUTE'),
  true, 'authenticated sí');
SELECT has_function('pileteria', 'submit_reporte',
  ARRAY['integer', 'text', 'text', 'text', 'timestamp with time zone', 'json', 'json', 'json', 'json'],
  'la función actual submit_reporte sigue existiendo con su firma');
SELECT has_column('pileteria', 'reporte_imagenes', 'foto_id', 'reporte_imagenes tiene foto_id');
SELECT has_column('pileteria', 'reporte_imagenes', 'clave', 'reporte_imagenes tiene clave');
SELECT col_is_null('pileteria', 'reporte_imagenes', 'url', 'la URL admite NULL (foto pendiente)');
SELECT col_default_is('pileteria', 'reporte_imagenes', 'estado_foto', 'vinculada', 'las fotos que llegan por URL quedan vinculadas');

-- ---- Un reporte nuevo (piletero P): 2 mediciones, 1 tarea, 1 producto y 3 fotos declaradas (que no esperan a subir).
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 1, pileteria.submit_reporte_v2(
  9901, 'rep-99-1', 'bueno', 'primera', '2026-12-20 10:00:00-03',
  jsonb_build_array(jsonb_build_object('medicion_tipo_id', (SELECT ph_id FROM fx), 'valor_decimal', 7.4)),
  '[{"tarea_id": 9901, "observacion": "con cepillo"}]',
  '[{"item_id": 9901, "cantidad": 2, "marca_snapshot": "M"}]',
  '["aaaaaaaa-0000-4000-8000-000000000001", "aaaaaaaa-0000-4000-8000-000000000002", "aaaaaaaa-0000-4000-8000-000000000003"]');
RESET ROLE;
SELECT is((SELECT r->>'estado' FROM res WHERE n = 1), 'registrado', 'el reporte nuevo se registra');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 1), false, 'la primera llamada no es «ya estaba»');
SELECT is((SELECT piletero_id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1'),
  '00000000-0000-0000-0000-0000000099a1'::uuid, 'el piletero es el del token');
SELECT is((SELECT realizado_en FROM pileteria.reportes WHERE client_local_id = 'rep-99-1'),
  '2026-12-20 13:00:00+00'::timestamptz, 'guarda la hora con su zona (D-19)');
SELECT is((SELECT r->'counts' FROM res WHERE n = 1),
  '{"mediciones": 1, "tareas": 1, "items": 1, "fotos": 3}'::jsonb, 'cuenta lo que guardó');
SELECT is((SELECT tarea_id FROM pileteria.reporte_tareas WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  9901::bigint, 'guarda la tarea (acepta e ignora su observación, como submit_reporte)');
SELECT is((SELECT cantidad_usada FROM pileteria.reporte_items WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  2::numeric, 'guarda la cantidad usada del producto');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)
  AND estado_foto = 'pendiente' AND url IS NULL), 3, 'las 3 fotos declaradas quedan pendientes, sin URL');
SELECT is((SELECT jsonb_array_length(r->'fotos') FROM res WHERE n = 1), 3, 'la respuesta trae las 3 fotos');
SELECT is((SELECT (SELECT bool_and(f->>'estado' = 'pendiente') FROM jsonb_array_elements(r->'fotos') f) FROM res WHERE n = 1),
  true, 'y todas figuran pendientes');
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 1), 3, 'fotos_pendientes = 3 (la web muestra «faltan 3 fotos»)');

-- ---- D-08: la misma clave dos veces devuelve el mismo reporte, sin cambiar sus datos; suma las fotos nuevas sin duplicar.
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 2, pileteria.submit_reporte_v2(
  9901, 'rep-99-1', 'malo', 'segunda', now(),
  jsonb_build_array(jsonb_build_object('medicion_tipo_id', (SELECT ph_id FROM fx), 'valor_decimal', 9)),
  '[]', '[]',
  '["aaaaaaaa-0000-4000-8000-000000000002", "aaaaaaaa-0000-4000-8000-000000000004", "aaaaaaaa-0000-4000-8000-000000000004"]');
RESET ROLE;
SELECT is((SELECT r->>'reporte_id' FROM res WHERE n = 2), (SELECT r->>'reporte_id' FROM res WHERE n = 1),
  'la misma clave devuelve el mismo reporte');
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 2), true, 'se marca «ya estaba»');
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id = 'rep-99-1'), 1, 'no se crea otro reporte');
SELECT is((SELECT estado::text || '|' || observaciones || '|' || realizado_en FROM pileteria.reportes WHERE client_local_id = 'rep-99-1'),
  'bueno|primera|2026-12-20 13:00:00+00', 'el reintento no cambia los datos del reporte');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_mediciones WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  1, 'ni sus mediciones');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  4, 'la foto nueva se suma y las que ya tenía no se duplican (3 + 1)');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE foto_id = 'aaaaaaaa-0000-4000-8000-000000000004'), 1,
  'un id repetido en la misma lista es una sola foto');
SELECT is((SELECT jsonb_array_length(r->'fotos') FROM res WHERE n = 2), 4, 'la respuesta trae el estado de las 4 fotos del reporte');
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 2), 4, 'las 4 pendientes');

-- ---- Estado de cada foto: vinculada (la unió sign-upload v3), pendiente y descartada. El reintento no los cambia.
UPDATE pileteria.reporte_imagenes
SET estado_foto = 'vinculada', url = 'https://cdn.test.com/reportes/a.jpg', clave = 'reportes/u/rep-99-1/a.jpg'
WHERE foto_id = 'aaaaaaaa-0000-4000-8000-000000000001';
UPDATE pileteria.reporte_imagenes SET estado_foto = 'descartada' WHERE foto_id = 'aaaaaaaa-0000-4000-8000-000000000003';
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 3, pileteria.submit_reporte_v2(
  9901, 'rep-99-1', 'bueno', NULL, NULL, '[]', '[]', '[]',
  '["aaaaaaaa-0000-4000-8000-000000000001", "aaaaaaaa-0000-4000-8000-000000000002", "aaaaaaaa-0000-4000-8000-000000000003"]');
RESET ROLE;
SELECT is((SELECT jsonb_object_agg(f->>'foto_id', f->>'estado') FROM res, jsonb_array_elements(r->'fotos') f WHERE n = 3),
  '{"aaaaaaaa-0000-4000-8000-000000000001": "vinculada", "aaaaaaaa-0000-4000-8000-000000000002": "pendiente",
    "aaaaaaaa-0000-4000-8000-000000000003": "descartada", "aaaaaaaa-0000-4000-8000-000000000004": "pendiente"}'::jsonb,
  'la respuesta trae vinculada, pendiente y descartada, cada una en su estado');
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 3), 2, 'fotos_pendientes cuenta solo las pendientes');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  4, 'repetir las mismas fotos no agrega filas');

-- ---- Idempotencia antes que las validaciones: un reintento cuya respuesta se perdió termina «ya estaba» aunque el producto
-- ya no exista o le hayan sacado la pileta (no es un error para un reporte que el servidor ya aceptó).
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 4, pileteria.submit_reporte_v2(9902, 'rep-99-1', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 987654321, "cantidad": 1}]');
RESET ROLE;
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 4), true,
  'un reintento de un reporte ya aceptado no falla aunque su contenido ya no valga');

-- ---- T-10: la misma clave con otro usuario no choca
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099b2', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 5, pileteria.submit_reporte_v2(9902, 'rep-99-1', 'regular', 'de Q', now(), '[]', '[]', '[]',
  '["aaaaaaaa-0000-4000-8000-000000000001"]');
RESET ROLE;
SELECT is((SELECT (r->>'ya_estaba')::boolean FROM res WHERE n = 5), false, 'la misma clave de otro usuario crea su propio reporte');
SELECT isnt((SELECT r->>'reporte_id' FROM res WHERE n = 5), (SELECT r->>'reporte_id' FROM res WHERE n = 1),
  'no devuelve el reporte del otro');
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id = 'rep-99-1'), 2, 'cada piletero tiene el suyo');
SELECT is((SELECT piletero_id FROM pileteria.reportes WHERE id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 5)),
  '00000000-0000-0000-0000-0000000099b2'::uuid, 'queda a nombre de Q');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE foto_id = 'aaaaaaaa-0000-4000-8000-000000000001'), 2,
  'el mismo id de foto en reportes distintos no choca');

-- ---- Errores del contrato: pileta no asignada (clase inválido; no revela si existe)
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099b2', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-ajena', 'bueno')$$,
  'PT422', 'pileta_no_asignada', 'una pileta de otra cuenta da «pileta no asignada»');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(987654321, 'rep-99-inexistente', 'bueno')$$,
  'PT422', 'pileta_no_asignada', 'una pileta inexistente responde igual que una ajena');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-ajena', 'bueno')$$))[4] IS NOT NULL, true,
  '«pileta no asignada» trae el texto para el piletero');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id IN ('rep-99-ajena', 'rep-99-inexistente')), 0,
  'una pileta no asignada no deja nada guardado');

-- ---- producto y tarea inexistentes: el error los nombra; no queda nada guardado
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-prod', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": 1}, {"item_id": 987654321, "cantidad": 1}]')$$,
  'PT422', 'producto_inexistente', 'un producto inexistente da «producto inexistente»');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-prod', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": 1}, {"item_id": 987654321, "cantidad": 1}]')$$))[3],
  'item_id=987654321', 'el error nombra cuál producto (en DETAIL)');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-prod', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": 1}, {"item_id": 987654321, "cantidad": 1}]')$$))[4] LIKE '%987654321%', true,
  'y también en el texto para el piletero');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-tarea', 'bueno', NULL, NULL, '[]',
  '[{"tarea_id": 9901}, {"tarea_id": 987654322}]')$$,
  'PT422', 'tarea_inexistente', 'una tarea inexistente da «tarea inexistente»');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-tarea', 'bueno', NULL, NULL, '[]',
  '[{"tarea_id": 9901}, {"tarea_id": 987654322}]')$$))[3],
  'tarea_id=987654322', 'el error nombra cuál tarea');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id IN ('rep-99-prod', 'rep-99-tarea')), 0,
  'los rechazos no dejan reportes');

-- ---- dato_repetido: un producto, una tarea o una medición repetidos (rompían la clave primaria)
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-dup1', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": 1}, {"item_id": 9901, "cantidad": 2}]')$$,
  'PT409', 'dato_repetido', 'un producto repetido da «dato repetido»');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-dup1', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": 1}, {"item_id": 9901, "cantidad": 2}]')$$))[3],
  'item_id=9901', 'nombra el producto repetido');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-dup2', 'bueno', NULL, NULL, '[]',
  '[{"tarea_id": 9902}, {"tarea_id": 9902}]')$$,
  'PT409', 'dato_repetido', 'una tarea repetida da «dato repetido»');
SELECT is((pg_temp.err($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-dup2', 'bueno', NULL, NULL, '[]',
  '[{"tarea_id": 9902}, {"tarea_id": 9902}]')$$))[3],
  'tarea_id=9902', 'nombra la tarea repetida');
SELECT throws_ok(format($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-dup3', 'bueno', NULL, NULL,
  '[{"medicion_tipo_id": %1$s, "valor_decimal": 7}, {"medicion_tipo_id": %1$s, "valor_decimal": 8}]')$$, (SELECT ph_id FROM fx)),
  'PT409', 'dato_repetido', 'una medición repetida da «dato repetido»');

-- ---- valor_fuera_de_rango
SELECT throws_ok(format($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango1', 'bueno', NULL, NULL,
  '[{"medicion_tipo_id": %s, "valor_decimal": 15}]')$$, (SELECT ph_id FROM fx)),
  'PT422', 'valor_fuera_de_rango', 'un pH de 15 está fuera de su rango');
SELECT is((pg_temp.err(format($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango1', 'bueno', NULL, NULL,
  '[{"medicion_tipo_id": %s, "valor_decimal": 15}]')$$, (SELECT ph_id FROM fx))))[3] LIKE 'medicion_tipo_id=%valor=15',
  true, 'el error nombra la medición y su valor');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango2', 'bueno', NULL, NULL,
  '[{"medicion_tipo_id": 987654, "valor_decimal": 1}]')$$,
  'PT422', 'valor_fuera_de_rango', 'un tipo de medición inexistente se rechaza como inválido');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango3', 'bueno', NULL, NULL, '[]', '[]',
  '[{"item_id": 9901, "cantidad": -1}]')$$,
  'PT422', 'valor_fuera_de_rango', 'una cantidad negativa está fuera de rango');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango4', 'rarisimo')$$,
  'PT422', 'valor_fuera_de_rango', 'un estado que no existe está fuera de rango');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, NULL, 'bueno')$$,
  'PT422', 'valor_fuera_de_rango', 'sin clave del reporte se rechaza');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango5', 'bueno', NULL, NULL, '[]', '[]', '[]',
  '["no-es-un-uuid"]')$$,
  'PT422', 'valor_fuera_de_rango', 'un id de foto que no es UUID se rechaza');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango7', 'bueno', NULL, NULL, '[]', '[]', '[]',
  '[null]')$$,
  'PT422', 'valor_fuera_de_rango', 'un null dentro de p_fotos se rechaza (no guarda una foto sin id)');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango8', 'bueno', NULL, NULL, '[]', '[]', '[]',
  '["aaaaaaaa-0000-4000-8000-000000000001", null]')$$,
  'PT422', 'valor_fuera_de_rango', 'ni acompañado de ids válidos');
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-rango6', 'bueno', NULL, NULL, '[]', '[]', '[]',
  '{"foto": "x"}')$$,
  'PT422', 'valor_fuera_de_rango', 'p_fotos que no es una lista se rechaza');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE client_local_id LIKE 'rep-99-dup%' OR client_local_id LIKE 'rep-99-rango%'), 0,
  'los rechazos de contenido no dejan reportes');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE foto_id IS NULL AND estado_foto = 'pendiente'), 0,
  'ni fotos sueltas');

-- ---- Sin sesión: HTTP 401 (PT401) y la clase «sin sesión»
SELECT set_config('request.jwt.claim.sub', '', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-sin-sesion', 'bueno')$$,
  'PT401', 'sin_sesion', 'sin usuario en la llamada da «sin sesión»');
RESET ROLE;
-- anon no la ejecuta (un permiso denegado con sesión válida no es «sin sesión»: lo decide el estado HTTP)
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT pileteria.submit_reporte_v2(9901, 'rep-99-anon', 'bueno')$$,
  '42501', NULL, 'anon no ejecuta la función');
RESET ROLE;

-- ---- Admin: reporta cualquier pileta, a su nombre
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099c3', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 6, pileteria.submit_reporte_v2(9902, 'rep-99-admin', 'bueno');
RESET ROLE;
SELECT is((SELECT piletero_id FROM pileteria.reportes WHERE client_local_id = 'rep-99-admin'),
  '00000000-0000-0000-0000-0000000099c3'::uuid, 'el admin reporta cualquier pileta, a su nombre');
SELECT is((SELECT r->'fotos' FROM res WHERE n = 6), '[]'::jsonb, 'un reporte sin fotos responde una lista vacía');

-- ---- Una foto pendiente no se inserta a mano: la RLS de reporte_imagenes sigue pidiendo una URL válida
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SET LOCAL ROLE authenticated;
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, foto_id, estado_foto)
  VALUES ((SELECT id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1' AND piletero_id = auth.uid()),
          'aaaaaaaa-0000-4000-8000-0000000000ff', 'pendiente')$$,
  '42501', NULL, 'el piletero no inserta a mano una foto pendiente sin URL');
-- Ni con estado, id o clave que solo fija el servidor, aunque la URL sea válida.
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url, estado_foto)
  VALUES ((SELECT id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1' AND piletero_id = auth.uid()),
          'http://sb.test/storage/v1/object/public/reportes/x.jpg', 'descartada')$$,
  '42501', NULL, 'el piletero no inserta a mano una foto «descartada»');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url, clave)
  VALUES ((SELECT id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1' AND piletero_id = auth.uid()),
          'http://sb.test/storage/v1/object/public/reportes/x.jpg', 'reportes/otro-usuario/x/y.jpg')$$,
  '42501', NULL, 'el piletero no inserta a mano una clave de objeto');
SELECT throws_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url, foto_id)
  VALUES ((SELECT id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1' AND piletero_id = auth.uid()),
          'http://sb.test/storage/v1/object/public/reportes/x.jpg', 'aaaaaaaa-0000-4000-8000-0000000000fe')$$,
  '42501', NULL, 'el piletero no inserta a mano un foto_id');
SELECT lives_ok($$INSERT INTO pileteria.reporte_imagenes (reporte_id, url)
  VALUES ((SELECT id FROM pileteria.reportes WHERE client_local_id = 'rep-99-1' AND piletero_id = auth.uid()),
          'http://sb.test/storage/v1/object/public/reportes/x.jpg')$$,
  'la vía vieja (foto con URL permitida) sigue funcionando');
-- Q no ve las fotos de P; P ve las suyas.
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  5, 'P ve las fotos de su reporte (4 declaradas y 1 de la vía vieja)');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099b2', true);
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)),
  0, 'Q no ve las fotos del reporte de P');
RESET ROLE;

-- ---- La función actual no cambia de comportamiento
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000099a1', true);
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 7, pileteria.submit_reporte(9901, 'rep-99-v1', 'bueno', NULL, now(), '[]', '[]', '[]',
  '[{"url":"http://sb.test/storage/v1/object/public/reportes/a.jpg"}]')::jsonb;
INSERT INTO res SELECT 8, pileteria.submit_reporte(9902, 'rep-99-v1-ajena', 'bueno')::jsonb;
INSERT INTO res SELECT 9, pileteria.submit_reporte(9901, 'rep-99-v1', 'bueno')::jsonb;
RESET ROLE;
SELECT is((SELECT r->>'success' FROM res WHERE n = 7), 'true', 'submit_reporte sigue aceptando un reporte con su URL');
SELECT is((SELECT estado_foto || '|' || (foto_id IS NULL)::text FROM pileteria.reporte_imagenes
  WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 7)),
  'vinculada|true', 'sus fotos quedan vinculadas y sin foto_id, como hasta ahora');
SELECT is((SELECT r->>'success' || '|' || (r->>'detail') FROM res WHERE n = 8), 'false|42501',
  'submit_reporte sigue respondiendo success:false con el SQLSTATE (no cambia su formato de errores)');
SELECT is((SELECT (r->>'already_exists')::boolean FROM res WHERE n = 9), true, 'y sigue siendo idempotente');

SELECT * FROM finish();
ROLLBACK;
