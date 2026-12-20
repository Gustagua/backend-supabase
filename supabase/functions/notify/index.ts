/**
 * GESTOR PRINCIPAL DE NOTIFICACIONES (MODULAR)
 * 
 * Recibe notificaciones y las distribuye a los canales configurados.
 * 
 * Endpoints:
 *   POST /notify - Enviar notificación directa
 *   POST /notify/batch - Enviar múltiples notificaciones
 *   POST /notify/template - Enviar usando template predefinido
 * 
 * Arquitectura:
 *   - Este archivo solo orquesta el flujo
 *   - Cada canal tiene su propio módulo en ./channels/
 *   - Los canales implementan la interfaz Sendable
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";

import {
  NotificationPayload,
  TemplatePayload,
  BatchPayload,
} from "../_shared/notification-types.ts";

import { isValidChannel } from "./channels/index.ts";
import { createAndSendNotification, sendFromTemplate, sendBatch } from "../_shared/notify-service.ts";
import { requireServerCaller } from "../_shared/auth.ts";
import { reportError } from "../_shared/error-reporter.ts";

// ============================================================================
// CORS
// ============================================================================

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// REQUEST HANDLERS
// ============================================================================

async function handleNotify(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const payload = body as NotificationPayload;
  
  // Validación básica
  if (!payload.recipient_id || !payload.title || !payload.body) {
    return new Response(
      JSON.stringify({ success: false, error: 'Missing required fields: recipient_id, title, body' }),
      { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
  
  // Validar canales si se especifican
  if (payload.channels) {
    for (const channel of payload.channels) {
      if (!isValidChannel(channel)) {
        return new Response(
          JSON.stringify({ success: false, error: `Invalid channel: ${channel}` }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        );
      }
    }
  }
  
  const result = await createAndSendNotification(supabase, payload);
  
  return new Response(
    JSON.stringify(result),
    { 
      status: result.success ? 200 : 500, 
      headers: { ...corsHeaders, 'Content-Type': 'application/json' } 
    }
  );
}

async function handleTemplate(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const payload = body as TemplatePayload;
  
  if (!payload.template_code || !payload.recipient_id) {
    return new Response(
      JSON.stringify({ success: false, error: 'Missing required fields: template_code, recipient_id' }),
      { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
  
  const result = await sendFromTemplate(supabase, payload);
  
  return new Response(
    JSON.stringify(result),
    { 
      status: result.success ? 200 : 500, 
      headers: { ...corsHeaders, 'Content-Type': 'application/json' } 
    }
  );
}

async function handleBatch(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const payload = body as BatchPayload;
  
  if (!payload.notifications || !Array.isArray(payload.notifications)) {
    return new Response(
      JSON.stringify({ success: false, error: 'Missing notifications array' }),
      { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
  
  const result = await sendBatch(supabase, payload);
  
  return new Response(
    JSON.stringify(result),
    { 
      status: result.success ? 200 : 207, // 207 Multi-Status if partial
      headers: { ...corsHeaders, 'Content-Type': 'application/json' } 
    }
  );
}

// ============================================================================
// MAIN HANDLER
// ============================================================================

Deno.serve(async (req: Request) => {
  // CORS preflight
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  // Solo el servidor (service role o secreto de cron): G-03.
  const denied = requireServerCaller(req);
  if (denied) return denied;
  
  // Solo POST
  if (req.method !== 'POST') {
    return new Response(
      JSON.stringify({ success: false, error: 'Method not allowed' }),
      { status: 405, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
  
  // Inicializar Supabase
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const supabase = createClient(supabaseUrl, serviceKey);
  
  // Parse body
  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return new Response(
      JSON.stringify({ success: false, error: 'Invalid JSON body' }),
      { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
  
  // Router basado en path
  const url = new URL(req.url);
  const path = url.pathname.split('/').pop() || '';
  
  try {
    switch (path) {
      case 'notify':
      case '':
        return await handleNotify(supabase, body);
      
      case 'template':
        return await handleTemplate(supabase, body);
      
      case 'batch':
        return await handleBatch(supabase, body);
      
      default:
        return new Response(
          JSON.stringify({ success: false, error: `Unknown endpoint: ${path}` }),
          { status: 404, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        );
    }
  } catch (error) {
    console.error('Handler error:', error);
    await reportError(error, { function: 'notify', req });
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : 'Internal error' 
      }),
      { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
});
