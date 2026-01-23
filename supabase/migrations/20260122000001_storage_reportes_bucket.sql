-- Migración: Crear bucket de Storage para reportes
-- Fecha: 2026-01-22

-- ===========================================
-- BUCKET: reportes
-- ===========================================
-- Bucket para almacenar imágenes de reportes de piletería

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'reportes',
  'reportes',
  true,  -- Público para acceso de lectura sin auth
  10485760,  -- 10MB límite por archivo
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

-- ===========================================
-- POLÍTICAS RLS PARA EL BUCKET
-- ===========================================

-- Política: Usuarios autenticados pueden subir imágenes
DROP POLICY IF EXISTS "Authenticated users can upload report images" ON storage.objects;
CREATE POLICY "Authenticated users can upload report images"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'reportes' AND
  -- Solo pueden subir en la carpeta reportes/
  (storage.foldername(name))[1] = 'reportes'
);

-- Política: Usuarios autenticados pueden ver sus propias imágenes
-- (y las de reportes que pueden ver según RLS de reportes)
DROP POLICY IF EXISTS "Users can view report images" ON storage.objects;
CREATE POLICY "Users can view report images"
ON storage.objects FOR SELECT
TO authenticated
USING (bucket_id = 'reportes');

-- Política: Acceso público de lectura (para URLs públicas)
DROP POLICY IF EXISTS "Public read access to report images" ON storage.objects;
CREATE POLICY "Public read access to report images"
ON storage.objects FOR SELECT
TO public
USING (bucket_id = 'reportes');

-- Política: Usuarios autenticados pueden eliminar sus propias imágenes
DROP POLICY IF EXISTS "Authenticated users can delete own images" ON storage.objects;
CREATE POLICY "Authenticated users can delete own images"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'reportes' AND
  -- El owner es el usuario actual
  owner = auth.uid()
);

-- ===========================================
-- COMENTARIOS
-- ===========================================
COMMENT ON POLICY "Authenticated users can upload report images" ON storage.objects IS 
  'Permite a usuarios autenticados subir imágenes de reportes';

COMMENT ON POLICY "Users can view report images" ON storage.objects IS 
  'Permite a usuarios autenticados ver imágenes de reportes';

COMMENT ON POLICY "Public read access to report images" ON storage.objects IS 
  'Permite acceso público de lectura para URLs compartidas';
