/**
 * WORKER: CHECK OVERDUE VISITS
 *
 * Detecta visitas activas prolongadas (>6h sin checkout) y envía
 * una notificación push+inapp al piletero preguntando si sigue
 * en el hotel.
 *
 * Ejecutado como cron job cada hora (pg_cron).
 *
 * Anti-spam: no re-notifica si ya se envió una notificación para
 * la misma visita en las últimas 6 horas.
 *
 * Usa la función SQL pileteria.get_visitas_prolongadas() que
 * busca entradas sin salida correspondiente con >6h de antigüedad.
 */

import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient, SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { sendFromTemplate } from '../_shared/notify-service.ts';
import { requireServerCaller } from '../_shared/auth.ts';
import { reportError, reportMessage } from '../_shared/error-reporter.ts';
import { conCors } from '../_shared/cors.ts';

// ============================================================================
// TYPES
// ============================================================================

interface OverdueVisit {
  visita_id: string;
  piletero_id: string;
  cuenta_id: string;
  cuenta_nombre: string;
  entrada_ts: string;
  horas_activa: number;
}

interface WorkerResult {
  success: boolean;
  visits_found: number;
  notifications_sent: number;
  notifications_skipped: number;
  errors: string[];
}

// ============================================================================
// CORS
// ============================================================================

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30). No lee cuerpo: solo servidor.
const corsHeaders = {
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
};

// ============================================================================
// HELPERS
// ============================================================================

/** Anti-spam: verifica si ya se notificó esta visita en las últimas N horas. */
async function wasRecentlyNotified(
  supabase: SupabaseClient,
  recipientId: string,
  visitaId: string,
  hoursAgo: number,
): Promise<boolean> {
  const cutoff = new Date(
    Date.now() - hoursAgo * 60 * 60 * 1000,
  ).toISOString();

  const { data } = await supabase
    .schema('notifications')
    .from('notifications')
    .select('id')
    .eq('recipient_id', recipientId)
    .eq('source_ref', `visita:${visitaId}`)
    .gte('created_at', cutoff)
    .limit(1);

  return data !== null && data.length > 0;
}

// ============================================================================
// MAIN LOGIC
// ============================================================================

/** Horas mínimas sin checkout para notificar. */
const OVERDUE_HOURS = 6;

/** Horas de cooldown entre re-notificaciones de la misma visita. */
const COOLDOWN_HOURS = 6;

async function checkOverdueVisits(): Promise<WorkerResult> {
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const supabase = createClient(supabaseUrl, serviceKey);

  const errors: string[] = [];
  let notificationsSent = 0;
  let notificationsSkipped = 0;

  // 1. Obtener visitas prolongadas
  const { data: overdueVisits, error: fetchError } = await supabase.rpc(
    'get_visitas_prolongadas',
    { p_horas_minimo: OVERDUE_HOURS },
  );

  if (fetchError) {
    console.error('Error fetching overdue visits:', fetchError);
    return {
      success: false,
      visits_found: 0,
      notifications_sent: 0,
      notifications_skipped: 0,
      errors: [fetchError.message],
    };
  }

  const visits = (overdueVisits || []) as OverdueVisit[];
  console.log(`Found ${visits.length} overdue visits`);

  if (visits.length === 0) {
    return {
      success: true,
      visits_found: 0,
      notifications_sent: 0,
      notifications_skipped: 0,
      errors: [],
    };
  }


  // 2. Procesar cada visita prolongada
  for (const visit of visits) {
    // Anti-spam
    const recentlyNotified = await wasRecentlyNotified(
      supabase,
      visit.piletero_id,
      visit.visita_id,
      COOLDOWN_HOURS,
    );

    if (recentlyNotified) {
      console.log(
        `Skipping: recently notified ${visit.piletero_id} for visit ${visit.visita_id}`,
      );
      notificationsSkipped++;
      continue;
    }

    try {
      const result = await sendFromTemplate(supabase, {
        template_code: 'visit_overdue',
        recipient_id: visit.piletero_id,
        variables: {
          client_name: visit.cuenta_nombre,
          hours: visit.horas_activa.toString(),
        },
        priority: 'normal',
        channels: ['inapp', 'push'],
        source: 'worker:check_overdue_visits',
        source_ref: `visita:${visit.visita_id}`,
        // Deep link: abre la vista de piscinas del hotel
        action_url: `/cuentas/${visit.cuenta_id}/piscinas`,
      });

      if (result.success) {
        notificationsSent++;
        console.log(
          `✓ Notified ${visit.piletero_id} for visit ${visit.visita_id} (${visit.horas_activa}h in ${visit.cuenta_nombre})`,
        );
      } else {
        errors.push(
          `Failed to notify ${visit.piletero_id} for visit ${visit.visita_id}: ${result.error ?? 'unknown error'}`,
        );
      }
    } catch (err) {
      const errorMsg = err instanceof Error ? err.message : String(err);
      errors.push(
        `Error notifying ${visit.piletero_id} for visit ${visit.visita_id}: ${errorMsg}`,
      );
    }
  }

  return {
    success: errors.length === 0,
    visits_found: visits.length,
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
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  // Solo el servidor (service role o secreto de cron): G-03.
  const denied = requireServerCaller(req);
  if (denied) return denied;

  // Acepta GET (cron) o POST (invocación manual)
  if (req.method !== 'GET' && req.method !== 'POST') {
    return new Response(
      JSON.stringify({ success: false, error: 'Method not allowed' }),
      {
        status: 405,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  try {
    console.log('=== CHECK OVERDUE VISITS WORKER ===');
    console.log(`Started at: ${new Date().toISOString()}`);
    const startTime = Date.now();

    const result = await checkOverdueVisits();

    const duration = Date.now() - startTime;
    console.log(`Worker completed in ${duration}ms`);
    console.log(
      `Visits: ${result.visits_found}, Sent: ${result.notifications_sent}, Skipped: ${result.notifications_skipped}`,
    );

    if (result.errors.length > 0) {
      console.warn('Errors:', result.errors);
      // Corrida con errores parciales: alerta en Sentry (G-19).
      await reportMessage(
        `check-overdue-visits terminó con ${result.errors.length} error(es): ${result.errors.slice(0, 3).join(' | ')}`,
        { function: 'check-overdue-visits', req, extra: { visits_found: result.visits_found, errors: result.errors.length } },
      );
    }

    return new Response(
      JSON.stringify({ ...result, duration_ms: duration }),
      {
        status: result.success ? 200 : 207,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  } catch (error) {
    console.error('Worker error:', error);
    await reportError(error, { function: 'check-overdue-visits', req });
    return new Response(
      JSON.stringify({
        success: false,
        error: error instanceof Error ? error.message : 'Internal error',
      }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }
}));
