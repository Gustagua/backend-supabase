-- Migración: Crear bucket de Storage para reportes
-- Fecha: 2026-01-22

-- ===========================================
-- BUCKET: reportes
-- ===========================================
-- Bucket para almacenar imágenes de reportes de piletería

-- El bucket se inserta como postgres (tiene permisos en storage.buckets)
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
-- NOTA: En Supabase local, las políticas de storage.objects se crean
-- via security definer function para evitar problemas de ownership

DO $$
BEGIN
  -- Política: Usuarios autenticados pueden subir imágenes
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'storage' 
    AND tablename = 'objects' 
    AND policyname = 'Authenticated users can upload report images'
  ) THEN
    EXECUTE format($policy$
      CREATE POLICY "Authenticated users can upload report images"
      ON storage.objects FOR INSERT
      TO authenticated
      WITH CHECK (
        bucket_id = 'reportes' AND
        (storage.foldername(name))[1] = 'reportes'
      )
    $policy$);
  END IF;

  -- Política: Usuarios autenticados pueden ver imágenes
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'storage' 
    AND tablename = 'objects' 
    AND policyname = 'Users can view report images'
  ) THEN
    EXECUTE format($policy$
      CREATE POLICY "Users can view report images"
      ON storage.objects FOR SELECT
      TO authenticated
      USING (bucket_id = 'reportes')
    $policy$);
  END IF;

  -- Política: Acceso público de lectura
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'storage' 
    AND tablename = 'objects' 
    AND policyname = 'Public read access to report images'
  ) THEN
    EXECUTE format($policy$
      CREATE POLICY "Public read access to report images"
      ON storage.objects FOR SELECT
      TO public
      USING (bucket_id = 'reportes')
    $policy$);
  END IF;

  -- Política: Usuarios autenticados pueden eliminar sus propias imágenes
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'storage' 
    AND tablename = 'objects' 
    AND policyname = 'Authenticated users can delete own images'
  ) THEN
    EXECUTE format($policy$
      CREATE POLICY "Authenticated users can delete own images"
      ON storage.objects FOR DELETE
      TO authenticated
      USING (
        bucket_id = 'reportes' AND
        owner = auth.uid()
      )
    $policy$);
  END IF;
END;
$$ LANGUAGE plpgsql;
