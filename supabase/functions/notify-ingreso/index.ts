/**
 * EDGE FUNCTION: NOTIFY-INGRESO
 *
 * Notifica a supervisores cuando un piletero entra o sale de un hotel.
 * Invocada desde el trigger notifications.notify_ingreso_supervisors().
 *
 * Flujo:
 *   1. Recibe datos del ingreso desde el trigger
 *   2. Resuelve supervisores asignados a la cuenta
 *   3. Anti-spam: no re-notifica la misma visita+tipo en 5 min
 *   4. Para salida: incluye resumen de piletas y duración
 *   5. Envía notificación a cada supervisor via /notify
 */

import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient, SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { NotificationPayload } from '../_shared/notification-types.ts';
import { createAndSendNotification } from '../_shared/notify-service.ts';
import { requireServerCaller } from '../_shared/auth.ts';
import { reportError, reportMessage } from '../_shared/error-reporter.ts';

// ============================================================================
// TYPES
// ============================================================================

interface IngresoPayload {
  tipo: 'entrada' | 'salida';
  visita_id: string;
  piletero_id: string;
  cuenta_id: string;
  piletero_nombre: string;
  cuenta_nombre: string;
  timestamp: string;
}

interface PoolStatus {
  nombre: string;
  estado: string; // 'verde' | 'amarillo' | 'rojo' | 'gris'
}

interface WorkerResult {
  success: boolean;
  supervisors_found: number;
  notifications_sent: number;
  notifications_skipped: number;
  errors: string[];
}

// ============================================================================
// CORS
// ============================================================================

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
};

// ============================================================================
// HELPERS
// ============================================================================

/** Mapea estado de reporte DB a color de cuadradito. */
function estadoToColor(estado: string | null): string {
  switch (estado) {
    case 'excelente':
    case 'bueno':
      return 'verde';
    case 'regular':
      return 'amarillo';
    case 'malo':
    case 'muy_malo':
      return 'rojo';
    default:
      return 'gris';
  }
}

/** Genera emojis de colores para el resumen de piletas. */
function poolsToEmojis(pools: PoolStatus[]): string {
  return pools
    .map((p) => {
      switch (p.estado) {
        case 'verde':
          return '🟢';
        case 'amarillo':
          return '🟡';
        case 'rojo':
          return '🔴';
        default:
          return '⬜';
      }
    })
    .join('');
}

/** Genera resumen textual de piletas. */
function poolsSummaryText(pools: PoolStatus[]): string {
  const counts: Record<string, number> = {};
  for (const p of pools) {
    counts[p.estado] = (counts[p.estado] || 0) + 1;
  }

  const parts: string[] = [];
  if (counts['verde']) parts.push(`${counts['verde']} OK`);
  if (counts['amarillo']) parts.push(`${counts['amarillo']} atención`);
  if (counts['rojo']) parts.push(`${counts['rojo']} crítica`);
  if (counts['gris']) parts.push(`${counts['gris']} sin reporte`);

  return parts.join(' · ');
}

/** Offset horario aplicado al formato de hora en notificaciones (horas respecto a UTC).
 *  Argentina estándar = -3. Ajustar si se observa desfase en notifs recibidas. */
const DISPLAY_TZ_OFFSET_HOURS = 0;

/** Formatea timestamp a hora HH:MM aplicando DISPLAY_TZ_OFFSET_HOURS.
 *  Usa cálculo manual porque el runtime de Deno no siempre tiene tzdata
 *  para que `toLocaleTimeString({ timeZone: ... })` aplique correctamente
 *  (se observó que caía a UTC en producción). */
function formatHora(timestamp: string): string {
  const utcMs = new Date(timestamp).getTime();
  const shifted = new Date(utcMs + DISPLAY_TZ_OFFSET_HOURS * 60 * 60 * 1000);
  const hh = shifted.getUTCHours().toString().padStart(2, '0');
  const mm = shifted.getUTCMinutes().toString().padStart(2, '0');
  return `${hh}:${mm}`;
}

/** Calcula duración formateada entre dos timestamps. */
function formatDuracion(entrada: string, salida: string): string {
  const ms = new Date(salida).getTime() - new Date(entrada).getTime();
  const totalMinutes = Math.round(ms / 60000);
  const hours = Math.floor(totalMinutes / 60);
  const minutes = totalMinutes % 60;

  if (hours === 0) return `${minutes}m`;
  if (minutes === 0) return `${hours}h`;
  return `${hours}h ${minutes}m`;
}

/** Anti-spam: verifica si ya se notificó esta visita+tipo en los últimos N minutos. */
async function wasRecentlyNotified(
  supabase: SupabaseClient,
  sourceRef: string,
  minutesAgo: number,
): Promise<boolean> {
  const cutoff = new Date(Date.now() - minutesAgo * 60 * 1000).toISOString();

  const { data } = await supabase
    .schema('notifications')
    .from('notifications')
    .select('id')
    .eq('source_ref', sourceRef)
    .gte('created_at', cutoff)
    .limit(1);

  return data !== null && data.length > 0;
}

/** Obtiene supervisores asignados a una cuenta. */
async function getSupervisors(
  supabase: SupabaseClient,
  cuentaId: string,
  excludeUserId: string,
): Promise<string[]> {
  const { data, error } = await supabase
    .schema('worker')
    .rpc('get_users_by_role_for_cuenta', {
      p_cuenta_id: cuentaId,
      p_role_codigo: 'supervisor_pileteria',
    });

  if (error) {
    console.error('Error fetching supervisors:', error);
    return [];
  }

  // Excluir al piletero si por alguna razón también es supervisor
  return ((data as string[]) || []).filter((id) => id !== excludeUserId);
}

/** Obtiene resumen de piletas para una salida. */
async function getPoolSummary(
  supabase: SupabaseClient,
  cuentaId: string,
  pileteroId: string,
  entradaTimestamp: string,
): Promise<PoolStatus[]> {
  // Obtener todas las piscinas activas de la cuenta
  const { data: piscinas } = await supabase
    .schema('pileteria')
    .from('piscinas')
    .select('id, nombre')
    .eq('cuenta_id', cuentaId)
    .eq('activo', true)
    .order('nombre');

  if (!piscinas || piscinas.length === 0) return [];

  // Obtener reportes del piletero durante esta visita
  const { data: reportes } = await supabase
    .schema('pileteria')
    .from('reportes')
    .select('piscina_id, estado')
    .eq('piletero_id', pileteroId)
    .gte('realizado_en', entradaTimestamp)
    .in(
      'piscina_id',
      piscinas.map((p: { id: number }) => p.id),
    );

  // Mapear cada piscina a su estado
  const reporteMap = new Map<number, string>();
  if (reportes) {
    for (const r of reportes) {
      reporteMap.set(r.piscina_id, r.estado);
    }
  }

  return piscinas.map((p: { id: number; nombre: string }) => ({
    nombre: p.nombre,
    estado: estadoToColor(reporteMap.get(p.id) || null),
  }));
}

/** Obtiene el timestamp de entrada para una visita. */
async function getEntradaTimestamp(
  supabase: SupabaseClient,
  visitaId: string,
): Promise<string | null> {
  const { data, error } = await supabase
    .schema('pileteria')
    .from('ingresos')
    .select('timestamp')
    .eq('visita_id', visitaId)
    .eq('tipo', 'entrada')
    .order('timestamp', { ascending: true })
    .limit(1)
    .maybeSingle();

  if (error) {
    console.error(
      `getEntradaTimestamp error for visita ${visitaId}:`,
      error.message,
    );
    return null;
  }

  return data?.timestamp ?? null;
}

// ============================================================================
// MAIN LOGIC
// ============================================================================

async function handleIngreso(payload: IngresoPayload): Promise<WorkerResult> {
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const supabase = createClient(supabaseUrl, serviceKey);

  const errors: string[] = [];
  let notificationsSent = 0;
  let notificationsSkipped = 0;

  // 1. Anti-spam
  const sourceRef = `visita:${payload.visita_id}:${payload.tipo}`;
  const recentlyNotified = await wasRecentlyNotified(supabase, sourceRef, 5);
  if (recentlyNotified) {
    console.log(`Skipping: recently notified for ${sourceRef}`);
    return {
      success: true,
      supervisors_found: 0,
      notifications_sent: 0,
      notifications_skipped: 1,
      errors: [],
    };
  }

  // 2. Obtener supervisores
  const supervisors = await getSupervisors(
    supabase,
    payload.cuenta_id,
    payload.piletero_id,
  );

  console.log(
    `Found ${supervisors.length} supervisors for cuenta ${payload.cuenta_nombre}`,
  );

  if (supervisors.length === 0) {
    return {
      success: true,
      supervisors_found: 0,
      notifications_sent: 0,
      notifications_skipped: 0,
      errors: [],
    };
  }

  // 3. Construir contenido de la notificación
  const hora = formatHora(payload.timestamp);
  const today = new Date(payload.timestamp).toISOString().split('T')[0];

  let title: string;
  let body: string;
  let poolSummary: PoolStatus[] | undefined;
  let entradaTimestamp: string | undefined;

  // Log timestamp para auditar discrepancias entre BD y notificación.
  console.log(
    `Notify ${payload.tipo}: visita=${payload.visita_id} ts=${payload.timestamp} → hora=${hora}`,
  );

  if (payload.tipo === 'entrada') {
    title = `${payload.cuenta_nombre} · ${payload.piletero_nombre}`;
    body = `Ingresó a las ${hora}`;
  } else {
    // Salida: incluir duración y resumen de piletas
    entradaTimestamp =
      (await getEntradaTimestamp(supabase, payload.visita_id)) || undefined;

    // Si no hay entrada para esta salida (data inconsistente), enviamos un
    // body más conservador en vez de "??:??" para evitar confusión al supervisor.
    if (!entradaTimestamp) {
      console.warn(
        `Salida sin entrada para visita_id=${payload.visita_id}; notificando con body degradado`,
      );
      title = `${payload.cuenta_nombre} · ${payload.piletero_nombre}`;
      body = `Salida registrada a las ${hora} (entrada no encontrada)`;
    } else {
      const horaEntrada = formatHora(entradaTimestamp);
      const duracion = formatDuracion(entradaTimestamp, payload.timestamp);

      // Resumen de piletas
      poolSummary = await getPoolSummary(
        supabase,
        payload.cuenta_id,
        payload.piletero_id,
        entradaTimestamp,
      );

      title = `${payload.cuenta_nombre} · ${payload.piletero_nombre}`;

      const emojis =
        poolSummary.length > 0 ? `\n${poolsToEmojis(poolSummary)}` : '';
      const summaryText =
        poolSummary.length > 0 ? `\n${poolsSummaryText(poolSummary)}` : '';

      body = `${horaEntrada} → ${hora} (${duracion})${emojis}${summaryText}`;
    }
  }

  // 4. Enviar a cada supervisor (directo, sin HTTP)
  const viewerUrl = `https://viewer.gustagua.com/hoteles/${payload.cuenta_id}?fecha=${today}`;

  for (const supervisorId of supervisors) {
    try {
      const notifPayload: NotificationPayload = {
        recipient_id: supervisorId,
        title,
        body,
        priority: 'normal',
        channels: ['push'],
        category: 'visitas',
        source: 'trigger:ingreso',
        source_ref: sourceRef,
        action_url: viewerUrl,
        data: {
          tipo: payload.tipo,
          visita_id: payload.visita_id,
          cuenta_id: payload.cuenta_id,
          cuenta_nombre: payload.cuenta_nombre,
          piletero_id: payload.piletero_id,
          piletero_nombre: payload.piletero_nombre,
          hora_entrada: entradaTimestamp
            ? formatHora(entradaTimestamp)
            : hora,
          timestamp: payload.timestamp,
          ...(poolSummary
            ? { pool_summary: JSON.stringify(poolSummary) }
            : {}),
        },
      };

      const result = await createAndSendNotification(supabase, notifPayload);

      if (result.success) {
        notificationsSent++;
        console.log(
          `✓ Notified supervisor ${supervisorId} for ${payload.tipo} at ${payload.cuenta_nombre}`,
        );
      } else {
        errors.push(
          `Failed to notify ${supervisorId}: ${result.error || 'unknown'}`,
        );
      }
    } catch (err) {
      const errorMsg = err instanceof Error ? err.message : String(err);
      errors.push(`Error notifying ${supervisorId}: ${errorMsg}`);
    }
  }

  return {
    success: errors.length === 0,
    supervisors_found: supervisors.length,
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
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  // Solo el servidor (service role o secreto de cron): G-03.
  const denied = requireServerCaller(req);
  if (denied) return denied;

  if (req.method !== 'POST') {
    return new Response(
      JSON.stringify({ success: false, error: 'Method not allowed' }),
      {
        status: 405,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  let body: IngresoPayload;
  try {
    body = (await req.json()) as IngresoPayload;
  } catch {
    return new Response(
      JSON.stringify({ success: false, error: 'Invalid JSON body' }),
      {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  // Validar campos requeridos
  if (
    !body.tipo ||
    !body.visita_id ||
    !body.piletero_id ||
    !body.cuenta_id
  ) {
    return new Response(
      JSON.stringify({
        success: false,
        error:
          'Missing required fields: tipo, visita_id, piletero_id, cuenta_id',
      }),
      {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  try {
    console.log('=== NOTIFY-INGRESO ===');
    console.log(
      `${body.tipo.toUpperCase()}: ${body.piletero_nombre} @ ${body.cuenta_nombre}`,
    );
    const startTime = Date.now();

    const result = await handleIngreso(body);

    const duration = Date.now() - startTime;
    console.log(
      `Completed in ${duration}ms: ${result.notifications_sent} sent, ${result.notifications_skipped} skipped`,
    );

    if (result.errors.length > 0) {
      console.warn('Errors:', result.errors);
      await reportMessage(
        `notify-ingreso terminó con ${result.errors.length} error(es): ${result.errors.slice(0, 3).join(' | ')}`,
        { function: 'notify-ingreso', req, extra: { errors: result.errors.length } },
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
    console.error('Handler error:', error);
    await reportError(error, { function: 'notify-ingreso', req });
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
});
