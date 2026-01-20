-- Crear usuario de prueba: debug@debug.com / debug
-- =================================================

-- Crear usuario en auth.users
INSERT INTO auth.users (
  id,
  instance_id,
  email,
  encrypted_password,
  email_confirmed_at,
  created_at,
  updated_at,
  raw_app_meta_data,
  raw_user_meta_data,
  aud,
  role
) VALUES (
  'a1b2c3d4-e5f6-7890-abcd-ef1234567890',
  '00000000-0000-0000-0000-000000000000',
  'debug@debug.com',
  crypt('debug', gen_salt('bf')),
  NOW(),
  NOW(),
  NOW(),
  '{"provider": "email", "providers": ["email"]}',
  '{"name": "Nombre Apellido"}',
  'authenticated',
  'authenticated'
) ON CONFLICT (id) DO NOTHING;

-- Crear perfil en worker.profiles
INSERT INTO worker.profiles (id, nombre, apellido, email, activo)
VALUES (
  'a1b2c3d4-e5f6-7890-abcd-ef1234567890',
  'Nombre',
  'Apellido',
  'debug@debug.com',
  true
) ON CONFLICT (id) DO NOTHING;
