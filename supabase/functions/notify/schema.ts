// Esquemas de las entradas de notify (G-30): POST /notify, /notify/template y /notify/batch.
// Las listas de canales y prioridades siguen a los tipos de `_shared/notification-types.ts` (el chequeo de tipos falla si
// se agrega un canal o una prioridad y no se suma acá).
import type { Channel, Priority } from '../_shared/notification-types.ts';
import { opt, z } from '../_shared/validation.ts';

const CANALES = ['inapp', 'push', 'email', 'whatsapp', 'sms'] as const;
const PRIORIDADES = ['low', 'normal', 'high', 'critical'] as const;

// Si falta un valor de Channel o Priority en las listas de arriba, estas dos líneas dejan de compilar.
const _cubreCanales: Channel extends (typeof CANALES)[number] ? true : never = true;
const _cubrePrioridades: Priority extends (typeof PRIORIDADES)[number] ? true : never = true;
void _cubreCanales;
void _cubrePrioridades;

const canal = z.enum(CANALES);
const prioridad = z.enum(PRIORIDADES);
const textoNoVacio = z.string().min(1);
const destinatario = z.string().uuid();

export const notificacionSchema = z.object({
  recipient_id: destinatario,
  title: textoNoVacio,
  body: textoNoVacio,
  priority: opt(prioridad),
  channels: opt(z.array(canal)),
  category: opt(z.string()),
  action_url: opt(z.string()),
  data: opt(z.record(z.unknown())),
  source: opt(z.string()),
  source_ref: opt(z.string()),
});

export const plantillaSchema = z.object({
  template_code: textoNoVacio,
  recipient_id: destinatario,
  variables: opt(z.record(z.string())),
  channels: opt(z.array(canal)),
  priority: opt(prioridad),
  source: opt(z.string()),
  source_ref: opt(z.string()),
  action_url: opt(z.string()),
});

export const loteSchema = z.object({
  notifications: z.array(notificacionSchema),
});
