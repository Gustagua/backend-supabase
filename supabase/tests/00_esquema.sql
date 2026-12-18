-- pgTAP: invariantes del esquema. Corre con scripts/db-test.sh después de db-migrate.sh.
BEGIN;
SELECT plan(11);

SELECT has_schema(s, format('existe el schema %s', s))
FROM unnest(ARRAY['worker','clients','pileteria','stock','trabajos','audit','notifications']) AS s;

-- La RLS es la autoridad de permisos: ninguna tabla de los schemas de negocio sin RLS.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND NOT c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications')$$,
  'todas las tablas de negocio tienen RLS habilitada (sin excepciones)');

SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid)$$,
  'toda tabla con RLS tiene al menos una política');

-- Toda SECURITY DEFINER corre con search_path fijo y vacío (nombres calificados): sin esto un usuario
-- puede anteponer un schema propio y hacer que la función ejecute su código con los privilegios del dueño.
SELECT is_empty(
  $$SELECT n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prosecdef
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND NOT ('search_path=""' = ANY (COALESCE(p.proconfig, '{}'::text[])))$$,
  'toda función SECURITY DEFINER tiene search_path fijo y vacío (sin excepciones)');

-- Ninguna SECURITY DEFINER es ejecutable por anon (ni por PUBLIC, que incluye a anon).
SELECT is_empty(
  $$SELECT n.nspname || '.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')'
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE p.prosecdef
      AND n.nspname IN ('public','worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = p.oid AND d.deptype = 'e')
      AND has_function_privilege('anon', p.oid, 'EXECUTE')$$,
  'ninguna función SECURITY DEFINER es ejecutable por anon');

SELECT * FROM finish();
ROLLBACK;
