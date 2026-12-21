-- =============================================================================
-- Migración: la foto tardía con hallazgo se conserva en el plan del histórico («se conservan las dos»)
-- Issue #73, seguimiento de #25 (PR 70). No edita la migración de #25: reemplaza la función con CREATE OR REPLACE.
--
-- Decisión de Cristian (21/12/2026), «Foto tardía» (backend-supabase#25, comentario 5984): si a una semana ya cerrada le llega
-- tarde una foto de un reporte con HALLAZGO, esa foto también se queda y la que ya estaba conservada no se toca. La semana
-- queda con dos fotos. La definición de hallazgo es la misma del resto del plan (estado malo/muy malo, observaciones con
-- texto o una medición fuera del rango ideal).
--
-- Qué cambia en pileteria.plan_historico_fotos(timestamptz) (misma firma, mismas columnas, mismos permisos):
--   · una foto tardía de una semana cerrada (su reporte pasó el margen de 30 días) cuyo reporte tiene hallazgo y que llegó
--     DESPUÉS de cerrarse la semana (foto_historico_semana.procesada_en) ya NO se archiva: sale como accion = 'conservar', motivo = 'tardia_con_hallazgo', criterio = 'hallazgo' e
--     imagen_id_conservada = ella misma (la foto que ya estaba conservada sigue siendo la suya, sin cambios);
--   · las tardías sin hallazgo se siguen archivando (semana_ya_cerrada), igual que antes; y una foto con hallazgo que ya
--     estaba cuando se cerró la semana y que el plan mandó archivar (se conservó otra) también sigue siendo de archivar: no
--     se «rescata» por haber quedado vigente. «Llegó» = la fila de la foto (reporte_imagenes.created_at) o, si es posterior,
--     su vinculación (fotos_subidas.vinculada_en);
--   · la conservada de la semana se sigue mostrando como contexto cuando hay alguna tardía (con o sin hallazgo).
-- Por eso una semana cerrada puede tener más de una fila 'conservar'; solo las de motivo 'tardia_con_hallazgo' son extra.
--
-- No cambia ninguna fila: solo reemplaza una función de solo lectura. Los GRANT/REVOKE se conservan (CREATE OR REPLACE),
-- pero se repiten por claridad. Reversión: volver a aplicar la función de 20261221100000_plan_historico_fotos.sql.
-- =============================================================================

-- Solo lectura (STABLE), sale de la base y no del listado de R2: una foto sin fila nunca entra. p_ahora existe para probar
-- con datos sintéticos y para repetir el mismo plan; el job usa el valor por defecto.
--
-- Qué fotos cuentan: las con objeto vigente (estado_archivo activa o recomprimida, estado_foto vinculada, con url).
-- Qué semanas entran (todas a la vez):
--   · semana completa: el lunes siguiente (00:00 de Argentina) quedó a más de 90 días de p_ahora;
--   · margen de sincronización: NINGÚN reporte de esa piscina y semana llegó al servidor (created_at) en los últimos 30 días.
--     Si alguno sí, la semana entera espera: un reporte hecho sin conexión y subido tarde podría traer la foto con el hallazgo;
--   · si la semana ya figura en foto_historico_semana (cerrada) no se reevalúa: la foto conservada no cambia y solo se
--     archivan las fotos que llegaron después (cuyo reporte pasó el margen de 30 días), salvo las de un reporte con hallazgo,
--     que también se conservan (#73). Si la semana cerrada no tiene una foto
--     conservada vigente, no se propone archivar nada de ella.
-- Qué foto se conserva (una por piscina y semana, más las tardías con hallazgo de una semana ya cerrada): primero la de un reporte con hallazgo y, entre las candidatas, la del
-- reporte más reciente (realizado_en), y a igualdad la foto de mayor id.
CREATE OR REPLACE FUNCTION pileteria.plan_historico_fotos(p_ahora timestamptz DEFAULT now())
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
  WITH fotos AS (
    SELECT ri.id AS f_imagen_id, ri.reporte_id AS f_reporte_id, r.piscina_id AS f_piscina_id,
           (date_trunc('week', r.realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires'))::date AS f_semana,
           r.realizado_en AS f_realizado_en, r.created_at AS f_reporte_creado_en,
           -- cuándo apareció la foto para el servidor: la fila (ri.created_at) o, si es posterior, su vinculación con el objeto
           GREATEST(ri.created_at, (SELECT fs.vinculada_en FROM pileteria.fotos_subidas fs
                                    WHERE fs.piletero_id = r.piletero_id AND fs.foto_id = ri.foto_id)) AS f_llegada_en,
           (r.estado::text IN ('malo', 'muy_malo')
            OR btrim(COALESCE(r.observaciones, '')) <> ''
            OR EXISTS (SELECT 1 FROM pileteria.reporte_mediciones rm
                       WHERE rm.reporte_id = r.id
                         AND rm.estado IN ('critico_bajo', 'warning_bajo', 'warning_alto', 'critico_alto'))) AS f_hallazgo
    FROM pileteria.reporte_imagenes ri
    JOIN pileteria.reportes r ON r.id = ri.reporte_id
    WHERE ri.estado_archivo IN ('activa', 'recomprimida')
      AND ri.estado_foto = 'vinculada'
      AND ri.url IS NOT NULL
  ),
  completas AS (
    SELECT f.* FROM fotos f
    WHERE ((f.f_semana + 7)::timestamp AT TIME ZONE 'America/Argentina/Buenos_Aires') < p_ahora - interval '90 days'
  ),
  recientes AS (   -- semanas con algún reporte llegado al servidor en los últimos 30 días
    SELECT DISTINCT r.piscina_id AS x_piscina_id,
           (date_trunc('week', r.realizado_en AT TIME ZONE 'America/Argentina/Buenos_Aires'))::date AS x_semana
    FROM pileteria.reportes r
    WHERE r.created_at >= p_ahora - interval '30 days'
  ),
  abiertas AS (    -- semanas sin procesar y sin reportes recientes
    SELECT c.* FROM completas c
    WHERE NOT EXISTS (SELECT 1 FROM pileteria.foto_historico_semana s
                      WHERE s.piscina_id = c.f_piscina_id AND s.semana = c.f_semana)
      AND NOT EXISTS (SELECT 1 FROM recientes x WHERE x.x_piscina_id = c.f_piscina_id AND x.x_semana = c.f_semana)
  ),
  ordenadas AS (
    SELECT a.*,
           row_number() OVER (PARTITION BY a.f_piscina_id, a.f_semana
                              ORDER BY a.f_hallazgo DESC, a.f_realizado_en DESC, a.f_imagen_id DESC) AS rn
    FROM abiertas a
  ),
  elegidas AS (
    SELECT o.f_piscina_id AS e_piscina_id, o.f_semana AS e_semana, o.f_imagen_id AS e_imagen_id,
           CASE WHEN o.f_hallazgo THEN 'hallazgo' ELSE 'mas_reciente' END AS e_criterio
    FROM ordenadas o WHERE o.rn = 1
  ),
  plan_abiertas AS (
    SELECT o.f_imagen_id, o.f_reporte_id, o.f_piscina_id, o.f_semana,
           CASE WHEN o.rn = 1 THEN 'conservar' ELSE 'archivar' END AS p_accion,
           CASE WHEN o.rn > 1 THEN 'otra_foto_conservada_en_la_semana'
                WHEN e.e_criterio = 'hallazgo' THEN 'reporte_con_hallazgo'
                ELSE 'mas_reciente_de_la_semana' END AS p_motivo,
           e.e_imagen_id AS p_conservada, e.e_criterio AS p_criterio
    FROM ordenadas o
    JOIN elegidas e ON e.e_piscina_id = o.f_piscina_id AND e.e_semana = o.f_semana
  ),
  tardias AS (     -- semanas cerradas con una foto vigente conservada: las fotos que llegaron después (reporte pasó el margen)
    SELECT c.f_imagen_id, c.f_reporte_id, c.f_piscina_id, c.f_semana,
           -- Con hallazgo Y llegada después de cerrada la semana (procesada_en): solo esas son «tardías con hallazgo». Una foto
           -- con hallazgo que ya estaba cuando se cerró y que el plan mandó archivar (porque se conservó otra) sigue siendo
           -- una foto a archivar: no se «rescata» por quedar vigente.
           (c.f_hallazgo AND c.f_llegada_en > s.procesada_en) AS t_con_hallazgo,
           s.imagen_id_conservada AS t_conservada, s.criterio AS t_criterio
    FROM completas c
    JOIN pileteria.foto_historico_semana s ON s.piscina_id = c.f_piscina_id AND s.semana = c.f_semana
    WHERE c.f_imagen_id <> s.imagen_id_conservada
      AND c.f_reporte_creado_en < p_ahora - interval '30 days'
      AND EXISTS (SELECT 1 FROM completas k WHERE k.f_imagen_id = s.imagen_id_conservada)
  ),
  plan_cerradas AS (
    -- Tardía sin hallazgo: se archiva. Tardía con hallazgo: también se queda («se conservan las dos», #73); la conservada
    -- de la semana no cambia y el criterio de esta foto es el hallazgo.
    SELECT t.f_imagen_id, t.f_reporte_id, t.f_piscina_id, t.f_semana,
           CASE WHEN t.t_con_hallazgo THEN 'conservar' ELSE 'archivar' END AS p_accion,
           CASE WHEN t.t_con_hallazgo THEN 'tardia_con_hallazgo' ELSE 'semana_ya_cerrada' END AS p_motivo,
           CASE WHEN t.t_con_hallazgo THEN t.f_imagen_id ELSE t.t_conservada END AS p_conservada,
           CASE WHEN t.t_con_hallazgo THEN 'hallazgo' ELSE t.t_criterio END AS p_criterio
    FROM tardias t
    UNION
    -- La conservada se muestra solo si hay alguna tardía en su semana (así el plan trae el contexto).
    SELECT c.f_imagen_id, c.f_reporte_id, c.f_piscina_id, c.f_semana,
           'conservar', 'conservada_en_semana_cerrada', c.f_imagen_id, s.criterio
    FROM completas c
    JOIN pileteria.foto_historico_semana s
      ON s.piscina_id = c.f_piscina_id AND s.semana = c.f_semana AND s.imagen_id_conservada = c.f_imagen_id
    WHERE EXISTS (SELECT 1 FROM tardias t WHERE t.f_piscina_id = c.f_piscina_id AND t.f_semana = c.f_semana)
  )
  SELECT u.f_imagen_id, u.f_reporte_id, u.f_piscina_id, u.f_semana, u.p_accion, u.p_motivo, u.p_conservada, u.p_criterio
  FROM (SELECT * FROM plan_abiertas UNION ALL SELECT * FROM plan_cerradas) u
  ORDER BY u.f_piscina_id, u.f_semana, (u.p_accion = 'archivar'), u.f_imagen_id;
$$;

COMMENT ON FUNCTION pileteria.plan_historico_fotos(timestamptz) IS
  'Plan del histórico de fotos (#25 y #73, dry-run, solo lectura): por cada foto vigente de una semana completa de más de 90 días, si se conserva o se archiva y por qué. Una foto por piscina y semana (lunes a domingo, hora de Argentina): la de un reporte con hallazgo o, si no, la más reciente. Una foto que llega tarde a una semana ya cerrada se archiva, salvo que su reporte tenga hallazgo: entonces se conservan las dos. Solo service_role (el job de #27).';

-- Es SECURITY DEFINER y devuelve datos de todas las cuentas: solo el servidor la ejecuta.
REVOKE EXECUTE ON FUNCTION pileteria.plan_historico_fotos(timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.plan_historico_fotos(timestamptz) TO service_role;
