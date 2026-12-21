-- =============================================================================
-- Migración: plan del histórico de fotos (dry-run) — función pileteria.plan_historico_fotos() y sus tablas de control
-- Issue #25 (R2-07). Sigue a #66 (ciclo de archivo de reporte_imagenes).
--
-- Decisiones de Cristian (18/12/2026) que esto aplica (ADR-009, «Histórico» y «Foto semanal»):
--   · Pasados 90 días se conserva UNA foto por pileta y semana; el resto se archiva (con papelera, en #27).
--   · La foto conservada es la de un reporte con HALLAZGO (estado malo o muy malo, observaciones no vacías o una medición
--     fuera de rango) y, si no hay, la más reciente.
--   · Semana de lunes a domingo en hora de Argentina; las semanas sin visitas no tienen foto.
--   · Sin marca «retener» (decisión del orquestador, 20/12/2026, por precedente de Cristian): el plan no lee ninguna.
--
-- Esta migración NO archiva, ni borra, ni cambia ninguna fila existente: crea dos tablas vacías y una función de SOLO
-- LECTURA que devuelve el plan. El job que lo ejecuta (papelera, R2) es #27.
--
--   pileteria.plan_historico_fotos(p_ahora timestamptz DEFAULT now())
--     Una fila por foto: accion = 'conservar' | 'archivar' y su motivo, con la foto conservada de esa pileta y semana.
--   pileteria.foto_historico_semana   control: la semana (piscina, lunes) ya procesada y qué foto quedó (la escribe #27).
--   pileteria.foto_historico_log      registro de lo que hizo el job con cada foto (lo escribe #27).
--
-- Reversión (solo hacia adelante; SQL para deshacerla a mano):
--   DROP FUNCTION IF EXISTS pileteria.plan_historico_fotos(timestamptz);
--   DROP TABLE IF EXISTS pileteria.foto_historico_log, pileteria.foto_historico_semana;
-- =============================================================================

-- 1. Tablas de control ---------------------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS pileteria.foto_historico_semana (
  piscina_id           BIGINT      NOT NULL REFERENCES pileteria.piscinas(id) ON DELETE CASCADE,
  semana               DATE        NOT NULL,
  imagen_id_conservada BIGINT      REFERENCES pileteria.reporte_imagenes(id) ON DELETE SET NULL,
  criterio             TEXT        NOT NULL,
  procesada_en         TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (piscina_id, semana),
  CONSTRAINT foto_historico_semana_lunes_check CHECK (extract(isodow FROM semana) = 1),
  CONSTRAINT foto_historico_semana_criterio_check CHECK (criterio IN ('hallazgo', 'mas_reciente'))
);

CREATE TABLE IF NOT EXISTS pileteria.foto_historico_log (
  id        BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  imagen_id BIGINT      NOT NULL,   -- sin FK a propósito: el registro sobrevive a la foto
  accion    TEXT        NOT NULL,
  resultado TEXT        NOT NULL,
  detalle   JSONB,
  creado_en TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_foto_historico_log_imagen ON pileteria.foto_historico_log (imagen_id, creado_en);

COMMENT ON TABLE pileteria.foto_historico_semana IS
  'Semanas (lunes, hora de Argentina) de una piscina ya procesadas por el job del histórico de fotos (#27) y la foto que quedó. Una semana cerrada no se vuelve a evaluar; solo se archivan las fotos que llegan tarde.';
COMMENT ON COLUMN pileteria.foto_historico_semana.criterio IS
  'Por qué quedó esa foto: hallazgo (reporte con estado malo/muy malo, observaciones o medición fuera de rango) o mas_reciente.';
COMMENT ON TABLE pileteria.foto_historico_log IS
  'Registro de lo que hizo el job del histórico de fotos (#27) con cada foto: acción, resultado y detalle. No tiene FK a la foto: sobrevive a ella.';

-- Nadie escribe por la API: lo escribe el servidor (service_role, que conserva ALL). Un admin las puede leer.
ALTER TABLE pileteria.foto_historico_semana ENABLE ROW LEVEL SECURITY;
ALTER TABLE pileteria.foto_historico_log    ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON pileteria.foto_historico_semana, pileteria.foto_historico_log FROM PUBLIC, anon, authenticated;
GRANT SELECT ON pileteria.foto_historico_semana, pileteria.foto_historico_log TO authenticated;

DROP POLICY IF EXISTS foto_historico_semana_select_admin ON pileteria.foto_historico_semana;
CREATE POLICY foto_historico_semana_select_admin ON pileteria.foto_historico_semana
  FOR SELECT TO authenticated
  USING ((SELECT public.is_admin()));

DROP POLICY IF EXISTS foto_historico_log_select_admin ON pileteria.foto_historico_log;
CREATE POLICY foto_historico_log_select_admin ON pileteria.foto_historico_log
  FOR SELECT TO authenticated
  USING ((SELECT public.is_admin()));

-- 2. El plan -----------------------------------------------------------------------------------------------------
-- Solo lectura (STABLE), sale de la base y no del listado de R2: una foto sin fila nunca entra. p_ahora existe para probar
-- con datos sintéticos y para repetir el mismo plan; el job usa el valor por defecto.
--
-- Qué fotos cuentan: las con objeto vigente (estado_archivo activa o recomprimida, estado_foto vinculada, con url).
-- Qué semanas entran (todas a la vez):
--   · semana completa: el lunes siguiente (00:00 de Argentina) quedó a más de 90 días de p_ahora;
--   · margen de sincronización: NINGÚN reporte de esa piscina y semana llegó al servidor (created_at) en los últimos 30 días.
--     Si alguno sí, la semana entera espera: un reporte hecho sin conexión y subido tarde podría traer la foto con el hallazgo;
--   · si la semana ya figura en foto_historico_semana (cerrada) no se reevalúa: la foto conservada no cambia y solo se
--     archivan las fotos que llegaron después (cuyo reporte pasó el margen de 30 días). Si la semana cerrada no tiene una foto
--     conservada vigente, no se propone archivar nada de ella.
-- Qué foto se conserva (una por piscina y semana): primero la de un reporte con hallazgo y, entre las candidatas, la del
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
           s.imagen_id_conservada AS t_conservada, s.criterio AS t_criterio
    FROM completas c
    JOIN pileteria.foto_historico_semana s ON s.piscina_id = c.f_piscina_id AND s.semana = c.f_semana
    WHERE c.f_imagen_id <> s.imagen_id_conservada
      AND c.f_reporte_creado_en < p_ahora - interval '30 days'
      AND EXISTS (SELECT 1 FROM completas k WHERE k.f_imagen_id = s.imagen_id_conservada)
  ),
  plan_cerradas AS (
    SELECT t.f_imagen_id, t.f_reporte_id, t.f_piscina_id, t.f_semana,
           'archivar'::text AS p_accion, 'semana_ya_cerrada'::text AS p_motivo,
           t.t_conservada AS p_conservada, t.t_criterio AS p_criterio
    FROM tardias t
    UNION
    -- La conservada se muestra solo si hay algo que archivar en su semana (así el plan trae el contexto).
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
  'Plan del histórico de fotos (#25, dry-run, solo lectura): por cada foto vigente de una semana completa de más de 90 días, si se conserva o se archiva y por qué. Una foto por piscina y semana (lunes a domingo, hora de Argentina): la de un reporte con hallazgo o, si no, la más reciente. Solo service_role (el job de #27).';

-- Es SECURITY DEFINER y devuelve datos de todas las cuentas: solo el servidor la ejecuta.
REVOKE EXECUTE ON FUNCTION pileteria.plan_historico_fotos(timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION pileteria.plan_historico_fotos(timestamptz) TO service_role;
