-- =============================================================================
-- Migración: Creación de schemas base y tablas para Gustagua
-- Fecha: 2026-01-19
-- Descripción: Crea la estructura inicial de la base de datos multi-schema
-- =============================================================================

-- =============================================================================
-- PARTE 1: SCHEMAS
-- =============================================================================

CREATE SCHEMA IF NOT EXISTS worker;
CREATE SCHEMA IF NOT EXISTS clients;
CREATE SCHEMA IF NOT EXISTS pileteria;
CREATE SCHEMA IF NOT EXISTS stock;
CREATE SCHEMA IF NOT EXISTS audit;
-- public ya existe por defecto

COMMENT ON SCHEMA worker IS 'Usuarios internos de Gustagua (empleados, pileteros, supervisores)';
COMMENT ON SCHEMA clients IS 'Cuentas de clientes y sistema comercial';
COMMENT ON SCHEMA pileteria IS 'Gestión de piscinas, reportes y tareas de mantenimiento';
COMMENT ON SCHEMA stock IS 'Inventario, almacenes y pedidos';
COMMENT ON SCHEMA audit IS 'Logs de auditoría separados de la lógica de negocio';

-- =============================================================================
-- PARTE 2: EXTENSIONES
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- =============================================================================
-- PARTE 3: TIPOS ENUMERADOS
-- =============================================================================

-- Tipos de cuenta de cliente
CREATE TYPE clients.tipo_cuenta AS ENUM (
  'individual',  -- Cliente persona física
  'empresa',     -- Cliente empresa (hoteles, complejos)
  'interno'      -- Gustagua (para almacenes propios)
);

-- Estados del ciclo de vida de un reporte
CREATE TYPE pileteria.estado_reporte AS ENUM (
  'borrador',    -- Draft local, no sincronizado
  'enviado',     -- Subido por piletero, pendiente revisión
  'observado',   -- Marcado con observaciones por revisor
  'aprobado'     -- Aprobado por revisor
);

-- Tipos de frecuencia para tareas
CREATE TYPE pileteria.tipo_frecuencia AS ENUM (
  'diaria',
  'semanal',
  'bisemanal',
  'mensual'
);

-- =============================================================================
-- PARTE 4: SCHEMA WORKER (Usuarios internos)
-- =============================================================================

-- Roles del sistema
CREATE TABLE worker.roles (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  codigo TEXT NOT NULL UNIQUE,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  permisos JSONB NOT NULL DEFAULT '[]'::jsonb,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE worker.roles IS 'Roles internos del sistema (admin, piletero, supervisor, etc)';

-- Seed de roles básicos
INSERT INTO worker.roles (codigo, nombre, descripcion) VALUES
  ('admin', 'Administrador', 'Acceso total al sistema'),
  ('piletero', 'Piletero', 'Trabajador de campo que realiza reportes'),
  ('supervisor_pileteria', 'Supervisor Piletería', 'Revisa reportes de pileteros'),
  ('gestor_stock', 'Gestor de Stock', 'Administra inventario');

-- Perfiles de trabajadores
CREATE TABLE worker.profiles (
  id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  nombre TEXT NOT NULL,
  apellido TEXT,
  email TEXT,
  telefono TEXT,
  avatar_url TEXT,
  activo BOOLEAN NOT NULL DEFAULT true,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE worker.profiles IS 'Datos del trabajador, FK a auth.users';

CREATE INDEX worker_profiles_email_idx ON worker.profiles(email);
CREATE INDEX worker_profiles_activo_idx ON worker.profiles(activo) WHERE activo = true;

-- Asignación de roles a usuarios
CREATE TABLE worker.user_roles (
  user_id UUID NOT NULL REFERENCES worker.profiles(id) ON DELETE CASCADE,
  role_id BIGINT NOT NULL REFERENCES worker.roles(id) ON DELETE CASCADE,
  granted_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  granted_by UUID REFERENCES worker.profiles(id),
  PRIMARY KEY (user_id, role_id)
);

COMMENT ON TABLE worker.user_roles IS 'Qué roles tiene cada trabajador';

-- =============================================================================
-- PARTE 5: SCHEMA CLIENTS (Cuentas de clientes)
-- =============================================================================

-- Cuentas de clientes
CREATE TABLE clients.cuentas (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  tipo clients.tipo_cuenta NOT NULL DEFAULT 'individual',
  nombre TEXT NOT NULL,
  razon_social TEXT,
  cuit TEXT,
  direccion TEXT,
  telefono TEXT,
  email TEXT,
  servicios_contratados TEXT[] NOT NULL DEFAULT '{}',
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE clients.cuentas IS 'Cuentas de clientes (individuales, empresas, interno)';

CREATE INDEX clients_cuentas_tipo_idx ON clients.cuentas(tipo);
CREATE INDEX clients_cuentas_activo_idx ON clients.cuentas(activo) WHERE activo = true;

-- Usuarios de cuenta (para empresas con múltiples usuarios)
CREATE TABLE clients.cuenta_usuarios (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  cuenta_id UUID NOT NULL REFERENCES clients.cuentas(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  es_titular BOOLEAN NOT NULL DEFAULT false,
  permisos TEXT[] NOT NULL DEFAULT '{}',
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE(cuenta_id, user_id)
);

COMMENT ON TABLE clients.cuenta_usuarios IS 'Usuarios que pertenecen a una cuenta de cliente';

CREATE INDEX clients_cuenta_usuarios_cuenta_idx ON clients.cuenta_usuarios(cuenta_id);
CREATE INDEX clients_cuenta_usuarios_user_idx ON clients.cuenta_usuarios(user_id);

-- Asignación de trabajadores a cuentas
CREATE TABLE worker.user_cuentas (
  user_id UUID NOT NULL REFERENCES worker.profiles(id) ON DELETE CASCADE,
  cuenta_id UUID NOT NULL REFERENCES clients.cuentas(id) ON DELETE CASCADE,
  es_principal BOOLEAN NOT NULL DEFAULT false,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, cuenta_id)
);

COMMENT ON TABLE worker.user_cuentas IS 'Qué cuentas de clientes atiende cada trabajador';

CREATE INDEX worker_user_cuentas_cuenta_idx ON worker.user_cuentas(cuenta_id);

-- =============================================================================
-- PARTE 6: SCHEMA STOCK (Inventario)
-- =============================================================================

-- Categorías de productos
CREATE TABLE stock.categorias (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  categoria_padre_id BIGINT REFERENCES stock.categorias(id),
  orden INTEGER NOT NULL DEFAULT 0,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE stock.categorias IS 'Categorías jerárquicas de productos';

CREATE INDEX stock_categorias_padre_idx ON stock.categorias(categoria_padre_id);

-- Seed de categorías
INSERT INTO stock.categorias (nombre, descripcion, orden) VALUES
  ('Químicos', 'Productos químicos para tratamiento de agua', 1),
  ('Equipamiento', 'Equipos y herramientas', 2),
  ('Repuestos', 'Repuestos para equipos', 3),
  ('Consumibles', 'Materiales de un solo uso', 4);

-- Marcas de productos
CREATE TABLE stock.marcas (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  logo_url TEXT,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE stock.marcas IS 'Marcas de productos';

-- Seed de marcas comunes
INSERT INTO stock.marcas (nombre) VALUES
  ('Genérico'),
  ('CTX'),
  ('Astral Pool'),
  ('Quimicamp'),
  ('Bayrol');

-- Unidades de medida
CREATE TABLE stock.unidades_medida (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL,
  abreviatura TEXT NOT NULL,
  tipo TEXT,  -- 'volumen', 'peso', 'unidad', 'longitud'
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE stock.unidades_medida IS 'Unidades de medida para productos';

-- Seed de unidades
INSERT INTO stock.unidades_medida (nombre, abreviatura, tipo) VALUES
  ('Kilogramo', 'kg', 'peso'),
  ('Gramo', 'g', 'peso'),
  ('Litro', 'L', 'volumen'),
  ('Mililitro', 'ml', 'volumen'),
  ('Unidad', 'u', 'unidad'),
  ('Metro', 'm', 'longitud');

-- Items (Catálogo unificado de productos)
CREATE TABLE stock.items (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  categoria_id BIGINT NOT NULL REFERENCES stock.categorias(id),
  marca_id BIGINT REFERENCES stock.marcas(id),
  unidad_medida_id BIGINT REFERENCES stock.unidades_medida(id),
  nombre TEXT NOT NULL,
  descripcion TEXT,
  codigo TEXT,  -- SKU o código interno
  concentracion NUMERIC,  -- Para químicos (ej: cloro al 15%)
  tipo TEXT NOT NULL DEFAULT 'producto',  -- 'producto', 'material', 'equipamiento'
  vendible BOOLEAN NOT NULL DEFAULT true,
  stockeable BOOLEAN NOT NULL DEFAULT true,
  activo BOOLEAN NOT NULL DEFAULT true,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE stock.items IS 'Catálogo unificado de productos, usado por piletería y otros módulos';

CREATE INDEX stock_items_categoria_idx ON stock.items(categoria_id);
CREATE INDEX stock_items_marca_idx ON stock.items(marca_id);
CREATE INDEX stock_items_codigo_idx ON stock.items(codigo) WHERE codigo IS NOT NULL;
CREATE INDEX stock_items_activo_idx ON stock.items(activo) WHERE activo = true;

-- Seed de productos químicos comunes para piletería
INSERT INTO stock.items (categoria_id, marca_id, unidad_medida_id, nombre, descripcion, concentracion) VALUES
  (1, 1, 1, 'Cloro Granulado', 'Hipoclorito de calcio granulado', 70),
  (1, 1, 3, 'Cloro Líquido', 'Hipoclorito de sodio líquido', 15),
  (1, 1, 1, 'pH Menos', 'Reductor de pH granulado', NULL),
  (1, 1, 1, 'pH Más', 'Elevador de pH granulado', NULL),
  (1, 1, 1, 'Algicida', 'Antialgas concentrado', NULL),
  (1, 1, 1, 'Floculante', 'Clarificador de agua', NULL);

-- =============================================================================
-- PARTE 7: SCHEMA PILETERIA (Piscinas y reportes)
-- =============================================================================

-- Piscinas
CREATE TABLE pileteria.piscinas (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  cuenta_id UUID NOT NULL REFERENCES clients.cuentas(id) ON DELETE RESTRICT,
  nombre TEXT NOT NULL,
  litros INTEGER,
  superficie_m2 INTEGER,
  descripcion TEXT,
  ubicacion TEXT,  -- Descripción de ubicación dentro del predio
  activo BOOLEAN NOT NULL DEFAULT true,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.piscinas IS 'Piscinas gestionadas por Gustagua';

CREATE INDEX pileteria_piscinas_cuenta_idx ON pileteria.piscinas(cuenta_id);
CREATE INDEX pileteria_piscinas_activo_idx ON pileteria.piscinas(activo) WHERE activo = true;

-- Propiedades de piscinas (catálogo)
CREATE TABLE pileteria.propiedades (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  codigo TEXT NOT NULL UNIQUE,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  icono TEXT,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.propiedades IS 'Catálogo de propiedades/características de piscinas';

-- Seed de propiedades
INSERT INTO pileteria.propiedades (codigo, nombre) VALUES
  ('POOL_CERRADA', 'Cerrada'),
  ('POOL_INFANTIL', 'Infantil'),
  ('POOL_SUITE', 'Suite'),
  ('POOL_CLORACION', 'Cloración'),
  ('POOL_FUENTE', 'Fuente'),
  ('POOL_CANALETON', 'Canaletón'),
  ('POOL_CLIMATIZADA', 'Climatizada'),
  ('POOL_SALINA', 'Salina');

-- Propiedades asignadas a piscinas
CREATE TABLE pileteria.propiedades_piscina (
  propiedad_id BIGINT NOT NULL REFERENCES pileteria.propiedades(id) ON DELETE CASCADE,
  piscina_id BIGINT NOT NULL REFERENCES pileteria.piscinas(id) ON DELETE CASCADE,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,  -- Valores específicos si aplica
  PRIMARY KEY (propiedad_id, piscina_id)
);

COMMENT ON TABLE pileteria.propiedades_piscina IS 'Relación M:N entre piscinas y sus propiedades';

-- Tareas de mantenimiento (catálogo)
CREATE TABLE pileteria.tareas (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  nombre TEXT NOT NULL,
  descripcion TEXT,
  instrucciones TEXT,  -- Instrucciones detalladas para el piletero
  orden INTEGER NOT NULL DEFAULT 0,
  requiere_foto BOOLEAN NOT NULL DEFAULT false,
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.tareas IS 'Catálogo de tareas de mantenimiento para piscinas';

-- Seed de tareas
INSERT INTO pileteria.tareas (nombre, descripcion, orden) VALUES
  ('Barrefondo', 'Limpiar fondo de la piscina con barrefondo', 1),
  ('Limpieza de skimmers', 'Vaciar y limpiar cestillos de skimmers', 2),
  ('Revisión de bomba', 'Verificar funcionamiento de bomba', 3),
  ('Limpieza de filtro', 'Contralavado o limpieza manual del filtro', 4),
  ('Cepillado de paredes', 'Cepillar paredes y escaleras', 5),
  ('Revisión de clorador', 'Verificar nivel de sal y funcionamiento', 6),
  ('Limpieza de rebosadero', 'Limpiar canal de rebose', 7);

-- Asignación de tareas a piscinas
CREATE TABLE pileteria.tareas_piscina (
  tarea_id BIGINT NOT NULL REFERENCES pileteria.tareas(id) ON DELETE CASCADE,
  piscina_id BIGINT NOT NULL REFERENCES pileteria.piscinas(id) ON DELETE CASCADE,
  obligatorio BOOLEAN NOT NULL DEFAULT false,  -- Si es obligatoria en cada visita
  PRIMARY KEY (tarea_id, piscina_id)
);

COMMENT ON TABLE pileteria.tareas_piscina IS 'Qué tareas aplican a cada piscina';

-- Configuración de frecuencia de tareas
CREATE TABLE pileteria.task_config (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tarea_id BIGINT NOT NULL REFERENCES pileteria.tareas(id) ON DELETE CASCADE,
  piscina_id BIGINT REFERENCES pileteria.piscinas(id) ON DELETE CASCADE,  -- NULL = aplica a todas
  tipo_frecuencia pileteria.tipo_frecuencia NOT NULL DEFAULT 'semanal',
  dias_semana SMALLINT[],  -- 0=dom, 1=lun...6=sab
  intervalo INTEGER NOT NULL DEFAULT 1,  -- Cada N unidades
  prioridad SMALLINT,  -- Para ordenar alertas
  activo BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.task_config IS 'Configuración de frecuencia y scheduling de tareas';

CREATE INDEX pileteria_task_config_tarea_idx ON pileteria.task_config(tarea_id);
CREATE INDEX pileteria_task_config_piscina_idx ON pileteria.task_config(piscina_id) WHERE piscina_id IS NOT NULL;

-- Reportes de visita
CREATE TABLE pileteria.reportes (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  piscina_id BIGINT NOT NULL REFERENCES pileteria.piscinas(id) ON DELETE RESTRICT,
  piletero_id UUID NOT NULL REFERENCES worker.profiles(id) ON DELETE RESTRICT,
  estado pileteria.estado_reporte NOT NULL DEFAULT 'enviado',
  reactivo_ph NUMERIC(4,2),  -- pH entre 0.00 y 14.00
  reactivo_cloro NUMERIC(5,2),  -- Cloro en ppm
  sal_ppm NUMERIC(6,0),  -- Sal en ppm (para piscinas salinas)
  temperatura NUMERIC(4,1),  -- Temperatura del agua
  porcentaje_produccion SMALLINT CHECK (porcentaje_produccion BETWEEN 0 AND 100),
  observaciones TEXT,
  realizado_en TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  revisado_en TIMESTAMPTZ,
  revisor_id UUID REFERENCES worker.profiles(id),
  client_local_id TEXT,  -- UUID del draft local para idempotencia
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.reportes IS 'Reportes de visita de pileteros a piscinas';

CREATE INDEX pileteria_reportes_piscina_fecha_idx ON pileteria.reportes(piscina_id, realizado_en DESC);
CREATE INDEX pileteria_reportes_piletero_fecha_idx ON pileteria.reportes(piletero_id, realizado_en DESC);
CREATE INDEX pileteria_reportes_estado_idx ON pileteria.reportes(estado);
CREATE UNIQUE INDEX pileteria_reportes_local_id_idx ON pileteria.reportes(client_local_id) WHERE client_local_id IS NOT NULL;

-- Productos usados en reportes
CREATE TABLE pileteria.reporte_items (
  reporte_id BIGINT NOT NULL REFERENCES pileteria.reportes(id) ON DELETE CASCADE,
  item_id BIGINT NOT NULL REFERENCES stock.items(id) ON DELETE RESTRICT,
  cantidad_usada NUMERIC,
  nombre_snapshot TEXT,  -- Nombre del producto al momento
  marca_snapshot TEXT,   -- Marca al momento
  PRIMARY KEY (reporte_id, item_id)
);

COMMENT ON TABLE pileteria.reporte_items IS 'Productos utilizados en un reporte';

-- Tareas realizadas en reportes
CREATE TABLE pileteria.reporte_tareas (
  reporte_id BIGINT NOT NULL REFERENCES pileteria.reportes(id) ON DELETE CASCADE,
  tarea_id BIGINT NOT NULL REFERENCES pileteria.tareas(id) ON DELETE RESTRICT,
  observacion TEXT,
  PRIMARY KEY (reporte_id, tarea_id)
);

COMMENT ON TABLE pileteria.reporte_tareas IS 'Tareas realizadas en un reporte (existencia = completada)';

-- Imágenes de reportes
CREATE TABLE pileteria.reporte_imagenes (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  reporte_id BIGINT NOT NULL REFERENCES pileteria.reportes(id) ON DELETE CASCADE,
  url TEXT NOT NULL,  -- URL en Cloudflare R2
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.reporte_imagenes IS 'Imágenes adjuntas a reportes (almacenadas en R2)';

CREATE INDEX pileteria_reporte_imagenes_reporte_idx ON pileteria.reporte_imagenes(reporte_id);

-- =============================================================================
-- PARTE 8: TABLAS DE SINCRONIZACIÓN
-- =============================================================================

-- Versiones de catálogos (para delta sync)
CREATE TABLE pileteria.catalog_versions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  catalog TEXT NOT NULL UNIQUE,
  version BIGINT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.catalog_versions IS 'Control de versiones para delta sync de catálogos';

-- Seed de catálogos
INSERT INTO pileteria.catalog_versions (catalog, version) VALUES
  ('piscinas', 1),
  ('propiedades', 1),
  ('tareas', 1),
  ('task_config', 1),
  ('items', 1),
  ('categorias', 1),
  ('marcas', 1),
  ('unidades_medida', 1),
  ('workers', 1);

-- Historial de cambios para sync incremental
CREATE TABLE pileteria.sync_changes (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  tipo_entidad TEXT NOT NULL,
  entidad_id BIGINT,
  accion CHAR(1) NOT NULL CHECK (accion IN ('I', 'U', 'D')),
  datos JSONB,
  cuenta_id UUID,  -- Scope de cuenta (NULL = global)
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE pileteria.sync_changes IS 'Historial de cambios para sincronización incremental';

CREATE INDEX pileteria_sync_changes_cuenta_ver_idx ON pileteria.sync_changes(cuenta_id, id);
CREATE INDEX pileteria_sync_changes_entidad_idx ON pileteria.sync_changes(tipo_entidad, entidad_id);

-- =============================================================================
-- PARTE 9: SCHEMA AUDIT
-- =============================================================================

-- Log de eventos de reportes
CREATE TABLE audit.reporte_log (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  reporte_id BIGINT NOT NULL,  -- Sin FK para permitir logs de reportes eliminados
  tipo_evento TEXT NOT NULL,
  descripcion TEXT,
  datos JSONB NOT NULL DEFAULT '{}'::jsonb,
  actor_id UUID,  -- Usuario que realizó la acción
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

COMMENT ON TABLE audit.reporte_log IS 'Audit trail de cambios y acciones sobre reportes';

CREATE INDEX audit_reporte_log_reporte_idx ON audit.reporte_log(reporte_id, created_at DESC);
CREATE INDEX audit_reporte_log_tipo_idx ON audit.reporte_log(tipo_evento);

-- =============================================================================
-- PARTE 10: SCHEMA PUBLIC (Compartido)
-- =============================================================================

-- Control de versiones de aplicaciones
CREATE TABLE public.app_versions (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  app_code TEXT NOT NULL,  -- 'gpg', 'vpg', 'gsg', etc
  platform TEXT NOT NULL,  -- 'android', 'ios', 'web'
  min_version TEXT NOT NULL,  -- Versión mínima requerida (semver)
  latest_version TEXT NOT NULL,  -- Última versión disponible
  force_update BOOLEAN NOT NULL DEFAULT false,
  grace_period_hours INTEGER,  -- Horas de gracia antes de bloquear
  update_url TEXT,
  changelog TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE(app_code, platform)
);

COMMENT ON TABLE public.app_versions IS 'Control de versiones de apps para forzar actualizaciones';

-- Seed inicial
INSERT INTO public.app_versions (app_code, platform, min_version, latest_version) VALUES
  ('gpg', 'android', '1.0.0', '1.0.0'),
  ('gpg', 'ios', '1.0.0', '1.0.0'),
  ('vpg', 'web', '1.0.0', '1.0.0');

-- =============================================================================
-- PARTE 11: TRIGGERS PARA UPDATED_AT
-- =============================================================================

CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Aplicar a todas las tablas con updated_at
CREATE TRIGGER update_worker_roles_updated_at BEFORE UPDATE ON worker.roles
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_worker_profiles_updated_at BEFORE UPDATE ON worker.profiles
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_clients_cuentas_updated_at BEFORE UPDATE ON clients.cuentas
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_clients_cuenta_usuarios_updated_at BEFORE UPDATE ON clients.cuenta_usuarios
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_stock_categorias_updated_at BEFORE UPDATE ON stock.categorias
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_stock_marcas_updated_at BEFORE UPDATE ON stock.marcas
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_stock_unidades_medida_updated_at BEFORE UPDATE ON stock.unidades_medida
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_stock_items_updated_at BEFORE UPDATE ON stock.items
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_piscinas_updated_at BEFORE UPDATE ON pileteria.piscinas
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_propiedades_updated_at BEFORE UPDATE ON pileteria.propiedades
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_tareas_updated_at BEFORE UPDATE ON pileteria.tareas
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_task_config_updated_at BEFORE UPDATE ON pileteria.task_config
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_reportes_updated_at BEFORE UPDATE ON pileteria.reportes
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_pileteria_catalog_versions_updated_at BEFORE UPDATE ON pileteria.catalog_versions
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

CREATE TRIGGER update_public_app_versions_updated_at BEFORE UPDATE ON public.app_versions
  FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- =============================================================================
-- PARTE 12: TRIGGER PARA DELTA SYNC
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.track_catalog_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_action CHAR(1);
  v_data JSONB;
  v_cuenta_id UUID;
  v_entity_id BIGINT;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_action := 'D';
    v_data := to_jsonb(OLD);
    v_entity_id := OLD.id;
  ELSIF TG_OP = 'INSERT' THEN
    v_action := 'I';
    v_data := to_jsonb(NEW);
    v_entity_id := NEW.id;
  ELSE
    v_action := 'U';
    v_data := to_jsonb(NEW);
    v_entity_id := NEW.id;
  END IF;

  -- Extraer cuenta_id si existe en la entidad
  v_cuenta_id := (v_data->>'cuenta_id')::UUID;

  -- Registrar cambio
  INSERT INTO pileteria.sync_changes (tipo_entidad, entidad_id, accion, datos, cuenta_id)
  VALUES (TG_TABLE_NAME, v_entity_id, v_action, v_data, v_cuenta_id);

  -- Actualizar versión del catálogo
  UPDATE pileteria.catalog_versions 
  SET version = version + 1, updated_at = NOW()
  WHERE catalog = TG_TABLE_NAME;

  -- Si no existe el catálogo, crearlo
  IF NOT FOUND THEN
    INSERT INTO pileteria.catalog_versions (catalog, version, updated_at)
    VALUES (TG_TABLE_NAME, 1, NOW())
    ON CONFLICT (catalog) DO UPDATE SET version = pileteria.catalog_versions.version + 1;
  END IF;

  -- Notificar para realtime
  PERFORM pg_notify('catalog_changes', json_build_object(
    'table', TG_TABLE_NAME,
    'action', v_action,
    'id', v_entity_id,
    'cuenta_id', v_cuenta_id
  )::text);

  RETURN COALESCE(NEW, OLD);
END;
$$;

-- Aplicar triggers de sync a tablas de catálogo
CREATE TRIGGER track_changes_piscinas
AFTER INSERT OR UPDATE OR DELETE ON pileteria.piscinas
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_propiedades
AFTER INSERT OR UPDATE OR DELETE ON pileteria.propiedades
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_tareas
AFTER INSERT OR UPDATE OR DELETE ON pileteria.tareas
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_task_config
AFTER INSERT OR UPDATE OR DELETE ON pileteria.task_config
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- Trigger para stock.items (cross-schema)
CREATE TRIGGER track_changes_items
AFTER INSERT OR UPDATE OR DELETE ON stock.items
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_categorias
AFTER INSERT OR UPDATE OR DELETE ON stock.categorias
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_marcas
AFTER INSERT OR UPDATE OR DELETE ON stock.marcas
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

CREATE TRIGGER track_changes_unidades_medida
AFTER INSERT OR UPDATE OR DELETE ON stock.unidades_medida
FOR EACH ROW EXECUTE FUNCTION pileteria.track_catalog_change();

-- =============================================================================
-- PARTE 13: TRIGGER PARA AUDIT DE REPORTES
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.log_reporte_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_tipo_evento TEXT;
  v_descripcion TEXT;
  v_datos JSONB;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_tipo_evento := 'reporte_creado';
    v_descripcion := 'Reporte enviado por piletero';
    v_datos := jsonb_build_object(
      'piscina_id', NEW.piscina_id,
      'estado', NEW.estado,
      'client_local_id', NEW.client_local_id
    );
    
    INSERT INTO audit.reporte_log (reporte_id, tipo_evento, descripcion, datos, actor_id)
    VALUES (NEW.id, v_tipo_evento, v_descripcion, v_datos, NEW.piletero_id);
    
  ELSIF TG_OP = 'UPDATE' THEN
    -- Detectar cambio de estado
    IF OLD.estado IS DISTINCT FROM NEW.estado THEN
      v_tipo_evento := 'estado_cambiado';
      v_descripcion := format('Estado cambiado de %s a %s', OLD.estado, NEW.estado);
      v_datos := jsonb_build_object(
        'estado_anterior', OLD.estado,
        'estado_nuevo', NEW.estado
      );
      
      INSERT INTO audit.reporte_log (reporte_id, tipo_evento, descripcion, datos, actor_id)
      VALUES (NEW.id, v_tipo_evento, v_descripcion, v_datos, NEW.revisor_id);
    END IF;
  END IF;
  
  RETURN NEW;
END;
$$;

CREATE TRIGGER log_reporte_changes
AFTER INSERT OR UPDATE ON pileteria.reportes
FOR EACH ROW EXECUTE FUNCTION pileteria.log_reporte_change();

-- =============================================================================
-- FIN DE MIGRACIÓN
-- =============================================================================
