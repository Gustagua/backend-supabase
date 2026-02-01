/**
 * CANAL: EMAIL
 * 
 * Envía emails via SendGrid, Resend u otro proveedor.
 * El usuario debe tener email en su perfil o en user_preferences.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel } from "../../_shared/notification-types.ts";

export class EmailHandler extends BaseChannelHandler {
  readonly channel: Channel = 'email';
  
  async send(
    supabase: SupabaseClient,
    _notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    // 1. Obtener email del usuario
    const email = await this.getEmail(supabase, payload.recipient_id);
    
    if (!email) {
      return this.skipped('No email configured');
    }
    
    // 2. Determinar proveedor y enviar
    const sendgridKey = Deno.env.get('SENDGRID_API_KEY');
    const resendKey = Deno.env.get('RESEND_API_KEY');
    
    if (sendgridKey) {
      return await this.sendWithSendGrid(sendgridKey, email, payload);
    } else if (resendKey) {
      return await this.sendWithResend(resendKey, email, payload);
    } else {
      console.log(`[EMAIL] No provider configured. Would send to ${email}: ${payload.title}`);
      return this.skipped('Email provider not configured');
    }
  }
  
  async isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean> {
    const email = await this.getEmail(supabase, userId);
    return email !== null;
  }
  
  private async getEmail(supabase: SupabaseClient, userId: string): Promise<string | null> {
    // Primero buscar en preferencias de notificación (email alternativo)
    const { data: prefs } = await supabase
      .schema('notifications')
      .from('user_preferences')
      .select('email_address')
      .eq('user_id', userId)
      .single();
    
    if (prefs?.email_address) {
      return prefs.email_address;
    }
    
    // Fallback: email del perfil de worker
    const { data: profile } = await supabase
      .schema('worker')
      .from('profiles')
      .select('email')
      .eq('id', userId)
      .single();
    
    if (profile?.email) {
      return profile.email;
    }
    
    // Último fallback: email de auth.users
    const { data: authUser } = await supabase
      .auth.admin.getUserById(userId);
    
    return authUser?.user?.email || null;
  }
  
  private async sendWithSendGrid(
    apiKey: string,
    toEmail: string,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    const fromEmail = Deno.env.get('EMAIL_FROM') || 'notificaciones@gustagua.com';
    
    try {
      const response = await fetch('https://api.sendgrid.com/v3/mail/send', {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          personalizations: [{ to: [{ email: toEmail }] }],
          from: { email: fromEmail, name: 'Gustagua' },
          subject: payload.title,
          content: [
            { type: 'text/plain', value: payload.body },
            { 
              type: 'text/html', 
              value: this.buildHtmlEmail(payload) 
            },
          ],
        }),
      });
      
      if (response.ok) {
        const messageId = response.headers.get('x-message-id');
        return this.success(messageId || undefined);
      } else {
        const error = await response.text();
        console.error('[EMAIL] SendGrid error:', error);
        return this.failed(`SendGrid error: ${response.status}`);
      }
      
    } catch (err) {
      console.error('[EMAIL] SendGrid error:', err);
      return this.failed(err instanceof Error ? err.message : 'Unknown error');
    }
  }
  
  private async sendWithResend(
    apiKey: string,
    toEmail: string,
    payload: NotificationPayload
  ): Promise<ChannelResult> {
    const fromEmail = Deno.env.get('EMAIL_FROM') || 'notificaciones@gustagua.com';
    
    try {
      const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          from: `Gustagua <${fromEmail}>`,
          to: [toEmail],
          subject: payload.title,
          text: payload.body,
          html: this.buildHtmlEmail(payload),
        }),
      });
      
      if (response.ok) {
        const result = await response.json();
        return this.success(result.id);
      } else {
        const error = await response.text();
        console.error('[EMAIL] Resend error:', error);
        return this.failed(`Resend error: ${response.status}`);
      }
      
    } catch (err) {
      console.error('[EMAIL] Resend error:', err);
      return this.failed(err instanceof Error ? err.message : 'Unknown error');
    }
  }
  
  private buildHtmlEmail(payload: NotificationPayload): string {
    const actionButton = payload.action_url 
      ? `<p style="margin-top: 20px;">
           <a href="${payload.action_url}" 
              style="background-color: #00ACC1; color: white; padding: 12px 24px; 
                     text-decoration: none; border-radius: 4px;">
             Ver detalles
           </a>
         </p>`
      : '';
    
    return `
      <!DOCTYPE html>
      <html>
      <head>
        <meta charset="utf-8">
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; }
          .container { max-width: 600px; margin: 0 auto; padding: 20px; }
          .header { background-color: #00ACC1; color: white; padding: 20px; text-align: center; }
          .content { padding: 20px; background-color: #f5f5f5; }
          .footer { text-align: center; padding: 10px; font-size: 12px; color: #666; }
        </style>
      </head>
      <body>
        <div class="container">
          <div class="header">
            <h1 style="margin: 0;">Gustagua</h1>
          </div>
          <div class="content">
            <h2>${payload.title}</h2>
            <p>${payload.body}</p>
            ${actionButton}
          </div>
          <div class="footer">
            <p>Este es un mensaje automático de Gustagua.</p>
          </div>
        </div>
      </body>
      </html>
    `;
  }
}

// Singleton export
export const emailHandler = new EmailHandler();
