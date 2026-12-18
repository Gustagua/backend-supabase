-- =============================================================================
-- Migración: la baja de un trabajador revoca sus worker_tokens (G-09 / SEC-11, OP-09)
-- Fecha: 2026-12-18
-- Descripción:
--   Desactivar un perfil (worker.profiles.activo pasa a false) no revocaba sus
--   public.worker_tokens: el trabajador seguía canjeando tokens de 90 días.
--   Este trigger setea revoked_at en todos sus tokens vigentes en el mismo
--   UPDATE, sin importar quién lo hace (update_worker_profile, edición directa de
--   un admin o service role). Reactivar el perfil NO revive tokens revocados:
--   hay que emitir uno nuevo.
--   La Edge Function exchange-worker-token además rechaza (401) a los usuarios
--   inactivos o baneados aunque su token no esté revocado.
-- =============================================================================

CREATE OR REPLACE FUNCTION worker.revocar_worker_tokens_al_desactivar()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.worker_tokens
  SET revoked_at = pg_catalog.now()
  WHERE user_id = NEW.id
    AND revoked_at IS NULL;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION worker.revocar_worker_tokens_al_desactivar() FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION worker.revocar_worker_tokens_al_desactivar() IS
  'Trigger de worker.profiles: al pasar activo a false revoca los worker_tokens vigentes del usuario.';

DROP TRIGGER IF EXISTS trg_revocar_worker_tokens_al_desactivar ON worker.profiles;

CREATE TRIGGER trg_revocar_worker_tokens_al_desactivar
  AFTER UPDATE OF activo ON worker.profiles
  FOR EACH ROW
  WHEN (OLD.activo IS DISTINCT FROM NEW.activo AND NEW.activo = false)
  EXECUTE FUNCTION worker.revocar_worker_tokens_al_desactivar();
