-- pgTAP: invariantes del esquema. Corre con scripts/db-test.sh después de db-migrate.sh.
BEGIN;
SELECT plan(9);

SELECT has_schema(s, format('existe el schema %s', s))
FROM unnest(ARRAY['worker','clients','pileteria','stock','trabajos','audit','notifications']) AS s;

-- La RLS es la autoridad de permisos: ninguna tabla de los schemas de negocio sin RLS.
-- DEUDA CONOCIDA (al migrar del monorepo, 2026-12-18): estas 4 tablas están sin RLS y quedan
-- exceptuadas hasta que se decida si son catálogos de solo lectura o necesitan políticas.
-- Para cerrar la deuda: habilitar RLS en una migración nueva y vaciar esta lista.
SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND NOT c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND n.nspname || '.' || c.relname NOT IN (
        'notifications.templates', 'pileteria.medicion_tipos',
        'pileteria.propiedad_mediciones', 'pileteria.reporte_mediciones')$$,
  'todas las tablas de negocio tienen RLS habilitada (salvo la deuda conocida)');

SELECT is_empty(
  $$SELECT n.nspname || '.' || c.relname
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'r' AND c.relrowsecurity
      AND n.nspname IN ('worker','clients','pileteria','stock','trabajos','audit','notifications')
      AND NOT EXISTS (SELECT 1 FROM pg_policy p WHERE p.polrelid = c.oid)$$,
  'toda tabla con RLS tiene al menos una política');

SELECT * FROM finish();
ROLLBACK;
