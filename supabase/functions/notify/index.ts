/**
 * GESTOR PRINCIPAL DE NOTIFICACIONES
 * 
 * Recibe notificaciones y las distribuye a los canales configurados.
 * 
 * Endpoints:
 *   POST /notify - Enviar notificación
 *   POST /notify/batch - Enviar múltiples notificaciones
 *   POST /notify/template - Enviar usando template
 * 
 * Esta función es el punto de entrada único para todas las notificaciones.
 * Los workers (como check-overdue-tasks) llaman aquí, no a los canales directamente.
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient, SupabaseClient } from "jsr:@supabase/supabase-js@2";

// ============================================================================
// TYPES
// ============================================================================

type Priority = 'low' | 'normal' | 'high' | 'critical';
type Channel = 'inapp' | 'push' | 'email' | 'whatsapp' | 'sms';
type DeliveryStatus = 'pending' | 'sent' | 'delivered' | 'read' | 'failed' | 'skipped';

interface NotificationPayload {
  recipient_id: string;
  title: string;
  body: string;
  priority?: Priority;
  channels?: Channel[];
  category?: string;
  action_url?: string;
  data?: Record<string, unknown>;
  source?: string;
  source_ref?: string;
}

interface TemplatePayload {
  template_code: string;
  recipient_id: string;
  variables?: Record<string, string>;
  channels?: Channel[];
  priority?: Priority;
  source?: string;
  source_ref?: string;
  action_url?: string;
}

interface BatchPayload {
  notifications: NotificationPayload[];
}

interface ChannelResult {
  channel: Channel;
  status: DeliveryStatus;
  provider_id?: string;
  error?: string;
}

interface NotifyResponse {
  success: boolean;
  notification_id?: number;
  notification_ids?: number[];
  channel_results?: ChannelResult[];
  error?: string;
}

// ============================================================================
// CORS
// ============================================================================

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

// ============================================================================
// CHANNEL HANDLERS
// ============================================================================

/**
 * Handlers para cada canal. Cada uno sabe cómo enviar por su medio.
 * En producción, estos llamarían a APIs externas (Twilio, SendGrid, Firebase, etc.)
 */

async function sendInApp(
  _supabase: SupabaseClient,
  notificationId: number,
  _payload: NotificationPayload
): Promise<ChannelResult> {
  // InApp es especial: la notificación ya está en la DB, solo marcamos como enviada
  // El cliente la lee con notifications.get_unread()
  return {
    channel: 'inapp',
    status: 'sent',
    provider_id: `inapp_${notificationId}`,
  };
}

async function sendPush(
  _supabase: SupabaseClient,
  _notificationId: number,
  payload: NotificationPayload
): Promise<ChannelResult> {
  // TODO: Implementar con Firebase Cloud Messaging
  // Por ahora simulamos éxito
  console.log(`[PUSH] Would send to ${payload.recipient_id}: ${payload.title}`);
  
  // En producción:
  // const fcmToken = await getUserPushToken(supabase, payload.recipient_id);
  // if (!fcmToken) return { channel: 'push', status: 'skipped' };
  // const response = await sendToFCM(fcmToken, payload);
  
  return {
    channel: 'push',
    status: 'skipped', // Skipped hasta implementar
  };
}

async function sendEmail(
  _supabase: SupabaseClient,
  _notificationId: number,
  payload: NotificationPayload
): Promise<ChannelResult> {
  // TODO: Implementar con SendGrid/Resend/etc
  console.log(`[EMAIL] Would send to ${payload.recipient_id}: ${payload.title}`);
  
  // En producción:
  // const email = await getUserEmail(supabase, payload.recipient_id);
  // if (!email) return { channel: 'email', status: 'skipped' };
  // const response = await sendWithSendGrid(email, payload);
  
  return {
    channel: 'email',
    status: 'skipped', // Skipped hasta implementar
  };
}

async function sendWhatsApp(
  _supabase: SupabaseClient,
  _notificationId: number,
  payload: NotificationPayload
): Promise<ChannelResult> {
  // TODO: Implementar con WhatsApp Business API / Twilio
  console.log(`[WHATSAPP] Would send to ${payload.recipient_id}: ${payload.title}`);
  
  // En producción:
  // const phone = await getUserWhatsAppNumber(supabase, payload.recipient_id);
  // if (!phone) return { channel: 'whatsapp', status: 'skipped' };
  // const response = await sendWithTwilio(phone, payload);
  
  return {
    channel: 'whatsapp',
    status: 'skipped', // Skipped hasta implementar
  };
}

async function sendSMS(
  _supabase: SupabaseClient,
  _notificationId: number,
  payload: NotificationPayload
): Promise<ChannelResult> {
  // TODO: Implementar con Twilio SMS
  console.log(`[SMS] Would send to ${payload.recipient_id}: ${payload.title}`);
  
  return {
    channel: 'sms',
    status: 'skipped',
  };
}

const channelHandlers: Record<Channel, typeof sendInApp> = {
  inapp: sendInApp,
  push: sendPush,
  email: sendEmail,
  whatsapp: sendWhatsApp,
  sms: sendSMS,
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
    .from('notifications.notifications')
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
  
  // 2. Distribuir a cada canal
  const channelResults: ChannelResult[] = [];
  let successCount = 0;
  let failCount = 0;
  
  for (const channel of channels) {
    const handler = channelHandlers[channel];
    if (!handler) {
      channelResults.push({ channel, status: 'failed', error: 'Unknown channel' });
      failCount++;
      continue;
    }
    
    try {
      const result = await handler(supabase, notificationId, payload);
      channelResults.push(result);
      
      // Registrar delivery
      await supabase.from('notifications.notification_deliveries').insert({
        notification_id: notificationId,
        channel: channel,
        status: result.status,
        provider_id: result.provider_id,
        last_error: result.error,
        attempts: 1,
        sent_at: result.status === 'sent' || result.status === 'delivered' 
          ? new Date().toISOString() 
          : null,
      });
      
      if (result.status === 'sent' || result.status === 'delivered') {
        successCount++;
      } else if (result.status === 'failed') {
        failCount++;
      }
    } catch (err) {
      const errorMsg = err instanceof Error ? err.message : 'Unknown error';
      channelResults.push({ channel, status: 'failed', error: errorMsg });
      failCount++;
      
      await supabase.from('notifications.notification_deliveries').insert({
        notification_id: notificationId,
        channel: channel,
        status: 'failed',
        last_error: errorMsg,
        attempts: 1,
      });
    }
  }
  
  // 3. Actualizar estado final de la notificación
  let finalStatus: string;
  if (failCount === 0 && successCount > 0) {
    finalStatus = 'sent';
  } else if (successCount > 0) {
    finalStatus = 'partial';
  } else {
    finalStatus = 'failed';
  }
  
  await supabase
    .from('notifications.notifications')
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
 * Envía notificación usando un template predefinido.
 */
async function sendFromTemplate(
  supabase: SupabaseClient,
  payload: TemplatePayload
): Promise<NotifyResponse> {
  // Usar la función SQL que ya hace el reemplazo de variables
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
  
  // Obtener la notificación creada para distribuir
  const { data: notification, error: fetchError } = await supabase
    .from('notifications.notifications')
    .select('*')
    .eq('id', notificationId)
    .single();
  
  if (fetchError || !notification) {
    return { success: false, error: 'Failed to fetch created notification' };
  }
  
  // Actualizar a processing
  await supabase
    .from('notifications.notifications')
    .update({ status: 'processing', processed_at: new Date().toISOString() })
    .eq('id', notificationId);
  
  // Distribuir a canales
  const channels = notification.channels as Channel[];
  const channelResults: ChannelResult[] = [];
  let successCount = 0;
  let failCount = 0;
  
  for (const channel of channels) {
    const handler = channelHandlers[channel];
    if (!handler) continue;
    
    try {
      const result = await handler(supabase, notificationId, {
        recipient_id: notification.recipient_id,
        title: notification.title,
        body: notification.body,
        priority: notification.priority,
        channels: channels,
        category: notification.category,
        action_url: notification.action_url,
        data: notification.data,
      });
      
      channelResults.push(result);
      
      await supabase.from('notifications.notification_deliveries').insert({
        notification_id: notificationId,
        channel: channel,
        status: result.status,
        provider_id: result.provider_id,
        last_error: result.error,
        attempts: 1,
        sent_at: result.status === 'sent' ? new Date().toISOString() : null,
      });
      
      if (result.status === 'sent' || result.status === 'delivered') successCount++;
      else if (result.status === 'failed') failCount++;
    } catch (err) {
      failCount++;
    }
  }
  
  // Actualizar estado final
  const finalStatus = failCount === 0 && successCount > 0 ? 'sent' 
    : successCount > 0 ? 'partial' 
    : 'failed';
  
  await supabase
    .from('notifications.notifications')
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
  const results: number[] = [];
  const errors: string[] = [];
  
  for (const notif of payload.notifications) {
    const result = await createAndSendNotification(supabase, notif);
    if (result.success && result.notification_id) {
      results.push(result.notification_id);
    } else {
      errors.push(result.error || 'Unknown error');
    }
  }
  
  return {
    success: results.length > 0,
    notification_ids: results,
    error: errors.length > 0 ? errors.join('; ') : undefined,
  };
}

// ============================================================================
// MAIN HANDLER
// ============================================================================

Deno.serve(async (req: Request) => {
  // CORS preflight
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  
  try {
    // Verificar método
    if (req.method !== "POST") {
      return new Response(
        JSON.stringify({ success: false, error: "Method not allowed" }),
        { status: 405, headers: { ...corsHeaders, "Content-Type": "application/json" } }
      );
    }
    
    // Crear cliente Supabase con service role para acceso completo
    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const supabase = createClient(supabaseUrl, serviceKey);
    
    // Obtener path del URL
    const url = new URL(req.url);
    const path = url.pathname.split('/').pop();
    
    // Parsear body
    const body = await req.json();
    
    let response: NotifyResponse;
    
    switch (path) {
      case 'template':
        // POST /notify/template
        response = await sendFromTemplate(supabase, body as TemplatePayload);
        break;
        
      case 'batch':
        // POST /notify/batch
        response = await sendBatch(supabase, body as BatchPayload);
        break;
        
      default:
        // POST /notify (default)
        response = await createAndSendNotification(supabase, body as NotificationPayload);
    }
    
    return new Response(
      JSON.stringify(response),
      { 
        status: response.success ? 200 : 400, 
        headers: { ...corsHeaders, "Content-Type": "application/json" } 
      }
    );
    
  } catch (error) {
    console.error("Error in notify function:", error);
    return new Response(
      JSON.stringify({ 
        success: false, 
        error: error instanceof Error ? error.message : "Internal error" 
      }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});
