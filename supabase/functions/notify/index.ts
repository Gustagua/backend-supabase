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
  Channel,
  ChannelResult,
  NotificationPayload,
  TemplatePayload,
  BatchPayload,
  NotifyResponse,
} from "../_shared/notification-types.ts";

import { getHandler, isValidChannel } from "./channels/index.ts";

// ============================================================================
// CORS
// ============================================================================

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// CORE FUNCTIONS
// ============================================================================

/**
 * Crea la notificación en la DB y la distribuye a los canales.
 */
async function createAndSendNotification(
  supabase: SupabaseClient,
  payload: NotificationPayload
): Promise<NotifyResponse> {
  const channels = payload.channels || ['inapp'];
  
  // 1. Insertar notificación en la DB
  const { data: notification, error: insertError } = await supabase
    .schema('notifications')
    .from('notifications')
    .insert({
      recipient_id: payload.recipient_id,
      title: payload.title,
      body: payload.body,
      priority: payload.priority || 'normal',
      channels: channels,
      category: payload.category,
      action_url: payload.action_url,
      data: payload.data || {},
      source: payload.source,
      source_ref: payload.source_ref,
      status: 'processing',
      processed_at: new Date().toISOString(),
    })
    .select('id')
    .single();
  
  if (insertError || !notification) {
    console.error('Error inserting notification:', insertError);
    return { success: false, error: insertError?.message || 'Insert failed' };
  }
  
  const notificationId = notification.id;
  
  // 2. Distribuir a cada canal usando los handlers modulares
  const channelResults = await sendToChannels(
    supabase,
    notificationId,
    payload,
    channels
  );
  
  // 3. Calcular estado final
  const successCount = channelResults.filter(r => 
    r.status === 'sent' || r.status === 'delivered'
  ).length;
  const failCount = channelResults.filter(r => r.status === 'failed').length;
  
  let finalStatus: string;
  if (failCount === 0 && successCount > 0) {
    finalStatus = 'sent';
  } else if (successCount > 0) {
    finalStatus = 'partial';
  } else {
    finalStatus = 'failed';
  }
  
  // 4. Actualizar estado de la notificación
  await supabase
    .schema('notifications')
    .from('notifications')
    .update({
      status: finalStatus,
      completed_at: new Date().toISOString(),
    })
    .eq('id', notificationId);
  
  return {
    success: successCount > 0,
    notification_id: notificationId,
    channel_results: channelResults,
  };
}

/**
 * Envía a todos los canales especificados usando los handlers modulares.
 */
async function sendToChannels(
  supabase: SupabaseClient,
  notificationId: number,
  payload: NotificationPayload,
  channels: Channel[]
): Promise<ChannelResult[]> {
  const results: ChannelResult[] = [];
  
  for (const channel of channels) {
    // Obtener el handler del registro
    const handler = getHandler(channel);
    
    if (!handler) {
      const result: ChannelResult = {
        channel,
        status: 'failed',
        error: `Unknown channel: ${channel}`,
      };
      results.push(result);
      await recordDelivery(supabase, notificationId, result);
      continue;
    }
    
    try {
      // Llamar al método send() del handler
      const result = await handler.send(supabase, notificationId, payload);
      results.push(result);
      
      // Registrar el intento de delivery
      await recordDelivery(supabase, notificationId, result);
      
    } catch (err) {
      const errorMsg = err instanceof Error ? err.message : 'Unknown error';
      const result: ChannelResult = {
        channel,
        status: 'failed',
        error: errorMsg,
      };
      results.push(result);
      await recordDelivery(supabase, notificationId, result);
    }
  }
  
  return results;
}

/**
 * Registra el resultado de un delivery en la tabla de tracking.
 */
async function recordDelivery(
  supabase: SupabaseClient,
  notificationId: number,
  result: ChannelResult
): Promise<void> {
  try {
    await supabase
      .schema('notifications')
      .from('notification_deliveries')
      .insert({
        notification_id: notificationId,
        channel: result.channel,
        status: result.status,
        provider_id: result.provider_id,
        last_error: result.error,
        attempts: 1,
        sent_at: result.status === 'sent' || result.status === 'delivered'
          ? new Date().toISOString()
          : null,
      });
  } catch (err) {
    console.error(`Failed to record delivery for ${result.channel}:`, err);
  }
}

/**
 * Envía notificación usando un template predefinido.
 */
async function sendFromTemplate(
  supabase: SupabaseClient,
  payload: TemplatePayload
): Promise<NotifyResponse> {
  // Usar la función SQL que hace el reemplazo de variables
  const { data, error } = await supabase.rpc('notifications.create_from_template', {
    p_template_code: payload.template_code,
    p_recipient_id: payload.recipient_id,
    p_variables: payload.variables || {},
    p_channels: payload.channels || null,
    p_priority: payload.priority || null,
    p_source: payload.source || null,
    p_source_ref: payload.source_ref || null,
    p_action_url: payload.action_url || null,
  });
  
  if (error) {
    console.error('Error creating from template:', error);
    return { success: false, error: error.message };
  }
  
  const notificationId = data as number;
  
  // Obtener la notificación creada
  const { data: notification, error: fetchError } = await supabase
    .schema('notifications')
    .from('notifications')
    .select('*')
    .eq('id', notificationId)
    .single();
  
  if (fetchError || !notification) {
    return { success: false, error: 'Failed to fetch created notification' };
  }
  
  // Marcar como processing
  await supabase
    .schema('notifications')
    .from('notifications')
    .update({ status: 'processing', processed_at: new Date().toISOString() })
    .eq('id', notificationId);
  
  // Distribuir a canales
  const channels = notification.channels as Channel[];
  const notificationPayload: NotificationPayload = {
    recipient_id: notification.recipient_id,
    title: notification.title,
    body: notification.body,
    priority: notification.priority,
    channels: channels,
    category: notification.category,
    action_url: notification.action_url,
    data: notification.data,
  };
  
  const channelResults = await sendToChannels(
    supabase,
    notificationId,
    notificationPayload,
    channels
  );
  
  // Calcular y actualizar estado final
  const successCount = channelResults.filter(r => 
    r.status === 'sent' || r.status === 'delivered'
  ).length;
  const failCount = channelResults.filter(r => r.status === 'failed').length;
  
  const finalStatus = failCount === 0 && successCount > 0 ? 'sent'
    : successCount > 0 ? 'partial'
    : 'failed';
  
  await supabase
    .schema('notifications')
    .from('notifications')
    .update({ status: finalStatus, completed_at: new Date().toISOString() })
    .eq('id', notificationId);
  
  return {
    success: successCount > 0,
    notification_id: notificationId,
    channel_results: channelResults,
  };
}

/**
 * Envía múltiples notificaciones en batch.
 */
async function sendBatch(
  supabase: SupabaseClient,
  payload: BatchPayload
): Promise<NotifyResponse> {
  const notificationIds: number[] = [];
  const errors: string[] = [];
  
  for (const notification of payload.notifications) {
    const result = await createAndSendNotification(supabase, notification);
    
    if (result.notification_id) {
      notificationIds.push(result.notification_id);
    }
    if (!result.success && result.error) {
      errors.push(result.error);
    }
  }
  
  return {
    success: notificationIds.length > 0,
    notification_ids: notificationIds,
    error: errors.length > 0 ? errors.join('; ') : undefined,
  };
}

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
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : 'Internal error' 
      }),
      { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
    );
  }
});
