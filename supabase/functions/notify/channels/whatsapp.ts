/**
 * CANAL: WHATSAPP
 * 
 * Envía mensajes via WhatsApp Business API (Twilio).
 * Requiere número de WhatsApp en user_preferences.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel } from "../../_shared/notification-types.ts";

export class WhatsAppHandler extends BaseChannelHandler {
  readonly channel: Channel = 'whatsapp';
  
  async send(
    supabase: SupabaseClient,
    _notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    // 1. Obtener número de WhatsApp del usuario
    const phoneNumber = await this.getWhatsAppNumber(supabase, payload.recipient_id);
    
    if (!phoneNumber) {
      return this.skipped('No WhatsApp number configured');
    }
    
    // 2. Verificar configuración de Twilio
    const accountSid = Deno.env.get('TWILIO_ACCOUNT_SID');
    const authToken = Deno.env.get('TWILIO_AUTH_TOKEN');
    const fromNumber = Deno.env.get('TWILIO_WHATSAPP_FROM');
    
    if (!accountSid || !authToken || !fromNumber) {
      console.log(`[WHATSAPP] Twilio not configured. Would send to ${phoneNumber}: ${payload.title}`);
      return this.skipped('Twilio not configured');
    }
    
    // 3. Enviar via Twilio
    try {
      const message = this.formatMessage(payload);
      
      const response = await fetch(
        `https://api.twilio.com/2010-04-01/Accounts/${accountSid}/Messages.json`,
        {
          method: 'POST',
          headers: {
            'Authorization': `Basic ${btoa(`${accountSid}:${authToken}`)}`,
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: new URLSearchParams({
            From: `whatsapp:${fromNumber}`,
            To: `whatsapp:${phoneNumber}`,
            Body: message,
          }),
        }
      );
      
      if (!response.ok) {
        const error = await response.json();
        console.error('[WHATSAPP] Twilio error:', error);
        return this.failed(`Twilio error: ${error.message || response.status}`);
      }
      
      const result = await response.json();
      return this.success(result.sid);
      
    } catch (err) {
      console.error('[WHATSAPP] Error:', err);
      return this.failed(err instanceof Error ? err.message : 'Unknown error');
    }
  }
  
  async isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean> {
    const phone = await this.getWhatsAppNumber(supabase, userId);
    return phone !== null;
  }
  
  private async getWhatsAppNumber(supabase: SupabaseClient, userId: string): Promise<string | null> {
    // Primero buscar en preferencias de notificación
    const { data: prefs } = await supabase
      .schema('notifications')
      .from('user_preferences')
      .select('whatsapp_number')
      .eq('user_id', userId)
      .single();
    
    if (prefs?.whatsapp_number) {
      return prefs.whatsapp_number;
    }
    
    // Fallback: teléfono del perfil de worker
    const { data: profile } = await supabase
      .schema('worker')
      .from('profiles')
      .select('telefono')
      .eq('id', userId)
      .single();
    
    return profile?.telefono || null;
  }
  
  private formatMessage(payload: NotificationPayload): string {
    // WhatsApp permite formato básico:
    // *bold*, _italic_, ~strikethrough~, ```monospace```
    let message = `*${payload.title}*\n\n${payload.body}`;
    
    if (payload.action_url) {
      message += `\n\n📱 Ver en la app: ${payload.action_url}`;
    }
    
    return message;
  }
}

// Singleton export
export const whatsAppHandler = new WhatsAppHandler();
