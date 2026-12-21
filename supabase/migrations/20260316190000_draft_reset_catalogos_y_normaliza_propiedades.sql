-- Reset de catalogos de stock (7 items simplificados) y normalizacion de propiedades de pileteria.
--
-- Objetivo:
-- 1) Dejar los catalogos de stock con 7 items SIMPLIFICADOS (1 por tipo).
--    TEMPORAL: hasta implementacion del modulo de stock completo.
--    Ver docs/STOCK_SIMPLIFICADO.md para detalles de la decision.
-- 2) Normalizar propiedades de pileteria (unificar codigos legacy/new) y su mapeo a mediciones.
--
-- HISTORIA (issue #17, 21/12/2026): esta migracion nacio como borrador destructivo (DELETE de
-- reporte_items, items, marcas, categorias, propiedades y propiedad_mediciones). Ya esta aplicada en los
-- ambientes existentes (Supabase solo registra la version, no un checksum), asi que su contenido solo
-- importa a los ambientes NUEVOS. Se la dejo sin ningun borrado y con el MISMO resultado final en una
-- base desde cero:
--   - los catalogos se reponen por UPSERT con los mismos ids (items, categorias, marcas) y por codigo
--     (propiedades, propiedad_mediciones);
--   - lo que antes se borraba se DESACTIVA (activo = false): marcas, categorias, items y propiedades que no
--     son del conjunto simplificado/canonico. Quedan en la base, sin uso, y se pueden reactivar;
--   - si el ambiente ya tiene reportes con productos (pileteria.reporte_items no esta vacia), los catalogos
--     de stock existentes NO se pisan ni se desactivan: solo se agregan los que faltan. Nunca se borra
--     ni se reescribe el historial de un piletero.
-- Convencion de migraciones con borrados: docs/deploy.md, «Migraciones destructivas».

BEGIN;

-- ============================================================================
-- A) RESET + RESEED DE STOCK
-- ============================================================================

-- Sin DELETE: los catalogos se reponen por UPSERT con los mismos ids y lo que sobra se desactiva.
-- Los UPDATE de los ON CONFLICT y las desactivaciones solo corren si el ambiente NO tiene historial de
-- productos en reportes (pileteria.reporte_items vacia): en una base desde cero siempre es asi.

-- Categorias legacy esperadas (normalizadas, sin duplicados).
INSERT INTO stock.categorias (id, nombre, descripcion, orden, activo)
OVERRIDING SYSTEM VALUE
VALUES
  (1, 'Sal', 'Productos a base de sal', 1, true),
  (2, 'Cloro', 'Productos clorados para desinfeccion', 2, true),
  (3, 'Ph', 'Reguladores de pH', 3, true),
  (4, 'Alguicida', 'Control de algas', 4, true),
  (5, 'Clarificador', 'Clarificadores de agua', 5, true),
  (6, 'Antiespumante', 'Control de espuma', 6, true)
ON CONFLICT (id) DO UPDATE
SET
  nombre = EXCLUDED.nombre,
  descripcion = EXCLUDED.descripcion,
  orden = EXCLUDED.orden,
  activo = EXCLUDED.activo
WHERE NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);

UPDATE stock.categorias
SET activo = false
WHERE id NOT IN (1, 2, 3, 4, 5, 6)
  AND activo
  AND NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);

-- Una sola marca generica (temporal hasta modulo stock completo).
INSERT INTO stock.marcas (id, nombre, descripcion, activo)
OVERRIDING SYSTEM VALUE
VALUES
  (1, 'Sin Marca', 'Marca generica', true)
ON CONFLICT (id) DO UPDATE
SET
  nombre = EXCLUDED.nombre,
  descripcion = EXCLUDED.descripcion,
  activo = EXCLUDED.activo
WHERE NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);

UPDATE stock.marcas
SET activo = false
WHERE id <> 1
  AND activo
  AND NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);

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

  -- Productos SIMPLIFICADOS: 7 items unicos (1 por tipo de producto).
  -- TEMPORAL: hasta implementacion del modulo de stock completo.
  -- El nombre del item ES la categoria para simplificar el selector en mobile/web.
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
    (1, 1, 1, 'Sin Marca', v_kg, 'Sal',           'producto', true, '{"simplificado": true}', true, true),
    (2, 2, 1, 'Sin Marca', v_kg, 'Cloro',         'producto', true, '{"simplificado": true}', true, true),
    (3, 4, 1, 'Sin Marca', v_l,  'Alguicida',     'producto', true, '{"simplificado": true}', true, true),
    (4, 3, 1, 'Sin Marca', v_l,  'pH +',          'producto', true, '{"simplificado": true}', true, true),
    (5, 3, 1, 'Sin Marca', v_l,  'pH -',          'producto', true, '{"simplificado": true}', true, true),
    (6, 6, 1, 'Sin Marca', v_l,  'Antiespumante', 'producto', true, '{"simplificado": true}', true, true),
    (7, 5, 1, 'Sin Marca', v_l,  'Clarificador',  'producto', true, '{"simplificado": true}', true, true)
  ON CONFLICT (id) DO UPDATE
  SET
    categoria_id = EXCLUDED.categoria_id,
    marca_id = EXCLUDED.marca_id,
    marca = EXCLUDED.marca,
    unidad_medida_id = EXCLUDED.unidad_medida_id,
    nombre = EXCLUDED.nombre,
    descripcion = NULL,
    codigo = NULL,
    concentracion = NULL,
    tipo = EXCLUDED.tipo,
    activo = EXCLUDED.activo,
    metadata = EXCLUDED.metadata,
    vendible = EXCLUDED.vendible,
    stockeable = EXCLUDED.stockeable
  WHERE NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);

  UPDATE stock.items
  SET activo = false
  WHERE id NOT IN (1, 2, 3, 4, 5, 6, 7)
    AND activo
    AND NOT EXISTS (SELECT 1 FROM pileteria.reporte_items);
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
  descripcion TEXT
) ON COMMIT DROP;

INSERT INTO tmp_prop_canon (codigo, nombre, descripcion) VALUES
  ('pileta', 'Pileta', 'Propiedad base para piletas tratadas'),
  ('cloracion_salina', 'Cloracion salina', 'Pileta con clorador salino'),
  ('climatizada', 'Climatizada', 'Pileta con sistema de climatizacion'),
  ('cerrada', 'Cerrada', 'Pileta fuera de servicio temporalmente'),
  ('infantil', 'Infantil', 'Pileta para ninos'),
  ('suite', 'Suite', 'Pileta de uso privado o premium'),
  ('fuente', 'Fuente', 'Fuente o espejo de agua ornamental'),
  ('canaleton', 'Canaleton', 'Pileta con rebalse tipo canaleton'),
  ('cubierta', 'Cubierta', 'Pileta techada/interior'),
  ('exterior', 'Exterior', 'Pileta al aire libre'),
  ('jacuzzi', 'Jacuzzi/Spa', 'Hidromasaje o spa');

-- Upsert de propiedades canonicas.
INSERT INTO pileteria.propiedades (codigo, nombre, descripcion, activo)
SELECT c.codigo, c.nombre, c.descripcion, true
FROM tmp_prop_canon c
ON CONFLICT (codigo) DO UPDATE
SET
  nombre = EXCLUDED.nombre,
  descripcion = EXCLUDED.descripcion,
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

-- Las relaciones con propiedades no canonicas se conservan (ya se copiaron a la canonica arriba): esas
-- propiedades quedan desactivadas mas abajo.

-- El mapeo propiedad -> mediciones se repone por UPSERT (sin vaciar la tabla primero).
-- Mapeo propiedad -> mediciones (canonico)
-- Base tratada: pH + cloro libre (no obligatorias)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo IN ('ph', 'cloro_libre')
WHERE p.codigo = 'pileta'
ON CONFLICT (propiedad_id, medicion_tipo_id) DO UPDATE
SET obligatoria = EXCLUDED.obligatoria, orden = EXCLUDED.orden;

-- Cloracion salina: sal + produccion (no obligatorias)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo IN ('sal_ppm', 'produccion_cloro')
WHERE p.codigo = 'cloracion_salina'
ON CONFLICT (propiedad_id, medicion_tipo_id) DO UPDATE
SET obligatoria = EXCLUDED.obligatoria, orden = EXCLUDED.orden;

-- Climatizada: temperatura (no obligatoria)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo = 'temperatura'
WHERE p.codigo = 'climatizada'
ON CONFLICT (propiedad_id, medicion_tipo_id) DO UPDATE
SET obligatoria = EXCLUDED.obligatoria, orden = EXCLUDED.orden;

-- Opcional para spa/jacuzzi: temperatura sugerida (no obligatoria)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, mt.id, false, mt.orden
FROM pileteria.propiedades p
JOIN pileteria.medicion_tipos mt ON mt.codigo = 'temperatura'
WHERE p.codigo = 'jacuzzi'
ON CONFLICT (propiedad_id, medicion_tipo_id) DO UPDATE
SET obligatoria = EXCLUDED.obligatoria, orden = EXCLUDED.orden;

-- Desactivar (no borrar) las propiedades no canonicas tras migrar relaciones.
UPDATE pileteria.propiedades
SET activo = false, updated_at = NOW()
WHERE codigo NOT IN (SELECT codigo FROM tmp_prop_canon)
  AND activo;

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
