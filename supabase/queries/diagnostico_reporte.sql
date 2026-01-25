-- ============================================================================
-- SQL de diagnóstico para reportes de piletería
-- Ejecutar en Supabase Dashboard → SQL Editor
-- ============================================================================

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 1. VER REPORTE COMPLETO POR ID                                            ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

-- Cambiar el ID según el reporte que quieras ver
WITH reporte_id AS (SELECT 1::BIGINT AS id) -- ← CAMBIAR AQUÍ

SELECT 
    r.id,
    r.piscina_id,
    p.nombre AS piscina_nombre,
    c.nombre AS cliente_nombre,
    r.estado::TEXT AS estado,
    r.observaciones,
    r.realizado_en,
    r.created_at,
    r.client_local_id,
    COALESCE(w.nombre || ' ' || COALESCE(w.apellido, ''), 'N/A') AS piletero
FROM pileteria.reportes r
JOIN pileteria.piscinas p ON r.piscina_id = p.id
JOIN clients.cuentas c ON p.cuenta_id = c.id
LEFT JOIN worker.profiles w ON r.piletero_id = w.id
WHERE r.id = (SELECT id FROM reporte_id);

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 2. MEDICIONES DEL REPORTE                                                 ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

WITH reporte_id AS (SELECT 1::BIGINT AS id) -- ← CAMBIAR AQUÍ

SELECT 
    rm.id,
    rm.reporte_id,
    mt.codigo AS medicion_codigo,
    mt.nombre AS medicion_nombre,
    mt.unidad,
    rm.valor_decimal,
    rm.valor_entero,
    rm.valor_enum,
    rm.estado
FROM pileteria.reporte_mediciones rm
JOIN pileteria.medicion_tipos mt ON rm.medicion_tipo_id = mt.id
WHERE rm.reporte_id = (SELECT id FROM reporte_id)
ORDER BY mt.orden;

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 3. TAREAS DEL REPORTE                                                     ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

WITH reporte_id AS (SELECT 1::BIGINT AS id) -- ← CAMBIAR AQUÍ

SELECT 
    rt.reporte_id,
    rt.tarea_id,
    t.id AS tarea_id_full,
    t.nombre AS tarea_nombre,
    t.descripcion,
    rt.observacion
FROM pileteria.reporte_tareas rt
JOIN pileteria.tareas t ON rt.tarea_id = t.id
WHERE rt.reporte_id = (SELECT id FROM reporte_id)
ORDER BY t.nombre;

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 4. PRODUCTOS/ITEMS DEL REPORTE                                            ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

WITH reporte_id AS (SELECT 1::BIGINT AS id) -- ← CAMBIAR AQUÍ

SELECT 
    ri.reporte_id,
    ri.item_id,
    i.codigo AS item_codigo,
    i.nombre AS item_nombre,
    m.nombre AS marca_nombre,
    u.abreviatura AS unidad,
    ri.cantidad_usada,
    ri.nombre_snapshot,
    ri.marca_snapshot
FROM pileteria.reporte_items ri
JOIN stock.items i ON ri.item_id = i.id
LEFT JOIN stock.marcas m ON i.marca_id = m.id
LEFT JOIN stock.unidades_medida u ON i.unidad_medida_id = u.id
WHERE ri.reporte_id = (SELECT id FROM reporte_id)
ORDER BY i.nombre;

-- ╔════════════════════════::BIGINT══════════════════════════════════════════════════╗
-- ║ 5. IMÁGENES DEL REPORTE                                                   ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

WITH reporte_id AS (SELECT 1 AS id) -- ← CAMBIAR AQUÍ

SELECT 
    img.id,
    img.reporte_id,
    img.url,
    img.created_at
FROM pileteria.reporte_imagenes img
WHERE img.reporte_id = (SELECT id FROM reporte_id)
ORDER BY img.created_at;

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 6. BUSCAR REPORTE POR client_local_id (para debug de queue)               ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

-- Cambiar el client_local_id según lo que aparece en los logs
SELECT 
    r.id,
    r.client_local_id,
    r.piscina_id,
    p.nombre AS piscina_nombre,
    c.nombre AS cliente_nombre,
    r.estado::TEXT,
    r.realizado_en,
    r.created_at,
    (SELECT COUNT(*) FROM pileteria.reporte_mediciones WHERE reporte_id = r.id) AS mediciones_count,
    (SELECT COUNT(*) FROM pileteria.reporte_tareas WHERE reporte_id = r.id) AS tareas_count,
    (SELECT COUNT(*) FROM pileteria.reporte_items WHERE reporte_id = r.id) AS items_count,
    (SELECT COUNT(*) FROM pileteria.reporte_imagenes WHERE reporte_id = r.id) AS imagenes_count
FROM pileteria.reportes r
JOIN pileteria.piscinas p ON r.piscina_id = p.id
JOIN clients.cuentas c ON p.cuenta_id = c.id
WHERE r.client_local_id = '201_20260119' -- ← CAMBIAR AQUÍ
ORDER BY r.created_at DESC;

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 7. VER REPORTES RECIENTES (últimos 10)                                    ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

SELECT 
    r.id,
    r.client_local_id,
    p.nombre AS piscina_nombre,
    c.nombre AS cliente_nombre,
    r.estado::TEXT,
    r.realizado_en,
    r.created_at,
    (SELECT COUNT(*) FROM pileteria.reporte_mediciones WHERE reporte_id = r.id) AS mediciones,
    (SELECT COUNT(*) FROM pileteria.reporte_tareas WHERE reporte_id = r.id) AS tareas,
    (SELECT COUNT(*) FROM pileteria.reporte_items WHERE reporte_id = r.id) AS items,
    (SELECT COUNT(*) FROM pileteria.reporte_imagenes WHERE reporte_id = r.id) AS imagenes
FROM pileteria.reportes r
JOIN pileteria.piscinas p ON r.piscina_id = p.id
JOIN clients.cuentas c ON p.cuenta_id = c.id
ORDER BY r.created_at DESC
LIMIT 10;

-- ╔══════════════════════════════════════════════════════════════════════════╗
-- ║ 8. DIAGNÓSTICO COMPLETO DE UN REPORTE (TODO EN UNA QUERY)                 ║
-- ╚══════════════════════════════════════════════════════════════════════════╝

-- Automáticamente selecciona el último reporte creado
WITH reporte_id AS (
    SELECT r.id 
    FROM pileteria.reportes r 
    ORDER BY r.created_at DESC 
    LIMIT 1
)

SELECT jsonb_build_object(
    'reporte', (
        SELECT jsonb_build_object(
            'id', r.id,
            'client_local_id', r.client_local_id,
            'piscina_id', r.piscina_id,
            'piscina_nombre', p.nombre::TEXT,
            'cliente_nombre', c.nombre,
            'estado', r.estado::TEXT,
            'observaciones', r.observaciones,
            'realizado_en', r.realizado_en,
            'created_at', r.created_at
        )
        FROM pileteria.reportes r
        JOIN pileteria.piscinas p ON r.piscina_id = p.id
        JOIN clients.cuentas c ON p.cuenta_id = c.id
        WHERE r.id = (SELECT id FROM reporte_id)
    ),
    'mediciones', (
        SELECT jsonb_agg(jsonb_build_object(
            'tipo', mt.nombre,
            'codigo', mt.codigo,
            'unidad', mt.unidad,
            'valor_decimal', rm.valor_decimal,
            'valor_entero', rm.valor_entero,
            'valor_enum', rm.valor_enum,
            'estado', rm.estado
        ) ORDER BY mt.orden)
        FROM pileteria.reporte_mediciones rm
        JOIN pileteria.medicion_tipos mt ON rm.medicion_tipo_id = mt.id
        WHERE rm.reporte_id = (SELECT id FROM reporte_id)
    ),
    'tareas', (
        SELECT jsonb_agg(jsonb_build_object(
            'id', t.id,
            'nombre', t.nombre,
            'descripcion', t.descripcion,
            'observacion', rt.observacion
        ) ORDER BY t.nombre)
        FROM pileteria.reporte_tareas rt
        JOIN pileteria.tareas t ON rt.tarea_id = t.id
        WHERE rt.reporte_id = (SELECT id FROM reporte_id)
    ),
    'items', (
        SELECT jsonb_agg(jsonb_build_object(
            'nombre', i.nombre,
            'codigo', i.codigo,
            'marca', m.nombre,
            'unidad', u.abreviatura,
            'cantidad_usada', ri.cantidad_usada,
            'nombre_snapshot', ri.nombre_snapshot,
            'marca_snapshot', ri.marca_snapshot
        ) ORDER BY i.nombre)
        FROM pileteria.reporte_items ri
        JOIN stock.items i ON ri.item_id = i.id
        LEFT JOIN stock.marcas m ON i.marca_id = m.id
        LEFT JOIN stock.unidades_medida u ON i.unidad_medida_id = u.id
        WHERE ri.reporte_id = (SELECT id FROM reporte_id)
    ),
    'imagenes', (
        SELECT jsonb_agg(jsonb_build_object(
            'url', img.url,
            'created_at', img.created_at
        ) ORDER BY img.created_at)
        FROM pileteria.reporte_imagenes img
        WHERE img.reporte_id = (SELECT id FROM reporte_id)
    )
) AS diagnostico_completo;
