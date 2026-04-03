-- =============================================================================
-- TEST: Notificaciones de ingreso a supervisores (entorno local)
--
-- Prerequisitos:
--   1. supabase start
--   2. supabase db reset  (o supabase migration up)
--   3. supabase functions serve notify-ingreso --no-verify-jwt
--   4. Ejecutar este script con: psql -h localhost -p 54322 -U postgres -d postgres -f test_ingreso_notifications.sql
--
-- Este script:
--   - Crea datos de prueba (piletero, supervisor, cuenta, piscinas)
--   - Inserta un ingreso de entrada → verifica que el trigger dispare
--   - Inserta reportes de piletas → simula progreso
--   - Inserta un ingreso de salida → verifica notificación de salida
--   - Limpia los datos al final
-- =============================================================================

BEGIN;

-- ============================================================================
-- 0. CLEANUP de ejecuciones previas
-- ============================================================================
DELETE FROM notifications.notifications WHERE source_ref LIKE 'visita:aaaaaaaa-bbbb-cccc-dddd-400000000001%';
DELETE FROM pileteria.reportes WHERE piletero_id = 'aaaaaaaa-bbbb-cccc-dddd-100000000001';
DELETE FROM pileteria.ingresos WHERE visita_id = 'aaaaaaaa-bbbb-cccc-dddd-400000000001';
DELETE FROM pileteria.piscinas WHERE cuenta_id = 'aaaaaaaa-bbbb-cccc-dddd-300000000001';
DELETE FROM worker.user_roles WHERE user_id = 'aaaaaaaa-bbbb-cccc-dddd-200000000001';
DELETE FROM worker.user_cuentas WHERE user_id IN ('aaaaaaaa-bbbb-cccc-dddd-100000000001', 'aaaaaaaa-bbbb-cccc-dddd-200000000001');

-- ============================================================================
-- 1. IDs de prueba (determinísticos para fácil cleanup)
-- ============================================================================
DO $$
DECLARE
  v_piletero_id    UUID := 'aaaaaaaa-bbbb-cccc-dddd-100000000001';
  v_supervisor_id  UUID := 'aaaaaaaa-bbbb-cccc-dddd-200000000001';
  v_cuenta_id      UUID := 'aaaaaaaa-bbbb-cccc-dddd-300000000001';
  v_visita_id      UUID := 'aaaaaaaa-bbbb-cccc-dddd-400000000001';
  v_role_id        BIGINT;
  v_piscina_ids    BIGINT[];
  v_piscina_id     BIGINT;
  v_ingreso_count  INT;
  v_notif_count    INT;
BEGIN

  RAISE NOTICE '=== SETUP: Creando datos de prueba ===';

  -- ──────────────────────────────────────────────────────────────
  -- 1. Crear usuarios en auth.users (mínimo para FK)
  -- ──────────────────────────────────────────────────────────────
  INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, role, aud, instance_id)
  VALUES
    (v_piletero_id, 'test-piletero@test.local', '$2a$10$abcdefghijklmnopqrstuv', NOW(), '{}', '{}', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000'),
    (v_supervisor_id, 'test-supervisor@test.local', '$2a$10$abcdefghijklmnopqrstuv', NOW(), '{}', '{}', 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000')
  ON CONFLICT (id) DO NOTHING;

  -- ──────────────────────────────────────────────────────────────
  -- 2. Crear perfiles en worker.profiles
  -- ──────────────────────────────────────────────────────────────
  INSERT INTO worker.profiles (id, nombre, apellido, activo)
  VALUES
    (v_piletero_id, 'Juan', 'Pérez Test', true),
    (v_supervisor_id, 'María', 'García Test', true)
  ON CONFLICT (id) DO UPDATE SET nombre = EXCLUDED.nombre, apellido = EXCLUDED.apellido;

  -- ──────────────────────────────────────────────────────────────
  -- 3. Crear cuenta (hotel)
  -- ──────────────────────────────────────────────────────────────
  INSERT INTO clients.cuentas (id, nombre)
  VALUES (v_cuenta_id, 'Hotel Test Notificaciones')
  ON CONFLICT (id) DO UPDATE SET nombre = EXCLUDED.nombre;

  -- ──────────────────────────────────────────────────────────────
  -- 4. Asignar roles: piletero + supervisor a la cuenta
  -- ──────────────────────────────────────────────────────────────

  -- Asegurarse de que existe el role 'supervisor_pileteria'
  SELECT id INTO v_role_id FROM worker.roles WHERE codigo = 'supervisor_pileteria' LIMIT 1;
  IF v_role_id IS NULL THEN
    INSERT INTO worker.roles (nombre, codigo, activo) VALUES ('Supervisor Piletería', 'supervisor_pileteria', true)
    RETURNING id INTO v_role_id;
  END IF;

  -- Asignar cuenta al piletero y supervisor
  INSERT INTO worker.user_cuentas (user_id, cuenta_id)
  VALUES
    (v_piletero_id, v_cuenta_id),
    (v_supervisor_id, v_cuenta_id)
  ON CONFLICT DO NOTHING;

  -- Asignar rol de supervisor
  INSERT INTO worker.user_roles (user_id, role_id)
  VALUES (v_supervisor_id, v_role_id)
  ON CONFLICT DO NOTHING;

  -- ──────────────────────────────────────────────────────────────
  -- 5. Crear piscinas de prueba
  -- ──────────────────────────────────────────────────────────────
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, activo)
  VALUES
    (v_cuenta_id, 'Pileta Principal', true),
    (v_cuenta_id, 'Pileta Infantil', true),
    (v_cuenta_id, 'Jacuzzi', true),
    (v_cuenta_id, 'Pileta Olimpica', true);

  -- Obtener IDs (solo las 4 de test, por nombre)
  SELECT ARRAY_AGG(id ORDER BY nombre)
  INTO v_piscina_ids
  FROM pileteria.piscinas
  WHERE cuenta_id = v_cuenta_id AND activo = true
    AND nombre IN ('Pileta Principal', 'Pileta Infantil', 'Jacuzzi', 'Pileta Olimpica');

  RAISE NOTICE 'Piscinas creadas (4 esperadas): %', v_piscina_ids;

  -- ──────────────────────────────────────────────────────────────
  -- 6. TEST: Insertar ingreso ENTRADA
  -- ──────────────────────────────────────────────────────────────
  RAISE NOTICE '';
  RAISE NOTICE '=== TEST 1: INSERT ingreso ENTRADA ===';
  RAISE NOTICE 'Si pg_net está disponible, el trigger llamará a notify-ingreso Edge Function';

  INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, timestamp)
  VALUES (v_visita_id, v_piletero_id, v_cuenta_id, 'entrada', NOW() - INTERVAL '2 hours');

  SELECT COUNT(*) INTO v_ingreso_count FROM pileteria.ingresos WHERE visita_id = v_visita_id;
  RAISE NOTICE 'Ingresos insertados para visita: % (esperado: 1)', v_ingreso_count;

  -- Verificar que el trigger no bloqueó el INSERT
  IF v_ingreso_count = 1 THEN
    RAISE NOTICE '✓ INSERT de entrada exitoso (trigger no bloqueó)';
  ELSE
    RAISE WARNING '✗ INSERT de entrada falló';
  END IF;

  -- ──────────────────────────────────────────────────────────────
  -- 7. TEST: Insertar reportes (simular progreso de piletas)
  -- ──────────────────────────────────────────────────────────────
  RAISE NOTICE '';
  RAISE NOTICE '=== TEST 2: INSERT reportes de piletas ===';

  -- Reporte 1: Pileta buena
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, realizado_en)
  VALUES (v_piscina_ids[1], v_piletero_id, 'excelente', NOW() - INTERVAL '90 minutes');

  -- Reporte 2: Pileta regular
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, realizado_en)
  VALUES (v_piscina_ids[2], v_piletero_id, 'regular', NOW() - INTERVAL '60 minutes');

  -- Reporte 3: Pileta mala
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, realizado_en)
  VALUES (v_piscina_ids[3], v_piletero_id, 'malo', NOW() - INTERVAL '30 minutes');

  RAISE NOTICE '✓ 3 reportes insertados (excelente, regular, malo). Pileta 4 sin reporte.';

  -- ──────────────────────────────────────────────────────────────
  -- 8. TEST: Insertar ingreso SALIDA
  -- ──────────────────────────────────────────────────────────────
  RAISE NOTICE '';
  RAISE NOTICE '=== TEST 3: INSERT ingreso SALIDA ===';
  RAISE NOTICE 'El trigger debería incluir resumen de piletas en la notificación';

  INSERT INTO pileteria.ingresos (visita_id, piletero_id, cuenta_id, tipo, timestamp)
  VALUES (v_visita_id, v_piletero_id, v_cuenta_id, 'salida', NOW());

  SELECT COUNT(*) INTO v_ingreso_count FROM pileteria.ingresos WHERE visita_id = v_visita_id;
  RAISE NOTICE 'Ingresos para visita: % (esperado: 2 — entrada + salida)', v_ingreso_count;

  IF v_ingreso_count = 2 THEN
    RAISE NOTICE '✓ INSERT de salida exitoso';
  ELSE
    RAISE WARNING '✗ INSERT de salida inesperado';
  END IF;

  -- ──────────────────────────────────────────────────────────────
  -- 9. Verificar que se crearon notificaciones (si la Edge Function respondió)
  -- ──────────────────────────────────────────────────────────────
  RAISE NOTICE '';
  RAISE NOTICE '=== VERIFICACIÓN ===';

  -- pg_net es async, esperar un poco no sirve en PL/pgSQL.
  -- Las notificaciones se crean via Edge Function, así que hay delay.
  SELECT COUNT(*) INTO v_notif_count
  FROM notifications.notifications
  WHERE recipient_id = v_supervisor_id
    AND category = 'visitas'
    AND source_ref LIKE 'visita:' || v_visita_id::text || '%';

  RAISE NOTICE 'Notificaciones para supervisor (puede ser 0 si Edge Function no respondió aún): %', v_notif_count;
  RAISE NOTICE '';
  RAISE NOTICE 'Para verificar manualmente después de unos segundos:';
  RAISE NOTICE '  SELECT id, title, body, source_ref, status, created_at';
  RAISE NOTICE '  FROM notifications.notifications';
  RAISE NOTICE '  WHERE recipient_id = ''%'' AND category = ''visitas'';', v_supervisor_id;
  RAISE NOTICE '';
  RAISE NOTICE 'Para ver los logs de pg_net:';
  RAISE NOTICE '  SELECT * FROM net._http_response ORDER BY created DESC LIMIT 5;';

END $$;

COMMIT;

-- ============================================================================
-- CLEANUP (ejecutar manualmente cuando termines de testear)
-- ============================================================================
-- BEGIN;
-- DELETE FROM notifications.notifications WHERE source_ref LIKE 'visita:aaaaaaaa-bbbb-cccc-dddd-400000000001%';
-- DELETE FROM pileteria.reportes WHERE piletero_id = 'aaaaaaaa-bbbb-cccc-dddd-100000000001';
-- DELETE FROM pileteria.ingresos WHERE visita_id = 'aaaaaaaa-bbbb-cccc-dddd-400000000001';
-- DELETE FROM pileteria.piscinas WHERE cuenta_id = 'aaaaaaaa-bbbb-cccc-dddd-300000000001';
-- DELETE FROM worker.user_roles WHERE user_id = 'aaaaaaaa-bbbb-cccc-dddd-200000000001';
-- DELETE FROM worker.user_cuentas WHERE user_id IN ('aaaaaaaa-bbbb-cccc-dddd-100000000001', 'aaaaaaaa-bbbb-cccc-dddd-200000000001');
-- DELETE FROM clients.cuentas WHERE id = 'aaaaaaaa-bbbb-cccc-dddd-300000000001';
-- DELETE FROM worker.profiles WHERE id IN ('aaaaaaaa-bbbb-cccc-dddd-100000000001', 'aaaaaaaa-bbbb-cccc-dddd-200000000001');
-- DELETE FROM auth.users WHERE id IN ('aaaaaaaa-bbbb-cccc-dddd-100000000001', 'aaaaaaaa-bbbb-cccc-dddd-200000000001');
-- COMMIT;
