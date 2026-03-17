-- =============================================================================
-- Migracion: Refrescar grants de API para schemas de negocio
-- Fecha: 2026-03-17
-- Descripcion:
--   Reaplica permisos para que PostgREST pueda operar sobre los schemas
--   expuestos mediante rol authenticated y service_role.
--
-- Nota importante:
--   La exposicion de schemas en PostgREST (Exposed schemas) NO se configura por SQL,
--   se configura en Supabase Dashboard > Settings > API.
-- =============================================================================

DO $$
DECLARE
  schema_name text;
BEGIN
  FOREACH schema_name IN ARRAY ARRAY['worker', 'clients', 'pileteria', 'stock', 'trabajos', 'notifications']
  LOOP
    -- Acceso a schema
    EXECUTE format('GRANT USAGE ON SCHEMA %I TO anon, authenticated;', schema_name);
    EXECUTE format('GRANT USAGE ON SCHEMA %I TO service_role;', schema_name);

    -- Tablas existentes
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO authenticated;', schema_name);
    EXECUTE format('GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA %I TO service_role;', schema_name);

    -- Secuencias existentes
    EXECUTE format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA %I TO authenticated;', schema_name);
    EXECUTE format('GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA %I TO service_role;', schema_name);

    -- Funciones existentes (RPC)
    EXECUTE format('GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA %I TO authenticated;', schema_name);
    EXECUTE format('GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA %I TO service_role;', schema_name);

    -- Objetos futuros: tablas
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;', schema_name);
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT ALL PRIVILEGES ON TABLES TO service_role;', schema_name);

    -- Objetos futuros: secuencias
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT USAGE, SELECT ON SEQUENCES TO authenticated;', schema_name);
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT ALL PRIVILEGES ON SEQUENCES TO service_role;', schema_name);

    -- Objetos futuros: funciones
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT EXECUTE ON FUNCTIONS TO authenticated;', schema_name);
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT EXECUTE ON FUNCTIONS TO service_role;', schema_name);
  END LOOP;
END
$$;
