-- ============================================
-- Seed: Usuario de prueba para desarrollo
-- ============================================
-- Email: debug@debug.com
-- Password: debug
--
-- IMPORTANTE: Este script SQL NO crea usuarios en auth.
-- Usar el script bash, que crea el usuario (API admin de Auth, o directo en auth.users
-- si no hay Auth) y después corre este SQL:
--
--   docker compose -f compose.dev.yml run --rm cli bash scripts/create-debug-user.sh
--
-- Este SQL solo crea el perfil y roles DESPUÉS de crear el usuario via API.
-- La asignación de cuentas se hace en test_mediciones.sql (después de crearlas).
-- ============================================

-- Variable para el UUID (se obtiene de la respuesta de la API)
-- Por defecto usamos un placeholder que debe ser reemplazado
DO $$
DECLARE
  debug_user_id UUID;
BEGIN
  -- Buscar el usuario creado por la API
  SELECT id INTO debug_user_id 
  FROM auth.users 
  WHERE email = 'debug@debug.com'
  LIMIT 1;

  IF debug_user_id IS NULL THEN
    RAISE NOTICE 'Usuario debug@debug.com no encontrado en auth.users.';
    RAISE NOTICE 'Crear primero con: scripts/create-debug-user.sh';
    RETURN;
  END IF;

  RAISE NOTICE 'Usuario encontrado: %', debug_user_id;

  -- Crear perfil en worker.profiles
  INSERT INTO worker.profiles (id, nombre, apellido, email, activo)
  VALUES (debug_user_id, 'Debug', 'User', 'debug@debug.com', true)
  ON CONFLICT (id) DO UPDATE SET
    nombre = EXCLUDED.nombre,
    apellido = EXCLUDED.apellido,
    activo = true;

  -- Asignar rol de piletero
  INSERT INTO worker.user_roles (user_id, role_id)
  SELECT debug_user_id, id
  FROM worker.roles 
  WHERE codigo = 'piletero'
  ON CONFLICT DO NOTHING;

  RAISE NOTICE 'Perfil y rol de piletero asignados correctamente.';
END $$;
