-- =============================================================================
-- Migración: privilegios de tabla de public.worker_tokens y public.app_versions (G-11)
-- Hallazgo de la matriz de permisos (supabase/tests/10_permisos.sql, backend-supabase#12).
-- =============================================================================
-- En `public`, Supabase concede por defecto ALL (incluido TRUNCATE, REFERENCES y TRIGGER)
-- a anon y authenticated sobre toda tabla nueva. La RLS no alcanza a TRUNCATE: con ese
-- privilegio, cualquiera con la clave anon (que va en el cliente) podía vaciar
-- `worker_tokens` y `app_versions` sin pasar por ninguna política.
--
-- Esta migración conserva el comportamiento actual y quita lo que sobra:
--   * worker_tokens: la política `deny_all_for_regular_clients` ya negaba todo a los
--     clientes; solo la usan las Edge Functions con la service_role y las funciones
--     SECURITY DEFINER. anon y authenticated quedan sin ningún privilegio.
--   * app_versions: anon no tiene política (no leía nada); authenticated conserva
--     SELECT/INSERT/UPDATE/DELETE (la RLS deja escribir solo al admin) pero pierde
--     TRUNCATE, REFERENCES y TRIGGER.
-- service_role no se toca.

REVOKE ALL ON public.worker_tokens FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.app_versions FROM PUBLIC, anon;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON public.app_versions FROM authenticated;
