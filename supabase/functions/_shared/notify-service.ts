/**
 * SERVICIO CORE DE NOTIFICACIONES
 *
 * Lógica de negocio para crear, distribuir y registrar notificaciones.
 * Importado por notify/index.ts (HTTP), notify-ingreso, check-overdue-tasks,
 * check-overdue-visits, y test-notifications.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import {
  Channel,
  ChannelResult,
  NotificationPayload,
  TemplatePayload,
  BatchPayload,
  NotifyResponse,
} from "./notification-types.ts";
import { getHandler } from "../notify/channels/index.ts";

/**
 * Crea la notificación en la DB y la distribuye a los canales.
 */
export async function createAndSendNotification(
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

  const allFailed = successCount === 0;
  return {
    success: !allFailed,
    notification_id: notificationId,
    channel_results: channelResults,
    ...(allFailed && {
      error: channelResults
        .map(r => `${r.channel}: ${r.error ?? r.status}`)
        .join('; '),
    }),
  };
}

/**
 * Envía a todos los canales especificados usando los handlers modulares.
 */
export async function sendToChannels(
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
export async function recordDelivery(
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
export async function sendFromTemplate(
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

  // Obtener solo los campos necesarios de la notificación creada
  const { data: notification, error: fetchError } = await supabase
    .schema('notifications')
    .from('notifications')
    .select('recipient_id, title, body, priority, channels, category, action_url, data')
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

  const allFailed = successCount === 0;
  return {
    success: !allFailed,
    notification_id: notificationId,
    channel_results: channelResults,
    ...(allFailed && {
      error: channelResults
        .map(r => `${r.channel}: ${r.error ?? r.status}`)
        .join('; '),
    }),
  };
}

/**
 * Envía múltiples notificaciones en batch.
 */
export async function sendBatch(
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
    if (!result.success) {
      const errMsg = result.error
        ?? result.channel_results
          ?.map(r => `${r.channel}: ${r.error ?? r.status}`)
          .join('; ')
        ?? 'All channels failed';
      errors.push(errMsg);
    }
  }

  return {
    success: notificationIds.length > 0,
    notification_ids: notificationIds,
    error: errors.length > 0 ? errors.join('; ') : undefined,
  };
}
