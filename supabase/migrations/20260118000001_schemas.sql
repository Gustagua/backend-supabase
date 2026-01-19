-- ============================================
-- Migración 001: Esquemas base del sistema
-- Fecha: 2026-01-18
-- ============================================

-- Crear esquemas
CREATE SCHEMA IF NOT EXISTS worker;
CREATE SCHEMA IF NOT EXISTS clients;
CREATE SCHEMA IF NOT EXISTS pileteria;
CREATE SCHEMA IF NOT EXISTS stock;
CREATE SCHEMA IF NOT EXISTS trabajos;

COMMENT ON SCHEMA worker IS 'Usuarios internos de Gustagua (pileteros, gestores, etc)';
COMMENT ON SCHEMA clients IS 'Cuentas de clientes (individuales y empresas)';
COMMENT ON SCHEMA pileteria IS 'Módulo de gestión de piscinas';
COMMENT ON SCHEMA stock IS 'Módulo de inventario (productos y materiales)';
COMMENT ON SCHEMA trabajos IS 'Módulo de proyectos y mantenimiento';
