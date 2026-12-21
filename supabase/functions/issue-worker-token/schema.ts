// Cuerpo de issue-worker-token (G-30): opcional. Si viene, es un objeto con `device_label` (texto) y nada más que se use.
// La etiqueta se recorta a 100 caracteres, como antes; una etiqueta vacía queda sin etiqueta.
import { z } from '../_shared/validation.ts';

export const DEVICE_LABEL_MAX = 100;

export const issueSchema = z
  .object({ device_label: z.string().nullish() })
  .nullish()
  .transform((cuerpo) => ({
    deviceLabel: cuerpo?.device_label ? cuerpo.device_label.slice(0, DEVICE_LABEL_MAX) : null,
  }));
