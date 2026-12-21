-- =============================================================================
-- Migración: invocador del archivado del histórico de fotos (Edge Function `archivar-fotos-historico`)
-- Issue #27 (R2-08). Sigue a #25 (plan_historico_fotos) y #66 (ciclo de archivo de reporte_imagenes).
--
-- Decisiones de Cristian (18/12/2026) que esto aplica (ADR-009, «Histórico», «Papelera» y «Job archivo»):
--   · pasados 90 días se conserva una foto por pileta y semana y el resto se elimina, con papelera de 7 días;
--   · el job es una Edge Function con pg_cron, con un token de R2 propio; el cron llega a producción SOLO con su
--     aprobación («Aprueba prod»).
--
-- Esta migración NO programa nada: no hay `cron.schedule` acá. Crea el invocador (que no se ejecuta solo) y dos funciones de
-- solo lectura para el job. Programarlo (un `cron.schedule` por entorno, a mano y con la aprobación de Cristian) está en
-- docs/archivado-historico.md.
--
--   pileteria.historico_fotos_a_archivar(p_limite, p_ahora)
--     Lo que el job tiene que hacer: SOLO las filas `archivar` de plan_historico_fotos(), sin las que una corrida anterior ya
--     omitió (registro `omitida` en foto_historico_log: semana con la conservada ausente o que no es de R2, foto de otro origen,
--     objeto ausente o compartido), ordenadas y con tope. Así lo que se salta no tapa al resto ni ocupa la ventana de lectura.
--     Para reintentar algo omitido se borra su registro `omitida` (service_role o SQL Editor).
--   pileteria.historico_filas_con_objeto(p_clave)
--     Filas de reporte_imagenes que apuntan a la clave de un objeto (por `clave` o por su `url`): el job no borra un objeto que
--     otra fila vigente todavía usa (reporte duplicado, fila v1 repetida).
--
--   notifications.invoke_archivar_fotos_historico(p_dry_run boolean DEFAULT true)
--     Llama por pg_net a la Edge Function `archivar-fotos-historico` con la service role y el secreto de cron (el mismo patrón
--     de invoke_check_overdue_visits) y registra la corrida en ops.cron_runs. `p_dry_run` es true por defecto y también si
--     llega NULL: solo `false` archiva de verdad.
--
-- Reversión (solo hacia adelante; SQL para deshacerla a mano):
--   SELECT cron.unschedule('archivar-fotos-historico');   -- solo si se programó
--   DROP FUNCTION IF EXISTS notifications.invoke_archivar_fotos_historico(boolean);
--   DROP FUNCTION IF EXISTS pileteria.historico_fotos_a_archivar(integer, timestamptz);
--   DROP FUNCTION IF EXISTS pileteria.historico_filas_con_objeto(text);
-- =============================================================================

CREATE OR REPLACE FUNCTION notifications.invoke_archivar_fotos_historico(p_dry_run boolean DEFAULT true)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_url TEXT;
  v_service_role_key TEXT;
  v_cron_secret TEXT;
  v_request_id BIGINT;
BEGIN
  v_url := coalesce(
    notifications.server_secret('app.settings.supabase_url', 'supabase_url'),
    notifications.server_secret('app.settings.supabase_url', 'BACK_URL')
  );

  IF v_url IS NULL THEN
    RAISE WARNING 'invoke_archivar_fotos_historico: URL del backend no resuelta; skip';
    PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'omitida: URL del backend no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_service_role_key := notifications.server_secret('app.settings.service_role_key', 'service_role_key');

  IF v_service_role_key IS NULL THEN
    RAISE WARNING 'invoke_archivar_fotos_historico: service_role_key no resuelto; skip';
    PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'omitida: service_role_key no resuelta (GUC ni Vault)');
    RETURN;
  END IF;

  v_cron_secret := notifications.server_secret('app.settings.cron_secret', 'cron_secret');

  -- Solo un false explícito archiva: NULL cuenta como dry_run.
  v_request_id := net.http_post(
    url := v_url || '/functions/v1/archivar-fotos-historico',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || v_service_role_key,
      'Content-Type', 'application/json'
    ) || CASE WHEN v_cron_secret IS NOT NULL
              THEN jsonb_build_object('x-cron-secret', v_cron_secret)
              ELSE '{}'::jsonb END,
    body := jsonb_build_object('dry_run', coalesce(p_dry_run, true)),
    -- La función trabaja hasta ~2 minutos (tope de la Edge Function: 150 s).
    timeout_milliseconds := 150000
  );

  PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'encolado', NULL, v_request_id);

EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'invoke_archivar_fotos_historico error: %', SQLERRM;
  PERFORM ops.registrar_cron_run('archivar-fotos-historico', 'error', 'invocación fallida: ' || SQLERRM);
END;
$$;

COMMENT ON FUNCTION notifications.invoke_archivar_fotos_historico(boolean) IS
'Invoca la Edge Function archivar-fotos-historico via pg_net (dry_run por defecto; solo false archiva) y registra la corrida en ops.cron_runs.
NO está programada: el cron lo crea Cristian por entorno (docs/archivado-historico.md). URL: GUC app.settings.supabase_url > vault.supabase_url > vault.BACK_URL.
Credenciales: service_role_key y x-cron-secret (GUC > Vault).';

-- Interna: solo el servidor (pg_cron corre como postgres) la ejecuta.
REVOKE ALL ON FUNCTION notifications.invoke_archivar_fotos_historico(boolean) FROM PUBLIC, anon, authenticated;

-- ----------------------------------------------------------------------------------------------------------------------
-- pileteria.historico_fotos_a_archivar: las filas `archivar` del plan que el job todavía puede hacer.
-- ----------------------------------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION pileteria.historico_fotos_a_archivar(p_limite integer DEFAULT 1000, p_ahora timestamptz DEFAULT now())
RETURNS TABLE (
  imagen_id            BIGINT,
  reporte_id           BIGINT,
  piscina_id           BIGINT,
  semana               DATE,
  accion               TEXT,
  motivo               TEXT,
  imagen_id_conservada BIGINT,
  criterio             TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p.imagen_id, p.reporte_id, p.piscina_id, p.semana, p.accion, p.motivo, p.imagen_id_conservada, p.criterio
  FROM pileteria.plan_historico_fotos(p_ahora) p
  WHERE p.accion = 'archivar'
    -- La foto ya fue omitida por una corrida anterior (de otro origen, objeto ausente o compartido con otra fila).
    AND NOT EXISTS (SELECT 1 FROM pileteria.foto_historico_log l
                    WHERE l.imagen_id = p.imagen_id AND l.accion = 'archivar' AND l.resultado = 'omitida')
    -- La semana fue omitida entera (su foto conservada no está en R2 o no es de R2).
    AND NOT EXISTS (SELECT 1 FROM pileteria.foto_historico_log l
                    WHERE l.accion = 'verificar_conservada' AND l.resultado = 'omitida'
                      AND l.detalle ->> 'piscina_id' = p.piscina_id::text
                      AND l.detalle ->> 'semana' = p.semana::text)
  ORDER BY p.piscina_id, p.semana, p.imagen_id
  LIMIT greatest(1, least(coalesce(p_limite, 1000), 1000));
$$;

COMMENT ON FUNCTION pileteria.historico_fotos_a_archivar(integer, timestamptz) IS
  'Lo que el job de archivado (#27) puede hacer: solo las filas archivar de plan_historico_fotos(), sin lo que una corrida anterior omitió (foto_historico_log, resultado omitida), ordenadas por piscina y semana y con tope de 1000. Solo service_role.';

REVOKE EXECUTE ON FUNCTION pileteria.historico_fotos_a_archivar(integer, timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.historico_fotos_a_archivar(integer, timestamptz) TO service_role;

-- ----------------------------------------------------------------------------------------------------------------------
-- pileteria.historico_filas_con_objeto: qué filas usan el objeto de R2 con esa clave.
-- ----------------------------------------------------------------------------------------------------------------------
-- reporte_imagenes no tiene unicidad sobre `url` ni `clave`: un reporte duplicado o una fila v1 repetida pueden apuntar al
-- mismo objeto. Devuelve candidatos (la clave aparece en `clave` o dentro de `url`, también con los espacios codificados): el
-- job confirma cuáles resuelven de verdad a esa clave y no borra si otra fila vigente la usa.
CREATE OR REPLACE FUNCTION pileteria.historico_filas_con_objeto(p_clave text)
RETURNS TABLE (id BIGINT, url TEXT, clave TEXT, estado_archivo TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT ri.id, ri.url, ri.clave, ri.estado_archivo
  FROM pileteria.reporte_imagenes ri
  WHERE coalesce(p_clave, '') <> ''
    AND (ri.clave = p_clave
         OR (ri.url IS NOT NULL AND (strpos(ri.url, p_clave) > 0 OR strpos(ri.url, replace(p_clave, ' ', '%20')) > 0)))
  ORDER BY ri.id
  LIMIT 100;
$$;

COMMENT ON FUNCTION pileteria.historico_filas_con_objeto(text) IS
  'Filas de reporte_imagenes que parecen apuntar al objeto de R2 con esa clave (por clave o por url). Candidatos: el job de archivado (#27) los confirma antes de decidir si borra. Solo service_role.';

REVOKE EXECUTE ON FUNCTION pileteria.historico_filas_con_objeto(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.historico_filas_con_objeto(text) TO service_role;
