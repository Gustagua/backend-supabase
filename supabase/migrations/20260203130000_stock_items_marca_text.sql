-- ============================================
-- Migración: Agregar campos a stock.items para ABM simplificado
-- Fecha: 2026-02-03
-- ============================================
-- El ABM de productos necesita:
-- 1. Campo 'marca' como texto directo (más simple que FK a stock.marcas)
-- 2. Campos vendible/stockeable para control de inventario

-- Agregar campo marca como texto libre
ALTER TABLE stock.items 
  ADD COLUMN IF NOT EXISTS marca TEXT;

-- Migrar datos existentes desde la FK si hay
UPDATE stock.items i
SET marca = m.nombre
FROM stock.marcas m
WHERE i.marca_id = m.id
  AND i.marca IS NULL;

-- Agregar columnas vendible/stockeable si no existen
ALTER TABLE stock.items 
  ADD COLUMN IF NOT EXISTS vendible BOOLEAN NOT NULL DEFAULT true;

ALTER TABLE stock.items 
  ADD COLUMN IF NOT EXISTS stockeable BOOLEAN NOT NULL DEFAULT true;

COMMENT ON COLUMN stock.items.marca IS 'Marca del producto como texto libre';
COMMENT ON COLUMN stock.items.vendible IS 'Si el producto se puede vender a clientes';
COMMENT ON COLUMN stock.items.stockeable IS 'Si se trackea inventario del producto';

-- Eliminar icono de medicion_tipos también (no se usa)
ALTER TABLE pileteria.medicion_tipos 
  DROP COLUMN IF EXISTS icono;
