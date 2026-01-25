-- =============================================================================
-- Migración: Ajustes de performance en RLS (initplan + políticas duplicadas)
-- Fecha: 2026-01-25
-- Contexto: El Performance Advisor marcó advertencias de "Auth RLS Initialization
-- Plan" por llamadas repetidas a auth.* en políticas, y "Multiple Permissive
-- Policies" por tener varias políticas permisivas para la misma acción/rol.
-- Estrategia:
-- 1) Evitar re-evaluar auth.uid() usando una función helper estable.
-- 2) Consolidar las políticas por tabla/acción en una sola política con ORs,
--    evitando duplicados y manteniendo la semántica original.
-- =============================================================================

-- Helper para cachear auth.uid() en el plan y evitar initplan por fila
CREATE OR REPLACE FUNCTION public.current_uid()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT auth.uid();
$$;

COMMENT ON FUNCTION public.current_uid() IS 'UID del usuario autenticado, estable durante la query';

-- =============================================================================
-- WORKER.PROFILES
-- =============================================================================

DROP POLICY IF EXISTS "Worker ve su propio perfil" ON worker.profiles;
DROP POLICY IF EXISTS "Admin ve todos los perfiles" ON worker.profiles;
DROP POLICY IF EXISTS "Supervisor ve perfiles de su equipo" ON worker.profiles;
DROP POLICY IF EXISTS "Worker puede actualizar su perfil básico" ON worker.profiles;

CREATE POLICY worker_profiles_select_authenticated
ON worker.profiles FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR id = (SELECT public.current_uid())
  OR (
    public.is_supervisor_pileteria()
    AND EXISTS (
      SELECT 1 FROM worker.user_cuentas uc1
      JOIN worker.user_cuentas uc2 ON uc1.cuenta_id = uc2.cuenta_id
      WHERE uc1.user_id = (SELECT public.current_uid())
      AND uc2.user_id = worker.profiles.id
    )
  )
);

CREATE POLICY worker_profiles_update_self
ON worker.profiles FOR UPDATE TO authenticated
USING (id = (SELECT public.current_uid()))
WITH CHECK (id = (SELECT public.current_uid()));

-- =============================================================================
-- WORKER.USER_ROLES
-- =============================================================================

DROP POLICY IF EXISTS "Worker ve sus propios roles" ON worker.user_roles;
DROP POLICY IF EXISTS "Admin ve todos los user_roles" ON worker.user_roles;
DROP POLICY IF EXISTS "Admin puede modificar user_roles" ON worker.user_roles;

CREATE POLICY worker_user_roles_select_authenticated
ON worker.user_roles FOR SELECT TO authenticated
USING (
  user_id = (SELECT public.current_uid())
  OR public.is_admin()
);

CREATE POLICY worker_user_roles_admin_insert
ON worker.user_roles FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY worker_user_roles_admin_update
ON worker.user_roles FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY worker_user_roles_admin_delete
ON worker.user_roles FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- WORKER.USER_CUENTAS
-- =============================================================================

DROP POLICY IF EXISTS "Worker ve sus propias asignaciones" ON worker.user_cuentas;
DROP POLICY IF EXISTS "Admin ve todas las asignaciones" ON worker.user_cuentas;
DROP POLICY IF EXISTS "Admin puede modificar asignaciones" ON worker.user_cuentas;

CREATE POLICY worker_user_cuentas_select_authenticated
ON worker.user_cuentas FOR SELECT TO authenticated
USING (
  user_id = (SELECT public.current_uid())
  OR public.is_admin()
);

CREATE POLICY worker_user_cuentas_admin_insert
ON worker.user_cuentas FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY worker_user_cuentas_admin_update
ON worker.user_cuentas FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY worker_user_cuentas_admin_delete
ON worker.user_cuentas FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- CLIENTS.CUENTAS
-- =============================================================================

DROP POLICY IF EXISTS "Worker ve cuentas asignadas" ON clients.cuentas;
DROP POLICY IF EXISTS "Cliente ve su propia cuenta" ON clients.cuentas;
DROP POLICY IF EXISTS "Admin ve todas las cuentas" ON clients.cuentas;
DROP POLICY IF EXISTS "Admin puede modificar cuentas" ON clients.cuentas;

CREATE POLICY clients_cuentas_select_authenticated
ON clients.cuentas FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR id IN (SELECT cuenta_id FROM worker.user_cuentas WHERE user_id = (SELECT public.current_uid()))
  OR id IN (SELECT cuenta_id FROM clients.cuenta_usuarios WHERE user_id = (SELECT public.current_uid()))
);

CREATE POLICY clients_cuentas_admin_insert
ON clients.cuentas FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY clients_cuentas_admin_update
ON clients.cuentas FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY clients_cuentas_admin_delete
ON clients.cuentas FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- CLIENTS.CUENTA_USUARIOS
-- =============================================================================

DROP POLICY IF EXISTS "Admin gestiona cuenta_usuarios" ON clients.cuenta_usuarios;
DROP POLICY IF EXISTS "Usuario ve sus propias asociaciones" ON clients.cuenta_usuarios;

CREATE POLICY clients_cuenta_usuarios_select_authenticated
ON clients.cuenta_usuarios FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR user_id = (SELECT public.current_uid())
);

CREATE POLICY clients_cuenta_usuarios_admin_insert
ON clients.cuenta_usuarios FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY clients_cuenta_usuarios_admin_update
ON clients.cuenta_usuarios FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY clients_cuenta_usuarios_admin_delete
ON clients.cuenta_usuarios FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.PISCINAS
-- =============================================================================

DROP POLICY IF EXISTS "Worker ve piscinas de cuentas asignadas" ON pileteria.piscinas;
DROP POLICY IF EXISTS "Admin ve todas las piscinas" ON pileteria.piscinas;
DROP POLICY IF EXISTS "Admin puede modificar piscinas" ON pileteria.piscinas;

CREATE POLICY pileteria_piscinas_select_authenticated
ON pileteria.piscinas FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR cuenta_id IN (SELECT public.my_cuenta_ids())
);

CREATE POLICY pileteria_piscinas_admin_insert
ON pileteria.piscinas FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_piscinas_admin_update
ON pileteria.piscinas FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_piscinas_admin_delete
ON pileteria.piscinas FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.PROPIEDADES
-- =============================================================================

DROP POLICY IF EXISTS "Propiedades visibles para autenticados" ON pileteria.propiedades;
DROP POLICY IF EXISTS "Admin modifica propiedades" ON pileteria.propiedades;

CREATE POLICY pileteria_propiedades_select_authenticated
ON pileteria.propiedades FOR SELECT TO authenticated
USING (activo = true OR public.is_admin());

CREATE POLICY pileteria_propiedades_admin_insert
ON pileteria.propiedades FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedades_admin_update
ON pileteria.propiedades FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedades_admin_delete
ON pileteria.propiedades FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.PROPIEDADES_PISCINA
-- =============================================================================

DROP POLICY IF EXISTS "Propiedades_piscina según acceso a piscina" ON pileteria.propiedades_piscina;
DROP POLICY IF EXISTS "Admin modifica propiedades_piscina" ON pileteria.propiedades_piscina;

CREATE POLICY pileteria_propiedades_piscina_select_authenticated
ON pileteria.propiedades_piscina FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

CREATE POLICY pileteria_propiedades_piscina_admin_insert
ON pileteria.propiedades_piscina FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedades_piscina_admin_update
ON pileteria.propiedades_piscina FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_propiedades_piscina_admin_delete
ON pileteria.propiedades_piscina FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.TAREAS
-- =============================================================================

DROP POLICY IF EXISTS "Tareas visibles para autenticados" ON pileteria.tareas;
DROP POLICY IF EXISTS "Admin modifica tareas" ON pileteria.tareas;

CREATE POLICY pileteria_tareas_select_authenticated
ON pileteria.tareas FOR SELECT TO authenticated
USING (activo = true OR public.is_admin());

CREATE POLICY pileteria_tareas_admin_insert
ON pileteria.tareas FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_tareas_admin_update
ON pileteria.tareas FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_tareas_admin_delete
ON pileteria.tareas FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.TAREAS_PISCINA
-- =============================================================================

DROP POLICY IF EXISTS "Tareas_piscina según acceso a piscina" ON pileteria.tareas_piscina;
DROP POLICY IF EXISTS "Admin modifica tareas_piscina" ON pileteria.tareas_piscina;

CREATE POLICY pileteria_tareas_piscina_select_authenticated
ON pileteria.tareas_piscina FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

CREATE POLICY pileteria_tareas_piscina_admin_insert
ON pileteria.tareas_piscina FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_tareas_piscina_admin_update
ON pileteria.tareas_piscina FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_tareas_piscina_admin_delete
ON pileteria.tareas_piscina FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.TASK_CONFIG
-- =============================================================================

DROP POLICY IF EXISTS "Task_config visible según piscina" ON pileteria.task_config;
DROP POLICY IF EXISTS "Admin modifica task_config" ON pileteria.task_config;

CREATE POLICY pileteria_task_config_select_authenticated
ON pileteria.task_config FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR piscina_id IS NULL
  OR piscina_id IN (
    SELECT id FROM pileteria.piscinas
    WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
  )
);

CREATE POLICY pileteria_task_config_admin_insert
ON pileteria.task_config FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_config_admin_update
ON pileteria.task_config FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_task_config_admin_delete
ON pileteria.task_config FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.REPORTES
-- =============================================================================

DROP POLICY IF EXISTS "Piletero ve sus propios reportes" ON pileteria.reportes;
DROP POLICY IF EXISTS "Piletero crea reportes en sus cuentas" ON pileteria.reportes;
DROP POLICY IF EXISTS "Piletero actualiza su borrador" ON pileteria.reportes;
DROP POLICY IF EXISTS "Supervisor ve reportes de sus cuentas" ON pileteria.reportes;
DROP POLICY IF EXISTS "Supervisor actualiza estado de reportes" ON pileteria.reportes;
DROP POLICY IF EXISTS "Admin acceso total a reportes" ON pileteria.reportes;

CREATE POLICY pileteria_reportes_select_authenticated
ON pileteria.reportes FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR piletero_id = (SELECT public.current_uid())
  OR (
    public.is_supervisor_pileteria()
    AND piscina_id IN (
      SELECT id FROM pileteria.piscinas
      WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    )
  )
);

CREATE POLICY pileteria_reportes_insert_authenticated
ON pileteria.reportes FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR (
    public.is_piletero()
    AND piscina_id IN (
      SELECT id FROM pileteria.piscinas
      WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    )
    AND piletero_id = (SELECT public.current_uid())
  )
);

CREATE POLICY pileteria_reportes_update_authenticated
ON pileteria.reportes FOR UPDATE TO authenticated
USING (
  public.is_admin()
  OR (
    piletero_id = (SELECT public.current_uid())
    AND estado = 'borrador'
  )
  OR (
    public.is_supervisor_pileteria()
    AND piscina_id IN (
      SELECT id FROM pileteria.piscinas
      WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    )
  )
)
WITH CHECK (
  public.is_admin()
  OR (
    piletero_id = (SELECT public.current_uid())
    AND estado = 'borrador'
  )
  OR (
    public.is_supervisor_pileteria()
    AND piscina_id IN (
      SELECT id FROM pileteria.piscinas
      WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
    )
  )
);

CREATE POLICY pileteria_reportes_delete_admin
ON pileteria.reportes FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.REPORTE_ITEMS
-- =============================================================================

DROP POLICY IF EXISTS "Reporte_items según acceso a reporte" ON pileteria.reporte_items;
DROP POLICY IF EXISTS "Piletero inserta items en su reporte" ON pileteria.reporte_items;
DROP POLICY IF EXISTS "Admin modifica reporte_items" ON pileteria.reporte_items;

CREATE POLICY pileteria_reporte_items_select_authenticated
ON pileteria.reporte_items FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

CREATE POLICY pileteria_reporte_items_insert_authenticated
ON pileteria.reporte_items FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
  )
);

CREATE POLICY pileteria_reporte_items_update_admin
ON pileteria.reporte_items FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_reporte_items_delete_admin
ON pileteria.reporte_items FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.REPORTE_TAREAS
-- =============================================================================

DROP POLICY IF EXISTS "Reporte_tareas según acceso a reporte" ON pileteria.reporte_tareas;
DROP POLICY IF EXISTS "Piletero inserta tareas en su reporte" ON pileteria.reporte_tareas;
DROP POLICY IF EXISTS "Admin modifica reporte_tareas" ON pileteria.reporte_tareas;

CREATE POLICY pileteria_reporte_tareas_select_authenticated
ON pileteria.reporte_tareas FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

CREATE POLICY pileteria_reporte_tareas_insert_authenticated
ON pileteria.reporte_tareas FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
  )
);

CREATE POLICY pileteria_reporte_tareas_update_admin
ON pileteria.reporte_tareas FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_reporte_tareas_delete_admin
ON pileteria.reporte_tareas FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- PILETERIA.REPORTE_IMAGENES
-- =============================================================================

DROP POLICY IF EXISTS "Reporte_imagenes según acceso a reporte" ON pileteria.reporte_imagenes;
DROP POLICY IF EXISTS "Piletero inserta imagenes en su reporte" ON pileteria.reporte_imagenes;
DROP POLICY IF EXISTS "Admin modifica reporte_imagenes" ON pileteria.reporte_imagenes;

CREATE POLICY pileteria_reporte_imagenes_select_authenticated
ON pileteria.reporte_imagenes FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
    OR (
      public.is_supervisor_pileteria()
      AND piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

CREATE POLICY pileteria_reporte_imagenes_insert_authenticated
ON pileteria.reporte_imagenes FOR INSERT TO authenticated
WITH CHECK (
  public.is_admin()
  OR reporte_id IN (
    SELECT id FROM pileteria.reportes
    WHERE piletero_id = (SELECT public.current_uid())
  )
);

CREATE POLICY pileteria_reporte_imagenes_update_admin
ON pileteria.reporte_imagenes FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY pileteria_reporte_imagenes_delete_admin
ON pileteria.reporte_imagenes FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- AUDIT.REPORTE_LOG
-- =============================================================================

DROP POLICY IF EXISTS "Supervisor ve logs de sus reportes" ON audit.reporte_log;
DROP POLICY IF EXISTS "Admin ve todos los logs" ON audit.reporte_log;

CREATE POLICY audit_reporte_log_select_authenticated
ON audit.reporte_log FOR SELECT TO authenticated
USING (
  public.is_admin()
  OR (
    public.is_supervisor_pileteria()
    AND reporte_id IN (
      SELECT id FROM pileteria.reportes
      WHERE piscina_id IN (
        SELECT id FROM pileteria.piscinas
        WHERE cuenta_id IN (SELECT public.my_cuenta_ids())
      )
    )
  )
);

-- =============================================================================
-- STOCK CATÁLOGOS (categorias, marcas, unidades_medida, items)
-- =============================================================================

DROP POLICY IF EXISTS "Categorías visibles para autenticados" ON stock.categorias;
DROP POLICY IF EXISTS "Admin/Gestor modifica categorías" ON stock.categorias;
DROP POLICY IF EXISTS "Marcas visibles para autenticados" ON stock.marcas;
DROP POLICY IF EXISTS "Admin/Gestor modifica marcas" ON stock.marcas;
DROP POLICY IF EXISTS "Unidades medida visibles para autenticados" ON stock.unidades_medida;
DROP POLICY IF EXISTS "Admin/Gestor modifica unidades" ON stock.unidades_medida;
DROP POLICY IF EXISTS "Items visibles para autenticados" ON stock.items;
DROP POLICY IF EXISTS "Admin/Gestor modifica items" ON stock.items;

CREATE POLICY stock_categorias_select_authenticated
ON stock.categorias FOR SELECT TO authenticated
USING (activo = true OR public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_categorias_admin_insert
ON stock.categorias FOR INSERT TO authenticated
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_categorias_admin_update
ON stock.categorias FOR UPDATE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']))
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_categorias_admin_delete
ON stock.categorias FOR DELETE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_marcas_select_authenticated
ON stock.marcas FOR SELECT TO authenticated
USING (activo = true OR public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_marcas_admin_insert
ON stock.marcas FOR INSERT TO authenticated
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_marcas_admin_update
ON stock.marcas FOR UPDATE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']))
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_marcas_admin_delete
ON stock.marcas FOR DELETE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_unidades_medida_select_authenticated
ON stock.unidades_medida FOR SELECT TO authenticated
USING (activo = true OR public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_unidades_medida_admin_insert
ON stock.unidades_medida FOR INSERT TO authenticated
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_unidades_medida_admin_update
ON stock.unidades_medida FOR UPDATE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']))
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_unidades_medida_admin_delete
ON stock.unidades_medida FOR DELETE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_items_select_authenticated
ON stock.items FOR SELECT TO authenticated
USING (activo = true OR public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_items_admin_insert
ON stock.items FOR INSERT TO authenticated
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_items_admin_update
ON stock.items FOR UPDATE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']))
WITH CHECK (public.has_any_role(ARRAY['admin', 'gestor_stock']));

CREATE POLICY stock_items_admin_delete
ON stock.items FOR DELETE TO authenticated
USING (public.has_any_role(ARRAY['admin', 'gestor_stock']));

-- =============================================================================
-- PUBLIC.APP_VERSIONS
-- =============================================================================

DROP POLICY IF EXISTS "App_versions lectura pública" ON public.app_versions;
DROP POLICY IF EXISTS "Admin modifica app_versions" ON public.app_versions;

CREATE POLICY public_app_versions_select_authenticated
ON public.app_versions FOR SELECT TO authenticated
USING (true);

CREATE POLICY public_app_versions_admin_insert
ON public.app_versions FOR INSERT TO authenticated
WITH CHECK (public.is_admin());

CREATE POLICY public_app_versions_admin_update
ON public.app_versions FOR UPDATE TO authenticated
USING (public.is_admin())
WITH CHECK (public.is_admin());

CREATE POLICY public_app_versions_admin_delete
ON public.app_versions FOR DELETE TO authenticated
USING (public.is_admin());

-- =============================================================================
-- FIN DE MIGRACIÓN
-- =============================================================================