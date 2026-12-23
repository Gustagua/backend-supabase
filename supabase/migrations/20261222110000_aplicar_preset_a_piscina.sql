-- =============================================================================
-- #100: aplicar un preset de tareas a una piscina (RPC pileteria.aplicar_preset)
-- =============================================================================
-- Decisión de Cristian (22/12/2026): «Sí, en piscinas de sus cuentas». El supervisor de piletería aplica presets a las
-- piscinas de sus cuentas; el admin, a cualquiera. Decisión del orquestador: va con una RPC que aplica el preset, sin
-- abrirle la escritura directa de `pileteria.tareas_piscina` (la RLS no cambia: solo el admin edita tareas sueltas).
--
-- Hace en una sola transacción lo que la web hacía en varios pedidos (borrar las tareas de la piscina, insertar las del
-- preset con su frecuencia y copiar las reglas de alerta de cada `alert_preset_id`), así un corte en el medio ya no deja
-- la piscina sin tareas. Como la web, reemplaza la configuración: la tarea que ya estaba y sigue en el preset se crea de
-- nuevo (sin su última ejecución ni sus ajustes de alertas; pendiente de decisión, ver el PR de #100).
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

  -- Las configuraciones de alertas de las tareas borradas se van con ellas (ON DELETE CASCADE).
  DELETE FROM pileteria.tareas_piscina WHERE piscina_id = p_piscina_id;

  -- El disparador de alta crea la configuración de alertas de cada tarea con su frecuencia.
  INSERT INTO pileteria.tareas_piscina (
    piscina_id, tarea_id, obligatorio, tipo_frecuencia, dias_semana, intervalo, dia_del_mes, prioridad
  )
  SELECT p_piscina_id, i.tarea_id, i.obligatorio, i.tipo_frecuencia, i.dias_semana, COALESCE(i.intervalo, 1),
         i.dia_del_mes, i.prioridad
  FROM pileteria.task_preset_items i
  WHERE i.preset_id = p_preset_id
  ORDER BY i.orden, i.id;
  GET DIAGNOSTICS v_tareas = ROW_COUNT;

  -- Reglas de alerta del preset de alertas de cada tarea (las que no tienen quedan con las reglas por defecto).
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
'Aplica un preset de tareas a una piscina de forma atómica: reemplaza sus tareas por las del preset (frecuencia, prioridad
y reglas de alerta). Admin: cualquier piscina; supervisor_pileteria: las de sus cuentas. Devuelve la cantidad de tareas.';
