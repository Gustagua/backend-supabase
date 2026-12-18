-- G-01 (SEC-01): update_worker_profile era SECURITY DEFINER sin verificación de rol y con EXECUTE
-- para PUBLIC/anon: cualquiera podía editar el perfil de cualquier trabajador.
-- Ahora: solo admin (public.is_admin()), search_path vacío con nombres calificados y
-- EXECUTE únicamente para authenticated. Firma y comportamiento del update se mantienen.

CREATE OR REPLACE FUNCTION public.update_worker_profile(
  worker_id uuid,
  worker_data jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT COALESCE(public.is_admin(), false) THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  UPDATE worker.profiles AS p
  SET
    nombre = COALESCE(worker_data->>'nombre', p.nombre),
    apellido = COALESCE(worker_data->>'apellido', p.apellido),
    telefono = COALESCE(worker_data->>'telefono', p.telefono),
    activo = COALESCE((worker_data->>'activo')::boolean, p.activo),
    updated_at = pg_catalog.now()
  WHERE p.id = worker_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.update_worker_profile(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_worker_profile(uuid, jsonb) TO authenticated;

COMMENT ON FUNCTION public.update_worker_profile(uuid, jsonb) IS
  'Actualiza el perfil de un trabajador. Solo admin (RAISE forbidden si no). Workaround para bug de schema en supabase-dart.';
