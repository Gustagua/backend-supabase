-- =============================================================================
-- Migración: la política INSERT de pileteria.reporte_imagenes valida la URL (G-07 / SEC-07, issue #34)
-- Fecha: 2026-12-18
-- Descripción:
--   submit_reporte (migración 20261218160000) solo guarda URLs de imágenes del
--   Storage propio o de `imagenes_hosts_permitidos` (pileteria.imagen_url_permitida),
--   pero el dueño del reporte podía insertar cualquier URL directo por PostgREST
--   (la Edge Function submit-reporte lo hace así). Ahora la política INSERT exige
--   la misma validación, también para admin.
--
--   El validador es interno (sin EXECUTE para authenticated) y una política se
--   evalúa con los privilegios de quien consulta, así que se agrega un wrapper
--   mínimo: pileteria.imagen_url_valida(text) devuelve solo el booleano y no
--   expone la configuración. service_role no pasa por RLS.
--   No cambia el contrato de la Edge Function ni de la RPC.
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.imagen_url_valida(p_url TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT pileteria.imagen_url_permitida(p_url);
$$;

REVOKE ALL ON FUNCTION pileteria.imagen_url_valida(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION pileteria.imagen_url_valida(TEXT) TO authenticated;

COMMENT ON FUNCTION pileteria.imagen_url_valida(TEXT) IS
  'Wrapper booleano de pileteria.imagen_url_permitida para la política INSERT de reporte_imagenes (no expone la configuración).';

DROP POLICY IF EXISTS pileteria_reporte_imagenes_insert_authenticated ON pileteria.reporte_imagenes;

CREATE POLICY pileteria_reporte_imagenes_insert_authenticated
ON pileteria.reporte_imagenes FOR INSERT TO authenticated
WITH CHECK (
  (
    public.is_admin()
    OR reporte_id IN (
      SELECT id FROM pileteria.reportes
      WHERE piletero_id = (SELECT public.current_uid())
    )
  )
  AND pileteria.imagen_url_valida(url)
);
