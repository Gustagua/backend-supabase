-- pgTAP: #100. El servidor reemplaza una foto declarada por otra del mismo reporte (Decisión de Cristian del 22/12/2026):
-- pileteria.fotos_reemplazar (la llama sign-upload v3, «reemplazar»). La vieja deja de esperarse sin contar como «no se pudo
-- enviar»; la nueva queda declarada y se vincula al confirmarse. Idempotente, en cualquier orden respecto de la subida de la
-- nueva y de la llegada del reporte; una vinculada no se reemplaza; cada piletero solo sobre sus reportes.
BEGIN;
SELECT plan(37);

-- ---- Fixtures: piletero P (cuenta 1), piletero Q (cuenta 2).
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000009a1'), ('00000000-0000-0000-0000-0000000009b2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000009a1', 'P'), ('00000000-0000-0000-0000-0000000009b2', 'Q');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000009a1', 'piletero'), ('00000000-0000-0000-0000-0000000009b2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-0000000009a1', 'Hotel 9n-1'), ('10000000-0000-0000-0000-0000000009b2', 'Hotel 9n-2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000009a1', '10000000-0000-0000-0000-0000000009a1'),
  ('00000000-0000-0000-0000-0000000009b2', '10000000-0000-0000-0000-0000000009b2');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9511, '10000000-0000-0000-0000-0000000009a1', 'Pisc 9n-1'), (9512, '10000000-0000-0000-0000-0000000009b2', 'Pisc 9n-2');

-- Ids cortos: foto(n) = c0000000-…-00000000000n.
CREATE FUNCTION pg_temp.foto(n INT) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('c0000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
CREATE FUNCTION pg_temp.p() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '00000000-0000-0000-0000-0000000009a1'::uuid $$;
CREATE FUNCTION pg_temp.q() RETURNS uuid LANGUAGE sql IMMUTABLE AS $$ SELECT '00000000-0000-0000-0000-0000000009b2'::uuid $$;
CREATE FUNCTION pg_temp.reporte(p_local TEXT, p_fotos INT[], p_piscina BIGINT DEFAULT 9511, p_user UUID DEFAULT pg_temp.p())
RETURNS JSONB LANGUAGE plpgsql AS $$
BEGIN
  PERFORM set_config('request.jwt.claim.sub', p_user::text, true);
  RETURN pileteria.submit_reporte_v2(p_piscina, p_local, p_fotos => (
    SELECT coalesce(jsonb_agg(pg_temp.foto(n) ORDER BY ord), '[]') FROM unnest(p_fotos) WITH ORDINALITY AS u(n, ord)));
END $$;
CREATE FUNCTION pg_temp.firmar(n INT, p_local TEXT) RETURNS text LANGUAGE sql AS $$
  SELECT pileteria.fotos_firmar(pg_temp.p(), pg_temp.foto(n), p_local, 'reportes/p/' || p_local || '/' || n || '.jpg',
    'https://cdn.test/reportes/p/' || p_local || '/' || n || '.jpg', 'image/jpeg', 100, 1000)->>'resultado' $$;
CREATE FUNCTION pg_temp.confirmar(n INT) RETURNS text LANGUAGE sql AS $$
  SELECT pileteria.fotos_confirmar(pg_temp.p(), pg_temp.foto(n))->>'resultado' $$;
CREATE FUNCTION pg_temp.reemplazar(vieja INT, nueva INT, p_local TEXT, p_user UUID DEFAULT pg_temp.p()) RETURNS text LANGUAGE sql AS $$
  SELECT pileteria.fotos_reemplazar(p_user, pg_temp.foto(vieja), pg_temp.foto(nueva), p_local)->>'resultado' $$;
-- Fotos del reporte como «n:estado», en orden de n.
CREATE FUNCTION pg_temp.fotos(p_local TEXT, p_user UUID DEFAULT pg_temp.p()) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(string_agg(right(ri.foto_id::text, 4)::int || ':' || ri.estado_foto, ' ' ORDER BY ri.foto_id), '')
  FROM pileteria.reporte_imagenes ri JOIN pileteria.reportes r ON r.id = ri.reporte_id
  WHERE r.piletero_id = p_user AND r.client_local_id = p_local $$;

-- ---- Seguridad
SELECT is((SELECT count(*)::int FROM pg_proc WHERE oid IN ('pileteria.fotos_reemplazar(uuid,uuid,uuid,text)'::regprocedure,
    'pileteria.aplicar_reemplazo_foto(uuid,bigint,uuid)'::regprocedure) AND prosecdef AND proconfig = ARRAY['search_path=""']), 2,
  'SECURITY DEFINER con search_path vacío');
SELECT is(has_function_privilege('authenticated', 'pileteria.fotos_reemplazar(uuid,uuid,uuid,text)', 'EXECUTE')
       OR has_function_privilege('anon', 'pileteria.fotos_reemplazar(uuid,uuid,uuid,text)', 'EXECUTE'), false,
  'solo el servidor (sign-upload) la ejecuta');

-- ---- 1. Reporte ya enviado, la nueva todavía no se pidió (la firma llega después)
SELECT pg_temp.reporte('r1', '{1,2}');
SELECT pg_temp.firmar(1, 'r1');
SELECT is(pg_temp.reemplazar(1, 3, 'r1'), 'reemplazada', 'reemplazar una declarada y sin llegar');
SELECT is(pg_temp.fotos('r1'), '2:pendiente 3:pendiente', 'la vieja deja de esperarse (sin «descartada») y la nueva queda declarada');
SELECT is(pg_temp.reemplazar(1, 3, 'r1'), 'reemplazada', 'repetirlo da lo mismo');
SELECT is(pg_temp.fotos('r1'), '2:pendiente 3:pendiente', 'y no duplica ni cambia nada');
SELECT is(pg_temp.firmar(1, 'r1'), 'descartada', 'la vieja no se vuelve a firmar');
SELECT is(pg_temp.confirmar(1), 'descartada', 'ni a confirmar');
SELECT is(pg_temp.firmar(3, 'r1'), 'firmada', 'la nueva se firma');
SELECT is(pg_temp.confirmar(3), 'vinculada', 'y se vincula al confirmarse');
SELECT is(pg_temp.fotos('r1'), '2:pendiente 3:vinculada', 'queda vinculada en su reporte');
SELECT is(pg_temp.reemplazar(1, 3, 'r1'), 'reemplazada', 'repetirlo con la nueva ya vinculada da lo mismo');
SELECT is(pg_temp.reporte('r1', '{1,2}')->'fotos_pendientes', '1'::jsonb, 'reenviar el reporte con la lista vieja no revive la vieja');
SELECT is(pg_temp.fotos('r1'), '2:pendiente 3:vinculada', 'ni duplica la nueva');

-- ---- 2. La nueva ya se había subido antes del reemplazo
SELECT pg_temp.reporte('r2', '{11}');
SELECT pg_temp.firmar(12, 'r2');
SELECT is(pg_temp.confirmar(12), 'subida', 'la nueva sube antes de reemplazar: todavía sin declarar');
SELECT is(pg_temp.reemplazar(11, 12, 'r2'), 'reemplazada', 'reemplazar después');
SELECT is(pg_temp.fotos('r2'), '12:vinculada', 'queda vinculada en el acto y el reporte completo');
SELECT is((SELECT estado FROM pileteria.fotos_subidas WHERE piletero_id = pg_temp.p() AND foto_id = pg_temp.foto(12)), 'vinculada',
  'y el registro la da por vinculada');

-- ---- 3. El reporte todavía no llegó (llega después, con la lista vieja o con las dos)
SELECT is(pg_temp.reemplazar(21, 22, 'r3'), 'reemplazada', 'sin reporte todavía: se anota');
SELECT is((pg_temp.reporte('r3', '{21,23}')->'fotos_pendientes')::int, 2, 'al llegar el reporte con la lista vieja quedan 2 pendientes');
SELECT is(pg_temp.fotos('r3'), '22:pendiente 23:pendiente', 'declara la nueva en lugar de la vieja');
SELECT is(pg_temp.reemplazar(31, 32, 'r4'), 'reemplazada', 'otra, con la nueva subida antes del reporte');
SELECT pg_temp.firmar(32, 'r4');
SELECT pg_temp.confirmar(32);
SELECT pg_temp.reporte('r4', '{31,32}');
SELECT is(pg_temp.fotos('r4'), '32:vinculada', 'con las dos en la lista queda solo la nueva, vinculada');

-- ---- 4. Dos reemplazos seguidos (en el orden que sea)
SELECT pg_temp.reporte('r5', '{41}');
SELECT is(pg_temp.reemplazar(42, 43, 'r5'), 'reemplazada', 'llega primero el segundo reemplazo');
SELECT is(pg_temp.reemplazar(41, 42, 'r5'), 'reemplazada', 'y después el primero');
SELECT is(pg_temp.fotos('r5'), '43:pendiente', 'queda solo la última');
SELECT is(pg_temp.reemplazar(43, 41, 'r5'), 'conflicto', 'no se arma un ciclo');
SELECT is(pg_temp.reemplazar(41, 44, 'r5'), 'conflicto', 'una vieja ya reemplazada no se reemplaza por otra distinta');

-- ---- 5. Lo que no se reemplaza
SELECT pg_temp.reporte('r6', '{51,52}');
SELECT pg_temp.firmar(51, 'r6');
SELECT pg_temp.confirmar(51);
SELECT is(pg_temp.reemplazar(51, 53, 'r6'), 'vinculada', 'una foto ya vinculada no se reemplaza');
SELECT is(pg_temp.fotos('r6'), '51:vinculada 52:pendiente', 'y no cambia nada');
SELECT pileteria.fotos_descartar(pg_temp.p(), pg_temp.foto(52));
SELECT is(pg_temp.reemplazar(52, 53, 'r6'), 'descartada', 'una descartada con constancia tampoco');
SELECT is(pg_temp.reemplazar(61, 62, 'r1') || ' ' || pg_temp.reemplazar(2, 63, 'r2'), 'reemplazada conflicto',
  'la vieja tiene que ser del reporte que se nombra');

-- La nueva descartada antes del reemplazo: ocupa el lugar y queda con su constancia.
SELECT pg_temp.reporte('r7', '{71}');
SELECT pileteria.fotos_descartar(pg_temp.p(), pg_temp.foto(72));
SELECT pg_temp.reemplazar(71, 72, 'r7');
SELECT is(pg_temp.fotos('r7'), '72:descartada', 'si la nueva ya se había descartado, se muestra esa constancia');

-- ---- 6. Dueño: otro piletero no toca el reporte ajeno
SELECT pg_temp.reporte('r8', '{81}');
SELECT is(pg_temp.reemplazar(81, 82, 'r8', pg_temp.q()), 'sin_acceso', 'otro piletero: sin acceso');
SELECT is(pg_temp.fotos('r8'), '81:pendiente', 'el reporte ajeno no cambia');
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas WHERE piletero_id = pg_temp.q()), 0, 'ni queda registro a su nombre');

-- ---- 7. La vieja reemplazada no cuenta como huérfana
UPDATE pileteria.fotos_subidas SET creada_en = now() - interval '10 days' WHERE piletero_id = pg_temp.p();
SELECT is((SELECT count(*)::int FROM pileteria.fotos_subidas_huerfanas(interval '3 days') WHERE foto_id = pg_temp.foto(1)), 0,
  'la vieja no aparece en las huérfanas');

SELECT * FROM finish();
ROLLBACK;
