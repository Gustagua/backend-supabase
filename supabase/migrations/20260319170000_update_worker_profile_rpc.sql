-- Función RPC para actualizar perfil de trabajador
-- Necesaria porque supabase-dart tiene un bug donde .schema() no se aplica
-- correctamente en operaciones de update.

CREATE OR REPLACE FUNCTION public.update_worker_profile(
  worker_id uuid,
  worker_data jsonb
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = worker, public
AS $$
BEGIN
  UPDATE worker.profiles
  SET
    nombre = COALESCE(worker_data->>'nombre', profiles.nombre),
    apellido = COALESCE(worker_data->>'apellido', profiles.apellido),
    telefono = COALESCE(worker_data->>'telefono', profiles.telefono),
    activo = COALESCE((worker_data->>'activo')::boolean, profiles.activo),
    updated_at = now()
  WHERE id = worker_id;
END;
$$;

-- Permisos para usuarios autenticados (admins)
GRANT EXECUTE ON FUNCTION public.update_worker_profile(uuid, jsonb) TO authenticated;

COMMENT ON FUNCTION public.update_worker_profile IS
  'Actualiza el perfil de un trabajador. Workaround para bug de schema en supabase-dart.';
