-- Issue worker token de forma atómica.
--
-- Reemplaza la secuencia "SELECT count + UPDATE revoke + INSERT" que la
-- edge function `issue-worker-token` hacía en pasos separados — vulnerable
-- a una race cuando el mismo usuario inicia sesión en dos dispositivos
-- casi simultáneamente y ambos ven `count < MAX`, terminando con más de
-- MAX tokens activos.
--
-- Usa `pg_advisory_xact_lock` per-user para serializar issues concurrentes
-- y mantener el invariante `count(active) <= p_max_active`.

CREATE OR REPLACE FUNCTION public.issue_worker_token(
  p_user_id uuid,
  p_token_hash text,
  p_expires_at timestamptz,
  p_device_label text,
  p_max_active int
) RETURNS TABLE(token_id uuid, revoked_count int)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_active_count int;
  v_to_revoke uuid[];
  v_new_id uuid;
  v_revoked_count int := 0;
BEGIN
  -- Lock per user_id (transaction-scoped). Dos invocaciones concurrentes
  -- para el mismo user_id se serializan; para distintos user_ids siguen
  -- en paralelo.
  PERFORM pg_advisory_xact_lock(hashtextextended(p_user_id::text, 0));

  SELECT COUNT(*) INTO v_active_count
  FROM public.worker_tokens
  WHERE user_id = p_user_id AND revoked_at IS NULL;

  IF v_active_count >= p_max_active THEN
    -- array_agg without ORDER BY: inner query already orders by created_at ASC
    -- and the UPDATE is an IN-list so order doesn't matter.
    SELECT array_agg(id)
    INTO v_to_revoke
    FROM (
      SELECT id
      FROM public.worker_tokens
      WHERE user_id = p_user_id AND revoked_at IS NULL
      ORDER BY created_at ASC
      LIMIT (v_active_count - p_max_active + 1)
    ) sub;

    UPDATE public.worker_tokens
    SET revoked_at = now()
    WHERE id = ANY(v_to_revoke);

    v_revoked_count := COALESCE(array_length(v_to_revoke, 1), 0);
  END IF;

  INSERT INTO public.worker_tokens (
    user_id, token_hash, expires_at, device_label
  ) VALUES (
    p_user_id, p_token_hash, p_expires_at, p_device_label
  )
  RETURNING id INTO v_new_id;

  token_id := v_new_id;
  revoked_count := v_revoked_count;
  RETURN NEXT;
END;
$$;

COMMENT ON FUNCTION public.issue_worker_token(uuid, text, timestamptz, text, int) IS
  'Issue + revoke atómico de worker tokens. Serializa concurrencia por user_id con pg_advisory_xact_lock.';

REVOKE EXECUTE ON FUNCTION public.issue_worker_token(uuid, text, timestamptz, text, int)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.issue_worker_token(uuid, text, timestamptz, text, int)
  TO service_role;
