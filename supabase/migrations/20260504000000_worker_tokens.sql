-- Worker tokens: long-lived tokens dedicados a workers de background.
--
-- Permiten que el worker de Workmanager (gpg-mobile) suba reportes
-- independientemente de la sesión Supabase del main app, evitando race
-- conditions con el refresh token single-use.
--
-- El worker no recibe el refresh token de la sesión del usuario; en su lugar,
-- recibe un `worker_token` que canjea por un JWT corto vía
-- `exchange-worker-token` cuando necesita autenticarse contra Supabase.
--
-- Solo se guarda el hash SHA-256 del token (no el plaintext). Si la base de
-- datos se compromete, el atacante no puede reusar tokens.

CREATE TABLE IF NOT EXISTS auth.worker_tokens (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  token_hash   text NOT NULL UNIQUE,
  created_at   timestamptz NOT NULL DEFAULT now(),
  expires_at   timestamptz NOT NULL,
  last_used_at timestamptz,
  revoked_at   timestamptz,
  device_label text
);

COMMENT ON TABLE auth.worker_tokens IS
  'Tokens dedicados a workers de background. Solo accesible vía edge functions con service role.';
COMMENT ON COLUMN auth.worker_tokens.token_hash IS
  'SHA-256 hex del token plaintext. El plaintext solo se devuelve al cliente una vez al emitir.';
COMMENT ON COLUMN auth.worker_tokens.device_label IS
  'Label opcional que identifica el dispositivo (ej. "GPG Mobile worker").';

-- Index para búsqueda rápida de tokens activos por usuario.
CREATE INDEX IF NOT EXISTS idx_worker_tokens_user_active
  ON auth.worker_tokens(user_id)
  WHERE revoked_at IS NULL;

-- Index para búsqueda por hash (lookup en exchange).
-- UNIQUE constraint ya crea un index pero es bueno ser explícito.
CREATE INDEX IF NOT EXISTS idx_worker_tokens_token_hash
  ON auth.worker_tokens(token_hash)
  WHERE revoked_at IS NULL;

-- RLS deshabilitado: la tabla solo se accede vía edge functions con service role.
-- Cualquier acceso desde un cliente con anon/publishable key debe fallar.
ALTER TABLE auth.worker_tokens ENABLE ROW LEVEL SECURITY;

-- Política deny-all explícita para clientes regulares.
-- Solo service_role bypassea RLS.
CREATE POLICY "deny_all_for_regular_clients"
  ON auth.worker_tokens
  FOR ALL
  USING (false);
