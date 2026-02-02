/**
 * CANAL: IN-APP
 * 
 * Las notificaciones in-app se guardan en la DB y el cliente las lee.
 * Este handler es "especial" porque el envío ya ocurrió al insertar en la tabla.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { BaseChannelHandler } from "../../_shared/sendable.ts";
import { ChannelResult, NotificationPayload, Channel } from "../../_shared/notification-types.ts";

export class InAppHandler extends BaseChannelHandler {
  readonly channel: Channel = 'inapp';
  
  async send(
    _supabase: SupabaseClient,
    notificationId: number,
    _payload: NotificationPayload
  ): Promise<ChannelResult> {
    // In-app es especial: la notificación ya está en la DB al llegar aquí.
    // El cliente móvil/web la lee con notifications.get_unread() o via Realtime.
    // Solo marcamos como enviada.
    return this.success(`inapp_${notificationId}`);
  }
  
  // In-app siempre está disponible para cualquier usuario autenticado
  async isConfiguredFor(_supabase: SupabaseClient, _userId: string): Promise<boolean> {
    return true;
  }
}

// Singleton export
export const inAppHandler = new InAppHandler();
