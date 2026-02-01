/**
 * INTERFAZ SENDABLE - Contrato para módulos de canal
 * 
 * Todos los canales de notificación implementan esta interfaz.
 * Permite agregar nuevos canales sin modificar el código principal.
 */

import { SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { Channel, ChannelResult, NotificationPayload } from "./notification-types.ts";

/**
 * Interfaz que todos los handlers de canal deben implementar.
 */
export interface Sendable {
  /** Identificador del canal */
  readonly channel: Channel;
  
  /**
   * Envía la notificación por este canal.
   * 
   * @param supabase - Cliente de Supabase para consultas (ej: obtener email/teléfono)
   * @param notificationId - ID de la notificación en la DB (para tracking)
   * @param payload - Datos de la notificación a enviar
   * @returns Resultado del envío
   */
  send(
    supabase: SupabaseClient,
    notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult>;
  
  /**
   * Verifica si el canal está configurado para un usuario.
   * 
   * @param supabase - Cliente de Supabase
   * @param userId - ID del usuario destinatario
   * @returns true si el usuario puede recibir por este canal
   */
  isConfiguredFor(supabase: SupabaseClient, userId: string): Promise<boolean>;
}

/**
 * Clase base abstracta para handlers de canal.
 * Provee implementación común y obliga a implementar lo específico.
 */
export abstract class BaseChannelHandler implements Sendable {
  abstract readonly channel: Channel;
  
  abstract send(
    supabase: SupabaseClient,
    notificationId: number,
    payload: NotificationPayload
  ): Promise<ChannelResult>;
  
  /**
   * Por defecto asume que el canal está configurado.
   * Override en canales que requieren configuración (email, whatsapp, push).
   */
  async isConfiguredFor(_supabase: SupabaseClient, _userId: string): Promise<boolean> {
    return true;
  }
  
  /**
   * Helper: crea resultado de éxito.
   */
  protected success(providerId?: string): ChannelResult {
    return {
      channel: this.channel,
      status: 'sent',
      provider_id: providerId,
    };
  }
  
  /**
   * Helper: crea resultado de fallo.
   */
  protected failed(error: string): ChannelResult {
    return {
      channel: this.channel,
      status: 'failed',
      error,
    };
  }
  
  /**
   * Helper: crea resultado de skipped.
   */
  protected skipped(reason?: string): ChannelResult {
    return {
      channel: this.channel,
      status: 'skipped',
      error: reason,
    };
  }
}
