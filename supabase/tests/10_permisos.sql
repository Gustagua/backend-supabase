-- pgTAP: matriz de permisos por rol (G-11 / backend-supabase#12).
--
-- Consolida en un solo archivo QUIÉN puede QUÉ en la base. La RLS y los GRANT son la única barrera de
-- permisos (no hay BFF), así que esta matriz es el contrato: si una migración cambia un permiso, este
-- test falla y obliga a cambiar la matriz a propósito (con su justificación), no por accidente.
--
-- Usuarios semilla (se crean abajo; la transacción se revierte al final):
--   anon          sin sesión (rol de Postgres `anon`, sin uid)
--   piletero_a    piletero de la cuenta A            (…b2)
--   piletero_b    piletero de la cuenta B            (…c3)
--   supervisor_a  supervisor_pileteria de la cuenta A (…d4)
--   gestor_stock  gestor_stock, sin cuentas          (…e5)
--   admin         admin                              (…a1)
-- Todos menos anon corren como el rol `authenticated` con el uid en `request.jwt.claim.sub` (es lo que lee
-- `auth.uid()` en esta imagen) y los claims completos en `request.jwt.claims`.
--
-- PARTE 1 · Tablas. Para cada tabla de los schemas de negocio y `public`, y cada rol, se ejecuta de verdad
-- (en una subtransacción que se revierte) SELECT, INSERT, UPDATE y DELETE sobre filas de prueba (`fx`).
-- Cada celda de la matriz es una letra; las 4 columnas (sel, ins, upd, del) llevan 6 letras, una por rol,
-- en este orden: anon · piletero_a · piletero_b · supervisor_a · gestor_stock · admin
--   lectura / modificación / borrado:  T = todas las filas de prueba · P = solo una parte (su alcance)
--                                      N = ninguna (0 filas, o rechazo por falta de privilegio, 42501)
--   inserción:                         S = la fila de prueba se inserta · N = rechazada (42501, RLS o GRANT)
--   Cualquier otro resultado (un error de constraint, por ejemplo) aparece como `E:<sqlstate>` y falla:
--   significa que la fila de prueba de la matriz está mal armada, no que el permiso sea distinto.
--
-- PARTE 2 · Funciones. Todas las funciones de los schemas de negocio (y de `public`) tienen una fila en la
-- matriz EXECUTE: anon / authenticated / service_role, y si son SECURITY DEFINER o INVOKER. Una función
-- nueva sin fila, o una fila de una función que ya no existe, rompe el test.
--
-- PARTE 3 · Llamadas. Las RPC que `authenticated` puede ejecutar se llaman de verdad con cada rol y se
-- compara el resultado (ok, 42501, o el código de error que devuelve la RPC en su JSON).
--
-- HALLAZGOS: ninguno abierto. Todos resueltos por decisión de Cristian:
--   H1  (21/12/2026, «Ingresos») pileteria.ingresos: solo un piletero registra entradas y salidas, y solo en hoteles de sus
--       cuentas (política INSERT: is_piletero() y cuenta_id en my_cuenta_ids()); el admin, en cualquiera.
--   H2  (21/12/2026, «Reportar») también el supervisor de la cuenta envía reportes: submit_reporte, submit_reporte_v2 y el
--       INSERT directo en reportes aceptan piletero o supervisor con la piscina en sus cuentas, más el admin.
--   H3  worker.profiles: cada usuario actualiza su propia fila, pero solo nombre, apellido, telefono y avatar_url
--       (GRANT UPDATE por columna; activo, email y metadata solo el admin, con update_worker_profile).
--   H4  audit.reporte_log: cerrado a propósito (sin GRANT SELECT) hasta que una pantalla lo necesite.
BEGIN;
SELECT plan(106);

-- ───────────────────────────── Fixtures (como postgres) ─────────────────────────────
INSERT INTO auth.users (id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3'), ('00000000-0000-0000-0000-0000000000d4'),
  ('00000000-0000-0000-0000-0000000000e5');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000a1', 'Admin'), ('00000000-0000-0000-0000-0000000000b2', 'PileteroA'),
  ('00000000-0000-0000-0000-0000000000c3', 'PileteroB'), ('00000000-0000-0000-0000-0000000000d4', 'SupervisorA'),
  ('00000000-0000-0000-0000-0000000000e5', 'GestorStock');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000a1', 'admin'), ('00000000-0000-0000-0000-0000000000b2', 'piletero'),
    ('00000000-0000-0000-0000-0000000000c3', 'piletero'),
    ('00000000-0000-0000-0000-0000000000d4', 'supervisor_pileteria'),
    ('00000000-0000-0000-0000-0000000000e5', 'gestor_stock')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-00000000000a', 'Cuenta A'), ('10000000-0000-0000-0000-00000000000b', 'Cuenta B');
-- Cuentas hoja (A2 de la cuenta A, B2 de la B): sin piscinas, para probar borrados de `clients.cuentas`.
INSERT INTO clients.cuentas (id, nombre) VALUES
  ('10000000-0000-0000-0000-0000000000a2', 'Fx cuenta A2'), ('10000000-0000-0000-0000-0000000000b2', 'Fx cuenta B2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-0000000000a2'),
  ('00000000-0000-0000-0000-0000000000d4', '10000000-0000-0000-0000-0000000000a2'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-0000000000b2');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000d4', '10000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b');
INSERT INTO clients.cuenta_usuarios (cuenta_id, user_id) VALUES
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000b2'),
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000d4'),
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000c3');
-- Piscinas: 9001/9002 con reportes y datos colgando; 9003/9004 con tareas y propiedades; 9005 (A) y 9006 (B) hoja.
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE VALUES
  (9001, '10000000-0000-0000-0000-00000000000a', 'Pisc A'), (9002, '10000000-0000-0000-0000-00000000000b', 'Pisc B'),
  (9003, '10000000-0000-0000-0000-00000000000a', 'Pisc A2'), (9004, '10000000-0000-0000-0000-00000000000b', 'Pisc B2'),
  (9005, '10000000-0000-0000-0000-00000000000a', 'Pisc A3'), (9006, '10000000-0000-0000-0000-00000000000b', 'Pisc B3');
-- Catálogos de prueba (ids 99001+: la matriz solo mira estas filas para no tocar el catálogo real).
INSERT INTO pileteria.medicion_tipos (id, codigo, nombre, tipo_dato) OVERRIDING SYSTEM VALUE VALUES
  (99001, 'fx1', 'Fx 1', 'decimal'), (99002, 'fx2', 'Fx 2', 'decimal');
INSERT INTO pileteria.propiedades (id, codigo, nombre, activo) OVERRIDING SYSTEM VALUE VALUES
  (99001, 'fx_prop1', 'Fx prop 1', true), (99002, 'fx_prop2', 'Fx prop 2', false);
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id) VALUES (99001, 99001), (99001, 99002);
INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id) VALUES (99001, 9003), (99001, 9004);
INSERT INTO pileteria.tareas (id, nombre, activo) OVERRIDING SYSTEM VALUE VALUES
  (99001, 'Fx tarea 1', true), (99002, 'Fx tarea 2', false), (99003, 'Fx tarea hoja 1', true), (99004, 'Fx tarea hoja 2', false);
INSERT INTO pileteria.tareas_piscina (id, tarea_id, piscina_id) OVERRIDING SYSTEM VALUE VALUES
  (99001, 99001, 9003), (99002, 99001, 9004), (99003, 99002, 9003);
-- El trigger de alta de tareas_piscina crea su configuración de notificaciones: la de 99003 se libera
-- para que la matriz pueda probar el INSERT sin chocar con el UNIQUE.
DELETE FROM notifications.task_notification_config WHERE tarea_piscina_id = 99003;
INSERT INTO pileteria.task_presets (id, nombre) OVERRIDING SYSTEM VALUE VALUES (99001, 'Fx preset');
INSERT INTO pileteria.task_preset_items (id, preset_id, tarea_id) OVERRIDING SYSTEM VALUE VALUES (99001, 99001, 99001);
INSERT INTO stock.categorias (id, nombre, activo) OVERRIDING SYSTEM VALUE VALUES
  (99001, 'Fx cat 1', true), (99002, 'Fx cat 2', false), (99003, 'Fx cat hoja 1', true), (99004, 'Fx cat hoja 2', false);
INSERT INTO stock.marcas (id, nombre, activo) OVERRIDING SYSTEM VALUE VALUES (99001, 'Fx marca 1', true), (99002, 'Fx marca 2', false);
INSERT INTO stock.unidades_medida (id, nombre, abreviatura, activo) OVERRIDING SYSTEM VALUE VALUES
  (99001, 'Fx unidad 1', 'fx1', true), (99002, 'Fx unidad 2', 'fx2', false);
INSERT INTO stock.items (id, categoria_id, nombre, activo) OVERRIDING SYSTEM VALUE VALUES
  (99001, 99001, 'Fx item 1', true), (99002, 99001, 'Fx item 2', false),
  (99003, 99001, 'Fx item hoja 1', true), (99004, 99001, 'Fx item hoja 2', false);
INSERT INTO notifications.alert_presets (nombre) VALUES ('fx alert 1');
INSERT INTO notifications.templates (code, title_template, body_template) VALUES ('fx_tpl', 't', 'b');
-- Reportes: 9101/9102 con hijos; 9103 (A) y 9104 (B) sin hijos, para probar borrados.
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id) OVERRIDING SYSTEM VALUE VALUES
  (9101, 9001, '00000000-0000-0000-0000-0000000000b2'), (9102, 9002, '00000000-0000-0000-0000-0000000000c3'),
  (9103, 9003, '00000000-0000-0000-0000-0000000000b2'), (9104, 9004, '00000000-0000-0000-0000-0000000000c3');
INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
  SELECT r, id, 7.2 FROM pileteria.medicion_tipos, (VALUES (9101), (9102)) AS x(r) WHERE codigo = 'ph';
INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES
  (9101, 'http://sb.test/storage/v1/object/public/reportes/a.jpg'), (9102, 'http://sb.test/storage/v1/object/public/reportes/b.jpg');
INSERT INTO pileteria.reporte_items (reporte_id, item_id) VALUES (9101, 99001), (9102, 99001);
INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id) VALUES (9101, 99001), (9102, 99001);
INSERT INTO pileteria.reporte_item_ops (piletero_id, client_local_id, reporte_id, item_id, resultado) VALUES
  ('00000000-0000-0000-0000-0000000000b2', 'fx-op-a', 9101, 99001, '{}'),
  ('00000000-0000-0000-0000-0000000000c3', 'fx-op-b', 9102, 99001, '{}');
INSERT INTO pileteria.firmas_solicitadas (piletero_id, cantidad) VALUES
  ('00000000-0000-0000-0000-0000000000b2', 1), ('00000000-0000-0000-0000-0000000000c3', 1);
INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, reporte_local_id, clave, url, tipo, bytes_declarados) VALUES
  ('00000000-0000-0000-0000-0000000000b2', '00000000-0000-4000-8000-0000000000a1', 'fx-rep-a', 'reportes/fx/a.jpg', 'http://sb.test/a.jpg', 'image/jpeg', 10),
  ('00000000-0000-0000-0000-0000000000c3', '00000000-0000-4000-8000-0000000000b1', 'fx-rep-b', 'reportes/fx/b.jpg', 'http://sb.test/b.jpg', 'image/jpeg', 10);
INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, criterio) VALUES (9001, '2027-03-22', 'mas_reciente');
INSERT INTO pileteria.foto_historico_log (imagen_id, accion, resultado) VALUES (1, 'verificar', 'ok');
INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo) VALUES
  ('20000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000b2', '10000000-0000-0000-0000-00000000000a', 'entrada'),
  ('20000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000c3', '10000000-0000-0000-0000-00000000000b', 'entrada');
INSERT INTO audit.reporte_log (reporte_id, tipo_evento) VALUES (9101, 'fx'), (9102, 'fx');
INSERT INTO pileteria.sync_changes (tipo_entidad, accion, cuenta_id) VALUES
  ('fx', 'I', '10000000-0000-0000-0000-00000000000a'), ('fx', 'I', '10000000-0000-0000-0000-00000000000b'), ('fx', 'I', NULL);
INSERT INTO notifications.notifications (id, recipient_id, title, body) OVERRIDING SYSTEM VALUE VALUES
  (9301, '00000000-0000-0000-0000-0000000000b2', 't', 'b'), (9302, '00000000-0000-0000-0000-0000000000c3', 't', 'b'),
  (9303, '00000000-0000-0000-0000-0000000000d4', 't', 'b'), (9304, '00000000-0000-0000-0000-0000000000a1', 't', 'b'),
  (9305, '00000000-0000-0000-0000-0000000000e5', 't', 'b');
INSERT INTO notifications.notification_deliveries (notification_id, channel)
  SELECT n, 'inapp'::notifications.channel FROM generate_series(9301, 9305) n;
INSERT INTO notifications.user_preferences (user_id) VALUES
  ('00000000-0000-0000-0000-0000000000a1'), ('00000000-0000-0000-0000-0000000000b2'),
  ('00000000-0000-0000-0000-0000000000c3'), ('00000000-0000-0000-0000-0000000000d4'),
  ('00000000-0000-0000-0000-0000000000e5');
INSERT INTO public.worker_tokens (user_id, token_hash, expires_at) VALUES
  ('00000000-0000-0000-0000-0000000000b2', 'fx-hash', now() + interval '1 day');

-- Config de servidor (no secretos) para la política INSERT de reporte_imagenes.
SELECT set_config('app.settings.supabase_url', 'http://sb.test', true);
SELECT set_config('app.settings.imagenes_hosts_permitidos', '', true);

-- ───────────────────────────── Ayudantes (schema temporal) ─────────────────────────────
-- Ejecutan una sentencia en una subtransacción que SIEMPRE se revierte (PT999) y devuelven qué pasó.
CREATE FUNCTION pg_temp.dml(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE n bigint;
BEGIN
  BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE EXCEPTION '%', n USING ERRCODE = 'PT999';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = 'PT999' THEN RETURN SQLERRM; END IF;
    RETURN 'err:' || SQLSTATE;
  END;
END $f$;
CREATE FUNCTION pg_temp.val(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE v text;
BEGIN
  BEGIN
    EXECUTE p_sql INTO v;
    RAISE EXCEPTION '%', coalesce(v, '<null>') USING ERRCODE = 'PT999';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = 'PT999' THEN RETURN SQLERRM; END IF;
    RETURN 'err:' || SQLSTATE;
  END;
END $f$;

-- ───────────────────────────── PARTE 1 · matriz de tablas ─────────────────────────────
--                          fx = filas de prueba      sel     ins     upd     del
CREATE TEMP TABLE matriz (tabla text PRIMARY KEY, fx text, sel text, ins text, upd text, del text, ins_sql text,
                          total bigint, colupd text);
INSERT INTO matriz (tabla, fx, sel, ins, upd, del, ins_sql) VALUES
 ('audit.reporte_log', 'true', 'NNNNNN', 'NNNNNN', 'NNNNNN', 'NNNNNN',   -- H4 (decidido): cerrado a propósito, sin GRANT SELECT para authenticated
  $q$INSERT INTO audit.reporte_log (reporte_id, tipo_evento) VALUES (9101, 'fx')$q$),
 ('clients.cuenta_usuarios', 'true', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO clients.cuenta_usuarios (cuenta_id, user_id) VALUES ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-0000000000e5')$q$),
 ('clients.cuentas', $q$id IN ('10000000-0000-0000-0000-0000000000a2', '10000000-0000-0000-0000-0000000000b2')$q$,
  'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO clients.cuentas (nombre) VALUES ('Fx cuenta nueva')$q$),
 ('notifications.alert_presets', $q$nombre LIKE 'fx%'$q$, 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO notifications.alert_presets (nombre) VALUES ('fx alert 2')$q$),
 ('notifications.notification_deliveries', 'true', 'NPPPPP', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO notifications.notification_deliveries (notification_id, channel) VALUES (9301, 'push')$q$),
 ('notifications.notifications', 'true', 'NPPPPP', 'NNNNNN', 'NPPPPP', 'NNNNNN',
  $q$INSERT INTO notifications.notifications (recipient_id, title, body) VALUES (public.current_uid(), 't', 'b')$q$),
 ('notifications.task_notification_config', 'tarea_piscina_id >= 99000', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO notifications.task_notification_config (tarea_piscina_id) VALUES (99003)$q$),
 ('notifications.templates', $q$code LIKE 'fx%'$q$, 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO notifications.templates (code, title_template, body_template) VALUES ('fx_tpl2', 't', 'b')$q$),
 ('notifications.user_preferences', 'true', 'NPPPPP', 'NSSSSS', 'NPPPPP', 'NPPPPP',
  $q$INSERT INTO notifications.user_preferences (user_id) VALUES (public.current_uid()) ON CONFLICT (user_id) DO UPDATE SET device_info = '{}'::jsonb$q$),
 ('pileteria.catalog_versions', 'true', 'NTTTTT', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.catalog_versions (catalog) VALUES ('fx')$q$),
 ('pileteria.ingresos', 'true', 'NPPPNT', 'NSNNNS', 'NNNNNT', 'NNNNNT',   -- H1 (decidido): piletero en sus cuentas, o admin
  $q$INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo) VALUES (gen_random_uuid(), public.current_uid(), '10000000-0000-0000-0000-00000000000a', 'entrada')$q$),
 ('pileteria.medicion_tipos', 'id IN (99001, 99002)', 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.medicion_tipos (codigo, nombre, tipo_dato) VALUES ('fx_nuevo', 'Fx nuevo', 'decimal')$q$),
 ('pileteria.piscinas', 'id IN (9005, 9006)', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.piscinas (cuenta_id, nombre) VALUES ('10000000-0000-0000-0000-00000000000a', 'Fx piscina nueva')$q$),
 ('pileteria.propiedad_mediciones', 'propiedad_id >= 99000', 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id) VALUES (99002, 99001)$q$),
 ('pileteria.foto_historico_log', 'true', 'NNNNNT', 'NNNNNN', 'NNNNNN', 'NNNNNN',   -- solo el servidor escribe; un admin lee
  $q$INSERT INTO pileteria.foto_historico_log (imagen_id, accion, resultado) VALUES (1, 'verificar', 'ok')$q$),
 ('pileteria.foto_historico_semana', 'true', 'NNNNNT', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, criterio) VALUES (9001, '2027-03-29', 'mas_reciente')$q$),
 ('pileteria.firmas_solicitadas', 'true', 'NPPNNN', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.firmas_solicitadas (piletero_id, cantidad) VALUES (public.current_uid(), 1)$q$),
 ('pileteria.fotos_subidas', 'true', 'NPPNNN', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, estado) VALUES (public.current_uid(), gen_random_uuid(), 'descartada')$q$),
 ('pileteria.propiedades', 'id >= 99000', 'NPPPPT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.propiedades (codigo, nombre) VALUES ('fx_nueva', 'Fx nueva')$q$),
 ('pileteria.propiedades_piscina', 'propiedad_id >= 99000', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id) VALUES (99002, 9003)$q$),
 ('pileteria.reporte_imagenes', 'true', 'NPPPNT', 'NSNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.reporte_imagenes (reporte_id, url) VALUES (9101, 'http://sb.test/storage/v1/object/public/reportes/c.jpg')$q$),
 ('pileteria.reporte_item_ops', 'true', 'NPPNNN', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.reporte_item_ops (piletero_id, client_local_id, reporte_id, item_id, resultado) VALUES (public.current_uid(), 'fx-op-nuevo', 9101, 99001, '{}')$q$),
 ('pileteria.reporte_items', 'true', 'NPPPNT', 'NSNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.reporte_items (reporte_id, item_id) VALUES (9101, 99002)$q$),
 ('pileteria.reporte_mediciones', 'true', 'NPPPNT', 'NSNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (9101, 99001, 20)$q$),
 ('pileteria.reporte_tareas', 'true', 'NPPPNT', 'NSNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.reporte_tareas (reporte_id, tarea_id) VALUES (9101, 99002)$q$),
 ('pileteria.reportes', 'id IN (9103, 9104)', 'NPPPNT', 'NSNSNS', 'NNNPNN', 'NNNNNT',   -- H2 (decidido): también el supervisor de la cuenta
  $q$INSERT INTO pileteria.reportes (piscina_id, piletero_id) VALUES (9001, public.current_uid())$q$),
 ('pileteria.sync_changes', 'true', 'NPPPPT', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.sync_changes (tipo_entidad, accion) VALUES ('fx', 'I')$q$),
 ('pileteria.sync_retencion', 'true', 'NTTTTT', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO pileteria.sync_retencion (id) VALUES (false)$q$),
 ('pileteria.tareas', 'id IN (99003, 99004)', 'NPPPPT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.tareas (nombre) VALUES ('Fx tarea nueva')$q$),
 ('pileteria.tareas_piscina', 'id >= 99000', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id) VALUES (99002, 9004)$q$),
 ('pileteria.task_preset_items', 'id >= 99000', 'NTTTTT', 'NNNSNS', 'NNNTNT', 'NNNTNT',   -- presets comunes: admin y cualquier supervisor escriben (21/12, #90)
  $q$INSERT INTO pileteria.task_preset_items (preset_id, tarea_id) VALUES (99001, 99002)$q$),
 ('pileteria.task_presets', 'id >= 99000', 'NTTTTT', 'NNNSNS', 'NNNTNT', 'NNNTNT',
  $q$INSERT INTO pileteria.task_presets (nombre) VALUES ('Fx preset nuevo')$q$),
 ('public.app_versions', 'true', 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO public.app_versions (app_code, platform, min_version, latest_version) VALUES ('fx', 'web', '1.0.0', '1.0.0')$q$),
 ('public.worker_tokens', 'true', 'NNNNNN', 'NNNNNN', 'NNNNNN', 'NNNNNN',
  $q$INSERT INTO public.worker_tokens (user_id, token_hash, expires_at) VALUES (public.current_uid(), 'fx-hash-2', now() + interval '1 day')$q$),
 ('stock.categorias', 'id IN (99003, 99004)', 'NPPPTT', 'NNNNSS', 'NNNNTT', 'NNNNTT',
  $q$INSERT INTO stock.categorias (nombre) VALUES ('Fx cat nueva')$q$),
 ('stock.items', 'id IN (99003, 99004)', 'NPPPTT', 'NNNNSS', 'NNNNTT', 'NNNNTT',
  $q$INSERT INTO stock.items (categoria_id, nombre) VALUES (99001, 'Fx item nuevo')$q$),
 ('stock.marcas', 'id >= 99000', 'NPPPTT', 'NNNNSS', 'NNNNTT', 'NNNNTT',
  $q$INSERT INTO stock.marcas (nombre) VALUES ('Fx marca nueva')$q$),
 ('stock.unidades_medida', 'id >= 99000', 'NPPPTT', 'NNNNSS', 'NNNNTT', 'NNNNTT',
  $q$INSERT INTO stock.unidades_medida (nombre, abreviatura) VALUES ('Fx unidad nueva', 'fxn')$q$),
 ('worker.profiles', 'true', 'NPPPPT', 'NNNNNN', 'NPPPPP', 'NNNNNN',   -- H3 (decidido): solo 4 columnas editables, ver las llamadas 45 a 48
  $q$INSERT INTO worker.profiles (id, nombre) VALUES (gen_random_uuid(), 'Fx')$q$),
 ('worker.roles', 'true', 'NTTTTT', 'NNNNNS', 'NNNNNT', 'NNNNNN',
  $q$INSERT INTO worker.roles (codigo, nombre) VALUES ('fx_rol', 'Fx rol')$q$),
 ('worker.user_cuentas', 'true', 'NPPPNT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES ('00000000-0000-0000-0000-0000000000e5', '10000000-0000-0000-0000-00000000000a')$q$),
 ('worker.user_roles', 'true', 'NPPPPT', 'NNNNNS', 'NNNNNT', 'NNNNNT',
  $q$INSERT INTO worker.user_roles (user_id, role_id) VALUES ('00000000-0000-0000-0000-0000000000b2', (SELECT id FROM worker.roles WHERE codigo = 'gestor_stock'))$q$);

-- Primera columna actualizable (ni identidad ALWAYS ni generada) y total de filas de prueba.
UPDATE matriz m SET colupd = (SELECT a.attname FROM pg_attribute a
  WHERE a.attrelid = m.tabla::regclass AND a.attnum > 0 AND NOT a.attisdropped
    AND a.attidentity <> 'a' AND a.attgenerated = '' ORDER BY a.attnum LIMIT 1);
CREATE FUNCTION pg_temp.contar(p_tabla text, p_fx text) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE n bigint;
BEGIN EXECUTE format('SELECT count(*) FROM %s WHERE %s', p_tabla, p_fx) INTO n; RETURN n; END $f$;
-- worker.profiles: la primera columna (id) no es editable; la matriz prueba con una de las 4 permitidas.
UPDATE matriz SET colupd = 'nombre' WHERE tabla = 'worker.profiles';
UPDATE matriz SET total = pg_temp.contar(tabla, fx);

-- Esperado, expandido a una fila por (tabla, rol, operación).
CREATE TEMP TABLE roles (n int PRIMARY KEY, rol text);
INSERT INTO roles VALUES (1, 'anon'), (2, 'piletero_a'), (3, 'piletero_b'), (4, 'supervisor_a'), (5, 'gestor_stock'), (6, 'admin');
CREATE TEMP TABLE esperado AS
  SELECT m.tabla, r.rol, o.op,
         substr(CASE o.op WHEN 'sel' THEN m.sel WHEN 'ins' THEN m.ins WHEN 'upd' THEN m.upd ELSE m.del END, r.n, 1) AS cod
  FROM matriz m CROSS JOIN roles r CROSS JOIN (VALUES ('sel'), ('ins'), ('upd'), ('del')) AS o(op);

-- Resultado observado: una fila por (tabla, rol, operación).
CREATE TEMP TABLE obs (tabla text, rol text, op text, cod text);
GRANT SELECT ON matriz, roles, esperado TO anon, authenticated;
GRANT ALL ON obs TO anon, authenticated;

-- Convierte lo observado a la letra de la matriz.
CREATE FUNCTION pg_temp.letra(p_res text, p_total bigint, p_ins boolean) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE
    WHEN p_res = 'err:42501' THEN 'N'
    WHEN p_res LIKE 'err:%' THEN 'E:' || substr(p_res, 5)
    WHEN p_ins THEN CASE WHEN p_res = '1' THEN 'S' ELSE 'E:filas=' || p_res END
    WHEN p_res::bigint = 0 THEN 'N'
    WHEN p_res::bigint = p_total THEN 'T'
    ELSE 'P' END
$f$;

CREATE FUNCTION pg_temp.sondear(p_rol text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE m record; n bigint; r text;
BEGIN
  FOR m IN SELECT * FROM matriz ORDER BY tabla LOOP
    BEGIN
      EXECUTE format('SELECT count(*) FROM %s WHERE %s', m.tabla, m.fx) INTO n; r := n::text;
    EXCEPTION WHEN OTHERS THEN r := 'err:' || SQLSTATE; END;
    INSERT INTO obs VALUES (m.tabla, p_rol, 'sel', pg_temp.letra(r, m.total, false));
    INSERT INTO obs VALUES (m.tabla, p_rol, 'ins', pg_temp.letra(pg_temp.dml(m.ins_sql), m.total, true));
    INSERT INTO obs VALUES (m.tabla, p_rol, 'upd', pg_temp.letra(
      pg_temp.dml(format('UPDATE %s SET %I = %I WHERE %s', m.tabla, m.colupd, m.colupd, m.fx)), m.total, false));
    INSERT INTO obs VALUES (m.tabla, p_rol, 'del', pg_temp.letra(
      pg_temp.dml(format('DELETE FROM %s WHERE %s', m.tabla, m.fx)), m.total, false));
  END LOOP;
END $f$;

-- Un rol por vez: el uid va en las dos formas de claim que lee Supabase.
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', true), set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT pg_temp.sondear('anon');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000b2"}', true);
SELECT pg_temp.sondear('piletero_a');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000c3"}', true);
SELECT pg_temp.sondear('piletero_b');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000d4"}', true);
SELECT pg_temp.sondear('supervisor_a');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e5', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000e5"}', true);
SELECT pg_temp.sondear('gestor_stock');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000a1"}', true);
SELECT pg_temp.sondear('admin');
RESET ROLE;

-- Cobertura: toda tabla de negocio (y de public) tiene fila en la matriz, y cada fila existe.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname AS tabla_sin_fila_en_la_matriz
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'p')
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
      AND n.nspname || '.' || c.relname NOT IN (SELECT tabla FROM matriz)$$,
  'toda tabla de negocio tiene su fila en la matriz de permisos');
SELECT is_empty($$SELECT tabla FROM matriz WHERE total = 0$$, 'cada tabla de la matriz tiene filas de prueba');
SELECT is((SELECT count(*)::int FROM obs), (SELECT count(*)::int FROM matriz) * 6 * 4,
  'se probó cada tabla con cada rol y cada operación');

-- anon no tiene privilegios sobre las tablas de negocio.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname AS tabla, p AS privilegio
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
         unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']) p
    WHERE c.relkind IN ('r', 'p') AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND has_table_privilege('anon', c.oid, p)$$,
  'anon no tiene ningún privilegio sobre las tablas de los schemas de negocio');
-- En `public` Supabase concede ALL por defecto a anon y authenticated, y TRUNCATE salta la RLS: ninguna
-- tabla de negocio ni de public la deja a anon, y authenticated no puede TRUNCATE ni crear triggers ni FKs.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname AS tabla, p AS privilegio
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
         unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER']) p
    WHERE c.relkind IN ('r', 'p') AND n.nspname = 'public'
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
      AND has_table_privilege('anon', c.oid, p)$$,
  'anon no tiene ningún privilegio sobre las tablas de public');
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname AS tabla, p AS privilegio
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
         unnest(ARRAY['TRUNCATE','REFERENCES','TRIGGER']) p
    WHERE c.relkind IN ('r', 'p') AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications','public')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
      AND has_table_privilege('authenticated', c.oid, p)$$,
  'authenticated no puede TRUNCATE ni crear triggers ni FKs sobre las tablas de negocio ni de public');

-- worker.profiles: authenticated solo puede UPDATE de 4 columnas (decisión de Cristian, H3).
SELECT is(
  (SELECT array_agg(a.attname::text ORDER BY a.attname) FROM pg_attribute a
   WHERE a.attrelid = 'worker.profiles'::regclass AND a.attnum > 0 AND NOT a.attisdropped
     AND has_column_privilege('authenticated', 'worker.profiles', a.attname, 'UPDATE')),
  ARRAY['apellido', 'avatar_url', 'nombre', 'telefono'],
  'authenticated solo actualiza nombre, apellido, telefono y avatar_url de worker.profiles');

-- Una aserción por tabla: lo observado coincide con la matriz en los 6 roles × 4 operaciones.
SELECT is_empty(
  format($$SELECT o.rol, o.op, o.cod AS observado, e.cod AS esperado FROM obs o
           JOIN esperado e ON e.tabla = o.tabla AND e.rol = o.rol AND e.op = o.op
           WHERE o.tabla = %L AND o.cod IS DISTINCT FROM e.cod ORDER BY 1, 2$$, m.tabla),
  m.tabla || ': permisos por rol según la matriz')
FROM matriz m ORDER BY m.tabla;

-- ───────────────────────────── PARTE 2 · matriz EXECUTE de las funciones ─────────────────────────────
-- tipo: D = SECURITY DEFINER · I = SECURITY INVOKER (corre con los permisos de quien llama: la RLS decide).
-- ejec: 3 dígitos, EXECUTE para anon · authenticated · service_role (1 = sí, 0 = no).
-- Las funciones de trigger no se pueden llamar a mano (Postgres lo impide), pero igual figuran.
CREATE TEMP TABLE matriz_funcs (firma text PRIMARY KEY, tipo char(1), ejec char(3));
INSERT INTO matriz_funcs VALUES
 ('notifications.cleanup_old_notifications(integer,integer)', 'I', '111'),
 ('notifications.create_from_template(text,uuid,jsonb,notifications.channel[],notifications.priority,text,text,text)', 'I', '111'),
 ('notifications.delete_all_notifications(uuid)', 'I', '111'),
 ('notifications.delete_read_notifications(uuid)', 'I', '111'),
 ('notifications.get_unread(uuid,integer)', 'I', '111'),
 ('notifications.invoke_archivar_fotos_historico(boolean)', 'D', '001'),
 ('notifications.invoke_check_overdue_tasks()', 'D', '001'),
 ('notifications.invoke_check_overdue_visits()', 'D', '001'),
 ('notifications.mark_all_as_read(uuid)', 'I', '111'),
 ('notifications.mark_as_read(bigint,uuid)', 'I', '111'),
 ('notifications.notify_ingreso_supervisors()', 'D', '001'),
 ('notifications.register_push_token(uuid,text,jsonb)', 'D', '001'),
 ('notifications.server_secret(text,text)', 'D', '001'),
 ('notifications.trg_sync_tarea_piscina_frecuencia()', 'I', '111'),
 ('notifications.trg_sync_tarea_piscina_insert()', 'I', '111'),
 ('notifications.unregister_push_token(uuid,text)', 'D', '001'),
 ('pileteria.add_product_to_report(bigint,bigint,numeric,text,text,timestamptz,text)', 'D', '011'),
 ('pileteria.calcular_estado_medicion(integer,numeric)', 'I', '111'),
 ('pileteria.can_add_product_to_report(bigint)', 'D', '011'),
 ('pileteria.firmas_solicitar(uuid,integer,integer,interval)', 'D', '001'),
 ('pileteria.fotos_confirmar(uuid,uuid)', 'D', '001'),
 ('pileteria.fotos_descartar(uuid,uuid)', 'D', '001'),
 ('pileteria.historico_fotos_a_archivar(integer,timestamptz)', 'D', '001'),
 ('pileteria.historico_filas_con_objeto(text)', 'D', '001'),
 ('pileteria.fotos_firmar(uuid,uuid,text,text,text,text,bigint,integer,interval)', 'D', '001'),
 ('pileteria.fotos_marcar_faltante(uuid,uuid)', 'D', '001'),
 ('pileteria.fotos_obtener(uuid,uuid)', 'D', '001'),
 ('pileteria.fotos_subidas_huerfanas(interval)', 'D', '001'),
 ('pileteria.get_catalog_changes(text,integer)', 'I', '011'),
 ('pileteria.get_cuenta_ingresos_stats(uuid,timestamptz,timestamptz)', 'D', '011'),
 ('pileteria.get_cuenta_piscinas_stats(uuid,timestamptz,timestamptz)', 'D', '011'),
 ('pileteria.get_cuenta_productos_resumen(uuid,timestamptz,timestamptz)', 'D', '011'),
 ('pileteria.get_hotel_productos_usados_dia(uuid,date)', 'D', '011'),
 ('pileteria.get_ingresos_stats_by_group(timestamptz,timestamptz,text,uuid,uuid)', 'D', '011'),
 ('pileteria.get_ingresos_summary(timestamptz,timestamptz,uuid,uuid)', 'D', '011'),
 ('pileteria.get_tareas_atrasadas()', 'D', '001'),
 ('pileteria.get_visitas_prolongadas(integer)', 'D', '001'),
 ('pileteria.get_visitas_timeline(timestamptz,timestamptz,uuid,uuid)', 'D', '011'),
 ('pileteria.imagen_url_permitida(text)', 'D', '001'),
 ('pileteria.imagen_url_valida(text)', 'D', '011'),
 ('pileteria.log_reporte_change()', 'D', '001'),
 ('pileteria.plan_historico_fotos(timestamptz)', 'D', '001'),
 ('pileteria.proteger_ciclo_archivo_imagen()', 'I', '001'),
 ('pileteria.purgar_sync_changes(interval)', 'I', '001'),
 ('pileteria.registrar_ingreso(uuid,text,uuid,timestamptz,numeric,numeric,boolean)', 'D', '011'),
 ('pileteria.stats_autorizar(uuid)', 'D', '001'),
 ('pileteria.submit_reporte(integer,text,text,text,timestamptz,json,json,json,json)', 'D', '011'),
 ('pileteria.submit_reporte_v2(bigint,text,text,text,timestamptz,jsonb,jsonb,jsonb,jsonb)', 'D', '011'),
 ('pileteria.track_catalog_change()', 'D', '001'),
 ('pileteria.track_cuenta_change()', 'D', '001'),
 ('pileteria.track_user_cuenta_change()', 'D', '001'),
 ('pileteria.trg_update_ultima_ejecucion()', 'I', '111'),
 ('pileteria.vincular_foto_declarada()', 'D', '001'),
 ('pileteria.trigger_calcular_estado_medicion()', 'I', '111'),
 ('pileteria.validate_ingreso_pair()', 'I', '111'),
 ('public.current_uid()', 'D', '011'),
 ('public.has_any_role(text[])', 'D', '011'),
 ('public.has_role(text)', 'D', '011'),
 ('public.is_admin()', 'D', '011'),
 ('public.is_piletero()', 'D', '011'),
 ('public.is_supervisor_pileteria()', 'D', '011'),
 ('public.issue_worker_token(uuid,text,timestamptz,text,integer)', 'D', '001'),
 ('public.my_cuenta_ids()', 'D', '011'),
 ('public.register_push_token(text,jsonb)', 'D', '011'),
 ('public.unregister_push_token(text)', 'D', '011'),
 ('public.update_updated_at_column()', 'I', '111'),
 ('public.update_worker_profile(uuid,jsonb)', 'D', '011'),
 ('worker.get_admins()', 'I', '111'),
 ('worker.validar_telefono_perfil()', 'I', '001'),
 ('worker.get_users_by_role_for_cuenta(uuid,text)', 'I', '111'),
 ('worker.revocar_worker_tokens_al_desactivar()', 'D', '001');

-- Cobertura: toda función de los schemas de negocio y de public tiene fila, y cada fila existe.
SELECT is_empty(
  $$SELECT p.oid::regprocedure::text AS funcion_sin_fila_en_la_matriz
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prokind IN ('f','p') AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND p.oid NOT IN (SELECT to_regprocedure(firma)::oid FROM matriz_funcs WHERE to_regprocedure(firma) IS NOT NULL)$$,
  'toda función de los schemas de negocio y de public tiene su fila en la matriz EXECUTE');
SELECT is_empty($$SELECT firma AS fila_sin_funcion FROM matriz_funcs WHERE to_regprocedure(firma) IS NULL$$,
  'toda fila de la matriz EXECUTE corresponde a una función que existe');
SELECT is_empty(
  $$SELECT m.firma, m.tipo AS esperado, CASE WHEN p.prosecdef THEN 'D' ELSE 'I' END AS real
    FROM matriz_funcs m JOIN pg_proc p ON p.oid = to_regprocedure(m.firma)
    WHERE m.tipo <> CASE WHEN p.prosecdef THEN 'D' ELSE 'I' END$$,
  'la matriz EXECUTE distingue bien SECURITY DEFINER de INVOKER');
SELECT is_empty(
  $$SELECT m.firma, m.ejec AS esperado,
           (has_function_privilege('anon', p.oid, 'EXECUTE')::int::text
            || has_function_privilege('authenticated', p.oid, 'EXECUTE')::int::text
            || has_function_privilege('service_role', p.oid, 'EXECUTE')::int::text) AS real
    FROM matriz_funcs m JOIN pg_proc p ON p.oid = to_regprocedure(m.firma)
    WHERE m.ejec <> (has_function_privilege('anon', p.oid, 'EXECUTE')::int::text
            || has_function_privilege('authenticated', p.oid, 'EXECUTE')::int::text
            || has_function_privilege('service_role', p.oid, 'EXECUTE')::int::text)$$,
  'EXECUTE de cada función para anon, authenticated y service_role según la matriz');
SELECT is_empty(
  $$SELECT p.oid::regprocedure::text AS secdef_con_execute_para_public
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace,
         aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
    WHERE p.prosecdef AND a.grantee = 0 AND a.privilege_type = 'EXECUTE'
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')$$,
  'ninguna SECURITY DEFINER es ejecutable por PUBLIC');

-- ───────────────────────────── PARTE 3 · llamadas a las RPC con cada rol ─────────────────────────────
-- esperado: 6 resultados separados por «|», en el orden anon · piletero_a · piletero_b · supervisor_a · gestor_stock · admin.
--   ok = se ejecutó · err:42501 = permiso denegado (falta EXECUTE o la propia RPC lo rechaza) · otro texto = lo que devuelve.
-- Cada llamada corre en una subtransacción que se revierte.
CREATE TEMP TABLE llamadas (id int PRIMARY KEY, descr text, sql text, esperado text);
INSERT INTO llamadas VALUES
 (1, 'update_worker_profile del piletero A: admin y el supervisor de su cuenta',   -- «Sup. edita» (21/12/2026)
  $q$SELECT 'ok' FROM (SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000b2'::uuid, '{"nombre":"X"}'::jsonb)) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (2, 'get_cuenta_ingresos_stats(cuenta A): admin y supervisor de A',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000a', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (3, 'get_cuenta_ingresos_stats(cuenta B): el supervisor de A no',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_ingresos_stats('10000000-0000-0000-0000-00000000000b', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (4, 'get_cuenta_piscinas_stats(cuenta A)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000a', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (5, 'get_cuenta_piscinas_stats(cuenta B)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_piscinas_stats('10000000-0000-0000-0000-00000000000b', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (6, 'get_cuenta_productos_resumen(cuenta A)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000a', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (7, 'get_cuenta_productos_resumen(cuenta B)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_cuenta_productos_resumen('10000000-0000-0000-0000-00000000000b', now() - interval '30 days', now())) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (8, 'get_hotel_productos_usados_dia(cuenta A)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000a', current_date)) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (9, 'get_hotel_productos_usados_dia(cuenta B)',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_hotel_productos_usados_dia('10000000-0000-0000-0000-00000000000b', current_date)) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (10, 'get_ingresos_summary sin filtros: admin y supervisor',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_ingresos_summary(now() - interval '30 days', now(), NULL, NULL)) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (11, 'get_ingresos_summary de la cuenta B: el supervisor de A no',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_ingresos_summary(now() - interval '30 days', now(), NULL, '10000000-0000-0000-0000-00000000000b')) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (12, 'get_ingresos_stats_by_group sin filtros',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_ingresos_stats_by_group(now() - interval '30 days', now(), 'piletero', NULL, NULL)) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (13, 'get_ingresos_stats_by_group de la cuenta B: el supervisor de A no',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_ingresos_stats_by_group(now() - interval '30 days', now(), 'cuenta', NULL, '10000000-0000-0000-0000-00000000000b')) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (14, 'get_visitas_timeline sin filtros',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_visitas_timeline(now() - interval '30 days', now(), NULL, NULL)) s$q$,
  'err:42501|err:42501|err:42501|ok|err:42501|ok'),
 (15, 'get_visitas_timeline de la cuenta B: el supervisor de A no',
  $q$SELECT 'ok' FROM (SELECT count(*) FROM pileteria.get_visitas_timeline(now() - interval '30 days', now(), NULL, '10000000-0000-0000-0000-00000000000b')) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (16, 'add_product_to_report en el reporte 9101: solo su dueño (piletero A)',
  $q$SELECT coalesce((pileteria.add_product_to_report(9101, 99001, 1, 'n', 'm', now(), NULL))->>'error', 'ok')$q$,
  'err:42501|ok|NOT_OWNER|NOT_OWNER|NOT_OWNER|NOT_OWNER'),
 (17, 'can_add_product_to_report en el reporte 9101: solo su dueño',
  $q$SELECT coalesce((pileteria.can_add_product_to_report(9101))->>'reason', 'ok')$q$,
  'err:42501|ok|NOT_OWNER|NOT_OWNER|NOT_OWNER|NOT_OWNER'),
 (18, 'submit_reporte en la piscina 9001 (cuenta A): piletero o supervisor con la cuenta, o admin',   -- H2 (decidido)
  $q$SELECT CASE WHEN r->>'success' = 'true' THEN 'ok' ELSE coalesce(r->>'detail', r->>'error') END
     FROM (SELECT pileteria.submit_reporte(9001, 'fx-llamada', 'bueno')::jsonb AS r) s$q$,
  'err:42501|ok|42501|ok|42501|ok'),
 (19, 'imagen_url_valida: cualquier autenticado, anon no',
  $q$SELECT pileteria.imagen_url_valida('http://sb.test/storage/v1/object/public/reportes/a.jpg')::text$q$,
  'err:42501|true|true|true|true|true'),
 (20, 'register_push_token (propio)', $q$SELECT 'ok' FROM (SELECT public.register_push_token('fx-token', '{}'::jsonb)) s$q$,
  'err:42501|ok|ok|ok|ok|ok'),
 (21, 'unregister_push_token (propio)', $q$SELECT 'ok' FROM (SELECT public.unregister_push_token('fx-token')) s$q$,
  'err:42501|ok|ok|ok|ok|ok'),
 (22, 'current_uid devuelve el uid del JWT', $q$SELECT public.current_uid()::text$q$,
  'err:42501|00000000-0000-0000-0000-0000000000b2|00000000-0000-0000-0000-0000000000c3|00000000-0000-0000-0000-0000000000d4|00000000-0000-0000-0000-0000000000e5|00000000-0000-0000-0000-0000000000a1'),
 (23, 'is_admin', $q$SELECT public.is_admin()::text$q$, 'err:42501|false|false|false|false|true'),
 (24, 'is_piletero', $q$SELECT public.is_piletero()::text$q$, 'err:42501|true|true|false|false|false'),
 (25, 'is_supervisor_pileteria (incluye admin)', $q$SELECT public.is_supervisor_pileteria()::text$q$, 'err:42501|false|false|true|false|true'),
 (26, 'has_role(gestor_stock)', $q$SELECT public.has_role('gestor_stock')::text$q$, 'err:42501|false|false|false|true|false'),
 (27, 'has_any_role(admin, gestor_stock)', $q$SELECT public.has_any_role(ARRAY['admin','gestor_stock'])::text$q$, 'err:42501|false|false|false|true|true'),
 (28, 'my_cuenta_ids: las cuentas asignadas a cada uno', $q$SELECT count(*)::text FROM public.my_cuenta_ids()$q$, 'err:42501|2|2|2|0|0'),
 (29, 'stats_autorizar es interna', $q$SELECT pileteria.stats_autorizar(NULL::uuid)::text$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (30, 'imagen_url_permitida es interna', $q$SELECT pileteria.imagen_url_permitida('http://sb.test/x')::text$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (31, 'server_secret es interna', $q$SELECT notifications.server_secret('app.settings.supabase_url', 'supabase_url')$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (32, 'notifications.register_push_token (de otro usuario) es interna',
  $q$SELECT 'ok' FROM (SELECT notifications.register_push_token('00000000-0000-0000-0000-0000000000c3'::uuid, 't', '{}'::jsonb)) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (33, 'notifications.unregister_push_token (de otro usuario) es interna',
  $q$SELECT 'ok' FROM (SELECT notifications.unregister_push_token('00000000-0000-0000-0000-0000000000c3'::uuid, 't')) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (34, 'issue_worker_token es solo de la service_role',
  $q$SELECT 'ok' FROM (SELECT * FROM public.issue_worker_token('00000000-0000-0000-0000-0000000000b2'::uuid, 'h', now() + interval '1 day', 'd', 3)) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (35, 'get_tareas_atrasadas es interna', $q$SELECT count(*)::text FROM pileteria.get_tareas_atrasadas()$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (36, 'get_visitas_prolongadas es interna', $q$SELECT count(*)::text FROM pileteria.get_visitas_prolongadas(1)$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (37, 'invoke_check_overdue_tasks es interna', $q$SELECT 'ok' FROM (SELECT notifications.invoke_check_overdue_tasks()) s$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (38, 'invoke_check_overdue_visits es interna', $q$SELECT 'ok' FROM (SELECT notifications.invoke_check_overdue_visits()) s$q$, 'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (39, 'INVOKER get_unread: la RLS deja ver solo las propias',
  $q$SELECT count(*)::text FROM notifications.get_unread('00000000-0000-0000-0000-0000000000b2'::uuid, 10)$q$, 'err:42501|1|0|0|0|0'),
 (40, 'INVOKER mark_as_read: no marca la notificación de otro',
  $q$SELECT notifications.mark_as_read(9301, '00000000-0000-0000-0000-0000000000b2'::uuid)::text$q$, 'err:42501|true|false|false|false|false'),
 (41, 'INVOKER delete_all_notifications: nadie borra (no hay política DELETE para authenticated)',
  $q$SELECT notifications.delete_all_notifications('00000000-0000-0000-0000-0000000000b2'::uuid)::text$q$, 'err:42501|0|0|0|0|0'),
 (42, 'INVOKER worker.get_admins: solo el admin ve a los admins (la RLS filtra user_roles)',
  $q$SELECT coalesce(array_length(worker.get_admins(), 1), 0)::text$q$, 'err:42501|0|0|0|0|1'),
 (43, 'INVOKER worker.get_users_by_role_for_cuenta(A, piletero)',
  $q$SELECT coalesce(array_length(worker.get_users_by_role_for_cuenta('10000000-0000-0000-0000-00000000000a', 'piletero'), 1), 0)::text$q$,
  'err:42501|1|0|0|0|1'),
 (44, 'INVOKER calcular_estado_medicion', $q$SELECT pileteria.calcular_estado_medicion(99001, 7::numeric)::text$q$,
  'err:42501|sin_rango|sin_rango|sin_rango|sin_rango|sin_rango'),
 (45, 'worker.profiles: editar el propio nombre sí',
  $q$UPDATE worker.profiles SET nombre = nombre WHERE id = public.current_uid() RETURNING 'ok'$q$, 'err:42501|ok|ok|ok|ok|ok'),
 (46, 'worker.profiles: nadie se cambia activo por la API (solo el admin con update_worker_profile)',
  $q$UPDATE worker.profiles SET activo = true WHERE id = public.current_uid() RETURNING 'ok'$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (47, 'worker.profiles: nadie se cambia el email por la API',
  $q$UPDATE worker.profiles SET email = 'x@fx.test' WHERE id = public.current_uid() RETURNING 'ok'$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (48, 'worker.profiles: nadie se cambia metadata por la API',
  $q$UPDATE worker.profiles SET metadata = '{}'::jsonb WHERE id = public.current_uid() RETURNING 'ok'$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|err:42501'),
 (49, 'update_worker_profile del piletero B (cuenta B): solo admin; el supervisor de A no',   -- «Sup. edita» (21/12/2026)
  $q$SELECT 'ok' FROM (SELECT public.update_worker_profile('00000000-0000-0000-0000-0000000000c3'::uuid, '{"nombre":"X"}'::jsonb)) s$q$,
  'err:42501|err:42501|err:42501|err:42501|err:42501|ok'),
 (50, 'registrar_ingreso en la cuenta A: el piletero A (que la tiene) y el admin; el supervisor no',   -- H1 (decidido)
  $q$SELECT 'ok' FROM (SELECT pileteria.registrar_ingreso(gen_random_uuid(), 'entrada', '10000000-0000-0000-0000-00000000000a', now())) s$q$,
  'err:42501|ok|err:PT422|err:42501|err:42501|ok'),
 (51, 'submit_reporte_v2 en la piscina 9001 (cuenta A): piletero o supervisor con la cuenta, o admin',   -- H2 (decidido)
  $q$SELECT 'ok' FROM (SELECT pileteria.submit_reporte_v2(9001, 'fx-llamada-v2', 'bueno')) s$q$,
  'err:42501|ok|err:PT422|ok|err:42501|ok');

CREATE TEMP TABLE obs_l (id int, rol text, res text);
GRANT SELECT ON llamadas TO anon, authenticated;
GRANT ALL ON obs_l TO anon, authenticated;
CREATE FUNCTION pg_temp.sondear_llamadas(p_rol text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE l record;
BEGIN
  FOR l IN SELECT * FROM llamadas ORDER BY id LOOP
    INSERT INTO obs_l VALUES (l.id, p_rol, pg_temp.val(l.sql));
  END LOOP;
END $f$;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', true), set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT pg_temp.sondear_llamadas('anon');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000b2', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000b2"}', true);
SELECT pg_temp.sondear_llamadas('piletero_a');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000c3', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000c3"}', true);
SELECT pg_temp.sondear_llamadas('piletero_b');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000d4', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000d4"}', true);
SELECT pg_temp.sondear_llamadas('supervisor_a');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000e5', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000e5"}', true);
SELECT pg_temp.sondear_llamadas('gestor_stock');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', true),
       set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-0000000000a1"}', true);
SELECT pg_temp.sondear_llamadas('admin');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM obs_l), (SELECT count(*)::int FROM llamadas) * 6, 'se hizo cada llamada con cada rol');
SELECT is_empty(
  format($$SELECT r.rol, o.res AS observado, (string_to_array(l.esperado, '|'))[r.n] AS esperado
           FROM obs_l o JOIN llamadas l ON l.id = o.id JOIN roles r ON r.rol = o.rol
           WHERE o.id = %s AND o.res IS DISTINCT FROM (string_to_array(l.esperado, '|'))[r.n] ORDER BY r.n$$, l.id),
  l.id || '. ' || l.descr)
FROM llamadas l ORDER BY l.id;

SELECT * FROM finish();
ROLLBACK;
