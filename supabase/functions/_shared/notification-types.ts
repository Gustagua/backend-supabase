/**
 * TIPOS COMPARTIDOS PARA EL SISTEMA DE NOTIFICACIONES
 */

// Prioridades de notificación
export type Priority = 'low' | 'normal' | 'high' | 'critical';

// Canales de envío disponibles
export type Channel = 'inapp' | 'push' | 'email' | 'whatsapp' | 'sms';

// Estados de entrega
export type DeliveryStatus = 'pending' | 'sent' | 'delivered' | 'read' | 'failed' | 'skipped';

// Destinatarios válidos en configuración de escalamiento
export type RecipientRole = 'piletero' | 'supervisor' | 'admin';

// Payload base de notificación
export interface NotificationPayload {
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

// Payload para envío con template
export interface TemplatePayload {
  template_code: string;
  recipient_id: string;
  variables?: Record<string, string>;
  channels?: Channel[];
  priority?: Priority;
  source?: string;
  source_ref?: string;
  action_url?: string;
}

// Payload para envío batch
export interface BatchPayload {
  notifications: NotificationPayload[];
}

// Resultado de envío por canal
export interface ChannelResult {
  channel: Channel;
  status: DeliveryStatus;
  provider_id?: string;
  error?: string;
}

// Respuesta del gestor de notificaciones
export interface NotifyResponse {
  success: boolean;
  notification_id?: number;
  notification_ids?: number[];
  channel_results?: ChannelResult[];
  error?: string;
}

// Configuración de regla de notificación (definida en tareas_piscina)
export interface NotificationRule {
  dias_atraso_min: number;
  dias_atraso_max: number | null;
  destinatarios: RecipientRole[];
  canales: Channel[];
  /**
   * Horas entre re-notificaciones. null = notificar solo una vez **por atraso y por regla de escalamiento**:
   * cada nivel le llega una vez a cada destinatario, aunque ya haya recibido avisos de un nivel anterior
   * (cada aviso guarda su regla en `source_ref`). Si la tarea se hace y vuelve a atrasarse, se vuelve a
   * avisar (decisión del orquestador, mapa §2, issues #51 y #80).
   */
  repetir_cada_horas?: number | null;
}

// Configuración completa de notificaciones de una tarea
export interface NotificationConfig {
  enabled: boolean;
  reglas: NotificationRule[];
}

// Tarea atrasada retornada por pileteria.get_tareas_atrasadas()
//
// Campos planos (no usa NotificationConfig wrapper) porque la función SQL
// retorna los campos de notificación directamente desde task_notification_config.
export interface OverdueTask {
  tarea_piscina_id: number;
  tarea_id: number;
  tarea_nombre: string;
  piscina_id: number;
  piscina_nombre: string;
  cuenta_id: string;
  cuenta_nombre: string;
  tipo_frecuencia: string;
  obligatorio: boolean;
  ultima_ejecucion: string | null;
  dias_atraso: number;
  prioridad: number | null;
  // Campos de notificación (planos, desde task_notification_config)
  notificacion_enabled: boolean;
  notificacion_reglas: NotificationRule[];
  // Destinatarios pre-calculados por la función SQL
  piletero_ids: string[];
  supervisor_ids: string[];
  admin_ids: string[];
}
