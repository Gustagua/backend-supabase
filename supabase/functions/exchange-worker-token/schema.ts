// Cuerpo de exchange-worker-token (G-30): `{ workerToken }`. El token se recorta y no puede quedar vacío.
import { z } from '../_shared/validation.ts';

export const exchangeSchema = z.object({
  workerToken: z.string().trim().min(1, 'es obligatorio'),
});

export type ExchangeBody = z.output<typeof exchangeSchema>;
