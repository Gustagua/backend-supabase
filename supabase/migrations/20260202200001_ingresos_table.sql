-- =============================================================================
-- Migración: Tabla de ingresos (entradas/salidas de pileteros)
-- Fecha: 2026-02-02
-- Descripción: Crea la tabla para registrar entradas y salidas de pileteros
-- =============================================================================

-- Tabla de ingresos (visitas de pileteros)
CREATE TABLE IF NOT EXISTS pileteria.ingresos (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  visita_id UUID NOT NULL,  -- Agrupa entrada con su salida correspondiente
  piletero_id UUID NOT NULL REFERENCES worker.profiles(id) ON DELETE RESTRICT,
  cuenta_id UUID NOT NULL REFERENCES clients.cuentas(id) ON DELETE RESTRICT,
  tipo VARCHAR(10) NOT NULL CHECK (tipo IN ('entrada', 'salida')),
  timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  latitud DECIMAL(10, 7),
  longitud DECIMAL(10, 7),
  observacion TEXT,
  registrado_offline BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.ingresos IS 'Registros de entrada y salida de pileteros a cuentas de clientes';

-- Índices para queries frecuentes
CREATE INDEX IF NOT EXISTS idx_ingresos_piletero ON pileteria.ingresos(piletero_id, timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_ingresos_cuenta ON pileteria.ingresos(cuenta_id, timestamp DESC);
CREATE INDEX IF NOT EXISTS idx_ingresos_visita ON pileteria.ingresos(visita_id);
CREATE INDEX IF NOT EXISTS idx_ingresos_tipo ON pileteria.ingresos(tipo, timestamp DESC);

-- Agregar a catalog_versions para sync
INSERT INTO pileteria.catalog_versions (catalog, version)
VALUES ('ingresos', 1)
ON CONFLICT (catalog) DO NOTHING;

-- =============================================================================
-- RLS POLICIES
-- =============================================================================

ALTER TABLE pileteria.ingresos ENABLE ROW LEVEL SECURITY;

-- Pileteros ven solo sus propios ingresos
CREATE POLICY pileteria_ingresos_select_piletero
ON pileteria.ingresos FOR SELECT TO authenticated
USING (piletero_id = auth.uid());

-- Supervisores/admins ven todos los ingresos de cuentas que supervisan
CREATE POLICY pileteria_ingresos_select_supervisor
ON pileteria.ingresos FOR SELECT TO authenticated
USING (
  -- Tiene rol de supervisor o admin
  auth.uid() IN (
    SELECT ur.user_id 
    FROM worker.user_roles ur
    JOIN worker.roles r ON ur.role_id = r.id
    WHERE r.codigo IN ('admin', 'supervisor_pileteria')
  )
);

-- Pileteros pueden insertar sus propios ingresos
CREATE POLICY pileteria_ingresos_insert_piletero
ON pileteria.ingresos FOR INSERT TO authenticated
WITH CHECK (piletero_id = auth.uid());

-- Solo admins pueden actualizar
CREATE POLICY pileteria_ingresos_update_admin
ON pileteria.ingresos FOR UPDATE TO authenticated
USING (
  auth.uid() IN (
    SELECT ur.user_id 
    FROM worker.user_roles ur
    JOIN worker.roles r ON ur.role_id = r.id
    WHERE r.codigo = 'admin'
  )
);

-- Solo admins pueden eliminar
CREATE POLICY pileteria_ingresos_delete_admin
ON pileteria.ingresos FOR DELETE TO authenticated
USING (
  auth.uid() IN (
    SELECT ur.user_id 
    FROM worker.user_roles ur
    JOIN worker.roles r ON ur.role_id = r.id
    WHERE r.codigo = 'admin'
  )
);
