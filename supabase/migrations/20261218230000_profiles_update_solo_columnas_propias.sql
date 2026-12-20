-- =============================================================================
-- Migración: cada usuario edita de su perfil solo nombre, apellido, telefono y avatar_url
-- Issue: backend-supabase#12 (hallazgo H3 de la matriz de permisos). Decisión (pendiente P3 del
-- archivo backend-supabase-12-impl-261218-1607.md, mapa §2: seguridad barata + «Crear trab.»).
-- =============================================================================
-- La política `worker_profiles_update_self` deja a cada usuario actualizar su propia fila
-- entera, de modo que un piletero desactivado con un JWT todavía vigente podía volver a
-- ponerse `activo = true` (o cambiar `email` o `metadata`). La RLS filtra filas, no columnas:
-- el límite va en el GRANT por columna. `activo`, `email` y `metadata` los cambia solo el
-- admin, con `public.update_worker_profile` (SECURITY DEFINER, no depende de este GRANT).

REVOKE UPDATE ON worker.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (nombre, apellido, telefono, avatar_url) ON worker.profiles TO authenticated;
