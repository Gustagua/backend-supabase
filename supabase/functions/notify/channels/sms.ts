/**
 * CANAL: SMS
 * 
 * Envía SMS via Twilio.
 * Canal de último recurso para notificaciones críticas.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel } from "../../_shared/notification-types.ts";

export class SMSHandler extends BaseChannelHandler {
  readonly channel: Channel = 'sms';
  
  async send(
    supabase: SupabaseClient,
    _notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    // 1. Obtener número de teléfono
    const phoneNumber = await this.getPhoneNumber(supabase, payload.recipient_id);
    
    if (!phoneNumber) {
      return this.skipped('No phone number configured');
    }
    
    // 2. Verificar configuración de Twilio
    const accountSid = Deno.env.get('TWILIO_ACCOUNT_SID');
    const authToken = Deno.env.get('TWILIO_AUTH_TOKEN');
    const fromNumber = Deno.env.get('TWILIO_SMS_FROM');
    
    if (!accountSid || !authToken || !fromNumber) {
      console.log(`[SMS] Twilio not configured. Would send to ${phoneNumber}: ${payload.title}`);
      return this.skipped('Twilio SMS not configured');
    }
    
    // 3. Enviar via Twilio
    try {
      // SMS tiene límite de 160 caracteres para 1 segmento
      // Truncamos el mensaje para evitar costos excesivos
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
            From: fromNumber,
            To: phoneNumber,
            Body: message,
          }),
        }
      );
      
      if (!response.ok) {
        const error = await response.json();
        console.error('[SMS] Twilio error:', error);
        return this.failed(`Twilio error: ${error.message || response.status}`);
      }
      
      const result = await response.json();
      return this.success(result.sid);
      
    } catch (err) {
      console.error('[SMS] Error:', err);
      return this.failed(err instanceof Error ? err.message : 'Unknown error');
    }
  }
  
  async isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean> {
    const phone = await this.getPhoneNumber(supabase, userId);
    return phone !== null;
  }
  
  private async getPhoneNumber(supabase: SupabaseClient, userId: string): Promise<string | null> {
    // Usar teléfono del perfil de worker
    const { data: profile } = await supabase
      .schema('worker')
      .from('profiles')
      .select('telefono')
      .eq('id', userId)
      .single();
    
    return profile?.telefono || null;
  }
  
  private formatMessage(payload: NotificationPayload): string {
    // SMS es costoso y tiene límite, mantenemos el mensaje corto
    const maxLength = 160;
    const message = `GUSTAGUA: ${payload.title} - ${payload.body}`;
    
    if (message.length <= maxLength) {
      return message;
    }
    
    // Truncar con elipsis
    return message.substring(0, maxLength - 3) + '...';
  }
}

// Singleton export
export const smsHandler = new SMSHandler();
