-- =============================================================================
-- Migración: audit.reporte_log queda cerrado a propósito (hallazgo H4 de la matriz de permisos)
-- Issue: backend-supabase#12. Decisión (pendiente P4 del archivo backend-supabase-12-impl-261218-1607.md, mapa §2).
-- =============================================================================
-- La política SELECT existe pero `authenticated` no tiene GRANT SELECT: hoy el historial de
-- reportes solo lo lee la service_role. Se deja así. Abrirlo (GRANT SELECT a authenticated,
-- con la política ya acotada a admin y supervisores de sus cuentas) se decide cuando una
-- pantalla lo necesite, junto con su test en supabase/tests/10_permisos.sql.
-- Esta migración solo documenta la decisión; no cambia permisos.

COMMENT ON POLICY audit_reporte_log_select_authenticated ON audit.reporte_log IS
  'Sin GRANT a propósito: authenticated no tiene SELECT sobre audit.reporte_log, así que esta política no se aplica hoy (solo lee la service_role). Abrirlo se decide cuando una pantalla lo necesite.';
COMMENT ON TABLE audit.reporte_log IS
  'Historial de cambios de reportes. Cerrado a authenticated a propósito (sin GRANT SELECT); lo lee la service_role.';
