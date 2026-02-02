-- ============================================
-- Migración: Permisos de acceso a schemas para API
-- Fecha: 2026-01-20
-- ============================================
-- PostgREST necesita permisos USAGE en los schemas y SELECT/INSERT/UPDATE/DELETE
-- en las tablas para que los roles anon y authenticated puedan acceder vía API.
-- RLS se encarga de filtrar qué filas puede ver/modificar cada usuario.

-- ===========================================
-- SCHEMA: worker
-- ===========================================
GRANT USAGE ON SCHEMA worker TO anon, authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA worker TO authenticated;
GRANT INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA worker TO authenticated;
-- Permisos para tablas futuras
ALTER DEFAULT PRIVILEGES IN SCHEMA worker
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;
-- Secuencias (para INSERTs con SERIAL/IDENTITY)
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA worker TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA worker
  GRANT USAGE, SELECT ON SEQUENCES TO authenticated;

-- ===========================================
-- SCHEMA: clients
-- ===========================================
GRANT USAGE ON SCHEMA clients TO anon, authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA clients TO authenticated;
GRANT INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA clients TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA clients
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA clients TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA clients
  GRANT USAGE, SELECT ON SEQUENCES TO authenticated;

-- ===========================================
-- SCHEMA: pileteria
-- ===========================================
GRANT USAGE ON SCHEMA pileteria TO anon, authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA pileteria TO authenticated;
GRANT INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA pileteria TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA pileteria
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA pileteria TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA pileteria
  GRANT USAGE, SELECT ON SEQUENCES TO authenticated;

-- ===========================================
-- SCHEMA: stock
-- ===========================================
GRANT USAGE ON SCHEMA stock TO anon, authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA stock TO authenticated;
GRANT INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA stock TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA stock
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA stock TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA stock
  GRANT USAGE, SELECT ON SEQUENCES TO authenticated;

-- ===========================================
-- SCHEMA: trabajos
-- ===========================================
GRANT USAGE ON SCHEMA trabajos TO anon, authenticated;
GRANT SELECT ON ALL TABLES IN SCHEMA trabajos TO authenticated;
GRANT INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA trabajos TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA trabajos
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO authenticated;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA trabajos TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA trabajos
  GRANT USAGE, SELECT ON SEQUENCES TO authenticated;

-- ===========================================
-- SERVICE ROLE: Acceso completo a todos los schemas
-- ===========================================
-- service_role es usado por Edge Functions y backend.
-- Necesita acceso completo para operaciones administrativas.
GRANT USAGE ON SCHEMA worker TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA worker TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA worker TO service_role;

GRANT USAGE ON SCHEMA clients TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA clients TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA clients TO service_role;

GRANT USAGE ON SCHEMA pileteria TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA pileteria TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA pileteria TO service_role;

GRANT USAGE ON SCHEMA stock TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA stock TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA stock TO service_role;

GRANT USAGE ON SCHEMA trabajos TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA trabajos TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA trabajos TO service_role;
