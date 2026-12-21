// Entradas de notifications-inbox (G-30): cuerpo de POST /read y parámetros de GET (lista).
import { idEntero, z } from '../_shared/validation.ts';

/** `{ ids: [1, 2] }` o `{ id: 1 }`; si vienen los dos, manda `ids` (como antes). Queda siempre una lista no vacía. */
export const marcarLeidasSchema = z
  .object({
    id: idEntero().optional(),
    ids: z.array(idEntero()).min(1).optional(),
  })
  .refine((c) => c.ids !== undefined || c.id !== undefined, { message: 'tiene que traer id o ids' })
  .transform((c) => ({ ids: c.ids ?? [c.id as number] }));

export const LIMITE_POR_DEFECTO = 20;
export const LIMITE_MAXIMO = 100;

/** Parámetros de la lista: `limit` (1 a 100, por defecto 20; más de 100 se corta en 100) y `offset` (0 o más). */
export const listaQuerySchema = z.object({
  limit: z.coerce.number().int().min(1).default(LIMITE_POR_DEFECTO).transform((n) => Math.min(n, LIMITE_MAXIMO)),
  offset: z.coerce.number().int().min(0).default(0),
});
