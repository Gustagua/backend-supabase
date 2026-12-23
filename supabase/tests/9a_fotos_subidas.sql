-- pgTAP: issue #41 (SYNC-12; defectos D-06 y D-22; contrato docs/contrato-sync.md §4).
-- Registro de subidas pileteria.fotos_subidas y sus funciones (las ejecuta solo la Edge Function sign-upload v3 con la
-- service_role): firma idempotente con límite por hora, confirmar, descartar, «faltante», vínculo con el reporte llegue
-- primero quien llegue y fotos huérfanas con plazo. submit_reporte_v2 y el insert viejo de reporte_imagenes siguen igual.
BEGIN;
SELECT plan(77);

-- ---- Fixtures: piletero P (cuenta 1), piletero Q (cuenta 2). Piscinas 9a01 y 9a02.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000009a1'), ('00000000-0000-0000-0000-0000000009b2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000009a1', 'P'), ('00000000-0000-0000-0000-0000000009b2', 'Q');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000009a1', 'piletero'), ('00000000-0000-0000-0000-0000000009b2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-0000000009a1', 'Hotel 9a-1'), ('10000000-0000-0000-0000-0000000009b2', 'Hotel 9a-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000009a1', '10000000-0000-0000-0000-0000000009a1'),
  ('00000000-0000-0000-0000-0000000009b2', '10000000-0000-0000-0000-0000000009b2');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9501, '10000000-0000-0000-0000-0000000009a1', 'Pisc 9a-1'), (9502, '10000000-0000-0000-0000-0000000009b2', 'Pisc 9a-2');
CREATE TEMP TABLE res (n INT PRIMARY KEY, r JSONB);
GRANT ALL ON res TO authenticated;
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);

-- Atajos: la Edge Function llama con el uid ya validado del token.
CREATE FUNCTION pg_temp.firmar(p_foto UUID, p_rep TEXT, p_bytes BIGINT, p_tipo TEXT DEFAULT 'image/jpeg',
                               p_limite INT DEFAULT 300, p_user UUID DEFAULT '00000000-0000-0000-0000-0000000009a1')
RETURNS JSONB LANGUAGE sql AS $$
  SELECT pileteria.fotos_firmar(p_user, p_foto, p_rep,
    'reportes/' || p_user || '/' || p_rep || '/' || p_foto || '.' || CASE p_tipo WHEN 'image/png' THEN 'png' ELSE 'jpg' END,
    'https://cdn.test/reportes/' || p_user || '/' || p_rep || '/' || p_foto || '.' || CASE p_tipo WHEN 'image/png' THEN 'png' ELSE 'jpg' END,
    p_tipo, p_bytes, p_limite) $$;

-- ---- La tabla y sus privilegios
SELECT has_table('pileteria', 'fotos_subidas', 'existe pileteria.fotos_subidas');
SELECT is((SELECT relrowsecurity FROM pg_class WHERE oid = 'pileteria.fotos_subidas'::regclass), true, 'con RLS activa');
SELECT is((SELECT count(*)::int FROM pg_policies WHERE schemaname = 'pileteria' AND tablename = 'fotos_subidas' AND permissive = 'PERMISSIVE'), 1, 'con una política explícita (SELECT propias)');
SELECT is(has_table_privilege('authenticated', 'pileteria.fotos_subidas', 'INSERT')
       OR has_table_privilege('authenticated', 'pileteria.fotos_subidas', 'UPDATE')
       OR has_table_privilege('authenticated', 'pileteria.fotos_subidas', 'DELETE'), false, 'authenticated no escribe directo');
SELECT is(has_table_privilege('authenticated', 'pileteria.fotos_subidas', 'SELECT'), true, 'authenticated lee (solo las suyas por RLS)');
SELECT is(has_table_privilege('anon', 'pileteria.fotos_subidas', 'SELECT'), false, 'anon no lee');

-- ---- Las funciones: SECURITY DEFINER, search_path vacío y solo service_role
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'pileteria' AND p.proname IN ('fotos_firmar', 'fotos_obtener', 'fotos_confirmar', 'fotos_descartar',
             'fotos_marcar_faltante', 'fotos_subidas_huerfanas', 'vincular_foto_declarada')
             AND p.prosecdef AND p.proconfig = ARRAY['search_path=""']), 7, 'las 7 funciones son SECURITY DEFINER con search_path vacío');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'pileteria' AND p.proname IN ('fotos_firmar', 'fotos_obtener', 'fotos_confirmar', 'fotos_descartar',
             'fotos_marcar_faltante', 'fotos_subidas_huerfanas', 'vincular_foto_declarada')
             AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('authenticated', p.oid, 'EXECUTE'))),
  0, 'ni anon ni authenticated las ejecutan');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           WHERE n.nspname = 'pileteria' AND p.proname LIKE 'fotos\_%' AND a.grantee = 0), 0, 'PUBLIC tampoco');
SELECT is((SELECT count(*)::int FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'pileteria' AND p.proname LIKE 'fotos\_%' AND has_function_privilege('service_role', p.oid, 'EXECUTE')),
  7, 'la service_role sí (las 7 funciones fotos_*)');

-- ---- fotos_firmar: idempotente (T-03), con la misma clave
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 5000)->>'resultado', 'firmada', 'primera firma: firmada');
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 5000)->>'clave',
  'reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-1/a0000000-0000-4000-8000-000000000001.jpg', 'la clave la arma el servidor y es la misma al repetir');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas WHERE foto_id = 'a0000000-0000-4000-8000-000000000001'), 1, 'repetir la firma no duplica el registro');
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 5000)->>'reemplazo', 'false', 'la misma firma no es un reemplazo');

-- Un pedido con otro tamaño antes de confirmar reemplaza al declarado.
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 7000)->>'reemplazo', 'true', 'otro tamaño antes de confirmar: reemplaza al declarado');
SELECT is((SELECT bytes_declarados FROM pileteria.fotos_subidas WHERE foto_id = 'a0000000-0000-4000-8000-000000000001'), 7000::bigint, 'y queda el nuevo tamaño');
-- Otro tipo cambia la extensión de la clave: avisa cuál era la anterior.
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 7000, 'image/png')->>'clave_anterior',
  'reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-1/a0000000-0000-4000-8000-000000000001.jpg', 'otro tipo: avisa la clave anterior para borrar su objeto');
SELECT is((SELECT clave FROM pileteria.fotos_subidas WHERE foto_id = 'a0000000-0000-4000-8000-000000000001'),
  'reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-1/a0000000-0000-4000-8000-000000000001.png', 'y la clave nueva queda registrada');
-- Mismo foto_id con otro reporte: conflicto.
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'otro-reporte', 7000, 'image/png')->>'resultado', 'conflicto', 'el mismo foto_id con otro reporte es un conflicto');
-- Otro piletero con el mismo foto_id no choca (la clave es por piletero).
SELECT is(pg_temp.firmar('a0000000-0000-4000-8000-000000000001', 'rep-9a-1', 100, 'image/jpeg', 300, '00000000-0000-0000-0000-0000000009b2')->>'resultado',
  'firmada', 'el mismo foto_id de otro piletero no choca');

-- ---- Límite de firmas por usuario: cuenta fotos nuevas de la última hora; reintentar no gasta cupo
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000001', 'rep-9a-2', 1, 'image/jpeg', 3)->>'resultado', 'firmada', 'límite 3: la 2.ª foto de P pasa (con la 1.ª de arriba)');
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000002', 'rep-9a-2', 1, 'image/jpeg', 3)->>'resultado', 'firmada', 'la 3.ª pasa');
UPDATE pileteria.fotos_subidas SET creada_en = now() - interval '50 minutes'
 WHERE piletero_id = '00000000-0000-0000-0000-0000000009a1' AND foto_id = 'a0000000-0000-4000-8000-000000000001';
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000003', 'rep-9a-2', 1, 'image/jpeg', 3)->>'resultado', 'limite', 'la 4.ª excede el límite');
SELECT ok((pg_temp.firmar('b0000000-0000-4000-8000-000000000003', 'rep-9a-2', 1, 'image/jpeg', 3)->>'retry_after')::int BETWEEN 590 AND 610,
  'con Retry-After = lo que falta para que la firma más vieja salga de la hora (~10 min)');
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000001', 'rep-9a-2', 1, 'image/jpeg', 3)->>'resultado', 'firmada', 'reintentar una foto del registro no gasta cupo');
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000003', 'rep-9a-2', 1, 'image/jpeg', 500)->>'resultado', 'firmada', 'una ráfaga mayor pasa con un límite mayor');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas WHERE foto_id = 'b0000000-0000-4000-8000-000000000003'), 1, 'y la foto rechazada antes no dejó fila');
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000004', 'rep-9a-2', 1, 'image/jpeg', 3, '00000000-0000-0000-0000-0000000009b2')->>'resultado',
  'firmada', 'el límite es por usuario: Q no lo comparte con P');

-- ---- fotos_confirmar sin reporte: «subida»; idempotente; desconocida: no_encontrada
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'c0000000-0000-4000-8000-0000000000ff')->>'resultado',
  'no_encontrada', 'confirmar una foto desconocida: no_encontrada');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009b2', 'b0000000-0000-4000-8000-000000000002')->>'resultado',
  'no_encontrada', 'un piletero no confirma la foto de otro');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000002')->>'resultado', 'subida', 'confirmar sin reporte: subida');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000002')->>'resultado', 'subida', 'repetir la confirmación da el mismo resultado');
SELECT isnt((SELECT subida_en FROM pileteria.fotos_subidas WHERE foto_id = 'b0000000-0000-4000-8000-000000000002' AND piletero_id = '00000000-0000-0000-0000-0000000009a1'),
  NULL, 'queda la hora de la subida');
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000002', 'rep-9a-2', 99)->>'resultado', 'subida', 'un «subir» de una foto confirmada responde que ya está subida (sin cambiar lo declarado)');
SELECT is((SELECT bytes_declarados FROM pileteria.fotos_subidas WHERE foto_id = 'b0000000-0000-4000-8000-000000000002' AND piletero_id = '00000000-0000-0000-0000-0000000009a1'),
  1::bigint, 'ya confirmada, el tamaño declarado no cambia');

-- ---- Llegue primero la que llegue: la foto subida antes del reporte queda vinculada al declararla submit_reporte_v2
SELECT pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000001');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 1, pileteria.submit_reporte_v2(9501, 'rep-9a-2', 'bueno', NULL, now(), '[]', '[]', '[]',
  '["b0000000-0000-4000-8000-000000000001", "b0000000-0000-4000-8000-000000000002", "b0000000-0000-4000-8000-000000000004"]');
RESET ROLE;
SELECT is((SELECT jsonb_object_agg(f->>'foto_id', f->>'estado') FROM res, jsonb_array_elements(r->'fotos') f WHERE n = 1),
  '{"b0000000-0000-4000-8000-000000000001": "vinculada", "b0000000-0000-4000-8000-000000000002": "vinculada", "b0000000-0000-4000-8000-000000000004": "pendiente"}'::jsonb,
  'las fotos ya subidas quedan vinculadas al declararse; la que no llegó, pendiente');
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 1), 1, 'fotos_pendientes = 1');
SELECT is((SELECT url FROM pileteria.reporte_imagenes WHERE foto_id = 'b0000000-0000-4000-8000-000000000001'),
  'https://cdn.test/reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-2/b0000000-0000-4000-8000-000000000001.jpg', 'con la URL armada por el servidor');
SELECT is((SELECT clave FROM pileteria.reporte_imagenes WHERE foto_id = 'b0000000-0000-4000-8000-000000000001'),
  'reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-2/b0000000-0000-4000-8000-000000000001.jpg', 'y la clave del objeto');
SELECT is((SELECT estado FROM pileteria.fotos_subidas WHERE foto_id = 'b0000000-0000-4000-8000-000000000001' AND piletero_id = '00000000-0000-0000-0000-0000000009a1'),
  'vinculada', 'el registro la da por vinculada');

-- Y al revés: la foto pendiente se vincula cuando se confirma después de que llegó el reporte.
SELECT is(pg_temp.firmar('b0000000-0000-4000-8000-000000000004', 'rep-9a-2', 10)->>'resultado', 'firmada', 'la foto pendiente se firma después del reporte');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000004')->>'resultado',
  'vinculada', 'confirmarla con el reporte ya llegado la deja vinculada');
SELECT is((SELECT estado_foto FROM pileteria.reporte_imagenes WHERE foto_id = 'b0000000-0000-4000-8000-000000000004'), 'vinculada', 'y la fila del reporte lo refleja');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 1)), 3,
  'ninguna foto se duplicó en el reporte');

-- ---- «faltante»: el registro la daba por vinculada y su objeto ya no está
SELECT is(pileteria.fotos_marcar_faltante('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000004')->>'resultado', 'faltante', 'marcar faltante');
SELECT is((SELECT estado_foto || '|' || (url IS NULL)::text || '|' || (clave IS NULL)::text FROM pileteria.reporte_imagenes WHERE foto_id = 'b0000000-0000-4000-8000-000000000004'),
  'pendiente|true|true', 'la fila del reporte vuelve a pendiente, sin URL ni clave');
SELECT is((SELECT estado FROM pileteria.fotos_subidas WHERE foto_id = 'b0000000-0000-4000-8000-000000000004' AND piletero_id = '00000000-0000-0000-0000-0000000009a1'),
  'firmada', 'y el registro a firmada (hay que subirla de nuevo)');
SELECT is(pileteria.fotos_marcar_faltante('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000004')->>'resultado', 'sin_cambios', 'repetirlo no cambia nada');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000004')->>'resultado', 'vinculada', 'subida de nuevo, se vincula otra vez');

-- ---- fotos_descartar: deja de contar como pendiente; con constancia; no revive; no pierde una foto vinculada
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 2, pileteria.submit_reporte_v2(9501, 'rep-9a-3', 'bueno', NULL, now(), '[]', '[]', '[]',
  '["d0000000-0000-4000-8000-000000000001", "d0000000-0000-4000-8000-000000000002"]');
RESET ROLE;
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 2), 2, 'el reporte nuevo espera 2 fotos');
SELECT pg_temp.firmar('d0000000-0000-4000-8000-000000000001', 'rep-9a-3', 5);
SELECT is(pileteria.fotos_descartar('00000000-0000-0000-0000-0000000009a1', 'd0000000-0000-4000-8000-000000000001')->>'resultado', 'descartada', 'descartar una foto firmada');
SELECT is(pileteria.fotos_descartar('00000000-0000-0000-0000-0000000009a1', 'd0000000-0000-4000-8000-000000000001')->>'clave',
  'reportes/00000000-0000-0000-0000-0000000009a1/rep-9a-3/d0000000-0000-4000-8000-000000000001.jpg', 'devuelve la clave para que se borre el objeto (también al repetir)');
SELECT is((SELECT estado_foto FROM pileteria.reporte_imagenes WHERE foto_id = 'd0000000-0000-4000-8000-000000000001'), 'descartada', 'la fila del reporte queda descartada');
SELECT is((SELECT count(*)::int FROM pileteria.reporte_imagenes WHERE reporte_id = (SELECT (r->>'reporte_id')::bigint FROM res WHERE n = 2) AND estado_foto = 'pendiente'),
  1, 'y deja de contar como pendiente (queda 1)');
SELECT is(pg_temp.firmar('d0000000-0000-4000-8000-000000000001', 'rep-9a-3', 5)->>'resultado', 'descartada', 'una foto descartada no se vuelve a firmar');
SELECT is(pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'd0000000-0000-4000-8000-000000000001')->>'resultado', 'descartada', 'ni se confirma');
-- Descartar antes de que exista el registro ni el reporte: constancia igual, y el reporte que llega después la da por descartada.
SELECT is(pileteria.fotos_descartar('00000000-0000-0000-0000-0000000009a1', 'd0000000-0000-4000-8000-000000000003')->>'resultado', 'descartada', 'descartar una foto que nunca se firmó');
SELECT is((SELECT estado FROM pileteria.fotos_subidas WHERE foto_id = 'd0000000-0000-4000-8000-000000000003'), 'descartada', 'deja constancia en el registro');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009a1', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 3, pileteria.submit_reporte_v2(9501, 'rep-9a-4', 'bueno', NULL, now(), '[]', '[]', '[]',
  '["d0000000-0000-4000-8000-000000000003"]');
RESET ROLE;
SELECT is((SELECT r->'fotos'->0->>'estado' FROM res WHERE n = 3), 'descartada', 'el reporte que declara una foto ya descartada la recibe descartada');
SELECT is((SELECT (r->>'fotos_pendientes')::int FROM res WHERE n = 3), 0, 'sin fotos pendientes');
-- Una vinculada no se pierde.
SELECT is(pileteria.fotos_descartar('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000001')->>'resultado', 'vinculada', 'descartar una foto ya vinculada no la descarta');
SELECT is((SELECT estado_foto FROM pileteria.reporte_imagenes WHERE foto_id = 'b0000000-0000-4000-8000-000000000001'), 'vinculada', 'la foto sigue vinculada con su URL');
-- Otro piletero no puede descartar la foto de P (no toca sus filas).
SELECT pileteria.fotos_descartar('00000000-0000-0000-0000-0000000009b2', 'd0000000-0000-4000-8000-000000000002');
SELECT is((SELECT estado_foto FROM pileteria.reporte_imagenes WHERE foto_id = 'd0000000-0000-4000-8000-000000000002'), 'pendiente', 'un piletero no descarta las fotos de otro');

-- ---- Huérfanas: una foto subida y sin vincular no lo es antes del plazo ni si ya existe un reporte con su clave
SELECT pg_temp.firmar('e0000000-0000-4000-8000-000000000001', 'rep-sin-reporte-1', 5);
SELECT pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'e0000000-0000-4000-8000-000000000001');
SELECT pg_temp.firmar('e0000000-0000-4000-8000-000000000002', 'rep-sin-reporte-2', 5);
SELECT pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'e0000000-0000-4000-8000-000000000002');
SELECT pg_temp.firmar('e0000000-0000-4000-8000-000000000003', 'rep-9a-3', 5);
SELECT pileteria.fotos_confirmar('00000000-0000-0000-0000-0000000009a1', 'e0000000-0000-4000-8000-000000000003');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas_huerfanas() WHERE foto_id::text LIKE 'e0000000%'), 0,
  'una foto subida y sin vincular no figura como huérfana antes del plazo');
UPDATE pileteria.fotos_subidas SET subida_en = now() - interval '2 days' WHERE foto_id::text LIKE 'e0000000%';
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas_huerfanas() WHERE foto_id::text LIKE 'e0000000%'), 0, 'a los 2 días todavía no (plazo de 3)');
UPDATE pileteria.fotos_subidas SET subida_en = now() - interval '4 days' WHERE foto_id::text LIKE 'e0000000%';
SELECT is((SELECT array_agg(foto_id::text ORDER BY foto_id::text) FROM pileteria.fotos_subidas_huerfanas() WHERE foto_id::text LIKE 'e0000000%'),
  ARRAY['e0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002'],
  'pasado el plazo figuran las que no tienen reporte; la que tiene un reporte con su clave, nunca');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas_huerfanas(interval '40 days') WHERE foto_id::text LIKE 'e0000000%'), 0, 'el plazo es un parámetro (40 días: ninguna)');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas_huerfanas() WHERE estado IN ('vinculada', 'descartada')), 0, 'una foto vinculada o descartada nunca es huérfana');

-- ---- RLS: cada piletero lee solo su registro; nadie escribe directo
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000009b2', true);
SET LOCAL ROLE authenticated;
INSERT INTO res SELECT 10, to_jsonb((SELECT count(*) FROM pileteria.fotos_subidas));
INSERT INTO res SELECT 11, to_jsonb((SELECT count(*) FROM pileteria.fotos_subidas WHERE piletero_id = '00000000-0000-0000-0000-0000000009a1'));
RESET ROLE;
SELECT is((SELECT r FROM res WHERE n = 10), '3'::jsonb, 'Q ve solo sus 3 filas de registro (las suyas, no las de P)');
SELECT is((SELECT r FROM res WHERE n = 11), '0'::jsonb, 'Q no ve las de P');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, estado) VALUES ('00000000-0000-0000-0000-0000000009b2', gen_random_uuid(), 'descartada')$$,
  '42501', NULL, 'authenticated no inserta directo en el registro');
SELECT throws_ok($$SELECT pileteria.fotos_firmar('00000000-0000-0000-0000-0000000009b2', gen_random_uuid(), 'r', 'c', 'u', 'image/png', 1, 10)$$,
  '42501', NULL, 'ni llama a las funciones del registro');
RESET ROLE;
-- La service_role sí las llama.
SET LOCAL ROLE service_role;
SELECT is(pileteria.fotos_obtener('00000000-0000-0000-0000-0000000009a1', 'b0000000-0000-4000-8000-000000000001')->>'estado', 'vinculada', 'la service_role lee el registro por fotos_obtener');
RESET ROLE;
SELECT is(pileteria.fotos_obtener('00000000-0000-0000-0000-0000000009a1', 'c0000000-0000-4000-8000-0000000000ff'), NULL, 'fotos_obtener de una foto desconocida: NULL');

-- ---- Lo que no cambia: el insert viejo de reporte_imagenes (URL permitida, sin foto_id) sigue vinculado y el disparador no lo toca
SELECT is((SELECT count(*)::int FROM pg_trigger WHERE tgrelid = 'pileteria.reporte_imagenes'::regclass AND tgname = 'trg_vincular_foto_declarada' AND NOT tgisinternal),
  1, 'el disparador de vínculo existe en reporte_imagenes');
SELECT is((SELECT tgtype & 1 FROM pg_trigger WHERE tgname = 'trg_vincular_foto_declarada'), 1, 'es por fila');
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, client_local_id) OVERRIDING SYSTEM VALUE
  VALUES (950001, 9501, '00000000-0000-0000-0000-0000000009a1', 'rep-viejo');
INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (950001, 'http://sb.test/storage/v1/object/public/reportes/viejo.jpg');
SELECT is((SELECT estado_foto || '|' || (foto_id IS NULL)::text FROM pileteria.reporte_imagenes WHERE reporte_id = 950001), 'vinculada|true',
  'la vía vieja sigue igual: vinculada y sin foto_id');

SELECT * FROM finish();
ROLLBACK;
