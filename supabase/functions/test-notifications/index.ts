/**
 * TEST NOTIFICATIONS - Edge Function de pruebas
 * 
 * Función dedicada para probar el sistema de notificaciones.
 * NO DEPLOYAR EN PRODUCCIÓN o proteger con feature flag.
 * 
 * Endpoints:
 *   POST /test-notifications/notify     - Test de envío directo
 *   POST /test-notifications/overdue    - Test de tarea atrasada simulada
 *   POST /test-notifications/escalation - Test de escalamiento por días
 *   GET  /test-notifications/status     - Estado del sistema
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

interface NotificationConfig {
  enabled: boolean;
  reglas: NotificationRule[];
}

interface TestResult {
  success: boolean;
  test_name: string;
  duration_ms: number;
  details: unknown;
  errors?: string[];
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

function getBaseUrl(): string {
  return Deno.env.get("SUPABASE_URL")!;
}

function getServiceKey(): string {
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
}

async function findTestRecipient(supabase: SupabaseClient): Promise<string | null> {
  // Intentar debug@debug.com primero
  const { data: debugUser } = await supabase
    .from('auth.users')
    .select('id')
    .eq('email', 'debug@debug.com')
    .single();
  
  if (debugUser) return debugUser.id;
  
  // Fallback: cualquier admin
  const { data: admins } = await supabase.rpc('worker.get_admins');
  if (admins && admins.length > 0) return admins[0];
  
  // Fallback: cualquier usuario en worker.profiles
  const { data: anyWorker } = await supabase
    .schema('worker')
    .from('profiles')
    .select('id')
    .eq('activo', true)
    .limit(1)
    .single();
  
  return anyWorker?.id || null;
}

// ============================================================================
// TEST: Notificación directa
// ============================================================================

async function testNotifyDirect(
  supabase: SupabaseClient,
  params: { recipient_id?: string; channels?: Channel[] }
): Promise<TestResult> {
  const startTime = Date.now();
  const testName = 'notify_direct';
  
  try {
    const recipientId = params.recipient_id || await findTestRecipient(supabase);
    
    if (!recipientId) {
      return {
        success: false,
        test_name: testName,
        duration_ms: Date.now() - startTime,
        details: { error: 'no_recipient' },
        errors: ['No recipient found. Create debug@debug.com or provide recipient_id.'],
      };
    }
    
    const channels = params.channels || ['inapp'];
    
    // Llamar a notify
    const response = await fetch(`${getBaseUrl()}/functions/v1/notify`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${getServiceKey()}`,
      },
      body: JSON.stringify({
        recipient_id: recipientId,
        title: '🧪 Test: Notificación Directa',
        body: `Prueba de envío directo generada el ${new Date().toLocaleString('es-AR')}. Canales: ${channels.join(', ')}.`,
        priority: 'normal',
        channels: channels,
        category: 'system',
        data: { test: true, test_name: testName },
        source: 'test:notify_direct',
        source_ref: `test:${Date.now()}`,
      }),
    });
    
    const responseData = await response.json();
    
    return {
      success: response.ok && responseData.success,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: {
        recipient_id: recipientId,
        channels: channels,
        notification_id: responseData.notification_id,
        channel_results: responseData.channel_results,
      },
      errors: response.ok ? undefined : [responseData.error],
    };
    
  } catch (err) {
    return {
      success: false,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: { error: 'exception' },
      errors: [err instanceof Error ? err.message : String(err)],
    };
  }
}

// ============================================================================
// TEST: Simular tarea atrasada
// ============================================================================

async function testOverdueTask(
  supabase: SupabaseClient,
  params: { recipient_id?: string; dias_atraso?: number }
): Promise<TestResult> {
  const startTime = Date.now();
  const testName = 'overdue_task';
  const diasAtraso = params.dias_atraso || 3;
  
  try {
    const recipientId = params.recipient_id || await findTestRecipient(supabase);
    
    if (!recipientId) {
      return {
        success: false,
        test_name: testName,
        duration_ms: Date.now() - startTime,
        details: { error: 'no_recipient' },
        errors: ['No recipient found.'],
      };
    }
    
    // Configuración de escalamiento por defecto
    const mockConfig: NotificationConfig = {
      enabled: true,
      reglas: [
        { dias_atraso_min: 1, dias_atraso_max: 2, destinatarios: ['piletero'], canales: ['inapp'] },
        { dias_atraso_min: 3, dias_atraso_max: 6, destinatarios: ['piletero', 'supervisor'], canales: ['inapp', 'whatsapp'] },
        { dias_atraso_min: 7, dias_atraso_max: null, destinatarios: ['piletero', 'supervisor', 'admin'], canales: ['inapp', 'whatsapp', 'email'] },
      ],
    };
    
    // Encontrar regla aplicable
    const regla = mockConfig.reglas.find(r => {
      const minOk = diasAtraso >= r.dias_atraso_min;
      const maxOk = r.dias_atraso_max === null || diasAtraso <= r.dias_atraso_max;
      return minOk && maxOk;
    });
    
    if (!regla) {
      return {
        success: false,
        test_name: testName,
        duration_ms: Date.now() - startTime,
        details: { dias_atraso: diasAtraso, config: mockConfig },
        errors: ['No applicable rule for given dias_atraso'],
      };
    }
    
    // Solo usar inapp para evitar costos
    const testChannels: Channel[] = ['inapp'];
    
    const response = await fetch(`${getBaseUrl()}/functions/v1/notify`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${getServiceKey()}`,
      },
      body: JSON.stringify({
        recipient_id: recipientId,
        title: `🧪 Test: Tarea atrasada (${diasAtraso} días)`,
        body: `Simulación de tarea "Limpieza de skimmers" en Piscina Principal con ${diasAtraso} días de atraso. Regla aplicada: ${regla.destinatarios.join('+')} vía ${regla.canales.join('+')}.`,
        priority: diasAtraso >= 7 ? 'critical' : diasAtraso >= 3 ? 'high' : 'normal',
        channels: testChannels,
        category: 'task_overdue',
        data: {
          test: true,
          test_name: testName,
          dias_atraso: diasAtraso,
          regla_aplicada: regla,
          canales_reales: regla.canales,
          nota: 'En producción se usarían los canales de la regla',
        },
        source: 'test:overdue_task',
        source_ref: `test:tarea:${Date.now()}`,
        action_url: '/piscinas/99999/reportar',
      }),
    });
    
    const responseData = await response.json();
    
    return {
      success: response.ok && responseData.success,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: {
        recipient_id: recipientId,
        dias_atraso: diasAtraso,
        regla_aplicada: regla,
        canales_produccion: regla.canales,
        canales_test: testChannels,
        notification_id: responseData.notification_id,
      },
      errors: response.ok ? undefined : [responseData.error],
    };
    
  } catch (err) {
    return {
      success: false,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: { error: 'exception' },
      errors: [err instanceof Error ? err.message : String(err)],
    };
  }
}

// ============================================================================
// TEST: Escalamiento completo (1, 3, 7 días)
// ============================================================================

async function testEscalation(
  supabase: SupabaseClient,
  params: { recipient_id?: string }
): Promise<TestResult> {
  const startTime = Date.now();
  const testName = 'escalation_sequence';
  
  try {
    const recipientId = params.recipient_id || await findTestRecipient(supabase);
    
    if (!recipientId) {
      return {
        success: false,
        test_name: testName,
        duration_ms: Date.now() - startTime,
        details: { error: 'no_recipient' },
        errors: ['No recipient found.'],
      };
    }
    
    const diasTests = [1, 3, 7]; // Representan cada nivel de escalamiento
    const results: Array<{ dias: number; success: boolean; regla: string }> = [];
    
    for (const dias of diasTests) {
      const result = await testOverdueTask(supabase, { recipient_id: recipientId, dias_atraso: dias });
      results.push({
        dias,
        success: result.success,
        regla: (result.details as { regla_aplicada?: NotificationRule })?.regla_aplicada 
          ? `${((result.details as { regla_aplicada: NotificationRule }).regla_aplicada).destinatarios.join('+')} → ${((result.details as { regla_aplicada: NotificationRule }).regla_aplicada).canales.join('+')}`
          : 'N/A',
      });
      
      // Pequeña pausa entre notificaciones
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    
    const allSuccess = results.every(r => r.success);
    
    return {
      success: allSuccess,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: {
        recipient_id: recipientId,
        sequence: results,
        summary: {
          '1-2 días': 'piletero → inapp',
          '3-6 días': 'piletero+supervisor → inapp+whatsapp',
          '7+ días': 'piletero+supervisor+admin → inapp+whatsapp+email',
        },
      },
      errors: allSuccess ? undefined : ['Some escalation levels failed'],
    };
    
  } catch (err) {
    return {
      success: false,
      test_name: testName,
      duration_ms: Date.now() - startTime,
      details: { error: 'exception' },
      errors: [err instanceof Error ? err.message : String(err)],
    };
  }
}

// ============================================================================
// STATUS: Verificar configuración
// ============================================================================

async function getSystemStatus(supabase: SupabaseClient): Promise<TestResult> {
  const startTime = Date.now();
  const testName = 'system_status';
  
  const checks: Record<string, { ok: boolean; detail: string }> = {};
  
  // Check 1: Supabase connection
  try {
    const { count } = await supabase
      .schema('notifications')
      .from('notifications')
      .select('*', { count: 'exact', head: true });
    checks['supabase_connection'] = { ok: true, detail: `${count} notifications in DB` };
  } catch (err) {
    checks['supabase_connection'] = { ok: false, detail: String(err) };
  }
  
  // Check 2: Test recipient available
  const recipient = await findTestRecipient(supabase);
  checks['test_recipient'] = recipient 
    ? { ok: true, detail: `Found: ${recipient}` }
    : { ok: false, detail: 'No test recipient (create debug@debug.com)' };
  
  // Check 3: Templates exist
  try {
    const { data: templates } = await supabase
      .schema('notifications')
      .from('templates')
      .select('code')
      .eq('active', true);
    checks['templates'] = { 
      ok: (templates?.length || 0) > 0, 
      detail: templates?.map(t => t.code).join(', ') || 'None' 
    };
  } catch {
    checks['templates'] = { ok: false, detail: 'Could not fetch templates' };
  }
  
  // Check 4: Environment variables
  const envVars = ['SUPABASE_URL', 'SUPABASE_SERVICE_ROLE_KEY'];
  const missingEnv = envVars.filter(v => !Deno.env.get(v));
  checks['environment'] = missingEnv.length === 0
    ? { ok: true, detail: 'All required env vars present' }
    : { ok: false, detail: `Missing: ${missingEnv.join(', ')}` };
  
  // Check 5: External services (sin probar conexión real)
  const externalEnv = {
    push: !!Deno.env.get('FCM_SERVER_KEY'),
    email: !!Deno.env.get('SENDGRID_API_KEY') || !!Deno.env.get('RESEND_API_KEY'),
    whatsapp: !!Deno.env.get('TWILIO_ACCOUNT_SID'),
    sms: !!Deno.env.get('TWILIO_ACCOUNT_SID'),
  };
  checks['external_services'] = {
    ok: true, // No es crítico
    detail: `push:${externalEnv.push ? '✓' : '✗'} email:${externalEnv.email ? '✓' : '✗'} whatsapp:${externalEnv.whatsapp ? '✓' : '✗'} sms:${externalEnv.sms ? '✓' : '✗'}`,
  };
  
  const allOk = Object.values(checks).every(c => c.ok);
  
  return {
    success: allOk,
    test_name: testName,
    duration_ms: Date.now() - startTime,
    details: {
      checks,
      summary: allOk ? 'All systems operational' : 'Some checks failed',
    },
  };
}

// ============================================================================
// MAIN HANDLER
// ============================================================================

Deno.serve(async (req: Request) => {
  // CORS
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  const url = new URL(req.url);
  const path = url.pathname.split('/').pop() || '';
  
  // Parse body para POST
  let body: Record<string, unknown> = {};
  if (req.method === 'POST') {
    try {
      body = await req.json();
    } catch {
      // Ignorar si no hay body
    }
  }
  
  // También aceptar params por query string
  const params: Record<string, unknown> = { ...body };
  url.searchParams.forEach((value, key) => {
    if (key === 'dias_atraso') {
      params[key] = parseInt(value);
    } else {
      params[key] = value;
    }
  });
  
  let result: TestResult;
  
  try {
    switch (path) {
      case 'notify':
        result = await testNotifyDirect(supabase, params);
        break;
      
      case 'overdue':
        result = await testOverdueTask(supabase, params);
        break;
      
      case 'escalation':
        result = await testEscalation(supabase, params);
        break;
      
      case 'status':
        result = await getSystemStatus(supabase);
        break;
      
      default:
        return new Response(
          JSON.stringify({
            success: false,
            error: 'Unknown test endpoint',
            available_endpoints: [
              'GET  /status     - System status check',
              'POST /notify     - Test direct notification',
              'POST /overdue    - Test overdue task (dias_atraso=N)',
              'POST /escalation - Test all escalation levels',
            ],
            example_params: {
              recipient_id: 'uuid (optional, defaults to debug@debug.com)',
              dias_atraso: 'number (for /overdue)',
              channels: '["inapp", "push", ...] (for /notify)',
            },
          }),
          { status: 404, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        );
    }
    
    return new Response(
      JSON.stringify(result),
      { 
        status: result.success ? 200 : 500, 
        headers: { ...corsHeaders, 'Content-Type': 'application/json' } 
      }
    );
    
  } catch (error) {
    return new Response(
      JSON.stringify({
        success: false,
        test_name: 'unknown',
        duration_ms: 0,
        errors: [error instanceof Error ? error.message : 'Internal error'],
      }),
      { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
});
