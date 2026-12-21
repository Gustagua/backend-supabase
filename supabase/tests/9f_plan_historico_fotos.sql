-- pgTAP: plan del histórico de fotos (issue #25, R2-07). Datos sintéticos: semanas, hallazgos, fotos tardías, husos y bordes.
-- Prueba que pileteria.plan_historico_fotos() sea de solo lectura, estable, que elija UNA foto por piscina y semana
-- (hallazgo o, si no, la más reciente), que respete los 90 días, el margen de 30 días y las semanas ya cerradas, y que
-- solo la ejecute el servidor. Fecha del plan: 2027-06-30 15:00 UTC. Semanas (lunes, Argentina): W-1 = 15/03, W1 = 22/03
-- (completa: su fin, el 29/03 00:00 de Argentina, está a más de 90 días), W2 = 29/03 (incompleta: termina el 05/04).
BEGIN;
SELECT plan(61);

INSERT INTO auth.users (id) VALUES ('00000000-0000-0000-0000-0000000000f1'), ('00000000-0000-0000-0000-0000000000f2');
INSERT INTO worker.profiles (id, nombre) VALUES
  ('00000000-0000-0000-0000-0000000000f1', 'PileteroPlan'), ('00000000-0000-0000-0000-0000000000f2', 'AdminPlan');
INSERT INTO worker.user_roles (user_id, role_id)
  SELECT u.id::uuid, r.id FROM (VALUES
    ('00000000-0000-0000-0000-0000000000f1', 'piletero'), ('00000000-0000-0000-0000-0000000000f2', 'admin')) AS u(id, rol)
  JOIN worker.roles r ON r.codigo = u.rol;
INSERT INTO clients.cuentas (id, nombre) VALUES ('10000000-0000-0000-0000-0000000000f1', 'Cuenta Plan');
INSERT INTO worker.user_cuentas (user_id, cuenta_id) VALUES
  ('00000000-0000-0000-0000-0000000000f1', '10000000-0000-0000-0000-0000000000f1');
INSERT INTO pileteria.piscinas (id, cuenta_id, nombre) OVERRIDING SYSTEM VALUE
  SELECT n, '10000000-0000-0000-0000-0000000000f1', 'Pisc ' || n FROM generate_series(9601, 9614) n;

-- Reportes: (id, piscina, estado, observaciones, realizado_en, created_at). El resto de fotos va abajo.
INSERT INTO pileteria.reportes (id, piscina_id, piletero_id, estado, observaciones, realizado_en, created_at) OVERRIDING SYSTEM VALUE
SELECT v.id, v.piscina, '00000000-0000-0000-0000-0000000000f1', v.estado::text::pileteria.estado_piscina, v.obs, v.realizado,
       COALESCE(v.creado, v.realizado + interval '1 hour')
FROM (VALUES
  -- P1: semana sin hallazgos (la observación en blanco no cuenta). Gana la más reciente.
  (8601, 9601, 'bueno',   NULL,         '2027-03-23 12:00-03'::timestamptz, NULL::timestamptz),
  (8602, 9601, 'regular', NULL,         '2027-03-25 12:00-03', NULL),
  (8603, 9601, 'bueno',   '   ',        '2027-03-26 09:00-03', NULL),
  (8604, 9601, 'bueno',   NULL,         '2027-03-27 09:00-03', NULL),       -- sin fotos
  (8605, 9601, 'bueno',   NULL,         '2027-03-16 12:00-03', NULL),       -- otra semana (W-1)
  (8606, 9601, 'bueno',   NULL,         '2027-03-30 12:00-03', NULL),       -- semana incompleta (W2)
  -- P2: hallazgo por observaciones en el reporte MÁS VIEJO de la semana.
  (8610, 9602, 'bueno',   'Agua verde', '2027-03-22 10:00-03', NULL),
  (8611, 9602, 'bueno',   NULL,         '2027-03-24 10:00-03', NULL),
  -- P3: hallazgo por estado malo y muy_malo. Gana el más reciente de los reportes con hallazgo.
  (8620, 9603, 'malo',    NULL,         '2027-03-23 10:00-03', NULL),
  (8621, 9603, 'muy_malo', NULL,        '2027-03-25 10:00-03', NULL),
  (8622, 9603, 'excelente', NULL,       '2027-03-27 10:00-03', NULL),
  -- P4: hallazgo por medición fuera de rango; P5: mediciones ideal o sin rango, no es hallazgo.
  (8630, 9604, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8631, 9604, 'bueno',   NULL,         '2027-03-24 10:00-03', NULL),
  (8632, 9604, 'bueno',   NULL,         '2027-03-25 10:00-03', NULL),
  (8640, 9605, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8641, 9605, 'bueno',   NULL,         '2027-03-25 10:00-03', NULL),
  -- P6: huso horario. 29/03 01:30 UTC es el domingo 28/03 22:30 en Argentina (W1); 22/03 02:30 UTC es el domingo 21/03 23:30 (W-1).
  (8650, 9606, 'bueno',   NULL,         '2027-03-29 01:30+00', NULL),
  (8651, 9606, 'bueno',   NULL,         '2027-03-22 02:30+00', NULL),
  -- P7: un reporte de la semana llegó al servidor hace 15 días (hecho sin conexión): la semana espera.
  (8660, 9607, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8661, 9607, 'bueno',   NULL,         '2027-03-25 10:00-03', '2027-06-15 10:00+00'),
  -- P8: llegó justo hace 30 días (espera); P9: un segundo antes (entra).
  (8670, 9608, 'bueno',   NULL,         '2027-03-23 10:00-03', '2027-05-31 15:00:00+00'),
  (8680, 9609, 'bueno',   NULL,         '2027-03-23 10:00-03', '2027-05-31 14:59:59+00'),
  -- P10: fotos que no cuentan (archivada, descartada, pendiente) y una recomprimida que sí.
  (8690, 9610, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8691, 9610, 'bueno',   NULL,         '2027-03-24 10:00-03', NULL),
  (8692, 9610, 'bueno',   NULL,         '2027-03-25 10:00-03', NULL),
  -- P11: semana ya cerrada con una foto tardía lista, otra tardía todavía dentro del margen y la conservada.
  (8700, 9611, 'bueno',   'Hallazgo',   '2027-03-23 10:00-03', NULL),
  (8701, 9611, 'bueno',   NULL,         '2027-03-26 10:00-03', '2027-05-01 10:00+00'),
  (8702, 9611, 'bueno',   NULL,         '2027-03-27 10:00-03', '2027-06-20 10:00+00'),
  -- P12: semana cerrada sin fotos tardías; P13: semana cerrada sin foto conservada vigente.
  (8710, 9612, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8720, 9613, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8721, 9613, 'bueno',   NULL,         '2027-03-24 10:00-03', NULL),
  -- P14 (#73, «se conservan las dos»): semana cerrada con la foto 7901 conservada y fotos tardías: 7902 (muy_malo), 7904
  -- (observaciones) y 7905 (medición fuera de rango) traen hallazgo; 7903 no; 7906 tiene hallazgo pero su reporte llegó hace 10 días.
  (8730, 9614, 'bueno',   NULL,         '2027-03-23 10:00-03', NULL),
  (8731, 9614, 'muy_malo', NULL,        '2027-03-26 10:00-03', '2027-05-01 10:00+00'),
  (8732, 9614, 'bueno',   NULL,         '2027-03-27 10:00-03', '2027-05-01 10:00+00'),
  (8733, 9614, 'bueno',   'Agua verde', '2027-03-25 10:00-03', '2027-05-02 10:00+00'),
  (8734, 9614, 'bueno',   NULL,         '2027-03-24 10:00-03', '2027-05-03 10:00+00'),
  (8735, 9614, 'muy_malo', NULL,        '2027-03-28 10:00-03', '2027-06-20 10:00+00'),
  -- 7907 (reporte 8736, hallazgo) ya estaba cuando se cerró la semana el 10/04: el plan lo manda a archivar, no se rescata.
  (8736, 9614, 'muy_malo', NULL,        '2027-03-25 11:00-03', '2027-04-01 10:00+00'),
  -- 7908 (reporte 8737, hallazgo): su fila existe desde antes del cierre, pero se vinculó con su objeto después (fotos_subidas).
  (8737, 9614, 'muy_malo', NULL,        '2027-03-26 11:00-03', '2027-04-01 10:00+00')
) AS v(id, piscina, estado, obs, realizado, creado);

-- Mediciones: ph 7.9 = warning_alto, 7.4 = ideal, NULL = sin_rango (las calcula el disparador del catálogo).
INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal)
  SELECT v.reporte, t.id, v.valor
  FROM (VALUES (8630, 7.9::numeric), (8631, 7.4), (8632, NULL), (8640, 7.4), (8641, NULL), (8734, 7.9)) AS v(reporte, valor)
  CROSS JOIN (SELECT id FROM pileteria.medicion_tipos WHERE codigo = 'ph') t;

-- Fotos (id, reporte). Las de P10 llevan estados especiales abajo.
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url) OVERRIDING SYSTEM VALUE
SELECT v.id, v.reporte, 'http://sb.test/storage/v1/object/public/reportes/plan/' || v.id || '.jpg'
FROM (VALUES
  (7601, 8601), (7602, 8602), (7603, 8602), (7604, 8603), (7605, 8605), (7606, 8606),
  (7610, 8610), (7611, 8611),
  (7620, 8620), (7621, 8621), (7622, 8622),
  (7630, 8630), (7631, 8631), (7632, 8632), (7640, 8640), (7641, 8641),
  (7650, 8650), (7651, 8651),
  (7660, 8660), (7661, 8661), (7670, 8670), (7680, 8680),
  (7693, 8691), (7694, 8692),
  (7700, 8700), (7701, 8701), (7702, 8702),
  (7710, 8710), (7720, 8720), (7721, 8721),
  (7901, 8730), (7902, 8731), (7903, 8732), (7904, 8733), (7905, 8734), (7906, 8735), (7907, 8736), (7908, 8737)) AS v(id, reporte);
-- Cuándo llegó cada foto de P14 al servidor (la fila): la 7901 antes del cierre (10/04); 7907 y 7908 también; las demás, después.
UPDATE pileteria.reporte_imagenes SET created_at = '2027-04-01 10:00+00' WHERE id IN (7901, 7907, 7908);
UPDATE pileteria.reporte_imagenes SET created_at = '2027-05-01 10:00+00' WHERE id IN (7902, 7903, 7904, 7905, 7906);
INSERT INTO pileteria.fotos_subidas (piletero_id, foto_id, reporte_local_id, clave, url, tipo, bytes_declarados, estado, vinculada_en)
  VALUES ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-4000-8000-0000000079f8', 'plan-7908', 'plan/7908.jpg', 'http://sb.test/plan/7908.jpg',
          'image/jpeg', 1000, 'vinculada', '2027-05-02 10:00+00');
UPDATE pileteria.reporte_imagenes SET foto_id = '00000000-0000-4000-8000-0000000079f8' WHERE id = 7908;
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, estado_archivo, archivada_en) OVERRIDING SYSTEM VALUE VALUES
  (7690, 8690, 'http://sb.test/storage/v1/object/public/reportes/plan/7690.jpg', 'archivada', '2027-04-01 10:00+00');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, estado_foto) OVERRIDING SYSTEM VALUE VALUES
  (7691, 8691, NULL, 'descartada');
INSERT INTO pileteria.reporte_imagenes (id, reporte_id, url, estado_foto, foto_id) OVERRIDING SYSTEM VALUE VALUES
  (7692, 8692, NULL, 'pendiente', '00000000-0000-4000-8000-0000000076f2');
UPDATE pileteria.reporte_imagenes SET estado_archivo = 'recomprimida', bytes_original = 4000000, bytes_actual = 900000 WHERE id = 7694;

-- Semanas ya cerradas por el job (#27): P11 con la foto 7700, P12 con la 7710, P13 sin foto conservada, P14 con la 7901.
INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, imagen_id_conservada, criterio, procesada_en) VALUES
  (9611, '2027-03-22', 7700, 'hallazgo', '2027-04-10 10:00+00'),
  (9612, '2027-03-22', 7710, 'mas_reciente', '2027-04-10 10:00+00'),
  (9613, '2027-03-22', NULL, 'mas_reciente', '2027-04-10 10:00+00'),
  (9614, '2027-03-22', 7901, 'mas_reciente', '2027-04-10 10:00+00');

-- Plan de referencia (como el servidor) y ayudante para leer una fila.
CREATE TEMP TABLE plan_ref AS SELECT * FROM pileteria.plan_historico_fotos('2027-06-30 15:00:00+00');
CREATE FUNCTION pg_temp.fila(p_imagen bigint) RETURNS text LANGUAGE sql AS $$
  SELECT semana || ' ' || accion || ' ' || motivo || ' ' || imagen_id_conservada || ' ' || criterio
  FROM plan_ref WHERE imagen_id = p_imagen $$;

-- 1. Estructura -------------------------------------------------------------------------------------------------
SELECT has_function('pileteria', 'plan_historico_fotos', ARRAY['timestamp with time zone'], 'existe pileteria.plan_historico_fotos(p_ahora)');
SELECT is((SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'pileteria.plan_historico_fotos(timestamptz)'::regprocedure), 's',
  'el plan es STABLE: solo lee');
SELECT col_is_pk('pileteria', 'foto_historico_semana', ARRAY['piscina_id', 'semana'], 'foto_historico_semana: clave (piscina_id, semana)');
SELECT has_table('pileteria', 'foto_historico_log', 'existe foto_historico_log');
SELECT hasnt_column('pileteria', 'reportes', 'retener', 'no hay marca «retener» en reportes (decisión del orquestador, 20/12/2026)');
SELECT throws_ok($$INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, criterio) VALUES (9614, '2027-03-23', 'mas_reciente')$$,
  '23514', NULL, 'la semana de control empieza en lunes');
SELECT throws_ok($$INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, criterio) VALUES (9614, '2027-03-22', 'alerta')$$,
  '23514', NULL, 'el criterio solo es hallazgo o mas_reciente');

-- 2. Una foto por piscina y semana: la más reciente, o la de un reporte con hallazgo ----------------------------
SELECT is(pg_temp.fila(7604), '2027-03-22 conservar mas_reciente_de_la_semana 7604 mas_reciente',
  'P1: sin hallazgo se conserva la más reciente de la semana (la observación en blanco no es hallazgo)');
SELECT is((SELECT string_agg(imagen_id::text, ',' ORDER BY imagen_id) FROM plan_ref WHERE piscina_id = 9601 AND semana = '2027-03-22' AND accion = 'archivar'),
  '7601,7602,7603', 'P1: las demás fotos de la semana se archivan (también las dos de un mismo reporte)');
SELECT is(pg_temp.fila(7601), '2027-03-22 archivar otra_foto_conservada_en_la_semana 7604 mas_reciente', 'P1: motivo de las archivadas y cuál se conservó');
SELECT is(pg_temp.fila(7605), '2027-03-15 conservar mas_reciente_de_la_semana 7605 mas_reciente', 'P1: otra semana de la misma piscina se resuelve aparte y su única foto se conserva');
SELECT is(pg_temp.fila(7606), NULL, 'P1: una semana que no está completa (hasta el 05/04) no entra al plan');
SELECT is(pg_temp.fila(7610), '2027-03-22 conservar reporte_con_hallazgo 7610 hallazgo', 'P2: observaciones no vacías = hallazgo, aunque el reporte sea el más viejo de la semana');
SELECT is(pg_temp.fila(7611), '2027-03-22 archivar otra_foto_conservada_en_la_semana 7610 hallazgo', 'P2: la más reciente sin hallazgo se archiva');
SELECT is(pg_temp.fila(7621), '2027-03-22 conservar reporte_con_hallazgo 7621 hallazgo', 'P3: con varios reportes con hallazgo (malo y muy_malo) gana el más reciente de ellos');
SELECT is((SELECT string_agg(imagen_id::text, ',' ORDER BY imagen_id) FROM plan_ref WHERE piscina_id = 9603 AND accion = 'archivar'),
  '7620,7622', 'P3: se archivan el otro hallazgo y el reporte excelente más reciente');
SELECT is((SELECT string_agg(estado, ',' ORDER BY reporte_id) FROM pileteria.reporte_mediciones WHERE reporte_id IN (8630, 8631, 8632)),
  'warning_alto,ideal,sin_rango', 'P4: las mediciones de prueba quedan warning_alto, ideal y sin_rango');
SELECT is(pg_temp.fila(7630), '2027-03-22 conservar reporte_con_hallazgo 7630 hallazgo', 'P4: una medición fuera de rango es hallazgo');
SELECT is(pg_temp.fila(7641), '2027-03-22 conservar mas_reciente_de_la_semana 7641 mas_reciente', 'P5: mediciones ideal o sin rango no son hallazgo: gana la más reciente');

-- 3. Semana de lunes a domingo en hora de Argentina ----------------------------------------------------------------
SELECT is(pg_temp.fila(7650), '2027-03-22 conservar mas_reciente_de_la_semana 7650 mas_reciente', 'P6: el domingo 22:30 de Argentina (lunes en UTC) cuenta en la semana que termina');
SELECT is(pg_temp.fila(7651), '2027-03-15 conservar mas_reciente_de_la_semana 7651 mas_reciente', 'P6: el domingo 23:30 de Argentina (lunes en UTC) cuenta en la semana anterior');

-- 4. Elegibilidad: 90 días, margen de 30 días y fotos que no cuentan ---------------------------------------------------
SELECT is((SELECT count(*)::int FROM pileteria.plan_historico_fotos('2027-06-27 03:00:00+00') WHERE piscina_id = 9601 AND semana = '2027-03-22'), 0,
  'borde: si el fin de la semana está justo a 90 días, todavía no entra (hace falta más de 90)');
SELECT is((SELECT count(*)::int FROM pileteria.plan_historico_fotos('2027-06-27 03:00:01+00') WHERE piscina_id = 9601 AND semana = '2027-03-22'), 4,
  'borde: un segundo después entra (1 conservada y 3 archivables)');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE piscina_id = 9607), 0,
  'P7: si un reporte de la semana llegó hace menos de 30 días, la semana entera espera (ni conservar ni archivar)');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE piscina_id = 9608), 0, 'P8: llegó justo hace 30 días: todavía espera');
SELECT is(pg_temp.fila(7680), '2027-03-22 conservar mas_reciente_de_la_semana 7680 mas_reciente', 'P9: llegó hace 30 días y un segundo: entra');
SELECT is((SELECT count(*)::int FROM pileteria.plan_historico_fotos('2027-07-20 15:00:00+00') WHERE piscina_id = 9607), 2,
  'P7: pasado el margen, la semana entra (1 conservada y 1 archivable)');
SELECT is(pg_temp.fila(7694), '2027-03-22 conservar mas_reciente_de_la_semana 7694 mas_reciente', 'P10: la foto recomprimida (con objeto) compite y gana por reciente');
SELECT is(pg_temp.fila(7693), '2027-03-22 archivar otra_foto_conservada_en_la_semana 7694 mas_reciente', 'P10: la activa más vieja se archiva');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE imagen_id IN (7690, 7691, 7692)), 0,
  'P10: las fotos ya archivadas, descartadas o pendientes (sin objeto) nunca entran al plan');
SELECT is((SELECT count(*)::int FROM plan_ref p WHERE NOT EXISTS (SELECT 1 FROM pileteria.reporte_imagenes ri WHERE ri.id = p.imagen_id)), 0,
  'el plan sale de la base: toda foto del plan tiene su fila');

-- 5. Semanas ya cerradas -----------------------------------------------------------------------------------------
SELECT is(pg_temp.fila(7701), '2027-03-22 archivar semana_ya_cerrada 7700 hallazgo', 'P11: una foto que llegó tarde a una semana cerrada se archiva y no cambia la conservada');
SELECT is(pg_temp.fila(7700), '2027-03-22 conservar conservada_en_semana_cerrada 7700 hallazgo', 'P11: el plan muestra la conservada como contexto');
SELECT is(pg_temp.fila(7702), NULL, 'P11: la foto tardía cuyo reporte llegó hace menos de 30 días espera');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE piscina_id = 9612), 0, 'P12: una semana cerrada sin fotos tardías no aparece (no se reevalúa)');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE piscina_id = 9613), 0, 'P13: sin foto conservada vigente no se propone archivar nada');
-- #73: una foto tardía de un reporte con hallazgo también se queda («se conservan las dos»).
SELECT is(pg_temp.fila(7901), '2027-03-22 conservar conservada_en_semana_cerrada 7901 mas_reciente', 'P14: la foto ya conservada no se toca');
SELECT is(pg_temp.fila(7902), '2027-03-22 conservar tardia_con_hallazgo 7902 hallazgo', 'P14: la tardía de un reporte muy_malo también se conserva (quedan las dos)');
SELECT is(pg_temp.fila(7904), '2027-03-22 conservar tardia_con_hallazgo 7904 hallazgo', 'P14: hallazgo por observaciones en una tardía: se conserva');
SELECT is(pg_temp.fila(7905), '2027-03-22 conservar tardia_con_hallazgo 7905 hallazgo', 'P14: hallazgo por medición fuera de rango en una tardía: se conserva');
SELECT is(pg_temp.fila(7903), '2027-03-22 archivar semana_ya_cerrada 7901 mas_reciente', 'P14: la tardía sin hallazgo se sigue archivando');
SELECT is(pg_temp.fila(7907), '2027-03-22 archivar semana_ya_cerrada 7901 mas_reciente', 'P14: una foto con hallazgo que ya estaba al cerrar la semana y que el plan mandó archivar no se rescata');
SELECT is(pg_temp.fila(7908), '2027-03-22 conservar tardia_con_hallazgo 7908 hallazgo', 'P14: una foto con hallazgo vinculada después de cerrada la semana se conserva');
SELECT is(pg_temp.fila(7906), NULL, 'P14: la tardía con hallazgo cuyo reporte llegó hace menos de 30 días espera, como cualquier otra');
SELECT is((SELECT string_agg(imagen_id::text || ':' || accion, ',' ORDER BY imagen_id) FROM plan_ref WHERE piscina_id = 9614),
  '7901:conservar,7902:conservar,7903:archivar,7904:conservar,7905:conservar,7907:archivar,7908:conservar', 'P14: la semana queda con 5 fotos conservadas y 2 archivables');
SELECT is_empty($$SELECT p.imagen_id FROM plan_ref p JOIN pileteria.reportes r ON r.id = p.reporte_id
                  JOIN pileteria.reporte_imagenes ri ON ri.id = p.imagen_id
                  JOIN pileteria.foto_historico_semana s ON s.piscina_id = p.piscina_id AND s.semana = p.semana
                  WHERE p.accion = 'archivar' AND p.motivo = 'semana_ya_cerrada' AND ri.created_at > s.procesada_en
                    AND (r.estado::text IN ('malo', 'muy_malo') OR btrim(COALESCE(r.observaciones, '')) <> ''
                         OR EXISTS (SELECT 1 FROM pileteria.reporte_mediciones m WHERE m.reporte_id = r.id AND m.estado IN ('critico_bajo', 'warning_bajo', 'warning_alto', 'critico_alto')))$$,
  'una foto con hallazgo que llegó después de cerrada la semana nunca se archiva');

-- 6. Estable, de solo lectura, nunca más de una conservada por piscina y semana -----------------------------------------
SELECT is_empty($$SELECT * FROM pileteria.plan_historico_fotos('2027-06-30 15:00:00+00') EXCEPT SELECT * FROM plan_ref$$,
  'repetir el plan da el mismo resultado (nada nuevo)');
SELECT is_empty($$SELECT * FROM plan_ref EXCEPT SELECT * FROM pileteria.plan_historico_fotos('2027-06-30 15:00:00+00')$$,
  'repetir el plan da el mismo resultado (nada de menos)');
SELECT is_empty($$SELECT piscina_id, semana FROM plan_ref WHERE accion = 'conservar' AND motivo <> 'tardia_con_hallazgo' GROUP BY 1, 2 HAVING count(*) > 1$$,
  'una sola foto conservada por piscina y semana (salvo las tardías con hallazgo de una semana cerrada, #73)');
SELECT is_empty($$SELECT piscina_id, semana FROM plan_ref GROUP BY 1, 2 HAVING count(*) FILTER (WHERE accion = 'conservar') = 0$$,
  'nunca se archiva en una semana sin una foto conservada');
SELECT is_empty($$SELECT imagen_id FROM plan_ref GROUP BY 1 HAVING count(*) > 1$$, 'ninguna foto aparece dos veces');
CREATE TEMP TABLE antes AS
  SELECT (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM pileteria.reporte_imagenes t) AS imagenes,
         (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM pileteria.reportes t) AS reportes,
         (SELECT md5(string_agg(t::text, '|' ORDER BY t.piscina_id, t.semana)) FROM pileteria.foto_historico_semana t) AS semanas,
         (SELECT count(*) FROM pileteria.foto_historico_log) AS log;
SELECT * INTO TEMP TABLE descartar FROM pileteria.plan_historico_fotos('2027-06-30 15:00:00+00');
SELECT is((SELECT row(imagenes, reportes, semanas, log)::text FROM antes),
  (SELECT row((SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM pileteria.reporte_imagenes t),
              (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM pileteria.reportes t),
              (SELECT md5(string_agg(t::text, '|' ORDER BY t.piscina_id, t.semana)) FROM pileteria.foto_historico_semana t),
              (SELECT count(*) FROM pileteria.foto_historico_log))::text),
  'el plan no cambia ninguna fila (fotos, reportes, semanas ni registro)');
SELECT is((SELECT count(*)::int FROM plan_ref WHERE accion = 'archivar'), 13, 'total de fotos archivables del escenario');

-- 7. Quién puede qué -----------------------------------------------------------------------------------------------
SELECT is(has_function_privilege('service_role', 'pileteria.plan_historico_fotos(timestamptz)', 'EXECUTE'), true, 'service_role ejecuta el plan');
SELECT is(has_function_privilege('anon', 'pileteria.plan_historico_fotos(timestamptz)', 'EXECUTE')
          OR has_function_privilege('authenticated', 'pileteria.plan_historico_fotos(timestamptz)', 'EXECUTE'), false,
  'anon y authenticated no lo ejecutan');
INSERT INTO pileteria.foto_historico_log (imagen_id, accion, resultado, detalle) VALUES (7700, 'verificar', 'ok', '{"x":1}');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f1', true);
SELECT throws_ok($$SELECT * FROM pileteria.plan_historico_fotos()$$, '42501', NULL, 'un piletero no puede pedir el plan');
SELECT is((SELECT count(*)::int FROM pileteria.foto_historico_semana) + (SELECT count(*)::int FROM pileteria.foto_historico_log), 0,
  'un piletero no ve las tablas de control (RLS)');
SELECT throws_ok($$INSERT INTO pileteria.foto_historico_semana (piscina_id, semana, criterio) VALUES (9614, '2027-03-22', 'mas_reciente')$$,
  '42501', NULL, 'ni escribe en ellas');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f2', true);
SELECT is((SELECT count(*)::int FROM pileteria.foto_historico_semana) + (SELECT count(*)::int FROM pileteria.foto_historico_log), 5,
  'un admin lee las tablas de control (4 semanas y 1 registro)');
RESET ROLE;
SELECT set_config('test.n_plan', (SELECT count(*)::text FROM plan_ref), true);
SET LOCAL ROLE service_role;
SELECT is((SELECT count(*)::int FROM pileteria.plan_historico_fotos('2027-06-30 15:00:00+00')), current_setting('test.n_plan')::int,
  'service_role obtiene el plan');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT * FROM pileteria.plan_historico_fotos()$$, '42501', NULL, 'anon no puede pedir el plan');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
