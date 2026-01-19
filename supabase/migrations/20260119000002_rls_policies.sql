-- =============================================================================
-- Migración: Políticas de Row Level Security (RLS)
-- Fecha: 2026-01-19
-- Descripción: Habilita RLS y define políticas de acceso por rol
-- =============================================================================

-- =============================================================================
-- PARTE 1: HABILITAR RLS EN TODAS LAS TABLAS
-- =============================================================================

-- Worker schema
ALTER TABLE worker.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE worker.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE worker.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE worker.user_cuentas ENABLE ROW LEVEL SECURITY;

-- Clients schema
ALTER TABLE clients.cuentas ENABLE ROW LEVEL SECURITY;
ALTER TABLE clients.cuenta_usuarios ENABLE ROW LEVEL SECURITY;

-- Stock schema
ALTER TABLE stock.categorias ENABLE ROW LEVEL SECURITY;
ALTER TABLE stock.marcas ENABLE ROW LEVEL SECURITY;
ALTER TABLE stock.unidades_medida ENABLE ROW LEVEL SECURITY;
ALTER TABLE stock.items ENABLE ROW LEVEL SECURITY;

-- Pileteria schema
ALTER TABLE pileteria.piscinas ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.propiedades ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.propiedades_piscina ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.tareas ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.tareas_piscina ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.task_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.reportes ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.reporte_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.reporte_tareas ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.reporte_imagenes ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.catalog_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.sync_changes ENABLE ROW LEVEL SECURITY;

-- Audit schema
ALTER TABLE audit.reporte_log ENABLE ROW LEVEL SECURITY;

-- Public schema
ALTER TABLE public.app_versions ENABLE ROW LEVEL SECURITY;

-- =============================================================================
-- PARTE 2: FUNCIONES HELPER PARA POLÍTICAS
-- =============================================================================

-- Verifica si el usuario tiene un rol específico
CREATE OR REPLACE FUNCTION public.has_role(role_code TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT EXISTS (
    SELECT 1 FROM worker.user_roles ur
    JOIN worker.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
    AND r.codigo = role_code
    AND r.activo = true
  );
$$;

COMMENT ON FUNCTION public.has_role(TEXT) IS
'Verifica si el usuario autenticado tiene un rol específico.

Parámetros:
  - role_code: Código del rol a verificar (ej: ''admin'', ''piletero'')

Retorna:
  - TRUE si el usuario tiene el rol activo
  - FALSE si no tiene el rol o el rol está inactivo

Ejemplo:
  SELECT public.has_role(''piletero'');  -- true/false';

-- Verifica si el usuario tiene alguno de los roles especificados
CREATE OR REPLACE FUNCTION public.has_any_role(role_codes TEXT[])
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT EXISTS (
    SELECT 1 FROM worker.user_roles ur
    JOIN worker.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
    AND r.codigo = ANY(role_codes)
    AND r.activo = true
  );
$$;

COMMENT ON FUNCTION public.has_any_role(TEXT[]) IS
'Verifica si el usuario autenticado tiene al menos uno de los roles especificados.

Parámetros:
  - role_codes: Array de códigos de rol a verificar

Retorna:
  - TRUE si el usuario tiene al menos uno de los roles activos
  - FALSE si no tiene ninguno de los roles

Ejemplo:
  SELECT public.has_any_role(ARRAY[''admin'', ''supervisor_pileteria'']);';

-- Obtiene las cuentas asignadas al trabajador actual
CREATE OR REPLACE FUNCTION public.my_cuenta_ids()
RETURNS SETOF UUID
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT cuenta_id FROM worker.user_cuentas
  WHERE user_id = auth.uid();
$$;

COMMENT ON FUNCTION public.my_cuenta_ids() IS
'Retorna los UUIDs de todas las cuentas de clientes asignadas al trabajador autenticado.

Usado en políticas RLS para filtrar datos por cuenta.
Retorna un conjunto vacío si el usuario no tiene cuentas asignadas.

Ejemplo en política:
  USING (cuenta_id IN (SELECT public.my_cuenta_ids()))';

-- Verifica si el usuario es admin
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT public.has_role('admin');
$$;

COMMENT ON FUNCTION public.is_admin() IS
'Shortcut para verificar si el usuario autenticado tiene rol de administrador.
Equivalente a: public.has_role(''admin'')';

-- Verifica si el usuario es piletero
CREATE OR REPLACE FUNCTION public.is_piletero()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT public.has_role('piletero');
$$;

COMMENT ON FUNCTION public.is_piletero() IS
'Shortcut para verificar si el usuario autenticado tiene rol de piletero.
Equivalente a: public.has_role(''piletero'')';

-- Verifica si el usuario es supervisor de piletería
CREATE OR REPLACE FUNCTION public.is_supervisor_pileteria()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT public.has_any_role(ARRAY['admin', 'supervisor_pileteria']);
$$;

COMMENT ON FUNCTION public.is_supervisor_pileteria() IS
'Verifica si el usuario tiene permisos de supervisión en piletería.
Retorna TRUE para admin o supervisor_pileteria.
Usado para políticas de revisión de reportes y acceso a logs.';

-- =============================================================================
-- PARTE 3: POLÍTICAS PARA WORKER SCHEMA
-- =============================================================================

-- Roles: todos pueden leer, solo admin modifica
CREATE POLICY "Roles visibles para todos los autenticados"
ON worker.roles FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin puede insertar roles"
ON worker.roles FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY "Admin puede modificar roles"
ON worker.roles FOR UPDATE TO authenticated
USING (public.is_admin());

-- Profiles: cada uno ve el suyo + supervisor ve su equipo
CREATE POLICY "Worker ve su propio perfil"
ON worker.profiles FOR SELECT TO authenticated
USING (id = auth.uid());

CREATE POLICY "Admin ve todos los perfiles"
ON worker.profiles FOR SELECT TO authenticated
USING (public.is_admin());

CREATE POLICY "Supervisor ve perfiles de su equipo"
ON worker.profiles FOR SELECT TO authenticated
USING (
  public.is_supervisor_pileteria()
  AND EXISTS (
    SELECT 1 FROM worker.user_cuentas uc1
    JOIN worker.user_cuentas uc2 ON uc1.cuenta_id = uc2.cuenta_id
    WHERE uc1.user_id = auth.uid()
    AND uc2.user_id = worker.profiles.id
  )
);

CREATE POLICY "Worker puede actualizar su perfil básico"
ON worker.profiles FOR UPDATE TO authenticated
USING (id = auth.uid())
WITH CHECK (id = auth.uid());

-- User roles: solo admin modifica
CREATE POLICY "Worker ve sus propios roles"
ON worker.user_roles FOR SELECT TO authenticated
USING (user_id = auth.uid());

CREATE POLICY "Admin ve todos los user_roles"
ON worker.user_roles FOR SELECT TO authenticated
USING (public.is_admin());

CREATE POLICY "Admin puede modificar user_roles"
ON worker.user_roles FOR ALL TO authenticated
USING (public.is_admin());

-- User cuentas: cada uno ve sus asignaciones
CREATE POLICY "Worker ve sus propias asignaciones"
ON worker.user_cuentas FOR SELECT TO authenticated
USING (user_id = auth.uid());

CREATE POLICY "Admin ve todas las asignaciones"
ON worker.user_cuentas FOR SELECT TO authenticated
USING (public.is_admin());

CREATE POLICY "Admin puede modificar asignaciones"
ON worker.user_cuentas FOR ALL TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PARTE 4: POLÍTICAS PARA CLIENTS SCHEMA
-- =============================================================================

-- Cuentas: workers ven sus asignadas, clientes ven la suya
CREATE POLICY "Worker ve cuentas asignadas"
ON clients.cuentas FOR SELECT TO authenticated
USING (
  id IN (SELECT cuenta_id FROM worker.user_cuentas WHERE user_id = auth.uid())
);

CREATE POLICY "Cliente ve su propia cuenta"
ON clients.cuentas FOR SELECT TO authenticated
USING (
  id IN (SELECT cuenta_id FROM clients.cuenta_usuarios WHERE user_id = auth.uid())
);

CREATE POLICY "Admin ve todas las cuentas"
ON clients.cuentas FOR SELECT TO authenticated
USING (public.is_admin());

CREATE POLICY "Admin puede modificar cuentas"
ON clients.cuentas FOR ALL TO authenticated
USING (public.is_admin());

-- Cuenta usuarios
CREATE POLICY "Admin gestiona cuenta_usuarios"
ON clients.cuenta_usuarios FOR ALL TO authenticated
USING (public.is_admin());

CREATE POLICY "Usuario ve sus propias asociaciones"
ON clients.cuenta_usuarios FOR SELECT TO authenticated
USING (user_id = auth.uid());

-- =============================================================================
-- PARTE 5: POLÍTICAS PARA STOCK SCHEMA (CATÁLOGOS)
-- =============================================================================

-- Catálogos de stock son read-only para todos, modificables por admin/gestor
CREATE POLICY "Categorías visibles para autenticados"
ON stock.categorias FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin/Gestor modifica categorías"
ON stock.categorias FOR ALL TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY "Marcas visibles para autenticados"
ON stock.marcas FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin/Gestor modifica marcas"
ON stock.marcas FOR ALL TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY "Unidades medida visibles para autenticados"
ON stock.unidades_medida FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin/Gestor modifica unidades"
ON stock.unidades_medida FOR ALL TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY "Items visibles para autenticados"
ON stock.items FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin/Gestor modifica items"
ON stock.items FOR ALL TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

-- =============================================================================
-- PARTE 6: POLÍTICAS PARA PILETERIA SCHEMA
-- =============================================================================

-- Catálogo de propiedades: público para lectura
CREATE POLICY "Propiedades visibles para autenticados"
ON pileteria.propiedades FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin modifica propiedades"
ON pileteria.propiedades FOR ALL TO authenticated
USING (public.is_admin());

-- Catálogo de tareas: público para lectura
CREATE POLICY "Tareas visibles para autenticados"
ON pileteria.tareas FOR SELECT TO authenticated
USING (activo = true);

CREATE POLICY "Admin modifica tareas"
ON pileteria.tareas FOR ALL TO authenticated
USING (public.is_admin());

-- Piscinas: según cuenta asignada
CREATE POLICY "Worker ve piscinas de cuentas asignadas"
ON pileteria.piscinas FOR SELECT TO authenticated
USING (
  cuenta_id IN (SELECT public.my_cuenta_ids())
);

CREATE POLICY "Admin ve todas las piscinas"
ON pileteria.piscinas FOR SELECT TO authenticated
USING (public.is_admin());

CREATE POLICY "Admin puede modificar piscinas"
ON pileteria.piscinas FOR ALL TO authenticated
USING (public.is_admin());

-- Propiedades de piscina: según piscina visible
CREATE POLICY "Propiedades_piscina según acceso a piscina"
ON pileteria.propiedades_piscina FOR SELECT TO authenticated
USING (
  piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    OR public.is_admin()
  )
);

CREATE POLICY "Admin modifica propiedades_piscina"
ON pileteria.propiedades_piscina FOR ALL TO authenticated
USING (public.is_admin());

-- Tareas de piscina: según piscina visible
CREATE POLICY "Tareas_piscina según acceso a piscina"
ON pileteria.tareas_piscina FOR SELECT TO authenticated
USING (
  piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    OR public.is_admin()
  )
);

CREATE POLICY "Admin modifica tareas_piscina"
ON pileteria.tareas_piscina FOR ALL TO authenticated
USING (public.is_admin());

-- Task config: según piscina o global
CREATE POLICY "Task_config visible según piscina"
ON pileteria.task_config FOR SELECT TO authenticated
USING (
  piscina_id IS NULL  -- Configs globales
  OR piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
  OR public.is_admin()
);

CREATE POLICY "Admin modifica task_config"
ON pileteria.task_config FOR ALL TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PARTE 7: POLÍTICAS PARA REPORTES
-- =============================================================================

-- Pileteros crean y ven sus propios reportes
CREATE POLICY "Piletero ve sus propios reportes"
ON pileteria.reportes FOR SELECT TO authenticated
USING (piletero_id = auth.uid());

-- Pileteros crean reportes en piscinas de cuentas asignadas
CREATE POLICY "Piletero crea reportes en sus cuentas"
ON pileteria.reportes FOR INSERT TO authenticated
WITH CHECK (
  public.is_piletero()
  AND piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

-- Piletero actualiza su reporte solo en estado borrador
CREATE POLICY "Piletero actualiza su borrador"
ON pileteria.reportes FOR UPDATE TO authenticated
USING (
  piletero_id = auth.uid()
  AND estado = 'borrador'
)
WITH CHECK (
  piletero_id = auth.uid()
);

-- Supervisor ve reportes de sus cuentas asignadas
CREATE POLICY "Supervisor ve reportes de sus cuentas"
ON pileteria.reportes FOR SELECT TO authenticated
USING (
  public.is_supervisor_pileteria()
  AND piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

-- Supervisor puede cambiar estado de reportes
CREATE POLICY "Supervisor actualiza estado de reportes"
ON pileteria.reportes FOR UPDATE TO authenticated
USING (
  public.is_supervisor_pileteria()
  AND piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

-- Admin ve y modifica todo
CREATE POLICY "Admin acceso total a reportes"
ON pileteria.reportes FOR ALL TO authenticated
USING (public.is_admin());

-- Reporte items: según acceso al reporte
CREATE POLICY "Reporte_items según acceso a reporte"
ON pileteria.reporte_items FOR SELECT TO authenticated
USING (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
    OR public.is_admin()
  )
);

CREATE POLICY "Piletero inserta items en su reporte"
ON pileteria.reporte_items FOR INSERT TO authenticated
WITH CHECK (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
  )
);

CREATE POLICY "Admin modifica reporte_items"
ON pileteria.reporte_items FOR ALL TO authenticated
USING (public.is_admin());

-- Reporte tareas: ídem
CREATE POLICY "Reporte_tareas según acceso a reporte"
ON pileteria.reporte_tareas FOR SELECT TO authenticated
USING (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
    OR public.is_admin()
  )
);

CREATE POLICY "Piletero inserta tareas en su reporte"
ON pileteria.reporte_tareas FOR INSERT TO authenticated
WITH CHECK (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
  )
);

CREATE POLICY "Admin modifica reporte_tareas"
ON pileteria.reporte_tareas FOR ALL TO authenticated
USING (public.is_admin());

-- Reporte imágenes: ídem
CREATE POLICY "Reporte_imagenes según acceso a reporte"
ON pileteria.reporte_imagenes FOR SELECT TO authenticated
USING (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
    OR public.is_admin()
  )
);

CREATE POLICY "Piletero inserta imagenes en su reporte"
ON pileteria.reporte_imagenes FOR INSERT TO authenticated
WITH CHECK (
  reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = auth.uid()
  )
);

CREATE POLICY "Admin modifica reporte_imagenes"
ON pileteria.reporte_imagenes FOR ALL TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PARTE 8: POLÍTICAS PARA SYNC
-- =============================================================================

-- Catalog versions: lectura pública
CREATE POLICY "Catalog_versions lectura para autenticados"
ON pileteria.catalog_versions FOR SELECT TO authenticated
USING (true);

-- Sync changes: según cuenta o global
CREATE POLICY "Sync_changes según cuenta"
ON pileteria.sync_changes FOR SELECT TO authenticated
USING (
  cuenta_id IS NULL  -- Cambios globales
  OR cuenta_id IN (SELECT public.my_cuenta_ids())
  OR public.is_admin()
);

-- =============================================================================
-- PARTE 9: POLÍTICAS PARA AUDIT
-- =============================================================================

-- Solo supervisores y admin ven logs
CREATE POLICY "Supervisor ve logs de sus reportes"
ON audit.reporte_log FOR SELECT TO authenticated
USING (
  public.is_supervisor_pileteria()
  AND reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piscina_id IN (
      SELECT id FROM pileteria.piscinas
      WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    )
  )
);

CREATE POLICY "Admin ve todos los logs"
ON audit.reporte_log FOR SELECT TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PARTE 10: POLÍTICAS PARA PUBLIC
-- =============================================================================

-- App versions: lectura pública
CREATE POLICY "App_versions lectura pública"
ON public.app_versions FOR SELECT TO authenticated
USING (true);

CREATE POLICY "Admin modifica app_versions"
ON public.app_versions FOR ALL TO authenticated
USING (public.is_admin());

-- =============================================================================
-- FIN DE MIGRACIÓN RLS
-- =============================================================================
