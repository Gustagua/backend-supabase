/**
 * WORKER: CHECK OVERDUE TASKS
 * 
 * Detecta tareas atrasadas y envía notificaciones según la configuración
 * de escalamiento definida en cada tarea_piscina.
 * 
 * Ejecutado como cron job cada 4 horas.
 * 
 * Lógica de escalamiento:
 *   - Cada tarea tiene notificacion_config con reglas por días de atraso
 *   - Las reglas definen: destinatarios (piletero/supervisor/admin) y canales
 *   - Ejemplo: 1-2 días → solo piletero por inapp
 *              3-6 días → piletero + supervisor por inapp + whatsapp
 *              7+ días  → todos por inapp + whatsapp + email
 * 
 * Usa la función SQL pileteria.get_tareas_atrasadas() que retorna toda la info.
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { Channel } from "../_shared/notification-types.ts";

// ============================================================================
// TYPES
// ============================================================================

interface NotificationRule {
  dias_atraso_min: number;
  dias_atraso_max: number | null;
  destinatarios: ('piletero' | 'supervisor' | 'admin')[];
  canales: Channel[];
}

interface OverdueTask {
  tarea_piscina_id: number;
  tarea_id: number;
  tarea_nombre: string;
  piscina_id: number;
  piscina_nombre: string;
  cuenta_id: string;
  cuenta_nombre: string;
  tipo_frecuencia: string;
  obligatorio: boolean;
  ultima_ejecucion: string | null;
  dias_atraso: number;
  prioridad: number;
  // Config desde tabla notifications.task_notification_config
  notificacion_enabled: boolean;
  notificacion_reglas: NotificationRule[];
  // Destinatarios pre-calculados
  piletero_ids: string[];
  supervisor_ids: string[];
  admin_ids: string[];
}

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

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// HELPERS
// ============================================================================

function getNotifyUrl(): string {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  return `${supabaseUrl}/functions/v1/notify/template`;
}

/**
 * Encuentra la regla de notificación aplicable según días de atraso.
 */
function findApplicableRule(
  enabled: boolean,
  reglas: NotificationRule[],
  diasAtraso: number
): NotificationRule | null {
  if (!enabled || !reglas) return null;
  
  for (const regla of reglas) {
    const minOk = diasAtraso >= regla.dias_atraso_min;
    const maxOk = regla.dias_atraso_max === null || diasAtraso <= regla.dias_atraso_max;
    
    if (minOk && maxOk) {
      return regla;
    }
  }
  
  return null;
}

/**
 * Obtiene los IDs de destinatarios según la regla.
 */
function getRecipientIds(
  task: OverdueTask,
  destinatarios: ('piletero' | 'supervisor' | 'admin')[]
): string[] {
  const ids = new Set<string>();
  
  for (const tipo of destinatarios) {
    let sourceIds: string[] = [];
    
    switch (tipo) {
      case 'piletero':
        sourceIds = task.piletero_ids || [];
        break;
      case 'supervisor':
        sourceIds = task.supervisor_ids || [];
        break;
      case 'admin':
        sourceIds = task.admin_ids || [];
        break;
    }
    
    for (const id of sourceIds) {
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
 */
async function wasRecentlyNotified(
  supabase: SupabaseClient,
  recipientId: string,
  taskId: number,
  hoursAgo: number = 24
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
  
  // 1. Obtener tareas atrasadas usando la función SQL
  const { data: overdueTasks, error: fetchError } = await supabase
    .rpc('pileteria.get_tareas_atrasadas');
  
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
  
  const notifyUrl = getNotifyUrl();
  
  // 2. Procesar cada tarea atrasada
  for (const task of tasks) {
    // Encontrar la regla aplicable según días de atraso
    const regla = findApplicableRule(
      task.notificacion_enabled, 
      task.notificacion_reglas, 
      task.dias_atraso
    );
    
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
    
    // Enviar a cada destinatario
    for (const recipientId of recipientIds) {
      // Verificar que no hayamos notificado recientemente (evitar spam)
      // Una notificación por día máximo por tarea atrasada
      const recentlyNotified = await wasRecentlyNotified(
        supabase,
        recipientId,
        task.tarea_piscina_id,
        24 // horas - máximo 1 notificación por día
      );
      
      if (recentlyNotified) {
        console.log(`Skipping: recently notified ${recipientId} for task ${task.tarea_piscina_id}`);
        notificationsSkipped++;
        continue;
      }
      
      try {
        const response = await fetch(notifyUrl, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${serviceKey}`,
          },
          body: JSON.stringify({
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
          }),
        });
        
        if (response.ok) {
          notificationsSent++;
          console.log(`✓ Notified ${recipientId} for task ${task.tarea_piscina_id} via ${regla.canales.join(',')}`);
        } else {
          const errorText = await response.text();
          errors.push(`Failed to notify ${recipientId} for task ${task.tarea_piscina_id}: ${errorText}`);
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

Deno.serve(async (req: Request) => {
  // CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  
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
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : "Internal error" 
      }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
