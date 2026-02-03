-- Migración: Crear tablas para presets de tareas
-- Fecha: 2026-02-02
-- Descripción: Los presets permiten crear configuraciones predefinidas de tareas
--              que luego se pueden aplicar rápidamente a nuevas piscinas.

-- Tabla de presets (configuraciones predefinidas)
CREATE TABLE pileteria.task_presets (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL UNIQUE,
  descripcion TEXT,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.task_presets IS 'Presets de configuración de tareas para aplicar a piscinas';

-- Items de cada preset (qué tareas incluye y si son obligatorias)
CREATE TABLE pileteria.task_preset_items (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  preset_id BIGINT NOT NULL REFERENCES pileteria.task_presets(id) ON DELETE CASCADE,
  tarea_id BIGINT NOT NULL REFERENCES pileteria.tareas(id) ON DELETE CASCADE,
  obligatorio BOOLEAN NOT NULL DEFAULT false,
  orden INTEGER NOT NULL DEFAULT 0,
  UNIQUE (preset_id, tarea_id)
);

COMMENT ON TABLE pileteria.task_preset_items IS 'Tareas incluidas en cada preset con su configuración';

-- Índices
CREATE INDEX task_preset_items_preset_idx ON pileteria.task_preset_items(preset_id);
CREATE INDEX task_preset_items_tarea_idx ON pileteria.task_preset_items(tarea_id);

-- Trigger para updated_at
CREATE TRIGGER task_presets_updated_at
  BEFORE UPDATE ON pileteria.task_presets
  FOR EACH ROW
  EXECUTE FUNCTION pileteria.update_updated_at_column();

-- Seed: Preset básico de ejemplo
INSERT INTO pileteria.task_presets (nombre, descripcion) VALUES
  ('Mantenimiento Básico', 'Tareas básicas de mantenimiento diario'),
  ('Mantenimiento Completo', 'Todas las tareas de mantenimiento incluyendo filtros'),
  ('Solo Químicos', 'Solo revisión de niveles químicos');

-- Asignar tareas al preset "Mantenimiento Básico" (tareas 1-3, 5)
INSERT INTO pileteria.task_preset_items (preset_id, tarea_id, obligatorio, orden)
SELECT 
  (SELECT id FROM pileteria.task_presets WHERE nombre = 'Mantenimiento Básico'),
  id,
  CASE WHEN nombre IN ('Barrefondo', 'Limpieza de skimmers') THEN true ELSE false END,
  orden
FROM pileteria.tareas 
WHERE nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Cepillado de paredes');

-- Asignar todas las tareas al preset "Mantenimiento Completo"
INSERT INTO pileteria.task_preset_items (preset_id, tarea_id, obligatorio, orden)
SELECT 
  (SELECT id FROM pileteria.task_presets WHERE nombre = 'Mantenimiento Completo'),
  id,
  true,
  orden
FROM pileteria.tareas;

-- RLS
ALTER TABLE pileteria.task_presets ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.task_preset_items ENABLE ROW LEVEL SECURITY;

-- Políticas: Todos los workers autenticados pueden leer
CREATE POLICY "Workers can read task_presets"
  ON pileteria.task_presets FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Workers can read task_preset_items"
  ON pileteria.task_preset_items FOR SELECT
  TO authenticated
  USING (true);

-- Solo admins pueden modificar (se implementa via funciones edge o checks adicionales)
CREATE POLICY "Admins can manage task_presets"
  ON pileteria.task_presets FOR ALL
  TO authenticated
  USING (true)
  WITH CHECK (true);

CREATE POLICY "Admins can manage task_preset_items"
  ON pileteria.task_preset_items FOR ALL
  TO authenticated
  USING (true)
  WITH CHECK (true);
