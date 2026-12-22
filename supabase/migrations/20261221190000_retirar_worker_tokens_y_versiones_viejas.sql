-- =============================================================================
-- Migración: retirar del servidor los worker tokens, sign-upload v1/v2 y la RPC submit_reporte anterior
-- Issue #43 (SYNC-41). Decisiones de Cristian (18/12/2026): «Vers. mínima» (versión mínima obligatoria con pantalla
-- «Actualizá la app») y «Usuarios hoy» (nadie usa la app hoy: no se espera a que cambien las versiones ni se mantiene
-- compatibilidad con las funciones viejas). ADR-005: se retiran el worker de Workmanager y sus «worker tokens».
--
-- Qué retira (solo hacia adelante; esta migración no edita ninguna anterior):
--   1. Worker tokens: el disparador y la función que los revocaba al desactivar un perfil, la función
--      public.issue_worker_token y la tabla public.worker_tokens (con sus índices y su política).
--      Los tokens guardados eran credenciales de 90 días de un mecanismo que se elimina: no es un dato de negocio.
--   2. sign-upload v1 y v2: la tabla pileteria.firmas_solicitadas y la función pileteria.firmas_solicitar, que solo
--      servían de límite por hora a esas versiones (la v3 cuenta en pileteria.fotos_subidas). Eran contadores de la
--      última hora, no datos del piletero.
--   3. La RPC anterior pileteria.submit_reporte (formato success:false). La vía vigente es submit_reporte_v2.
--      NO se toca el INSERT directo en pileteria.reportes ni sus políticas, ni pileteria.imagen_url_permitida.
--
-- No toca datos de reportes, fotos, catálogos ni perfiles.
-- =============================================================================

-- migracion-destructiva: baja public.worker_tokens (tokens de 90 días de un mecanismo que se elimina: credenciales, no datos de negocio) y pileteria.firmas_solicitadas (contador de la última hora de sign-upload v1/v2); decisiones de Cristian del 18/12/2026 «Vers. mínima» y «Usuarios hoy» (nadie usa la app hoy). No toca reportes, fotos, catálogos ni perfiles.

-- 1. Worker tokens ---------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_revocar_worker_tokens_al_desactivar ON worker.profiles;
DROP FUNCTION IF EXISTS worker.revocar_worker_tokens_al_desactivar();
DROP FUNCTION IF EXISTS public.issue_worker_token(uuid, text, timestamptz, text, integer);
DROP TABLE IF EXISTS public.worker_tokens;

-- 2. Límite de firmas de sign-upload v1 y v2 ----------------------------------------
DROP FUNCTION IF EXISTS pileteria.firmas_solicitar(uuid, integer, integer, interval);
DROP TABLE IF EXISTS pileteria.firmas_solicitadas;

-- 3. RPC submit_reporte anterior ------------------------------------------------------
DROP FUNCTION IF EXISTS pileteria.submit_reporte(integer, text, text, text, timestamptz, json, json, json, json);
