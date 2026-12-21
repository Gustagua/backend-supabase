// Cuerpo de notify-ingreso (G-30): lo arma el trigger `notifications.notify_ingreso_supervisors()` con estos siete campos.
import { fechaHora, z } from '../_shared/validation.ts';

export const ingresoSchema = z.object({
  tipo: z.enum(['entrada', 'salida']),
  visita_id: z.string().uuid(),
  piletero_id: z.string().uuid(),
  cuenta_id: z.string().uuid(),
  piletero_nombre: z.string().min(1),
  cuenta_nombre: z.string().min(1),
  timestamp: fechaHora(),
});

export type IngresoPayload = z.output<typeof ingresoSchema>;
