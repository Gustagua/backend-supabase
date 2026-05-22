-- =============================================================================
-- Migración: Reschedule de check-overdue-tasks
-- Fecha: 2026-05-22
-- Descripción:
--   El cron original (`0 */3 * * *` UTC) disparaba notificaciones a las
--   03:00, 06:00 y 21:00 hora Argentina (UTC-3) — fuera de horario laboral,
--   despertando a supervisores que son destinatarios por las reglas de
--   escalamiento en notifications.task_notification_config.
--
--   Lo cambiamos a una sola corrida diaria a las 15:00 ARG (18:00 UTC).
-- =============================================================================

SELECT cron.unschedule('check-overdue-tasks')
WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'check-overdue-tasks');

SELECT cron.schedule(
  'check-overdue-tasks',
  '0 18 * * *',  -- 18:00 UTC = 15:00 Argentina (UTC-3)
  $$SELECT notifications.invoke_check_overdue_tasks()$$
);
