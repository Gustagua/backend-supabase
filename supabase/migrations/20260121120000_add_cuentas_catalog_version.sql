-- ============================================
-- Migration: Agregar 'cuentas' a catalog_versions
-- Fecha: 2026-01-21
-- ============================================
-- Necesario para el delta sync de cuentas/hoteles asignados al piletero

INSERT INTO pileteria.catalog_versions (catalog, version)
VALUES ('cuentas', 1)
ON CONFLICT (catalog) DO NOTHING;
