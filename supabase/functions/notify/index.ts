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

import { createAndSendNotification, sendFromTemplate, sendBatch } from "../_shared/notify-service.ts";
import { requireServerCaller } from "../_shared/auth.ts";
import { reportError } from "../_shared/error-reporter.ts";
import { conCors } from "../_shared/cors.ts";
import { leerJson, validar } from "../_shared/validation.ts";
import { loteSchema, notificacionSchema, plantillaSchema } from "./schema.ts";

// ============================================================================
// CORS
// ============================================================================

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30).
const corsHeaders = {
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// REQUEST HANDLERS
// ============================================================================

function respuestaJson(cuerpo: unknown, status: number): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

function pedidoInvalido(error: string): Response {
  return respuestaJson({ success: false, error }, 400);
}

async function handleNotify(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const valido = validar(notificacionSchema, body);
  if (!valido.ok) return pedidoInvalido(valido.error);

  const result = await createAndSendNotification(supabase, valido.value);
  return respuestaJson(result, result.success ? 200 : 500);
}

async function handleTemplate(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const valido = validar(plantillaSchema, body);
  if (!valido.ok) return pedidoInvalido(valido.error);

  const result = await sendFromTemplate(supabase, valido.value);
  return respuestaJson(result, result.success ? 200 : 500);
}

async function handleBatch(supabase: SupabaseClient, body: unknown): Promise<Response> {
  const valido = validar(loteSchema, body);
  if (!valido.ok) return pedidoInvalido(valido.error);

  const result = await sendBatch(supabase, valido.value);
  return respuestaJson(result, result.success ? 200 : 207); // 207 Multi-Status si es parcial
}

// ============================================================================
// MAIN HANDLER
// ============================================================================

Deno.serve(conCors(async (req: Request) => {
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
  const json = await leerJson(req);
  if (!json.ok) return pedidoInvalido(json.error);
  const body = json.value;
  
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
}));
