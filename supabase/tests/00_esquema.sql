-- pgTAP: invariantes del esquema. Corre con scripts/db-test.sh después de db-migrate.sh.
BEGIN;
SELECT plan(14);

SELECT has_schema(s, format('existe el schema %s', s))
FROM unnest(ARRAY['worker','clients','pileteria','stock','trabajos','audit','notifications','ops']) AS s;

-- La RLS es la autoridad de permisos: ninguna tabla de los schemas de negocio sin RLS.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND NOT c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications','ops')$$,
  'todas las tablas de negocio tienen RLS habilitada (sin excepciones)');

SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications','ops')
      AND NOT EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid AND p.polpermissive)$$,
  'toda tabla con RLS tiene al menos una política permisiva');

-- Toda SECURITY DEFINER corre con search_path fijo y vacío (nombres calificados): sin esto un usuario
-- puede anteponer un schema propio y hacer que la función ejecute su código con los privilegios del dueño.
SELECT is_empty(
  $$SELECT n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prosecdef
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications','ops')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND NOT ('search_path=""' = ANY (COALESCE(p.proconfig, '{}'::text[])))$$,
  'toda función SECURITY DEFINER tiene search_path fijo y vacío (sin excepciones)');

-- Ninguna SECURITY DEFINER es ejecutable por anon (ni por PUBLIC, que incluye a anon).
SELECT is_empty(
  $$SELECT n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prosecdef
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications','ops')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND has_function_privilege('anon', p.oid, 'EXECUTE')$$,
  'ninguna función SECURITY DEFINER es ejecutable por anon');

-- Ninguna función de negocio (invoker o definer) sin search_path fijo: es el aviso
-- function_search_path_mutable del linter de Supabase (`supabase db advisors`).
SELECT is_empty(
  $$SELECT n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prokind IN ('f','p')
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications','ops')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND NOT EXISTS (SELECT 1 FROM unnest(COALESCE(p.proconfig, '{}'::text[])) c WHERE c LIKE 'search_path=%')$$,
  'ninguna función de los schemas de negocio queda sin search_path fijo');

-- Cuenta desactivada (#103): toda tabla de negocio con RLS (y storage.objects) lleva la política restrictiva
-- `solo_cuenta_activa`. Una tabla nueva sin ella dejaría leer o escribir a una cuenta desactivada con sus filas propias.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r','p') AND c.relrowsecurity
      AND (n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications','ops')
           OR (n.nspname = 'storage' AND c.relname = 'objects'))
      AND NOT EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid AND p.polname = 'solo_cuenta_activa'
                        AND NOT p.polpermissive)$$,
  'toda tabla de negocio tiene la política restrictiva solo_cuenta_activa');

SELECT * FROM finish();
ROLLBACK;
