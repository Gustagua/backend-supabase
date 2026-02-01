/**
 * WORKER: CHECK OVERDUE TASKS
 * 
 * Detecta tareas atrasadas y envía notificaciones a los pileteros responsables.
 * 
 * Este worker está diseñado para ejecutarse periódicamente (cron job):
 *   - Cada hora: detectar tareas recién atrasadas
 *   - Cada mañana: resumen de tareas del día
 * 
 * Usa la función SQL pileteria.get_tareas_atrasadas() para obtener los datos.
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

// ============================================================================
// TYPES
// ============================================================================

interface OverdueTask {
  tarea_piscina_id: number;
  tarea_id: number;
  tarea_nombre: string;
  piscina_id: number;
  piscina_nombre: string;
  cuenta_id: string;
  cuenta_nombre: string;
  tipo_frecuencia: string;
  ultima_ejecucion: string | null;
  dias_atraso: number;
  piletero_ids: string[];
}

interface WorkerResult {
  success: boolean;
  tasks_found: number;
  notifications_sent: number;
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
// HELPER: Get base URL for Edge Functions
// ============================================================================

function getNotifyUrl(): string {
  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  // En producción: https://xxx.supabase.co/functions/v1/notify
  // En local: http://localhost:54321/functions/v1/notify
  return `${supabaseUrl}/functions/v1/notify/template`;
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
  
  // 1. Obtener tareas atrasadas usando la función SQL
  const { data: overdueTasks, error: fetchError } = await supabase
    .rpc('pileteria.get_tareas_atrasadas');
  
  if (fetchError) {
    console.error('Error fetching overdue tasks:', fetchError);
    return {
      success: false,
      tasks_found: 0,
      notifications_sent: 0,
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
      errors: [],
    };
  }
  
  // 2. Agrupar por piletero para evitar spam
  // Un piletero puede tener varias tareas atrasadas, las agrupamos
  const tasksByPiletero = new Map<string, OverdueTask[]>();
  
  for (const task of tasks) {
    for (const pileteroId of task.piletero_ids) {
      if (!tasksByPiletero.has(pileteroId)) {
        tasksByPiletero.set(pileteroId, []);
      }
      tasksByPiletero.get(pileteroId)!.push(task);
    }
  }
  
  // 3. Enviar notificaciones
  const notifyUrl = getNotifyUrl();
  
  for (const [pileteroId, pileteroTasks] of tasksByPiletero) {
    // Si tiene muchas tareas atrasadas, enviar resumen
    if (pileteroTasks.length > 3) {
      try {
        const response = await fetch(notifyUrl, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${serviceKey}`,
          },
          body: JSON.stringify({
            template_code: 'task_overdue',
            recipient_id: pileteroId,
            variables: {
              task_name: `${pileteroTasks.length} tareas`,
              pool_name: 'varias piscinas',
              days_overdue: Math.max(...pileteroTasks.map(t => t.dias_atraso)).toString(),
            },
            priority: 'high',
            channels: ['inapp', 'whatsapp'],
            source: 'worker:check_overdue_tasks',
            source_ref: `batch:${pileteroTasks.map(t => t.tarea_piscina_id).join(',')}`,
          }),
        });
        
        if (response.ok) {
          notificationsSent++;
        } else {
          const errorText = await response.text();
          errors.push(`Failed to notify ${pileteroId}: ${errorText}`);
        }
      } catch (err) {
        errors.push(`Error notifying ${pileteroId}: ${err}`);
      }
    } else {
      // Pocas tareas: enviar una notificación por cada una
      for (const task of pileteroTasks) {
        // Verificar que no hayamos enviado esta misma notificación recientemente
        // (evitar spam si el worker corre múltiples veces)
        const { data: recentNotif } = await supabase
          .from('notifications.notifications')
          .select('id')
          .eq('recipient_id', pileteroId)
          .eq('source_ref', `tarea_piscina:${task.tarea_piscina_id}`)
          .gte('created_at', new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString())
          .limit(1);
        
        if (recentNotif && recentNotif.length > 0) {
          console.log(`Skipping duplicate notification for task ${task.tarea_piscina_id}`);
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
              recipient_id: pileteroId,
              variables: {
                task_name: task.tarea_nombre,
                pool_name: `${task.piscina_nombre} (${task.cuenta_nombre})`,
                days_overdue: task.dias_atraso.toString(),
              },
              priority: task.dias_atraso >= 3 ? 'critical' : 'high',
              channels: ['inapp', 'whatsapp'],
              source: 'worker:check_overdue_tasks',
              source_ref: `tarea_piscina:${task.tarea_piscina_id}`,
              action_url: `/piscinas/${task.piscina_id}/reportar`,
            }),
          });
          
          if (response.ok) {
            notificationsSent++;
          } else {
            const errorText = await response.text();
            errors.push(`Failed for task ${task.tarea_piscina_id}: ${errorText}`);
          }
        } catch (err) {
          errors.push(`Error for task ${task.tarea_piscina_id}: ${err}`);
        }
      }
    }
  }
  
  return {
    success: errors.length === 0,
    tasks_found: tasks.length,
    notifications_sent: notificationsSent,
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
    console.log('Starting check-overdue-tasks worker...');
    const startTime = Date.now();
    
    const result = await checkOverdueTasks();
    
    const duration = Date.now() - startTime;
    console.log(`Worker completed in ${duration}ms:`, result);
    
    return new Response(
      JSON.stringify({ ...result, duration_ms: duration }),
      { 
        status: result.success ? 200 : 207, // 207 Multi-Status if partial success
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
