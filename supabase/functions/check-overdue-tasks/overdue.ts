/**
 * Lógica pura de check-overdue-tasks (sin red ni Supabase), para poder probarla con Deno.
 *
 * Qué tareas están atrasadas lo decide la base: `pileteria.get_tareas_atrasadas()` lee solo de
 * `notifications.task_notification_config` (frecuencia duplicada por trigger: diaria, cada_x_dias, semanal,
 * cada_x_semanas, mensual, cada_x_meses y el viejo bisemanal). Acá se decide, con lo que devuelve esa función,
 * qué regla de escalamiento aplica, a quién se avisa y cuándo toca volver a avisar (`repetir_cada_horas`).
 */

import type { NotificationRule, OverdueTask, RecipientRole } from '../_shared/notification-types.ts';

const MS_POR_HORA = 60 * 60 * 1000;

/**
 * Regla de escalamiento aplicable según los días de atraso: la primera que cumple, gana.
 * Defensivo con la config (viene de un JSONB editable): si `reglas` no es una lista o una regla está mal
 * armada, esa regla se ignora en vez de tirar abajo toda la corrida.
 */
export function findApplicableRule(task: OverdueTask): NotificationRule | null {
  if (!task.notificacion_enabled || !Array.isArray(task.notificacion_reglas)) return null;

  for (const regla of task.notificacion_reglas) {
    if (regla === null || typeof regla !== 'object') continue;
    if (typeof regla.dias_atraso_min !== 'number') continue;
    if (!Array.isArray(regla.destinatarios) || !Array.isArray(regla.canales)) continue;

    const minOk = task.dias_atraso >= regla.dias_atraso_min;
    const maxOk = regla.dias_atraso_max === null || regla.dias_atraso_max === undefined ||
      task.dias_atraso <= regla.dias_atraso_max;
    if (minOk && maxOk) return regla;
  }

  return null;
}

/** Ids de los destinatarios de la regla, sin repetidos (usa los arrays que arma la función SQL). */
export function getRecipientIds(task: OverdueTask, destinatarios: RecipientRole[]): string[] {
  const ids = new Set<string>();

  for (const tipo of destinatarios) {
    const sourceIds = tipo === 'piletero'
      ? task.piletero_ids
      : tipo === 'supervisor'
      ? task.supervisor_ids
      : tipo === 'admin'
      ? task.admin_ids
      : [];

    for (const id of sourceIds || []) {
      if (id) ids.add(id);
    }
  }

  return Array.from(ids);
}

/** Prioridad de la notificación según los días de atraso. */
export function getPriorityFromDays(diasAtraso: number): 'low' | 'normal' | 'high' | 'critical' {
  if (diasAtraso >= 7) return 'critical';
  if (diasAtraso >= 3) return 'high';
  if (diasAtraso >= 1) return 'normal';
  return 'low';
}

/**
 * Horas entre avisos de la regla. `null` = avisar una sola vez por atraso.
 * Falta, `null`, negativo o no numérico => una sola vez (lo más conservador: no manda de más).
 */
export function repetirCadaHoras(regla: NotificationRule): number | null {
  const valor = regla.repetir_cada_horas;
  if (valor === null || valor === undefined) return null;
  const horas = Number(valor);
  return Number.isFinite(horas) && horas >= 0 ? horas : null;
}

/**
 * Referencia con la que se guarda (`notifications.source_ref`) y se busca cada aviso: tarea **y regla de
 * escalamiento** (la regla se identifica por su `dias_atraso_min`). Así «ya avisado» se mira por regla y un
 * aviso de un nivel anterior no tapa el del nivel siguiente (#80).
 * Los avisos viejos, guardados como `tarea_piscina:<id>` sin regla, no cuentan para ninguna regla.
 */
export function sourceRefAviso(tareaPiscinaId: number, regla: NotificationRule): string {
  return `tarea_piscina:${tareaPiscinaId}:regla:${regla.dias_atraso_min}`;
}

/**
 * Desde cuándo cuenta un aviso como «ya avisado» para esta tarea, regla y destinatario.
 * Quien consulta filtra además por `sourceRefAviso` (los avisos de otra regla no cuentan).
 *
 * - Con `repetir_cada_horas = N`: los avisos de las últimas N horas.
 * - Con `null` («solo una vez»): todos los avisos de esta regla dentro de este atraso, es decir, desde la
 *   última ejecución de la tarea. Una vez por atraso **y por regla**: cada nivel le llega una vez a cada
 *   destinatario aunque ya haya recibido avisos de un nivel anterior.
 * - En los dos casos, los avisos anteriores a la última ejecución son de un atraso anterior y no cuentan:
 *   si la tarea se hizo y vuelve a atrasarse, se vuelve a avisar.
 */
export function avisadoDesde(regla: NotificationRule, ultimaEjecucion: string | null, ahora: Date): Date {
  const ultima = ultimaEjecucion ? new Date(ultimaEjecucion) : null;
  const inicioAtraso = ultima && !Number.isNaN(ultima.getTime()) ? ultima : new Date(0);

  const horas = repetirCadaHoras(regla);
  if (horas === null) return inicioAtraso;

  const ventana = new Date(ahora.getTime() - horas * MS_POR_HORA);
  return ventana > inicioAtraso ? ventana : inicioAtraso;
}
