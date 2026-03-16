-- DRAFT MIGRATION (pendiente de aprobacion)
-- Objetivo:
-- 1) Limpiar catalogos de stock inconsistentes y resembrar base legacy normalizada.
-- 2) Normalizar propiedades de pileteria (unificar codigos legacy/new) y su mapeo a mediciones.
--
-- IMPORTANTE:
-- - Entorno en desarrollo: esta migracion es destructiva para catalogos.
-- - Elimina relaciones en pileteria.reporte_items para permitir reset de stock.items.

BEGIN;

-- ============================================================================
-- A) RESET + RESEED DE STOCK
-- ============================================================================

-- Evita bloqueos por FK: reporte_items referencia stock.items con ON DELETE RESTRICT.
DELETE FROM pileteria.reporte_items;

TRUNCATE TABLE stock.items RESTART IDENTITY;
TRUNCATE TABLE stock.marcas RESTART IDENTITY;
TRUNCATE TABLE stock.categorias RESTART IDENTITY;

-- Categorias legacy esperadas (normalizadas, sin duplicados).
INSERT INTO stock.categorias (id, nombre, descripcion, orden, activo)
OVERRIDING SYSTEM VALUE
VALUES
  (1, 'Sal', 'Productos a base de sal', 1, true),
  (2, 'Cloro', 'Productos clorados para desinfeccion', 2, true),
  (3, 'Ph', 'Reguladores de pH', 3, true),
  (4, 'Alguicida', 'Control de algas', 4, true),
  (5, 'Clarificador', 'Clarificadores de agua', 5, true),
  (6, 'Antiespumante', 'Control de espuma', 6, true);

-- Marcas legacy esperadas (normalizadas, deduplicadas).
-- Nota: en origen venia "Sin Marca" repetida (id 1 e id 7).
INSERT INTO stock.marcas (id, nombre, descripcion, activo)
OVERRIDING SYSTEM VALUE
VALUES
  (1, 'Sin Marca', 'Marca generica', true),
  (2, 'Makintal', NULL, true),
  (3, 'Nataclor', NULL, true),
  (4, 'Bio Clean', NULL, true),
  (5, 'Kushiro', NULL, true),
  (6, 'Brasil', NULL, true);

DO $$
DECLARE
  v_kg BIGINT;
  v_l BIGINT;
BEGIN
  SELECT id INTO v_kg FROM stock.unidades_medida WHERE abreviatura = 'kg' LIMIT 1;
  SELECT id INTO v_l  FROM stock.unidades_medida WHERE abreviatura = 'L'  LIMIT 1;

  IF v_kg IS NULL OR v_l IS NULL THEN
    RAISE EXCEPTION 'No se encontraron unidades base (kg/L) en stock.unidades_medida';
  END IF;

  -- Productos legacy esperados (normalizados).
  -- Criterio de unidad:
  -- - Solidos/granulados: kg
  -- - Liquidos/aditivos: L
  INSERT INTO stock.items (
    id,
    categoria_id,
    marca_id,
    marca,
    unidad_medida_id,
    nombre,
    tipo,
    activo,
    metadata,
    vendible,
    stockeable
  )
  OVERRIDING SYSTEM VALUE
  VALUES
    (1, 1, 1, 'Sin Marca', v_kg, 'Comun', 'producto', true, '{"legacy_unidad_codigo": 0}', true, true),
    (2, 2, 1, 'Sin Marca', v_kg, 'Tripleaccion', 'producto', true, '{"legacy_unidad_codigo": 0}', true, true),
    (3, 2, 1, 'Sin Marca', v_kg, 'Granulado', 'producto', true, '{"legacy_unidad_codigo": 0}', true, true),
    (4, 2, 1, 'Sin Marca', v_kg, 'A 90', 'producto', true, '{"legacy_unidad_codigo": 0}', true, true),
    (5, 3, 1, 'Sin Marca', v_l,  'pH +', 'producto', true, '{"legacy_unidad_codigo": 1}', true, true),
    (6, 3, 1, 'Sin Marca', v_l,  'pH -', 'producto', true, '{"legacy_unidad_codigo": 1}', true, true),
    (7, 4, 1, 'Sin Marca', v_l,  'Comun', 'producto', true, '{"legacy_unidad_codigo": 1}', true, true),
    (8, 5, 1, 'Sin Marca', v_l,  'Comun', 'producto', true, '{"legacy_unidad_codigo": 1}', true, true),
    (9, 6, 1, 'Sin Marca', v_l,  'Comun', 'producto', true, '{"legacy_unidad_codigo": 3}', true, true);
END $$;

-- Re-sincronizar secuencias identity luego de inserts explicitos.
SELECT setval(
  pg_get_serial_sequence('stock.categorias', 'id'),
  (SELECT COALESCE(MAX(id), 1) FROM stock.categorias),
  true
);

SELECT setval(
  pg_get_serial_sequence('stock.marcas', 'id'),
  (SELECT COALESCE(MAX(id), 1) FROM stock.marcas),
  true
);

SELECT setval(
  pg_get_serial_sequence('stock.items', 'id'),
  (SELECT COALESCE(MAX(id), 1) FROM stock.items),
  true
);

-- ============================================================================
-- B) NORMALIZACION DE PROPIEDADES (legacy POOL_* + codigos nuevos)
-- ============================================================================

CREATE TEMP TABLE tmp_prop_alias (
  alias_code TEXT PRIMARY KEY,
  canon_code TEXT NOT NULL
) ON COMMIT DROP;

INSERT INTO tmp_prop_alias (alias_code, canon_code) VALUES
  ('pool_cerrada', 'cerrada'),
  ('pool_infantil', 'infantil'),
  ('pool_suite', 'suite'),
  ('pool_cloracion', 'cloracion_salina'),
  ('pool_fuente', 'fuente'),
  ('pool_canaleton', 'canaleton'),
  ('pool_climatizada', 'climatizada'),
  ('pool_salina', 'cloracion_salina'),
  ('cloracion', 'cloracion_salina'),
  ('salina', 'cloracion_salina'),
  ('climatizada', 'climatizada'),
  ('cloracion_salina', 'cloracion_salina'),
  ('pileta', 'pileta'),
  ('cubierta', 'cubierta'),
  ('exterior', 'exterior'),
  ('jacuzzi', 'jacuzzi');

CREATE TEMP TABLE tmp_prop_canon (
  codigo TEXT PRIMARY KEY,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  icono TEXT
) ON COMMIT DROP;

INSERT INTO tmp_prop_canon (codigo, nombre, descripcion, icono) VALUES
  ('pileta', 'Pileta', 'Propiedad base para piletas tratadas', 'pool'),
  ('cloracion_salina', 'Cloracion salina', 'Pileta con clorador salino', 'settings'),
  ('climatizada', 'Climatizada', 'Pileta con sistema de climatizacion', 'thermostat'),
  ('cerrada', 'Cerrada', 'Pileta fuera de servicio temporalmente', 'do_not_disturb_on'),
  ('infantil', 'Infantil', 'Pileta para ninos', 'child_care'),
  ('suite', 'Suite', 'Pileta de uso privado o premium', 'star'),
  ('fuente', 'Fuente', 'Fuente o espejo de agua ornamental', 'water'),
  ('canaleton', 'Canaleton', 'Pileta con rebalse tipo canaleton', 'view_stream'),
  ('cubierta', 'Cubierta', 'Pileta techada/interior', 'roofing'),
  ('exterior', 'Exterior', 'Pileta al aire libre', 'wb_sunny'),
  ('jacuzzi', 'Jacuzzi/Spa', 'Hidromasaje o spa', 'hot_tub');

-- Upsert de propiedades canonicas.
INSERT INTO pileteria.propiedades (codigo, nombre, descripcion, icono, activo)
SELECT c.codigo, c.nombre, c.descripcion, c.icono, true
FROM tmp_prop_canon c
ON CONFLICT (codigo) DO UPDATE
SET
  nombre = EXCLUDED.nombre,
  descripcion = EXCLUDED.descripcion,
  icono = EXCLUDED.icono,
  activo = true,
  updated_at = NOW();

-- Mapa de propiedades existentes -> codigo canonico.
CREATE TEMP TABLE tmp_prop_map AS
SELECT
  p.id AS old_id,
  p.codigo AS old_code,
  COALESCE(a.canon_code, LOWER(p.codigo)) AS canon_code
FROM pileteria.propiedades p
LEFT JOIN tmp_prop_alias a ON LOWER(p.codigo) = a.alias_code;

-- Reasignar propiedades_piscina al id canonico.
INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id, metadata)
SELECT
  pc.id AS propiedad_id,
  pp.piscina_id,
  COALESCE(pp.metadata, '{}'::jsonb)
FROM pileteria.propiedades_piscina pp
JOIN tmp_prop_map m ON m.old_id = pp.propiedad_id
JOIN pileteria.propiedades pc ON pc.codigo = m.canon_code
ON CONFLICT (propiedad_id, piscina_id) DO UPDATE
SET metadata = EXCLUDED.metadata;

-- Quitar relaciones que quedaron colgando con codigos no canonicos.
DELETE FROM pileteria.propiedades_piscina pp
USING pileteria.propiedades p
WHERE pp.propiedad_id = p.id
  AND p.codigo NOT IN (SELECT codigo FROM tmp_prop_canon);

-- Borrar mapeo anterior para reconstruirlo canonicamente.
DELETE FROM pileteria.propiedad_mediciones;

-- Mapeo propiedad -> mediciones (canonico)
-- Base tratada: pH + cloro libre (no obligatorias)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo IN ('ph', 'cloro_libre')
WHERE p.codigo = 'pileta'
ON CONFLICT DO NOTHING;

-- Cloracion salina: sal + produccion (no obligatorias)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo IN ('sal_ppm', 'produccion_cloro')
WHERE p.codigo = 'cloracion_salina'
ON CONFLICT DO NOTHING;

-- Climatizada: temperatura (no obligatoria)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo = 'temperatura'
WHERE p.codigo = 'climatizada'
ON CONFLICT DO NOTHING;

-- Opcional para spa/jacuzzi: temperatura sugerida (no obligatoria)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo = 'temperatura'
WHERE p.codigo = 'jacuzzi'
ON CONFLICT DO NOTHING;

-- Eliminar propiedades no canonicas tras migrar relaciones.
DELETE FROM pileteria.propiedades
WHERE codigo NOT IN (SELECT codigo FROM tmp_prop_canon);

-- ============================================================================
-- C) VERSIONADO DE CATALOGOS (forzar refresh por delta/full sync)
-- ============================================================================

UPDATE pileteria.catalog_versions
SET
  version = version + 1,
  updated_at = NOW()
WHERE catalog IN (
  'categorias',
  'marcas',
  'items',
  'propiedades',
  'propiedades_piscina',
  'propiedad_mediciones'
);

COMMIT;
