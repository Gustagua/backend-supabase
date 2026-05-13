-- Índice compuesto parcial para acelerar issue_worker_token / revoke.
--
-- El flujo de revocación en public.issue_worker_token ordena por created_at
-- ASC filtrando por user_id y revoked_at IS NULL. Con el índice existente
-- (solo user_id WHERE revoked_at IS NULL), Postgres puede tener que ordenar
-- en memoria cuando un usuario acumula muchos tokens. El índice compuesto
-- elimina ese sort.

CREATE INDEX IF NOT EXISTS idx_worker_tokens_user_created_active
  ON public.worker_tokens(user_id, created_at)
  WHERE revoked_at IS NULL;

COMMENT ON INDEX public.idx_worker_tokens_user_created_active IS
  'Soporta issue/revoke: filtra tokens activos por user_id ordenados por antigüedad.';
