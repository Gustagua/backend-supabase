-- ============================================
-- Migración: Sistema de Mediciones y Propiedades Configurables
-- Fecha: 2026-01-21
-- ============================================
-- Permite configurar qué mediciones aplican a cada piscina según sus propiedades.
-- Las propiedades (pileta, cloración_salina, climatizada, etc.) habilitan mediciones específicas.
-- Los rangos de estado (crítico/warning/ideal) permiten visualización por colores.

-- ===========================================
-- TIPOS DE MEDICIÓN (catálogo maestro)
-- ===========================================
CREATE TABLE IF NOT EXISTS pileteria.medicion_tipos (
  id SERIAL PRIMARY KEY,
  codigo VARCHAR(50) UNIQUE NOT NULL,    -- 'ph', 'cloro_libre', 'sal_ppm'
  nombre VARCHAR(100) NOT NULL,          -- 'pH', 'Cloro libre', 'Sal'
  unidad VARCHAR(20),                    -- 'ppm', '°C', '%', NULL (adimensional)
  tipo_dato VARCHAR(20) NOT NULL         -- 'decimal', 'integer', 'enum'
    CHECK (tipo_dato IN ('decimal', 'integer', 'enum')),
  
  -- Límites de validación (min/max absolutos)
  valor_min DECIMAL,
  valor_max DECIMAL,
  
  -- Rangos de estado para visualización (6 niveles de color)
  -- NULL = no aplica ese rango para esta medición
  rango_critico_bajo DECIMAL,     -- < este = ROJO (crítico bajo)
  rango_warning_bajo DECIMAL,     -- < este = NARANJA (warning bajo)  
  rango_ideal_min DECIMAL,        -- >= este Y <= ideal_max = VERDE
  rango_ideal_max DECIMAL,
  rango_warning_alto DECIMAL,     -- > este = NARANJA (warning alto)
  rango_critico_alto DECIMAL,     -- > este = ROJO (crítico alto)
  
  -- Para mediciones tipo 'enum'
  opciones_enum JSONB,            -- ['muy_malo', 'malo', 'regular', 'bueno', 'excelente']
  
  icono VARCHAR(50),
  orden INT DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

-- Datos iniciales de tipos de medición
INSERT INTO pileteria.medicion_tipos (
  codigo, nombre, unidad, tipo_dato,
  valor_min, valor_max,
  rango_critico_bajo, rango_warning_bajo, rango_ideal_min, rango_ideal_max, rango_warning_alto, rango_critico_alto,
  icono, orden
) VALUES 
  -- pH: escala 0-14, ideal 7.2-7.6
  ('ph', 'pH', NULL, 'decimal',
   0, 14,
   6.8, 7.0, 7.2, 7.6, 7.8, 8.0,
   'science', 1),
  
  -- Cloro libre: ppm, ideal 1.0-3.0
  ('cloro_libre', 'Cloro libre', 'ppm', 'decimal',
   0, 10,
   0.5, 0.8, 1.0, 3.0, 4.0, 5.0,
   'water_drop', 2),
  
  -- Sal: ppm, para cloración salina
  ('sal_ppm', 'Sal', 'ppm', 'decimal',
   0, 10000,
   2500, 2700, 3000, 3500, 4000, 4500,
   'water', 3),
  
  -- Producción de cloro: %, sin rangos de alerta
  ('produccion_cloro', 'Producción cloro', '%', 'integer',
   0, 100,
   NULL, NULL, NULL, NULL, NULL, NULL,
   'settings', 4),
  
  -- Temperatura: °C, para piscinas climatizadas
  ('temperatura', 'Temperatura', '°C', 'decimal',
   0, 50,
   NULL, 24, 26, 30, 32, NULL,
   'thermostat', 5),
  
  -- Estado de piscina: enum con 5 niveles (del legacy)
  ('estado_piscina', 'Estado de piscina', NULL, 'enum',
   NULL, NULL,
   NULL, NULL, NULL, NULL, NULL, NULL,
   'visibility', 6)
ON CONFLICT (codigo) DO UPDATE SET
  nombre = EXCLUDED.nombre,
  rango_critico_bajo = EXCLUDED.rango_critico_bajo,
  rango_warning_bajo = EXCLUDED.rango_warning_bajo,
  rango_ideal_min = EXCLUDED.rango_ideal_min,
  rango_ideal_max = EXCLUDED.rango_ideal_max,
  rango_warning_alto = EXCLUDED.rango_warning_alto,
  rango_critico_alto = EXCLUDED.rango_critico_alto,
  updated_at = NOW();

-- Opciones para estado_piscina (del legacy: 0=muy_malo a 4=excelente)
UPDATE pileteria.medicion_tipos 
SET opciones_enum = '["muy_malo", "malo", "regular", "bueno", "excelente"]'::jsonb
WHERE codigo = 'estado_piscina';


-- ===========================================
-- PROPIEDADES (añadir código si no existe)
-- ===========================================
ALTER TABLE pileteria.propiedades 
  ADD COLUMN IF NOT EXISTS codigo VARCHAR(50) UNIQUE;

-- Crear índice para búsquedas por código
CREATE INDEX IF NOT EXISTS idx_propiedades_codigo 
  ON pileteria.propiedades(codigo) WHERE codigo IS NOT NULL;

-- Insertar propiedades base
INSERT INTO pileteria.propiedades (codigo, nombre, descripcion, icono) VALUES
  -- Propiedad base: toda piscina la tiene (habilita pH, cloro, estado)
  ('pileta', 'Pileta', 'Propiedad base de toda piscina', 'pool'),
  -- Propiedades específicas
  ('cloracion_salina', 'Cloración salina', 'Piscina con clorador salino', 'settings'),
  ('climatizada', 'Climatizada', 'Piscina con sistema de climatización', 'thermostat'),
  ('cubierta', 'Cubierta', 'Piscina techada/interior', 'roofing'),
  ('exterior', 'Exterior', 'Piscina al aire libre', 'wb_sunny'),
  ('jacuzzi', 'Jacuzzi/Spa', 'Hidromasaje o spa', 'hot_tub')
ON CONFLICT (codigo) DO NOTHING;


-- ===========================================
-- PROPIEDAD → MEDICIONES
-- ===========================================
-- Define qué mediciones habilita cada propiedad.
-- Si existe el registro, la propiedad habilita esa medición.
-- No hay campo 'activo' - si no queremos la relación, eliminamos el registro.

CREATE TABLE IF NOT EXISTS pileteria.propiedad_mediciones (
  propiedad_id INT NOT NULL REFERENCES pileteria.propiedades(id) ON DELETE CASCADE,
  medicion_tipo_id INT NOT NULL REFERENCES pileteria.medicion_tipos(id) ON DELETE CASCADE,
  obligatoria BOOLEAN DEFAULT false,  -- Si es obligatorio completarla en reportes
  orden INT DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  PRIMARY KEY (propiedad_id, medicion_tipo_id)
);

-- Propiedad "pileta" habilita: pH, cloro_libre, estado_piscina (mediciones base)
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, m.id, true, m.orden
FROM pileteria.propiedades p
CROSS JOIN pileteria.medicion_tipos m
WHERE p.codigo = 'pileta' 
  AND m.codigo IN ('ph', 'cloro_libre', 'estado_piscina')
ON CONFLICT DO NOTHING;

-- Propiedad "cloracion_salina" habilita: sal_ppm, produccion_cloro
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, m.id, true, m.orden
FROM pileteria.propiedades p
CROSS JOIN pileteria.medicion_tipos m
WHERE p.codigo = 'cloracion_salina' 
  AND m.codigo IN ('sal_ppm', 'produccion_cloro')
ON CONFLICT DO NOTHING;

-- Propiedad "climatizada" habilita: temperatura
INSERT INTO pileteria.propiedad_mediciones (propiedad_id, medicion_tipo_id, obligatoria, orden)
SELECT p.id, m.id, true, m.orden
FROM pileteria.propiedades p
CROSS JOIN pileteria.medicion_tipos m
WHERE p.codigo = 'climatizada' 
  AND m.codigo = 'temperatura'
ON CONFLICT DO NOTHING;


-- ===========================================
-- ASIGNAR PROPIEDAD "pileta" A TODAS LAS PISCINAS EXISTENTES
-- ===========================================
-- Toda piscina debe tener la propiedad base "pileta"
INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id, created_at)
SELECT 
  (SELECT id FROM pileteria.propiedades WHERE codigo = 'pileta'),
  p.id,
  NOW()
FROM pileteria.piscinas p
WHERE NOT EXISTS (
  SELECT 1 FROM pileteria.propiedades_piscina pp
  JOIN pileteria.propiedades prop ON pp.propiedad_id = prop.id
  WHERE pp.piscina_id = p.id AND prop.codigo = 'pileta'
)
ON CONFLICT DO NOTHING;


-- ===========================================
-- REPORTE_MEDICIONES (valores registrados en cada reporte)
-- ===========================================
CREATE TABLE IF NOT EXISTS pileteria.reporte_mediciones (
  id SERIAL PRIMARY KEY,
  reporte_id INT NOT NULL REFERENCES pileteria.reportes(id) ON DELETE CASCADE,
  medicion_tipo_id INT NOT NULL REFERENCES pileteria.medicion_tipos(id),
  
  -- Solo uno de estos tiene valor según tipo_dato
  valor_decimal DECIMAL,
  valor_entero INT,
  valor_enum VARCHAR(50),
  
  -- Estado calculado al guardar (para queries rápidos y visualización)
  estado VARCHAR(20) CHECK (estado IN (
    'critico_bajo', 'warning_bajo', 'ideal', 'warning_alto', 'critico_alto', 'sin_rango'
  )),
  
  created_at TIMESTAMPTZ DEFAULT NOW(),
  
  UNIQUE(reporte_id, medicion_tipo_id)
);

-- Índices para análisis temporal y queries de reportes
CREATE INDEX IF NOT EXISTS idx_reporte_mediciones_tipo_fecha 
  ON pileteria.reporte_mediciones(medicion_tipo_id, created_at);

CREATE INDEX IF NOT EXISTS idx_reporte_mediciones_reporte 
  ON pileteria.reporte_mediciones(reporte_id);

CREATE INDEX IF NOT EXISTS idx_reporte_mediciones_estado 
  ON pileteria.reporte_mediciones(estado) WHERE estado IN ('critico_bajo', 'critico_alto');


-- ===========================================
-- FUNCIÓN: Calcular estado de medición
-- ===========================================
CREATE OR REPLACE FUNCTION pileteria.calcular_estado_medicion(
  p_medicion_tipo_id INT,
  p_valor DECIMAL
) RETURNS VARCHAR(20) AS $$
DECLARE
  v_tipo pileteria.medicion_tipos%ROWTYPE;
BEGIN
  SELECT * INTO v_tipo FROM pileteria.medicion_tipos WHERE id = p_medicion_tipo_id;
  
  IF NOT FOUND OR p_valor IS NULL THEN
    RETURN 'sin_rango';
  END IF;
  
  -- Crítico bajo
  IF v_tipo.rango_critico_bajo IS NOT NULL AND p_valor < v_tipo.rango_critico_bajo THEN
    RETURN 'critico_bajo';
  END IF;
  
  -- Crítico alto
  IF v_tipo.rango_critico_alto IS NOT NULL AND p_valor > v_tipo.rango_critico_alto THEN
    RETURN 'critico_alto';
  END IF;
  
  -- Warning bajo
  IF v_tipo.rango_warning_bajo IS NOT NULL AND p_valor < v_tipo.rango_warning_bajo THEN
    RETURN 'warning_bajo';
  END IF;
  
  -- Warning alto
  IF v_tipo.rango_warning_alto IS NOT NULL AND p_valor > v_tipo.rango_warning_alto THEN
    RETURN 'warning_alto';
  END IF;
  
  -- Ideal (dentro del rango ideal)
  IF v_tipo.rango_ideal_min IS NOT NULL AND v_tipo.rango_ideal_max IS NOT NULL THEN
    IF p_valor >= v_tipo.rango_ideal_min AND p_valor <= v_tipo.rango_ideal_max THEN
      RETURN 'ideal';
    END IF;
    -- Entre warning e ideal
    IF p_valor < v_tipo.rango_ideal_min THEN
      RETURN 'warning_bajo';
    END IF;
    IF p_valor > v_tipo.rango_ideal_max THEN
      RETURN 'warning_alto';
    END IF;
  END IF;
  
  RETURN 'sin_rango';
END;
$$ LANGUAGE plpgsql IMMUTABLE;


-- ===========================================
-- TRIGGER: Auto-calcular estado al insertar/actualizar
-- ===========================================
CREATE OR REPLACE FUNCTION pileteria.trigger_calcular_estado_medicion()
RETURNS TRIGGER AS $$
BEGIN
  -- Usar valor_decimal o valor_entero según corresponda
  NEW.estado := pileteria.calcular_estado_medicion(
    NEW.medicion_tipo_id,
    COALESCE(NEW.valor_decimal, NEW.valor_entero::decimal)
  );
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_calcular_estado_medicion ON pileteria.reporte_mediciones;
CREATE TRIGGER trg_calcular_estado_medicion
  BEFORE INSERT OR UPDATE ON pileteria.reporte_mediciones
  FOR EACH ROW
  EXECUTE FUNCTION pileteria.trigger_calcular_estado_medicion();


-- ===========================================
-- PERMISOS (para PostgREST)
-- ===========================================
GRANT SELECT ON pileteria.medicion_tipos TO anon, authenticated;
GRANT SELECT ON pileteria.propiedad_mediciones TO anon, authenticated;
GRANT SELECT, INSERT ON pileteria.reporte_mediciones TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE pileteria.medicion_tipos_id_seq TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE pileteria.reporte_mediciones_id_seq TO authenticated;


-- ===========================================
-- COMENTARIOS
-- ===========================================
COMMENT ON TABLE pileteria.medicion_tipos IS 
  'Catálogo de tipos de medición con rangos configurables para alertas visuales';

COMMENT ON TABLE pileteria.propiedad_mediciones IS 
  'Define qué mediciones habilita cada propiedad de piscina';

COMMENT ON TABLE pileteria.reporte_mediciones IS 
  'Valores de mediciones registrados en cada reporte, con estado calculado';

COMMENT ON FUNCTION pileteria.calcular_estado_medicion IS 
  'Calcula el estado (crítico/warning/ideal) de una medición según los rangos configurados';
