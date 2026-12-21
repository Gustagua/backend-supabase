-- ============================================
-- Seed: Datos de prueba para testing de mediciones
-- Fecha: 2026-01-21
-- ============================================
-- Este seed crea:
-- - 2 cuentas (hoteles) de prueba
-- - 7 piscinas con diferentes configuraciones
-- - Productos y marcas adicionales
-- - Tareas de limpieza con asignaciones variadas
-- - Propiedades para testear mediciones
-- ============================================

-- Habilitar unaccent para comparaciones robustas (evita problemas de encoding)
CREATE EXTENSION IF NOT EXISTS unaccent;

-- ===========================================
-- TAREAS ADICIONALES
-- ===========================================
INSERT INTO pileteria.tareas (nombre, descripcion, orden, requiere_foto, activo) VALUES
  ('Limpiar guarda', 'Limpiar línea de guarda con cepillo y producto', 10, false, true),
  ('Limpiar canaleta', 'Limpiar canaleta de desborde', 11, false, true),
  ('Recirculado de filtros', 'Verificar y ajustar sistema de recirculación', 12, true, true),
  ('Control nivel de agua', 'Verificar nivel de agua y rellenar si necesario', 13, false, true),
  ('Aspirado manual', 'Aspirar zonas problemáticas manualmente', 14, true, true)
ON CONFLICT DO NOTHING;

-- ===========================================
-- MARCAS ADICIONALES
-- ===========================================
INSERT INTO stock.marcas (nombre, descripcion, activo) VALUES
  ('Nataclor', 'Marca argentina de productos para piscinas', true),
  ('Hidroquim', 'Productos químicos para tratamiento de agua', true),
  ('AquaPool', 'Línea premium de tratamiento de agua', true)
ON CONFLICT DO NOTHING;

-- ===========================================
-- PRODUCTOS ADICIONALES
-- ===========================================
-- Obtener IDs de categorías y marcas
DO $$
DECLARE
  v_cat_quimicos INT;
  v_cat_equip INT;
  v_marca_nataclor INT;
  v_marca_hidroquim INT;
  v_marca_aquapool INT;
  v_unidad_kg INT;
  v_unidad_l INT;
  v_unidad_u INT;
BEGIN
  SELECT id INTO v_cat_quimicos FROM stock.categorias WHERE unaccent(nombre) = unaccent('Quimicos') LIMIT 1;
  SELECT id INTO v_cat_equip FROM stock.categorias WHERE unaccent(nombre) = unaccent('Equipamiento') LIMIT 1;
  SELECT id INTO v_marca_nataclor FROM stock.marcas WHERE nombre = 'Nataclor' LIMIT 1;
  SELECT id INTO v_marca_hidroquim FROM stock.marcas WHERE nombre = 'Hidroquim' LIMIT 1;
  SELECT id INTO v_marca_aquapool FROM stock.marcas WHERE nombre = 'AquaPool' LIMIT 1;
  SELECT id INTO v_unidad_kg FROM stock.unidades_medida WHERE abreviatura = 'kg' LIMIT 1;
  SELECT id INTO v_unidad_l FROM stock.unidades_medida WHERE abreviatura = 'L' LIMIT 1;
  SELECT id INTO v_unidad_u FROM stock.unidades_medida WHERE abreviatura = 'u' LIMIT 1;

  -- Productos químicos adicionales
  INSERT INTO stock.items (categoria_id, marca_id, unidad_medida_id, nombre, descripcion, concentracion, activo)
  VALUES
    (v_cat_quimicos, v_marca_nataclor, v_unidad_kg, 'Cloro Shock', 'Cloro de acción rápida para tratamiento shock', 65, true),
    (v_cat_quimicos, v_marca_hidroquim, v_unidad_l, 'Alguicida Premium', 'Antialgas de alta concentración', NULL, true),
    (v_cat_quimicos, v_marca_aquapool, v_unidad_kg, 'Estabilizador', 'Ácido cianúrico para estabilizar cloro', NULL, true),
    (v_cat_quimicos, v_marca_nataclor, v_unidad_l, 'Clarificador', 'Clarificador de agua líquido', NULL, true),
    (v_cat_quimicos, v_marca_hidroquim, v_unidad_kg, 'Desincrustante', 'Limpiador de depósitos calcáreos', NULL, true),
    (v_cat_equip, v_marca_aquapool, v_unidad_u, 'Kit análisis agua', 'Kit de testeo pH y cloro', NULL, true)
  ON CONFLICT DO NOTHING;
END $$;

-- ===========================================
-- CUENTAS (HOTELES) DE PRUEBA
-- ===========================================
INSERT INTO clients.cuentas (id, tipo, nombre, razon_social, direccion, telefono, email, servicios_contratados, activo) VALUES
  ('11111111-1111-1111-1111-111111111111', 'empresa', 'Hotel Paradise Resort', 'Paradise Resort S.A.', 'Av. Costanera 1234, Mar del Plata', '+54 223 456-7890', 'admin@paradiseresort.com', ARRAY['pileteria', 'stock'], true),
  ('22222222-2222-2222-2222-222222222222', 'empresa', 'Club Deportivo Norte', 'Club Deportivo Norte Asoc. Civil', 'Calle 45 #890, Pilar', '+54 230 432-1098', 'piscinas@clubnorte.com', ARRAY['pileteria'], true)
ON CONFLICT (id) DO UPDATE SET
  nombre = EXCLUDED.nombre,
  activo = true;

-- ===========================================
-- PISCINAS DE HOTEL PARADISE (4 piscinas)
-- ===========================================
-- Obtener IDs de propiedades
DO $$
DECLARE
  v_cuenta_paradise UUID := '11111111-1111-1111-1111-111111111111';
  v_cuenta_club UUID := '22222222-2222-2222-2222-222222222222';
  v_prop_pileta INT;
  v_prop_salina INT;
  v_prop_climatizada INT;
  v_prop_exterior INT;
  v_prop_cubierta INT;
  v_piscina_id INT;
  v_tarea_barrefondo INT;
  v_tarea_skimmers INT;
  v_tarea_bomba INT;
  v_tarea_filtro INT;
  v_tarea_cepillado INT;
  v_tarea_clorador INT;
  v_tarea_rebosadero INT;
  v_tarea_guarda INT;
  v_tarea_canaleta INT;
  v_tarea_recirculado INT;
  v_tarea_nivel INT;
  v_tarea_aspirado INT;
BEGIN
  -- Obtener IDs de propiedades
  SELECT id INTO v_prop_pileta FROM pileteria.propiedades WHERE codigo = 'pileta' LIMIT 1;
  SELECT id INTO v_prop_salina FROM pileteria.propiedades WHERE codigo = 'cloracion_salina' LIMIT 1;
  SELECT id INTO v_prop_climatizada FROM pileteria.propiedades WHERE codigo = 'climatizada' LIMIT 1;
  SELECT id INTO v_prop_exterior FROM pileteria.propiedades WHERE codigo = 'exterior' LIMIT 1;
  SELECT id INTO v_prop_cubierta FROM pileteria.propiedades WHERE codigo = 'cubierta' LIMIT 1;
  
  -- Si no existe propiedad exterior o cubierta, crearlas
  IF v_prop_exterior IS NULL THEN
    INSERT INTO pileteria.propiedades (codigo, nombre, descripcion, activo)
    VALUES ('exterior', 'Exterior', 'Piscina al aire libre', true)
    RETURNING id INTO v_prop_exterior;
  END IF;
  
  IF v_prop_cubierta IS NULL THEN
    INSERT INTO pileteria.propiedades (codigo, nombre, descripcion, activo)
    VALUES ('cubierta', 'Cubierta', 'Piscina techada/interior', true)
    RETURNING id INTO v_prop_cubierta;
  END IF;

  -- Obtener IDs de tareas
  SELECT id INTO v_tarea_barrefondo FROM pileteria.tareas WHERE nombre ILIKE '%barrefondo%' LIMIT 1;
  SELECT id INTO v_tarea_skimmers FROM pileteria.tareas WHERE nombre ILIKE '%skimmer%' LIMIT 1;
  SELECT id INTO v_tarea_bomba FROM pileteria.tareas WHERE nombre ILIKE '%bomba%' LIMIT 1;
  SELECT id INTO v_tarea_filtro FROM pileteria.tareas WHERE nombre ILIKE '%filtro%' AND nombre NOT ILIKE '%recirculado%' LIMIT 1;
  SELECT id INTO v_tarea_cepillado FROM pileteria.tareas WHERE nombre ILIKE '%cepillado%' OR nombre ILIKE '%paredes%' LIMIT 1;
  SELECT id INTO v_tarea_clorador FROM pileteria.tareas WHERE nombre ILIKE '%clorador%' LIMIT 1;
  SELECT id INTO v_tarea_rebosadero FROM pileteria.tareas WHERE nombre ILIKE '%rebosadero%' LIMIT 1;
  SELECT id INTO v_tarea_guarda FROM pileteria.tareas WHERE nombre ILIKE '%guarda%' LIMIT 1;
  SELECT id INTO v_tarea_canaleta FROM pileteria.tareas WHERE nombre ILIKE '%canaleta%' LIMIT 1;
  SELECT id INTO v_tarea_recirculado FROM pileteria.tareas WHERE nombre ILIKE '%recirculado%' LIMIT 1;
  SELECT id INTO v_tarea_nivel FROM pileteria.tareas WHERE nombre ILIKE '%nivel%' LIMIT 1;
  SELECT id INTO v_tarea_aspirado FROM pileteria.tareas WHERE nombre ILIKE '%aspirado%' LIMIT 1;

  -- =============================================
  -- HOTEL PARADISE: 4 PISCINAS
  -- =============================================

  -- PISCINA 1: Principal exterior con cloración salina + pileta
  -- Tendrá mediciones: pH, cloro, estado_piscina (de pileta) + sal_ppm, produccion_cloro (de salina)
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_paradise, 'Piscina Principal', 200000, 150, 'Piscina principal con clorador salino', 'Área recreativa central', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_salina, v_piscina_id),
    (v_prop_exterior, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  -- Tareas para piscina principal
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, 
    CASE WHEN t.nombre IN ('Barrefondo', 'Limpieza de skimmers') THEN true ELSE false END
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Limpieza de filtro', 'Cepillado de paredes', 'Revisión de clorador', 'Limpiar guarda', 'Control nivel de agua')
  ON CONFLICT DO NOTHING;

  -- PISCINA 2: Climatizada interior solo con "pileta"
  -- Tendrá mediciones: pH, cloro, estado_piscina (de pileta) + temperatura (de climatizada)
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_paradise, 'Piscina Climatizada Spa', 50000, 40, 'Piscina interior climatizada', 'Zona Spa - Nivel -1', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_climatizada, v_piscina_id),
    (v_prop_cubierta, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  -- Tareas para piscina climatizada
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, false
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Cepillado de paredes', 'Recirculado de filtros')
  ON CONFLICT DO NOTHING;

  -- PISCINA 3: Infantil con solo propiedad "pileta"
  -- Tendrá mediciones: pH, cloro, estado_piscina (solo base)
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_paradise, 'Pileta Infantil', 15000, 20, 'Piscina para niños, poca profundidad', 'Junto a piscina principal', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_exterior, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  -- Tareas para piscina infantil (pocas)
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, true
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Control nivel de agua')
  ON CONFLICT DO NOTHING;

  -- PISCINA 4: Pileta SIN propiedad "pileta" (para testing - no debería tener mediciones base)
  -- Esta es una pileta de ornato/decorativa sin tratamiento químico
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_paradise, 'Espejo de agua lobby', 5000, 10, 'Espejo de agua decorativo - sin tratamiento', 'Lobby principal', true)
  RETURNING id INTO v_piscina_id;
  
  -- Solo propiedad exterior, NO tiene "pileta" - no debería mostrar mediciones de pH/cloro
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES (v_prop_exterior, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  -- Solo limpieza visual
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, false
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Control nivel de agua', 'Aspirado manual')
  ON CONFLICT DO NOTHING;

  -- =============================================
  -- CLUB DEPORTIVO: 3 PISCINAS
  -- =============================================

  -- PISCINA 5: Semi-olímpica exterior con "pileta" y cloración
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_club, 'Piscina Semi-olímpica', 625000, 312, 'Piscina 25x12.5m para natación', 'Complejo deportivo - Sector norte', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_exterior, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  -- Muchas tareas para piscina grande
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, 
    CASE WHEN t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba') THEN true ELSE false END
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Limpieza de filtro', 'Cepillado de paredes', 'Limpieza de rebosadero', 'Limpiar guarda', 'Limpiar canaleta', 'Recirculado de filtros', 'Control nivel de agua')
  ON CONFLICT DO NOTHING;

  -- PISCINA 6: Recreativa clorada con "pileta"
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_club, 'Pileta Recreativa', 80000, 60, 'Piscina recreativa para socios', 'Complejo deportivo - Sector sur', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_exterior, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, false
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Cepillado de paredes', 'Limpiar guarda', 'Aspirado manual')
  ON CONFLICT DO NOTHING;

  -- PISCINA 7: Natatorio cubierto climatizado con pileta y climatizada
  INSERT INTO pileteria.piscinas (cuenta_id, nombre, litros, superficie_m2, descripcion, ubicacion, activo)
  VALUES (v_cuenta_club, 'Natatorio Cubierto', 375000, 250, 'Piscina de 25m cubierta y climatizada', 'Edificio natatorio', true)
  RETURNING id INTO v_piscina_id;
  
  INSERT INTO pileteria.propiedades_piscina (propiedad_id, piscina_id)
  VALUES 
    (v_prop_pileta, v_piscina_id),
    (v_prop_climatizada, v_piscina_id),
    (v_prop_cubierta, v_piscina_id)
  ON CONFLICT DO NOTHING;
  
  INSERT INTO pileteria.tareas_piscina (tarea_id, piscina_id, obligatorio)
  SELECT t.id, v_piscina_id, 
    CASE WHEN t.nombre IN ('Revisión de bomba', 'Recirculado de filtros') THEN true ELSE false END
  FROM pileteria.tareas t 
  WHERE t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Limpieza de filtro', 'Cepillado de paredes', 'Limpiar canaleta', 'Recirculado de filtros')
  ON CONFLICT DO NOTHING;

  RAISE NOTICE 'Seed de piscinas y configuraciones creado exitosamente';
END $$;

-- ===========================================
-- ASIGNAR USUARIO DEBUG A AMBAS CUENTAS
-- ===========================================
DO $$
DECLARE
  v_debug_user_id UUID;
BEGIN
  -- Buscar el usuario debug
  SELECT id INTO v_debug_user_id 
  FROM auth.users 
  WHERE email = 'debug@debug.com'
  LIMIT 1;

  IF v_debug_user_id IS NOT NULL THEN
    -- Asignar a Hotel Paradise
    INSERT INTO worker.user_cuentas (user_id, cuenta_id, es_principal)
    VALUES (v_debug_user_id, '11111111-1111-1111-1111-111111111111', true)
    ON CONFLICT DO NOTHING;
    
    -- Asignar a Club Deportivo
    INSERT INTO worker.user_cuentas (user_id, cuenta_id, es_principal)
    VALUES (v_debug_user_id, '22222222-2222-2222-2222-222222222222', false)
    ON CONFLICT DO NOTHING;
    
    RAISE NOTICE 'Usuario debug asignado a ambas cuentas de prueba';
  ELSE
    RAISE NOTICE 'Usuario debug no encontrado. Ejecutar debug_user.sql primero.';
  END IF;
END $$;

-- ===========================================
-- CONFIGURACIÓN DE FRECUENCIA DE TAREAS Y ALERTAS
-- ===========================================
-- Una tarea por tipo de frecuencia (docs-organizacion: docs/backend/tarea-alert-config.md):
-- diaria, cada_x_dias, semanal, cada_x_semanas, mensual y cada_x_meses. `bisemanal` está deprecado (se usa
-- cada_x_semanas con intervalo 2). Cada UPDATE de tareas_piscina se propaga por trigger a
-- notifications.task_notification_config, que es lo que lee check-overdue-tasks.
-- Las `ultima_ejecucion` dejan varias tareas atrasadas a propósito, para probar el worker en local.
DO $$
DECLARE
  v_piscina_id BIGINT;
  v_alerta_rapida BIGINT;
  v_alerta_normal BIGINT;
  v_alerta_lenta BIGINT;
BEGIN
  SELECT p.id INTO v_piscina_id
  FROM pileteria.piscinas p
  JOIN clients.cuentas c ON p.cuenta_id = c.id
  WHERE c.nombre ILIKE '%Paradise%' AND p.nombre ILIKE '%Principal%'
  LIMIT 1;

  IF v_piscina_id IS NOT NULL THEN
    -- Barrefondo y skimmers: todos los días (hechas ayer => atrasadas 1 día).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'diaria', intervalo = 1, prioridad = 1, activo = true,
        ultima_ejecucion = now() - interval '1 day'
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre IN ('Barrefondo', 'Limpieza de skimmers');

    -- Bomba: semanal, lunes y jueves (hecha hace 8 días => atrasada).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'semanal', dias_semana = ARRAY[1, 4], intervalo = 1, prioridad = 2, activo = true,
        ultima_ejecucion = now() - interval '8 days'
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre = 'Revisión de bomba';

    -- Filtro: cada 2 semanas, los martes (reemplaza al bisemanal; hecha hace 10 días => al día).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'cada_x_semanas', dias_semana = ARRAY[2], intervalo = 2, prioridad = 3, activo = true,
        ultima_ejecucion = now() - interval '10 days'
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre = 'Limpieza de filtro';

    -- Cepillado: cada 3 días (hecho hace 5 días => atrasado).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'cada_x_dias', intervalo = 3, prioridad = 2, activo = true,
        ultima_ejecucion = now() - interval '5 days'
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre = 'Cepillado de paredes';

    -- Clorador: mensual, el día 1 (nunca hecho => atrasado).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'mensual', dia_del_mes = 1, intervalo = 1, prioridad = 3, activo = true
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre = 'Revisión de clorador';

    -- Guarda: cada 2 meses, el día 15 (hecha hace 1 mes => al día).
    UPDATE pileteria.tareas_piscina tp
    SET tipo_frecuencia = 'cada_x_meses', dia_del_mes = 15, intervalo = 2, prioridad = 3, activo = true,
        ultima_ejecucion = now() - interval '1 month'
    FROM pileteria.tareas t
    WHERE tp.tarea_id = t.id AND tp.piscina_id = v_piscina_id AND t.nombre = 'Limpiar guarda';

    -- «Control nivel de agua» queda sin frecuencia (opcional): no genera alertas.

    -- Alertas: cada tarea con su preset (reglas de escalamiento con repetir_cada_horas por regla).
    SELECT id INTO v_alerta_rapida FROM notifications.alert_presets WHERE nombre = 'Escalamiento rápido';
    SELECT id INTO v_alerta_normal FROM notifications.alert_presets WHERE nombre = 'Escalamiento normal';
    SELECT id INTO v_alerta_lenta FROM notifications.alert_presets WHERE nombre = 'Escalamiento lento';

    UPDATE notifications.task_notification_config tnc
    SET alert_preset_id = ap.id, reglas = ap.reglas, enabled = true, updated_at = NOW()
    FROM pileteria.tareas_piscina tp
    JOIN pileteria.tareas t ON t.id = tp.tarea_id
    JOIN notifications.alert_presets ap ON ap.id = CASE
      WHEN t.nombre IN ('Barrefondo', 'Limpieza de skimmers') THEN v_alerta_rapida
      WHEN t.nombre IN ('Revisión de clorador', 'Limpiar guarda') THEN v_alerta_lenta
      ELSE v_alerta_normal
    END
    WHERE tnc.tarea_piscina_id = tp.id
      AND tp.piscina_id = v_piscina_id
      AND t.nombre IN ('Barrefondo', 'Limpieza de skimmers', 'Revisión de bomba', 'Limpieza de filtro',
                       'Cepillado de paredes', 'Revisión de clorador', 'Limpiar guarda');
  END IF;
END $$;

-- ===========================================
-- ACTUALIZAR VERSIONES DE CATÁLOGOS
-- ===========================================
UPDATE pileteria.catalog_versions SET version = version + 1 WHERE catalog IN ('piscinas', 'propiedades', 'tareas', 'tareas_piscina');

-- ===========================================
-- VERIFICACIÓN FINAL
-- ===========================================
DO $$
DECLARE
  v_count_cuentas INT;
  v_count_piscinas INT;
  v_count_tareas INT;
  v_count_productos INT;
  v_count_medicion_tipos INT;
BEGIN
  SELECT COUNT(*) INTO v_count_cuentas FROM clients.cuentas WHERE id IN ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
  SELECT COUNT(*) INTO v_count_piscinas FROM pileteria.piscinas WHERE cuenta_id IN ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
  SELECT COUNT(*) INTO v_count_tareas FROM pileteria.tareas;
  SELECT COUNT(*) INTO v_count_productos FROM stock.items WHERE activo = true;
  SELECT COUNT(*) INTO v_count_medicion_tipos FROM pileteria.medicion_tipos;
  
  RAISE NOTICE '';
  RAISE NOTICE '================================================';
  RAISE NOTICE 'SEED COMPLETADO - RESUMEN:';
  RAISE NOTICE '================================================';
  RAISE NOTICE 'Cuentas de prueba: %', v_count_cuentas;
  RAISE NOTICE 'Piscinas creadas: %', v_count_piscinas;
  RAISE NOTICE 'Tareas disponibles: %', v_count_tareas;
  RAISE NOTICE 'Productos activos: %', v_count_productos;
  RAISE NOTICE 'Tipos de medición: %', v_count_medicion_tipos;
  RAISE NOTICE '================================================';
  RAISE NOTICE '';
  RAISE NOTICE 'CONFIGURACIÓN DE PISCINAS PARA TEST:';
  RAISE NOTICE '- Piscina Principal: pileta + salina + exterior (pH, cloro, estado, sal, producción)';
  RAISE NOTICE '- Piscina Climatizada: pileta + climatizada + cubierta (pH, cloro, estado, temperatura)';
  RAISE NOTICE '- Pileta Infantil: pileta + exterior (pH, cloro, estado)';
  RAISE NOTICE '- Espejo de agua: exterior SIN pileta (sin mediciones químicas)';
  RAISE NOTICE '- Semi-olímpica: pileta + exterior (pH, cloro, estado)';
  RAISE NOTICE '- Recreativa: pileta + exterior (pH, cloro, estado)';
  RAISE NOTICE '- Natatorio: pileta + climatizada + cubierta (pH, cloro, estado, temperatura)';
  RAISE NOTICE '================================================';
END $$;

-- ===========================================
-- ASIGNAR CUENTAS AL USUARIO DEBUG
-- ===========================================
DO $$
DECLARE
  debug_user_id UUID;
BEGIN
  -- Buscar el usuario debug
  SELECT id INTO debug_user_id 
  FROM auth.users 
  WHERE email = 'debug@debug.com'
  LIMIT 1;

  IF debug_user_id IS NULL THEN
    RAISE NOTICE 'Usuario debug@debug.com no encontrado. Las cuentas no se asignarán automáticamente.';
    RETURN;
  END IF;

  -- Asignar cuentas de prueba al piletero
  INSERT INTO worker.user_cuentas (user_id, cuenta_id, es_principal)
  VALUES 
    (debug_user_id, '11111111-1111-1111-1111-111111111111', true),  -- Hotel Paradise
    (debug_user_id, '22222222-2222-2222-2222-222222222222', false)  -- Club Norte
  ON CONFLICT DO NOTHING;

  RAISE NOTICE 'Cuentas de prueba asignadas al usuario debug: Hotel Paradise (principal), Club Norte';
END $$;

-- ===========================================
-- REPORTES DE PRUEBA CON MEDICIONES
-- ===========================================
DO $$
DECLARE
  v_debug_user_id UUID;
  v_piscina_principal INT;
  v_piscina_climatizada INT;
  v_piscina_infantil INT;
  v_piscina_semiolimpica INT;
  v_piscina_recreativa INT;
  v_piscina_natatorio INT;
  v_reporte_id INT;
BEGIN
  -- Obtener usuario debug
  SELECT id INTO v_debug_user_id FROM auth.users WHERE email = 'debug@debug.com' LIMIT 1;
  
  IF v_debug_user_id IS NULL THEN
    RAISE NOTICE 'Usuario debug no encontrado, no se crearán reportes de prueba';
    RETURN;
  END IF;
  
  -- Obtener IDs de piscinas
  SELECT p.id INTO v_piscina_principal FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Paradise%' AND p.nombre ILIKE '%Principal%' LIMIT 1;
  
  SELECT p.id INTO v_piscina_climatizada FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Paradise%' AND p.nombre ILIKE '%Climatizada%' LIMIT 1;
  
  SELECT p.id INTO v_piscina_infantil FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Paradise%' AND p.nombre ILIKE '%Infantil%' LIMIT 1;
  
  SELECT p.id INTO v_piscina_semiolimpica FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Club%' AND p.nombre ILIKE '%Semi%' LIMIT 1;
  
  SELECT p.id INTO v_piscina_recreativa FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Club%' AND p.nombre ILIKE '%Recreativa%' LIMIT 1;
  
  SELECT p.id INTO v_piscina_natatorio FROM pileteria.piscinas p 
    JOIN clients.cuentas c ON p.cuenta_id = c.id 
    WHERE c.nombre ILIKE '%Club%' AND p.nombre ILIKE '%Natatorio%' LIMIT 1;

  -- ========== CREAR REPORTES Y SUS MEDICIONES ==========
  -- Las mediciones ahora van en reporte_mediciones, no en campos de reportes
  -- El estado es ahora estado_piscina: muy_malo, malo, regular, bueno, excelente
  
  -- Reporte 1: Piscina Principal - valores ideales (salina)
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_principal, v_debug_user_id, 'excelente', 'Piscina en excelente estado. Agua cristalina.', NOW() - INTERVAL '2 hours')
  RETURNING id INTO v_reporte_id;
  -- Mediciones: pH=7.4, cloro=2.0, sal=3200, producción=85%
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.4); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 2.0); -- cloro
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 3, 3200); -- sal
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_entero) VALUES (v_reporte_id, 4, 85); -- producción
  
  -- Reporte 2: Piscina Climatizada - pH ligeramente alto (warning)
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_climatizada, v_debug_user_id, 'bueno', 'Temperatura estable. Se ajustó pH.', NOW() - INTERVAL '3 hours')
  RETURNING id INTO v_reporte_id;
  -- Mediciones: pH=7.7, cloro=1.5, temperatura=28.5
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.7); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 1.5); -- cloro
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 5, 28.5); -- temperatura

  -- Reporte 3: Piscina Infantil - cloro bajo (warning)
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_infantil, v_debug_user_id, 'regular', 'Cloro por debajo del ideal. Se agregó producto.', NOW() - INTERVAL '1 day' - INTERVAL '4 hours')
  RETURNING id INTO v_reporte_id;
  -- Mediciones: pH=7.2, cloro=0.7
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.2); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 0.7); -- cloro
  
  -- Reporte 4: Semi-olímpica - valores ideales
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_semiolimpica, v_debug_user_id, 'excelente', 'Todo en orden.', NOW() - INTERVAL '1 day' - INTERVAL '5 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.3); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 2.5); -- cloro

  -- Reporte 5: Recreativa - pH crítico bajo
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_recreativa, v_debug_user_id, 'malo', 'pH muy bajo, se requiere intervención urgente.', NOW() - INTERVAL '2 days' - INTERVAL '3 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 6.5); -- pH crítico
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 1.8); -- cloro
  
  -- Reporte 6: Natatorio - valores ideales con temperatura
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_natatorio, v_debug_user_id, 'excelente', 'Piscina en condiciones óptimas para natación.', NOW() - INTERVAL '2 days' - INTERVAL '6 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.5); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 2.2); -- cloro
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 5, 27.0); -- temperatura

  -- Reporte 7: Piscina Principal - cloro alto (warning)
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_principal, v_debug_user_id, 'bueno', 'Cloro algo elevado, se redujo producción del clorador.', NOW() - INTERVAL '3 days' - INTERVAL '2 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.4); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 3.8); -- cloro alto
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 3, 3400); -- sal
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_entero) VALUES (v_reporte_id, 4, 90); -- producción
  
  -- Reporte 8: Climatizada - temperatura alta
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_climatizada, v_debug_user_id, 'bueno', 'Temperatura elevada por calor exterior. Se ajustó termostato.', NOW() - INTERVAL '3 days' - INTERVAL '4 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.3); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 1.8); -- cloro
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 5, 31.5); -- temp alta

  -- Reporte 9: Infantil - valores perfectos (revisado)
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en, revisor_id, revisado_en)
  VALUES (v_piscina_infantil, v_debug_user_id, 'excelente', 'Control rutinario sin novedades.', NOW() - INTERVAL '7 days', v_debug_user_id, NOW() - INTERVAL '6 days')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.4); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 2.0); -- cloro
  
  -- Reporte 10: Semi-olímpica - con sal para test
  INSERT INTO pileteria.reportes (piscina_id, piletero_id, estado, observaciones, realizado_en)
  VALUES (v_piscina_semiolimpica, v_debug_user_id, 'bueno', 'Nota: Sal agregada para test aunque no es salina.', NOW() - INTERVAL '7 days' - INTERVAL '5 hours')
  RETURNING id INTO v_reporte_id;
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 1, 7.2); -- pH
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 2, 1.5); -- cloro
  INSERT INTO pileteria.reporte_mediciones (reporte_id, medicion_tipo_id, valor_decimal) VALUES (v_reporte_id, 3, 2600); -- sal

  RAISE NOTICE 'Reportes de prueba creados exitosamente (10 reportes con mediciones en reporte_mediciones)';
END $$;
