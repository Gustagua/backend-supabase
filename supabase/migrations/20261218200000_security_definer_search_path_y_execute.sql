-- Issue #9 (G-08, SEC-09 y SEC-10): toda función SECURITY DEFINER de los schemas de negocio
-- (1) lleva SET search_path = '' (los cuerpos ya usan nombres calificados) y
-- (2) no es ejecutable por PUBLIC ni por anon. En Postgres toda función nace ejecutable por PUBLIC,
--     y el refresh de grants de 20260317183000 dio EXECUTE a anon/authenticated sobre todas.
-- La migración solo cambia atributos y privilegios (no toca datos ni cuerpos). Es idempotente.
-- Los tests pgTAP 00_esquema.sql y 90_security_definer_search_path_y_execute.sql fijan el invariante.

-- ---------------------------------------------------------------------------
-- 1) search_path fijo y vacío en las funciones que no lo tenían o lo tenían con lista.
-- ---------------------------------------------------------------------------
-- Helpers de RLS
ALTER FUNCTION public.current_uid()                   SET search_path = '';
ALTER FUNCTION public.has_role(text)                  SET search_path = '';
ALTER FUNCTION public.has_any_role(text[])            SET search_path = '';
ALTER FUNCTION public.is_admin()                      SET search_path = '';
ALTER FUNCTION public.is_piletero()                   SET search_path = '';
ALTER FUNCTION public.is_supervisor_pileteria()       SET search_path = '';
ALTER FUNCTION public.my_cuenta_ids()                 SET search_path = '';
-- Push tokens (wrapper público y funciones del schema notifications)
ALTER FUNCTION public.register_push_token(text, jsonb)                 SET search_path = '';
ALTER FUNCTION public.unregister_push_token(text)                      SET search_path = '';
ALTER FUNCTION notifications.register_push_token(uuid, text, jsonb)    SET search_path = '';
ALTER FUNCTION notifications.unregister_push_token(uuid, text)         SET search_path = '';
-- Tokens de worker (tenía search_path = public)
ALTER FUNCTION public.issue_worker_token(uuid, text, timestamptz, text, integer) SET search_path = '';
-- Reportes y catálogos (RPCs del piletero, triggers y funciones del cron)
ALTER FUNCTION pileteria.add_product_to_report(bigint, bigint, numeric, text, text, timestamptz, text) SET search_path = '';
ALTER FUNCTION pileteria.can_add_product_to_report(bigint)  SET search_path = '';
ALTER FUNCTION pileteria.get_tareas_atrasadas()             SET search_path = '';
ALTER FUNCTION pileteria.get_visitas_prolongadas(integer)   SET search_path = '';
ALTER FUNCTION pileteria.log_reporte_change()               SET search_path = '';
ALTER FUNCTION pileteria.track_catalog_change()             SET search_path = '';

-- Las 16 funciones SECURITY INVOKER sin search_path (aviso function_search_path_mutable del linter
-- de Supabase, `supabase db advisors`). Todos los cuerpos usan nombres calificados (revisados uno por uno).
ALTER FUNCTION notifications.cleanup_old_notifications(integer, integer)  SET search_path = '';
ALTER FUNCTION notifications.create_from_template(text, uuid, jsonb, notifications.channel[], notifications.priority, text, text, text) SET search_path = '';
ALTER FUNCTION notifications.delete_all_notifications(uuid)               SET search_path = '';
ALTER FUNCTION notifications.delete_read_notifications(uuid)              SET search_path = '';
ALTER FUNCTION notifications.get_unread(uuid, integer)                    SET search_path = '';
ALTER FUNCTION notifications.mark_all_as_read(uuid)                       SET search_path = '';
ALTER FUNCTION notifications.mark_as_read(bigint, uuid)                   SET search_path = '';
ALTER FUNCTION notifications.trg_sync_tarea_piscina_frecuencia()          SET search_path = '';
ALTER FUNCTION notifications.trg_sync_tarea_piscina_insert()              SET search_path = '';
ALTER FUNCTION pileteria.calcular_estado_medicion(integer, numeric)       SET search_path = '';
ALTER FUNCTION pileteria.trg_update_ultima_ejecucion()                    SET search_path = '';
ALTER FUNCTION pileteria.trigger_calcular_estado_medicion()               SET search_path = '';
ALTER FUNCTION pileteria.validate_ingreso_pair()                          SET search_path = '';
ALTER FUNCTION public.update_updated_at_column()                          SET search_path = '';
ALTER FUNCTION worker.get_admins()                                        SET search_path = '';
ALTER FUNCTION worker.get_users_by_role_for_cuenta(uuid, text)            SET search_path = '';

-- ---------------------------------------------------------------------------
-- 2) EXECUTE: nada para PUBLIC ni anon.
-- ---------------------------------------------------------------------------
-- Helpers de RLS: las evalúan las políticas de authenticated (y las usa service_role).
REVOKE EXECUTE ON FUNCTION public.current_uid()               FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.has_role(text)              FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.has_any_role(text[])        FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_admin()                  FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_piletero()               FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_supervisor_pileteria()   FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.my_cuenta_ids()             FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.current_uid()               TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.has_role(text)              TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.has_any_role(text[])        TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.is_admin()                  TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.is_piletero()               TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.is_supervisor_pileteria()   TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.my_cuenta_ids()             TO authenticated, service_role;

-- RPCs del piletero que usan auth.uid() adentro: solo usuarios autenticados.
REVOKE EXECUTE ON FUNCTION public.register_push_token(text, jsonb)  FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.unregister_push_token(text)       FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION public.register_push_token(text, jsonb)  TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION public.unregister_push_token(text)       TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION pileteria.add_product_to_report(bigint, bigint, numeric, text, text, timestamptz, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION pileteria.can_add_product_to_report(bigint) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.add_product_to_report(bigint, bigint, numeric, text, text, timestamptz, text) TO authenticated, service_role;
GRANT  EXECUTE ON FUNCTION pileteria.can_add_product_to_report(bigint) TO authenticated, service_role;

-- Funciones internas que reciben un user_id arbitrario o leen datos de todas las cuentas sin
-- chequear a quien llama: solo service_role (Edge Functions de cron) y postgres. Los clientes usan
-- los wrappers públicos de arriba, que pasan auth.uid().
REVOKE EXECUTE ON FUNCTION notifications.register_push_token(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION notifications.unregister_push_token(uuid, text)      FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION notifications.register_push_token(uuid, text, jsonb) TO service_role;
GRANT  EXECUTE ON FUNCTION notifications.unregister_push_token(uuid, text)      TO service_role;
REVOKE EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas()           FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.get_visitas_prolongadas(integer) FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION pileteria.get_tareas_atrasadas()           TO service_role;
GRANT  EXECUTE ON FUNCTION pileteria.get_visitas_prolongadas(integer) TO service_role;

-- Triggers: Postgres chequea EXECUTE al crear el trigger, no al dispararlo; nadie los invoca a mano.
REVOKE EXECUTE ON FUNCTION pileteria.log_reporte_change()   FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION pileteria.track_catalog_change() FROM PUBLIC, anon, authenticated;
