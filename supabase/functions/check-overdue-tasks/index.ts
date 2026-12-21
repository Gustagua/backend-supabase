/**
 * WORKER: CHECK OVERDUE TASKS
 * 
 * Detecta tareas atrasadas y envía notificaciones según la configuración
 * de escalamiento definida en cada tarea_piscina.
 * 
 * Ejecutado como cron job cada 3 horas (pg_cron).
 * 
 * Lógica de escalamiento:
 *   - Cada tarea tiene reglas en task_notification_config (vía get_tareas_atrasadas)
 *   - Las reglas definen: destinatarios (piletero/supervisor/admin) y canales
 *   - Ejemplo: 1-2 días → solo piletero por inapp
 *              3-6 días → piletero + supervisor por inapp + whatsapp
 *              7+ días  → todos por inapp + whatsapp + email
 * 
 * Anti-spam: usa `repetir_cada_horas` por regla de escalamiento (null = solo una vez).
 * 
 * Usa la función SQL pileteria.get_tareas_atrasadas() que lee de
 * notifications.task_notification_config y solo hace join para nombres.
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";
import {
  NotificationRule,
  OverdueTask,
  RecipientRole
} from "../_shared/notification-types.ts";
import { sendFromTemplate } from "../_shared/notify-service.ts";
import { requireServerCaller } from "../_shared/auth.ts";
import { reportError, reportMessage } from "../_shared/error-reporter.ts";
import { conCors } from "../_shared/cors.ts";

// ============================================================================
// TYPES
// ============================================================================

interface WorkerResult {
  success: boolean;
  tasks_found: number;
  notifications_sent: number;
  notifications_skipped: number;
  errors: string[];
}

// ============================================================================
// CORS
// ============================================================================

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30). No lee cuerpo: solo servidor.
const corsHeaders = {
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// HELPERS
// ============================================================================

/**
 * Encuentra la regla de notificación aplicable según días de atraso.
 * Las reglas se evalúan secuencialmente (primera que cumple, gana).
 */
function findApplicableRule(
  task: OverdueTask
): NotificationRule | null {
  if (!task.notificacion_enabled || !task.notificacion_reglas) return null;
  
  for (const regla of task.notificacion_reglas) {
    const minOk = task.dias_atraso >= regla.dias_atraso_min;
    const maxOk = regla.dias_atraso_max === null || task.dias_atraso <= regla.dias_atraso_max;
    
    if (minOk && maxOk) {
      return regla;
    }
  }
  
  return null;
}

/**
 * Obtiene los IDs de destinatarios según la regla.
 * Usa los arrays pre-calculados por la función SQL.
 */
function getRecipientIds(
  task: OverdueTask,
  destinatarios: RecipientRole[]
): string[] {
  const ids = new Set<string>();
  
  for (const tipo of destinatarios) {
    const sourceIds = tipo === 'piletero'
      ? task.piletero_ids
      : tipo === 'supervisor'
        ? task.supervisor_ids
        : task.admin_ids;
    
    for (const id of (sourceIds || [])) {
      if (id) ids.add(id);
    }
  }
  
  return Array.from(ids);
}

/**
 * Determina la prioridad de la notificación según días de atraso.
 */
function getPriorityFromDays(diasAtraso: number): 'low' | 'normal' | 'high' | 'critical' {
  if (diasAtraso >= 7) return 'critical';
  if (diasAtraso >= 3) return 'high';
  if (diasAtraso >= 1) return 'normal';
  return 'low';
}

/**
 * Verifica si ya se envió una notificación similar recientemente.
 * Usa `repetir_cada_horas` de la configuración de la tarea.
 */
async function wasRecentlyNotified(
  supabase: SupabaseClient,
  recipientId: string,
  taskId: number,
  hoursAgo: number
): Promise<boolean> {
  const cutoff = new Date(Date.now() - hoursAgo * 60 * 60 * 1000).toISOString();
  
  const { data } = await supabase
    .schema('notifications')
    .from('notifications')
    .select('id')
    .eq('recipient_id', recipientId)
    .eq('source_ref', `tarea_piscina:${taskId}`)
    .gte('created_at', cutoff)
    .limit(1);
  
  return data !== null && data.length > 0;
}

// ============================================================================
// MAIN LOGIC
// ============================================================================

async function checkOverdueTasks(): Promise<WorkerResult> {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const errors: string[] = [];
  let notificationsSent = 0;
  let notificationsSkipped = 0;
  
  // 1. Obtener tareas atrasadas usando la función SQL optimizada.
  //    La función lee de task_notification_config (campos duplicados, sin joins
  //    para evaluar atraso) y solo hace join para nombres.
  const { data: overdueTasks, error: fetchError } = await supabase
    .rpc('get_tareas_atrasadas');
  
  if (fetchError) {
    console.error('Error fetching overdue tasks:', fetchError);
    return {
      success: false,
      tasks_found: 0,
      notifications_sent: 0,
      notifications_skipped: 0,
      errors: [fetchError.message],
    };
  }
  
  const tasks = (overdueTasks || []) as OverdueTask[];
  console.log(`Found ${tasks.length} overdue tasks`);
  
  if (tasks.length === 0) {
    return {
      success: true,
      tasks_found: 0,
      notifications_sent: 0,
      notifications_skipped: 0,
      errors: [],
    };
  }
  

  // 2. Procesar cada tarea atrasada
  for (const task of tasks) {
    // Encontrar la regla aplicable según días de atraso
    const regla = findApplicableRule(task);
    
    if (!regla) {
      console.log(`No applicable rule for task ${task.tarea_piscina_id} (${task.dias_atraso} days)`);
      continue;
    }
    
    // Obtener destinatarios según la regla
    const recipientIds = getRecipientIds(task, regla.destinatarios);
    
    if (recipientIds.length === 0) {
      console.log(`No recipients for task ${task.tarea_piscina_id}`);
      continue;
    }
    
    // Anti-spam: leer repetir_cada_horas desde la regla aplicable.
    // null = notificar solo una vez (no re-notificar).
    const cooldownHours = regla.repetir_cada_horas;
    
    // Enviar a cada destinatario
    for (const recipientId of recipientIds) {
      // Verificar cooldown de re-notificación
      if (cooldownHours === null || cooldownHours === undefined) {
        // Solo una vez: si ya se notificó alguna vez para esta tarea, skip
        const everNotified = await wasRecentlyNotified(
          supabase, recipientId, task.tarea_piscina_id, 999999
        );
        if (everNotified) {
          console.log(`Skipping: already notified ${recipientId} for task ${task.tarea_piscina_id} (solo una vez)`);
          notificationsSkipped++;
          continue;
        }
      } else {
        const recentlyNotified = await wasRecentlyNotified(
          supabase, recipientId, task.tarea_piscina_id, cooldownHours
        );
        if (recentlyNotified) {
          console.log(`Skipping: recently notified ${recipientId} for task ${task.tarea_piscina_id} (cooldown ${cooldownHours}h)`);
          notificationsSkipped++;
          continue;
        }
      }
      
      try {
        const result = await sendFromTemplate(supabase, {
          template_code: 'task_overdue',
          recipient_id: recipientId,
          variables: {
            task_name: task.tarea_nombre,
            pool_name: task.piscina_nombre,
            client_name: task.cuenta_nombre,
            days_overdue: task.dias_atraso.toString(),
            frequency: task.tipo_frecuencia,
          },
          priority: getPriorityFromDays(task.dias_atraso),
          channels: regla.canales,
          source: 'worker:check_overdue_tasks',
          source_ref: `tarea_piscina:${task.tarea_piscina_id}`,
          action_url: `/piscinas/${task.piscina_id}/reportar`,
        });

        if (result.success) {
          notificationsSent++;
          console.log(`✓ Notified ${recipientId} for task ${task.tarea_piscina_id} via ${regla.canales.join(',')}`);
        } else {
          errors.push(`Failed to notify ${recipientId} for task ${task.tarea_piscina_id}: ${result.error ?? 'unknown error'}`);
        }
      } catch (err) {
        const errorMsg = err instanceof Error ? err.message : String(err);
        errors.push(`Error notifying ${recipientId} for task ${task.tarea_piscina_id}: ${errorMsg}`);
      }
    }
  }
  
  return {
    success: errors.length === 0,
    tasks_found: tasks.length,
    notifications_sent: notificationsSent,
    notifications_skipped: notificationsSkipped,
    errors,
  };
}

// ============================================================================
// HANDLER
// ============================================================================

Deno.serve(conCors(async (req: Request) => {
  // CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  // Solo el servidor (service role o secreto de cron): G-03.
  const denied = requireServerCaller(req);
  if (denied) return denied;
  
  // Este worker acepta GET (para cron jobs) o POST (para invocación manual)
  if (req.method !== "GET" && req.method !== "POST") {
    return new Response(
      JSON.stringify({ success: false, error: "Method not allowed" }),
      { status: 405, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
  
  try {
    console.log('=== CHECK OVERDUE TASKS WORKER ===');
    console.log(`Started at: ${new Date().toISOString()}`);
    const startTime = Date.now();
    
    const result = await checkOverdueTasks();
    
    const duration = Date.now() - startTime;
    console.log(`Worker completed in ${duration}ms`);
    console.log(`Tasks: ${result.tasks_found}, Sent: ${result.notifications_sent}, Skipped: ${result.notifications_skipped}`);
    
    if (result.errors.length > 0) {
      console.warn('Errors:', result.errors);
      // Corrida con errores parciales: alerta en Sentry (G-19).
      await reportMessage(
        `check-overdue-tasks terminó con ${result.errors.length} error(es): ${result.errors.slice(0, 3).join(' | ')}`,
        { function: 'check-overdue-tasks', req, extra: { tasks_found: result.tasks_found, errors: result.errors.length } },
      );
    }
    
    return new Response(
      JSON.stringify({ ...result, duration_ms: duration }),
      { 
        status: result.success ? 200 : 207,
        headers: { ...corsHeaders, "Content-Type": "application/json" } 
      }
    );
    
  } catch (error) {
    console.error("Worker error:", error);
    await reportError(error, { function: 'check-overdue-tasks', req });
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : "Internal error" 
      }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
}));
