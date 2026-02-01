/**
 * CANAL: PUSH NOTIFICATIONS
 * 
 * Envía push notifications via Firebase Cloud Messaging (FCM).
 * Requiere que el usuario tenga un push_token guardado en user_preferences.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel } from "../../_shared/notification-types.ts";

export class PushHandler extends BaseChannelHandler {
  readonly channel: Channel = 'push';
  
  async send(
    supabase: SupabaseClient,
    _notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    // 1. Obtener push token del usuario
    const pushToken = await this.getPushToken(supabase, payload.recipient_id);
    
    if (!pushToken) {
      return this.skipped('No push token configured');
    }
    
    // 2. Enviar via FCM
    // TODO: Implementar cuando se configure Firebase
    const fcmServerKey = Deno.env.get('FCM_SERVER_KEY');
    
    if (!fcmServerKey) {
      console.log(`[PUSH] FCM not configured. Would send to ${payload.recipient_id}: ${payload.title}`);
      return this.skipped('FCM not configured');
    }
    
    try {
      const response = await fetch('https://fcm.googleapis.com/fcm/send', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Authorization': `key=${fcmServerKey}`,
        },
        body: JSON.stringify({
          to: pushToken,
          notification: {
            title: payload.title,
            body: payload.body,
            click_action: payload.action_url,
          },
          data: {
            category: payload.category,
            action_url: payload.action_url,
            ...payload.data,
          },
          priority: payload.priority === 'critical' ? 'high' : 'normal',
        }),
      });
      
      if (!response.ok) {
        const error = await response.text();
        console.error('[PUSH] FCM error:', error);
        return this.failed(`FCM error: ${response.status}`);
      }
      
      const result = await response.json();
      
      if (result.success === 1) {
        return this.success(result.multicast_id?.toString());
      } else {
        return this.failed(result.results?.[0]?.error || 'FCM delivery failed');
      }
      
    } catch (err) {
      console.error('[PUSH] Error:', err);
      return this.failed(err instanceof Error ? err.message : 'Unknown error');
    }
  }
  
  async isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean> {
    const token = await this.getPushToken(supabase, userId);
    return token !== null;
  }
  
  private async getPushToken(supabase: SupabaseClient, userId: string): Promise<string | null> {
    const { data } = await supabase
      .schema('notifications')
      .from('user_preferences')
      .select('push_token')
      .eq('user_id', userId)
      .single();
    
    return data?.push_token || null;
  }
}

// Singleton export
export const pushHandler = new PushHandler();
