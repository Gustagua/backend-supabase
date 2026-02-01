/**
 * REGISTRO DE CANALES
 * 
 * Exporta todos los handlers de canal y proporciona
 * una función para obtener el handler correcto por nombre.
 */

import { Sendable } from "../../_shared/sendable.ts";
import { Channel } from "../../_shared/notification-types.ts";

import { inAppHandler } from "./inapp.ts";
import { pushHandler } from "./push.ts";
import { emailHandler } from "./email.ts";
import { whatsAppHandler } from "./whatsapp.ts";
import { smsHandler } from "./sms.ts";

// Registro de todos los handlers disponibles
const handlers: Record<Channel, Sendable> = {
  inapp: inAppHandler,
  push: pushHandler,
  email: emailHandler,
  whatsapp: whatsAppHandler,
  sms: smsHandler,
};

/**
 * Obtiene el handler para un canal específico.
 */
export function getHandler(channel: Channel): Sendable | undefined {
  return handlers[channel];
}

/**
 * Obtiene todos los handlers disponibles.
 */
export function getAllHandlers(): Sendable[] {
  return Object.values(handlers);
}

/**
 * Verifica si un canal está soportado.
 */
export function isValidChannel(channel: string): channel is Channel {
  return channel in handlers;
}

// Re-exportar handlers individuales por si se necesitan directamente
export { inAppHandler, pushHandler, emailHandler, whatsAppHandler, smsHandler };
