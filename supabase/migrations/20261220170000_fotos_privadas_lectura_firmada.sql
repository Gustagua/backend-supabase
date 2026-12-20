-- =============================================================================
-- Migración: fotos de reportes privadas, con lectura por link firmado (G-27 / SEC-12, issue #44)
-- Fecha: 2026-12-20
-- Decisión: ADR-009 (Cristian, 18/12/2026, «Fotos login»): las fotos son privadas; se ven con un link firmado de corta
--   duración que la app le pide al servidor (Edge Function sign-read), y el servidor lo da solo a quien la RLS deja
--   ver el reporte. Una URL vieja sin firma deja de funcionar.
--
-- Qué cambia en el Storage propio (el respaldo de las fotos viejas; las nuevas viven en R2, ver docs/sign-read.md):
--   1. El bucket `reportes` deja de ser público: su URL `/object/public/…` ya no sirve a nadie.
--   2. Se borra la política «Public read access to report images» (lectura para `public`, o sea sin sesión).
--   3. «Users can view report images» dejaba a CUALQUIER usuario con sesión leer cualquier objeto del bucket por la
--      API de Storage (saltándose el link firmado). Ahora un usuario ve un objeto solo si lo subió él o si su nombre es la
--      `clave` de una foto de un reporte que la RLS de `reporte_imagenes` le deja ver. NO se compara con la `url`: la
--      escribe el piletero (la política INSERT solo valida el host) y con ella podría «adoptar» el objeto de otro. La
--      `clave` la fija el servidor (la política INSERT exige clave NULL). Las fotos viejas (solo `url`) se leen por
--      sign-read, que arma el link con la service role (no pasa por RLS).
--
-- No se tocan: la política de subida (`Authenticated users can upload report images`) ni la de borrado de lo propio;
-- la app mobile sigue subiendo y comprobando lo que subió (`list` de su propio objeto).
-- Las fotos de R2 se cierran en Cloudflare (sin dominio ni acceso público al bucket): ver docs/sign-read.md.
-- =============================================================================

UPDATE storage.buckets SET public = false WHERE id = 'reportes';

DROP POLICY IF EXISTS "Public read access to report images" ON storage.objects;
DROP POLICY IF EXISTS "Users can view report images" ON storage.objects;

CREATE POLICY "Users can view report images"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'reportes'
  AND (
    owner = (SELECT auth.uid())
    -- La subconsulta corre con la RLS de quien consulta: solo cuentan las fotos de reportes que puede ver.
    -- Solo por `clave` (la fija el servidor), nunca por `url` (la escribe el cliente).
    OR EXISTS (
      SELECT 1 FROM pileteria.reporte_imagenes ri WHERE ri.clave = objects.name
    )
  )
);
