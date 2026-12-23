-- =============================================================================
-- #100: aplicar un preset de tareas a una piscina (RPC pileteria.aplicar_preset)
-- =============================================================================
-- Decisión de Cristian (22/12/2026): «Sí, en piscinas de sus cuentas». El supervisor de piletería aplica presets a las
-- piscinas de sus cuentas; el admin, a cualquiera. Decisión del orquestador: va con una RPC que aplica el preset, sin
-- abrirle la escritura directa de `pileteria.tareas_piscina` (la RLS no cambia: solo el admin edita tareas sueltas).
--
-- Hace en una sola transacción lo que la web hacía en varios pedidos (dejar en la piscina las tareas del preset, con su
-- frecuencia y las reglas de alerta de cada `alert_preset_id`), así un corte en el medio ya no deja la piscina sin tareas.
--
-- Decisión del orquestador (PR #101, aplica la de Cristian del 21/12 sobre contar el atraso desde la última ejecución): la
-- tarea que ya estaba en la piscina y sigue en el preset conserva su última ejecución y, si estaban apagadas, sus alertas
-- apagadas. Obligatoria, frecuencia, prioridad y reglas de alerta salen del preset (sin preset de alertas, las reglas por
-- defecto). Las que no están en el preset se sacan y las nuevas se crean.
--
-- Devuelve cuántas tareas quedaron en la piscina. Errores: 42501 (sin permiso), PT404 `piscina_inexistente` y
-- `preset_inexistente`.
-- =============================================================================

CREATE OR REPLACE FUNCTION pileteria.aplicar_preset(
  p_preset_id  BIGINT,
  p_piscina_id BIGINT
) RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tareas INTEGER;
BEGIN
  -- is_supervisor_pileteria() es TRUE también para el admin.
  IF NOT public.is_supervisor_pileteria() THEN
    RAISE EXCEPTION 'No tenés permiso para aplicar presets: se requiere rol admin o supervisor_pileteria.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- El supervisor solo en sus cuentas. Una piscina que no existe da el mismo rechazo (no se revela cuáles existen).
  IF NOT public.is_admin() AND NOT EXISTS (
    SELECT 1 FROM pileteria.piscinas p
    WHERE p.id = p_piscina_id AND p.cuenta_id IN (SELECT public.my_cuenta_ids())
  ) THEN
    RAISE EXCEPTION 'No tenés permiso para aplicar presets en esa piscina: no es de una cuenta asignada a tu usuario.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Candado de la piscina: dos aplicaciones a la vez se hacen una después de la otra (no se mezclan los presets).
  -- FOR NO KEY UPDATE no frena a quien inserta reportes de esa piscina.
  PERFORM 1 FROM pileteria.piscinas p WHERE p.id = p_piscina_id FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION USING ERRCODE = 'PT404', MESSAGE = 'piscina_inexistente',
      HINT = 'La piscina ya no existe. Actualizá la lista.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pileteria.task_presets tp WHERE tp.id = p_preset_id) THEN
    RAISE EXCEPTION USING ERRCODE = 'PT404', MESSAGE = 'preset_inexistente',
      HINT = 'El preset ya no existe. Actualizá la lista y elegí otro.';
  END IF;

  -- Se sacan las que no están en el preset (sus configuraciones de alertas se van con ellas, ON DELETE CASCADE).
  DELETE FROM pileteria.tareas_piscina tp
  WHERE tp.piscina_id = p_piscina_id
    AND NOT EXISTS (
      SELECT 1 FROM pileteria.task_preset_items i WHERE i.preset_id = p_preset_id AND i.tarea_id = tp.tarea_id
    );

  -- Las nuevas se crean y las que siguen se actualizan: `ultima_ejecucion` no se toca (ni el id de la fila, así que sus
  -- alertas siguen apagadas si lo estaban). Los disparadores llevan la frecuencia a la configuración de alertas.
  INSERT INTO pileteria.tareas_piscina (
    piscina_id, tarea_id, obligatorio, tipo_frecuencia, dias_semana, intervalo, dia_del_mes, prioridad
  )
  SELECT p_piscina_id, i.tarea_id, i.obligatorio, i.tipo_frecuencia, i.dias_semana, COALESCE(i.intervalo, 1),
         i.dia_del_mes, i.prioridad
  FROM pileteria.task_preset_items i
  WHERE i.preset_id = p_preset_id
  ORDER BY i.orden, i.id
  ON CONFLICT (tarea_id, piscina_id) DO UPDATE SET
    obligatorio     = EXCLUDED.obligatorio,
    tipo_frecuencia = EXCLUDED.tipo_frecuencia,
    dias_semana     = EXCLUDED.dias_semana,
    intervalo       = EXCLUDED.intervalo,
    dia_del_mes     = EXCLUDED.dia_del_mes,
    prioridad       = EXCLUDED.prioridad,
    activo          = true;
  GET DIAGNOSTICS v_tareas = ROW_COUNT;

  -- Toda tarea de la piscina queda con su configuración de alertas (una asignación vieja podía no tenerla).
  INSERT INTO notifications.task_notification_config (
    tarea_piscina_id, tipo_frecuencia, intervalo, dias_semana, dia_del_mes, ultima_ejecucion
  )
  SELECT tp.id, tp.tipo_frecuencia::TEXT, tp.intervalo, tp.dias_semana, tp.dia_del_mes, tp.ultima_ejecucion
  FROM pileteria.tareas_piscina tp
  WHERE tp.piscina_id = p_piscina_id
  ON CONFLICT (tarea_piscina_id) DO NOTHING;

  -- Reglas de alerta: las del preset de alertas de cada tarea y, si no tiene, las reglas por defecto. `enabled` no se toca.
  UPDATE notifications.task_notification_config c
     SET reglas = DEFAULT, alert_preset_id = NULL
    FROM pileteria.tareas_piscina tp
   WHERE tp.piscina_id = p_piscina_id
     AND c.tarea_piscina_id = tp.id;

  UPDATE notifications.task_notification_config c
     SET reglas = ap.reglas, alert_preset_id = ap.id
    FROM pileteria.tareas_piscina tp
    JOIN pileteria.task_preset_items i ON i.tarea_id = tp.tarea_id AND i.preset_id = p_preset_id
    JOIN notifications.alert_presets ap ON ap.id = i.alert_preset_id
   WHERE tp.piscina_id = p_piscina_id
     AND c.tarea_piscina_id = tp.id;

  RETURN v_tareas;
END;
$$;

REVOKE EXECUTE ON FUNCTION pileteria.aplicar_preset(BIGINT, BIGINT) FROM PUBLIC, anon;
GRANT  EXECUTE ON FUNCTION pileteria.aplicar_preset(BIGINT, BIGINT) TO authenticated, service_role;

COMMENT ON FUNCTION pileteria.aplicar_preset(BIGINT, BIGINT) IS
'Aplica un preset de tareas a una piscina de forma atómica: deja las tareas del preset (frecuencia, prioridad y reglas de
alerta); las que ya estaban conservan su última ejecución y sus alertas apagadas. Admin: cualquier piscina;
supervisor_pileteria: las de sus cuentas. Devuelve la cantidad de tareas.';
