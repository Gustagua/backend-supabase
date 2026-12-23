-- pgTAP: issue #103. Una cuenta desactivada (worker.profiles.activo = false) no lee ni envía datos.
--   - No tiene roles ni cuentas para el servidor (has_role, has_any_role, my_cuenta_ids), así que la toman la RLS y las RPC.
--   - La política restrictiva `solo_cuenta_activa` cubre además lo que las políticas permiten sin pasar por esos ayudantes
--     (filas propias por auth.uid(), catálogos abiertos, storage). Queda solo la lectura de su propia fila de perfil.
--   - submit_reporte_v2, registrar_ingreso, add_product_to_report y get_catalog_changes dicen `cuenta_desactivada`.
--   - Bloquea solo activo = false: sin fila en worker.profiles todo sigue igual. Reactivar devuelve todo como estaba.
BEGIN;
SELECT plan(63);

-- ───────────────────────────── Fixtures (como postgres; todo se revierte al final) ─────────────────────────────
-- a1 admin · b1 supervisor · c1 piletero · c2 piletero activo (control), los tres últimos con la cuenta 103-A
-- d1 usuario del portal de clientes (clients.cuenta_usuarios), SIN fila en worker.profiles: es el único caso posible de «sin
-- fila», porque los roles y las cuentas de trabajador cuelgan del perfil por FK.
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000103a1'), ('00000000-0000-0000-0000-0000000103b1'), ('00000000-0000-0000-0000-0000000103c1'),
  ('00000000-0000-0000-0000-0000000103c2'), ('00000000-0000-0000-0000-0000000103d1');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000103a1', 'Admin103'), ('00000000-0000-0000-0000-0000000103b1', 'Sup103'),
  ('00000000-0000-0000-0000-0000000103c1', 'Pil103'), ('00000000-0000-0000-0000-0000000103c2', 'Control103');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000103a1', 'admin'), ('00000000-0000-0000-0000-0000000103b1', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000103c1', 'piletero'), ('00000000-0000-0000-0000-0000000103c2', 'piletero')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-000000010301', 'Hotel 103-A');
INSERT INTO worker.user_cuentas (user_id, cuenta_id)
  SELECT u::uuid, '10000000-0000-0000-0000-000000010301' FROM unnest(ARRAY[
    '00000000-0000-0000-0000-0000000103b1', '00000000-0000-0000-0000-0000000103c1',
    '00000000-0000-0000-0000-0000000103c2']) AS u;
INSERT INTO clients.cuenta_usuarios (cuenta_id, user_id)
  SELECT '10000000-0000-0000-0000-000000010301', u::uuid FROM unnest(ARRAY[
    '00000000-0000-0000-0000-0000000103c1', '00000000-0000-0000-0000-0000000103d1']) AS u;
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (10301, '10000000-0000-0000-0000-000000010301', 'Pisc 103');
INSERT INTO stock.categorias (id, nombre) OVERRIDING SYSTEM VALUE VALUES (10301, 'Cat 103');
INSERT INTO stock.items (id, categoria_id, nombre) OVERRIDING SYSTEM VALUE VALUES (10301, 10301, 'Cloro 103');
INSERT INTO pileteria.tareas (id, nombre) OVERRIDING SYSTEM VALUE VALUES (10301, 'Tarea 103');
INSERT INTO pileteria.tareas_piscina (id, piscina_id, tarea_id, tipo_frecuencia) OVERRIDING SYSTEM VALUE VALUES (10301, 10301, 10301, 'diaria');
INSERT INTO notifications.task_notification_config (tarea_piscina_id, tipo_frecuencia, intervalo, enabled)
  VALUES (10301, 'diaria', 1, true)
  ON CONFLICT (tarea_piscina_id) DO UPDATE SET enabled = true, tipo_frecuencia = 'diaria', intervalo = 1, ultima_ejecucion = NULL;
INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (10301, 'Preset 103');
-- Un reporte propio del piletero c1 (con un producto) y uno del supervisor, para que haya algo que leer.
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, client_local_id, realizado_en) OVERRIDING SYSTEM VALUE VALUES
  (10301, 10301, '00000000-0000-0000-0000-0000000103c1', '103-previo', now()),
  (10302, 10301, '00000000-0000-0000-0000-0000000103b1', '103-sup', now());
INSERT INTO pileteria.reporte_items (reporte_id, item_id, cantidad_usada) VALUES (10301, 10301, 1);
INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, "timestamp")
  VALUES ('20000000-0000-0000-0000-000000010301', '00000000-0000-0000-0000-0000000103c1',
          '10000000-0000-0000-0000-000000010301', 'entrada', now() - interval '8 hours');
INSERT INTO notifications.notifications (recipient_id, title, body)
  SELECT u::uuid, 't103', 'b' FROM unnest(ARRAY['00000000-0000-0000-0000-0000000103a1', '00000000-0000-0000-0000-0000000103b1',
    '00000000-0000-0000-0000-0000000103c1']) AS u;
INSERT INTO notifications.user_preferences (user_id)
  SELECT u::uuid FROM unnest(ARRAY['00000000-0000-0000-0000-0000000103a1', '00000000-0000-0000-0000-0000000103b1',
    '00000000-0000-0000-0000-0000000103c1']) AS u
  ON CONFLICT (user_id) DO NOTHING;
INSERT INTO storage.objects (bucket_id, name, owner) VALUES
  ('reportes', 'reportes/103/propia.jpg', '00000000-0000-0000-0000-0000000103c1');

-- ───────────────────────────── Ayudantes ─────────────────────────────
CREATE SCHEMA t103;
-- Tablas de los schemas de negocio (y storage.objects) en las que el usuario actual ve al menos una fila.
CREATE FUNCTION t103.visibles() RETURNS text[] LANGUAGE plpgsql AS $$
DECLARE t record; n bigint; v text[] := '{}';
BEGIN
  FOR t IN
    SELECT s.nspname, c.relname FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace
    WHERE c.relkind = 'r' AND s.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications','ops','storage')
      AND (s.nspname <> 'storage' OR c.relname = 'objects')
    ORDER BY 1, 2
  LOOP
    BEGIN
      EXECUTE format('SELECT count(*) FROM %I.%I', t.nspname, t.relname) INTO n;
    EXCEPTION WHEN insufficient_privilege THEN
      n := 0;
    END;
    IF n > 0 THEN v := v || (t.nspname || '.' || t.relname); END IF;
  END LOOP;
  RETURN v;
END $$;
-- {SQLSTATE, mensaje} del error de una llamada (NULL si no falla; en ese caso lo hecho se deshace igual con el ROLLBACK).
CREATE FUNCTION t103.err(p_sql text) RETURNS text[] LANGUAGE plpgsql AS $$
DECLARE s text; m text;
BEGIN
  EXECUTE p_sql;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS s = RETURNED_SQLSTATE, m = MESSAGE_TEXT;
  RETURN ARRAY[s, m];
END $$;
-- Filas que toca una modificación.
CREATE FUNCTION t103.filas(p_sql text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE n bigint;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
-- Lo que el servidor le reconoce al usuario del JWT: roles y cantidad de cuentas.
CREATE FUNCTION t103.identidad() RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws('|', public.is_admin(), public.is_piletero(), public.is_supervisor_pileteria(),
    public.has_role('supervisor_pileteria'), public.has_any_role(ARRAY['admin','piletero','supervisor_pileteria','gestor_stock']),
    (SELECT count(*) FROM public.my_cuenta_ids()));
$$;
GRANT USAGE ON SCHEMA t103 TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA t103 TO authenticated;

CREATE FUNCTION t103.como(p_sufijo text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000103' || p_sufijo, true);
$$;
GRANT EXECUTE ON FUNCTION t103.como(text) TO authenticated;

-- Foto de lo que ve cada uno antes de desactivarlos (para comparar al reactivar).
CREATE TEMP TABLE antes (quien text PRIMARY KEY, identidad text, visibles text[]);
GRANT ALL ON antes TO authenticated;
SET LOCAL ROLE authenticated;
SELECT t103.como('c1'); INSERT INTO antes VALUES ('c1', t103.identidad(), t103.visibles());
SELECT t103.como('b1'); INSERT INTO antes VALUES ('b1', t103.identidad(), t103.visibles());
SELECT t103.como('a1'); INSERT INTO antes VALUES ('a1', t103.identidad(), t103.visibles());
RESET ROLE;
SELECT is((SELECT identidad FROM antes WHERE quien = 'c1'), 'f|t|f|f|t|1', 'activo: el piletero tiene su rol y su cuenta');
SELECT is((SELECT identidad FROM antes WHERE quien = 'b1'), 'f|f|t|t|t|1', 'activo: el supervisor tiene su rol y su cuenta');
SELECT is((SELECT identidad FROM antes WHERE quien = 'a1'), 't|f|t|f|t|0', 'activo: el admin es admin');

UPDATE worker.profiles SET activo = false WHERE id IN ('00000000-0000-0000-0000-0000000103a1',
  '00000000-0000-0000-0000-0000000103b1', '00000000-0000-0000-0000-0000000103c1');

-- ───────────────────────────── Sin roles, sin cuentas y sin filas ─────────────────────────────
SET LOCAL ROLE authenticated;
SELECT t103.como('c1');
SELECT is(t103.identidad(), 'f|f|f|f|f|0', 'piletero desactivado: ningún rol ni cuenta');
SELECT is(t103.visibles(), ARRAY['worker.profiles'], 'piletero desactivado: no ve ninguna fila, salvo su propio perfil');
SELECT is((SELECT array_agg(nombre) FROM worker.profiles), ARRAY['Pil103'], '… y de perfiles, solo el suyo');
SELECT t103.como('b1');
SELECT is(t103.identidad(), 'f|f|f|f|f|0', 'supervisor desactivado: ningún rol ni cuenta');
SELECT is(t103.visibles(), ARRAY['worker.profiles'], 'supervisor desactivado: no ve ninguna fila, salvo su propio perfil');
SELECT is((SELECT array_agg(nombre) FROM worker.profiles), ARRAY['Sup103'], '… y no ve los perfiles de su equipo');
SELECT t103.como('a1');
SELECT is(t103.identidad(), 'f|f|f|f|f|0', 'admin desactivado: ningún rol ni cuenta');
SELECT is(t103.visibles(), ARRAY['worker.profiles'], 'admin desactivado: no ve ninguna fila, salvo su propio perfil');
SELECT is((SELECT array_agg(nombre) FROM worker.profiles), ARRAY['Admin103'], '… y de perfiles, solo el suyo');

-- ───────────────────────────── Escrituras directas ─────────────────────────────
SELECT t103.como('c1');
SELECT is((t103.err($$INSERT INTO pileteria.reportes (piscina_id, piletero_id) VALUES (10301, public.current_uid())$$))[1],
  '42501', 'piletero desactivado: no inserta un reporte');
SELECT is((t103.err($$INSERT INTO pileteria.reporte_items (reporte_id, item_id, cantidad_usada) VALUES (10301, 10301, 1)$$))[1],
  '42501', '… ni suma productos a su reporte');
SELECT is((t103.err($$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo)
    VALUES (gen_random_uuid(), public.current_uid(), '10000000-0000-0000-0000-000000010301', 'entrada')$$))[1],
  '42501', '… ni un ingreso');
SELECT is((t103.err($$INSERT INTO storage.objects (bucket_id, name, owner) VALUES ('reportes', 'reportes/103/nueva.jpg', public.current_uid())$$))[1],
  '42501', '… ni sube una foto al Storage');
SELECT is(t103.filas($$DELETE FROM storage.objects WHERE name = 'reportes/103/propia.jpg'$$), 0::bigint, '… ni borra la suya');
SELECT is((t103.err($$UPDATE worker.profiles SET nombre = 'X' WHERE id = public.current_uid()$$))[1],
  '42501', '… ni edita su perfil');
SELECT is(t103.filas($$UPDATE notifications.notifications SET read_at = now() WHERE recipient_id = public.current_uid()$$),
  0::bigint, '… ni marca sus notificaciones');
SELECT is((t103.err($$INSERT INTO notifications.user_preferences (user_id) VALUES (public.current_uid())
    ON CONFLICT (user_id) DO UPDATE SET device_info = '{}'::jsonb$$))[1], '42501', '… ni escribe sus preferencias');
SELECT t103.como('b1');
SELECT is(t103.filas($$UPDATE pileteria.reportes SET observaciones = 'x' WHERE id = 10301$$), 0::bigint,
  'supervisor desactivado: no revisa reportes');
SELECT is((t103.err($$INSERT INTO pileteria.task_presets (nombre) VALUES ('nuevo')$$))[1], '42501', '… ni crea presets');
SELECT is((t103.err($$SELECT pileteria.aplicar_preset(10301, 10301)$$))[1], '42501', '… ni aplica un preset');
SELECT is((t103.err($$SELECT * FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-000000010301', now() - interval '1 day', now())$$))[1],
  '42501', '… ni lee estadísticas');
SELECT is((t103.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000103c2', '{"nombre":"X"}'::jsonb)$$))[1],
  '42501', '… ni edita a su equipo');
SELECT t103.como('a1');
SELECT is(t103.filas($$DELETE FROM pileteria.ingresos WHERE cuenta_id = '10000000-0000-0000-0000-000000010301'$$), 0::bigint,
  'admin desactivado: no borra ingresos (política que mira worker.user_roles directo)');
SELECT is(t103.filas($$UPDATE pileteria.ingresos SET latitud = 1 WHERE cuenta_id = '10000000-0000-0000-0000-000000010301'$$), 0::bigint,
  '… ni los modifica');
SELECT is((t103.err($$SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000103a1', '{"activo":true}'::jsonb)$$))[1],
  '42501', '… ni se reactiva a sí mismo');

-- ───────────────────────────── RPC del envío: código cuenta_desactivada (PT403) ─────────────────────────────
SELECT t103.como('c1');
SELECT is(t103.err($$SELECT pileteria.submit_reporte_v2(10301, '103-nuevo')$$), ARRAY['PT403', 'cuenta_desactivada'],
  'submit_reporte_v2: cuenta_desactivada');
SELECT is(t103.err($$SELECT pileteria.submit_reporte_v2(10301, '103-previo')$$), ARRAY['PT403', 'cuenta_desactivada'],
  'submit_reporte_v2: tampoco el reintento de un reporte que ya estaba (no lee ni suma fotos)');
SELECT is(t103.err($$SELECT pileteria.registrar_ingreso(gen_random_uuid(), 'entrada', '10000000-0000-0000-0000-000000010301', now())$$),
  ARRAY['PT403', 'cuenta_desactivada'], 'registrar_ingreso: cuenta_desactivada');
SELECT is(t103.err($$SELECT pileteria.registrar_ingreso('20000000-0000-0000-0000-000000010301', 'entrada', '10000000-0000-0000-0000-000000010301', now())$$),
  ARRAY['PT403', 'cuenta_desactivada'], 'registrar_ingreso: tampoco el reintento de una entrada que ya estaba');
SELECT is((SELECT r ->> 'success' || '|' || (r ->> 'error') FROM pileteria.add_product_to_report(10301, 10301, 2, 'Cloro', NULL, now(), '103-op') AS r),
  'false|cuenta_desactivada', 'add_product_to_report: success=false, error=cuenta_desactivada (contrato §6)');
SELECT is((SELECT r ->> 'can_add' || '|' || (r ->> 'reason') FROM pileteria.can_add_product_to_report(10301) AS r),
  'false|cuenta_desactivada', 'can_add_product_to_report: no');
SELECT is(t103.err($$SELECT pileteria.get_catalog_changes(NULL)$$), ARRAY['PT403', 'cuenta_desactivada'],
  'get_catalog_changes: cuenta_desactivada (falla, así el teléfono no avanza el cursor)');
SELECT t103.como('b1');
SELECT is(t103.err($$SELECT pileteria.submit_reporte_v2(10301, '103-sup-nuevo')$$), ARRAY['PT403', 'cuenta_desactivada'],
  'submit_reporte_v2: supervisor desactivado, cuenta_desactivada');
SELECT t103.como('a1');
SELECT is(t103.err($$SELECT pileteria.submit_reporte_v2(10301, '103-admin-nuevo')$$), ARRAY['PT403', 'cuenta_desactivada'],
  'submit_reporte_v2: admin desactivado, cuenta_desactivada');
SELECT is(t103.err($$SELECT pileteria.registrar_ingreso(gen_random_uuid(), 'entrada', '10000000-0000-0000-0000-000000010301', now())$$),
  ARRAY['PT403', 'cuenta_desactivada'], 'registrar_ingreso: admin desactivado, cuenta_desactivada');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM pileteria.reportes WHERE piscina_id = 10301), 2, 'no quedó ningún reporte nuevo');
SELECT is((SELECT count(*)::int FROM pileteria.ingresos WHERE cuenta_id = '10000000-0000-0000-0000-000000010301'), 1, 'ni ningún ingreso');
SELECT is((SELECT cantidad_usada FROM pileteria.reporte_items WHERE reporte_id = 10301), 1::numeric, 'ni se sumaron productos');

-- ───────────────────────────── Avisos: una cuenta desactivada no es destinataria ─────────────────────────────
SELECT ok(NOT ('00000000-0000-0000-0000-0000000103c1' = ANY (worker.get_users_by_role_for_cuenta('10000000-0000-0000-0000-000000010301', 'piletero'))),
  'get_users_by_role_for_cuenta: sin el piletero desactivado');
SELECT ok('00000000-0000-0000-0000-0000000103c2' = ANY (worker.get_users_by_role_for_cuenta('10000000-0000-0000-0000-000000010301', 'piletero')),
  '… con el activo');
SELECT is(worker.get_users_by_role_for_cuenta('10000000-0000-0000-0000-000000010301', 'supervisor_pileteria'), '{}'::uuid[],
  '… y sin el supervisor desactivado');
SELECT ok(NOT ('00000000-0000-0000-0000-0000000103a1' = ANY (worker.get_admins())), 'get_admins: sin el admin desactivado');
SELECT is((SELECT count(*)::int FROM pileteria.get_visitas_prolongadas(6) WHERE piletero_id = '00000000-0000-0000-0000-0000000103c1'), 0,
  'get_visitas_prolongadas: no le avisa al piletero desactivado');
UPDATE worker.profiles SET activo = false WHERE id = '00000000-0000-0000-0000-0000000103c2';
SELECT is((SELECT piletero_ids::text || '|' || supervisor_ids::text FROM pileteria.get_tareas_atrasadas() WHERE tarea_piscina_id = 10301),
  '{}|{}', 'get_tareas_atrasadas: la tarea sigue listada (para el admin) aunque todos sus pileteros estén desactivados');

-- ───────────────────────────── Sin fila de perfil: como siempre ─────────────────────────────
SET LOCAL ROLE authenticated;
SELECT t103.como('d1');
SELECT is((SELECT count(*)::int FROM clients.cuentas WHERE id = '10000000-0000-0000-0000-000000010301'), 1,
  'sin fila en worker.profiles: lee su cuenta como antes');
SELECT ok('stock.items' = ANY (t103.visibles()), '… y lo que ve cualquier autenticado');
SELECT lives_ok($$INSERT INTO notifications.user_preferences (user_id) VALUES (public.current_uid())$$, '… y escribe lo suyo como antes');
SELECT ok(public.cuenta_activa(), '… porque la cuenta cuenta como activa');

-- ───────────────────────────── Reactivar devuelve todo ─────────────────────────────
RESET ROLE;
UPDATE worker.profiles SET activo = true WHERE id IN ('00000000-0000-0000-0000-0000000103a1',
  '00000000-0000-0000-0000-0000000103b1', '00000000-0000-0000-0000-0000000103c1', '00000000-0000-0000-0000-0000000103c2');
SET LOCAL ROLE authenticated;
SELECT t103.como('c1');
SELECT is(t103.identidad(), (SELECT identidad FROM antes WHERE quien = 'c1'), 'reactivado: el piletero recupera rol y cuenta');
SELECT is(t103.visibles(), (SELECT visibles FROM antes WHERE quien = 'c1'), '… y ve lo mismo que antes');
SELECT t103.como('b1');
SELECT is(t103.identidad(), (SELECT identidad FROM antes WHERE quien = 'b1'), 'reactivado: el supervisor recupera rol y cuenta');
SELECT is(t103.visibles(), (SELECT visibles FROM antes WHERE quien = 'b1'), '… y ve lo mismo que antes');
SELECT t103.como('a1');
SELECT is(t103.identidad(), (SELECT identidad FROM antes WHERE quien = 'a1'), 'reactivado: el admin recupera su rol');
SELECT is(t103.visibles(), (SELECT visibles FROM antes WHERE quien = 'a1'), '… y ve lo mismo que antes');
SELECT t103.como('c1');
SELECT is((SELECT r ->> 'estado' FROM pileteria.submit_reporte_v2(10301, '103-nuevo') AS r), 'registrado',
  'reactivado: el envío que había rechazado entra');
SELECT is((SELECT r ->> 'success' FROM pileteria.add_product_to_report(10301, 10301, 2, 'Cloro', NULL, now(), '103-op') AS r), 'true',
  '… y el producto, con la misma clave');
SELECT ok((SELECT pileteria.get_catalog_changes(NULL) ? 'cursor'), '… y baja el catálogo');
RESET ROLE;

-- ───────────────────────────── La función de base ─────────────────────────────
SELECT is(has_function_privilege('anon', 'public.cuenta_activa()', 'EXECUTE'), false, 'anon no ejecuta cuenta_activa()');
SELECT is((SELECT p.provolatile::text || p.prosecdef::text FROM pg_proc p WHERE p.oid = 'public.cuenta_activa()'::regprocedure),
  'strue', 'cuenta_activa() es STABLE y SECURITY DEFINER');
SELECT is((SELECT count(*)::int FROM pg_proc p
    WHERE p.oid IN ('public.has_role(text)'::regprocedure, 'public.has_any_role(text[])'::regprocedure, 'public.my_cuenta_ids()'::regprocedure)
      AND p.provolatile = 's' AND p.prosecdef), 3, 'has_role, has_any_role y my_cuenta_ids siguen STABLE y SECURITY DEFINER');

SELECT * FROM finish();
ROLLBACK;
