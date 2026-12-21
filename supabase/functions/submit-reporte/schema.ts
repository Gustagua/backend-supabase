// Cuerpo de submit-reporte (G-30). Sin topes inventados: solo tipos y obligatorios; el resto lo resuelven la base y la RLS.
import { fechaHora, idEntero, opt, z } from '../_shared/validation.ts';

const texto = z.string();

export const reporteSchema = z.object({
  client_local_id: texto.min(1),
  piscina_id: idEntero(),
  // Vacío cuenta como ausente: el servidor usa el usuario del token.
  piletero_id: opt(z.union([z.string().uuid(), z.literal('')])),
  estado: opt(texto),
  observaciones: opt(texto),
  realizado_en: opt(fechaHora()),
  mediciones: opt(
    z.array(z.object({
      medicion_tipo_id: idEntero(),
      valor_decimal: opt(z.number()),
      valor_entero: opt(z.number().int()),
      valor_enum: opt(texto),
    })),
  ),
  tareas: opt(z.array(z.object({ tarea_id: idEntero(), observacion: opt(texto) }))),
  items: opt(
    z.array(z.object({
      item_id: idEntero(),
      cantidad_usada: opt(z.number()),
      observacion: opt(texto),
    })),
  ),
  imagenes: opt(z.array(texto.min(1))),
});

export type ReportPayload = z.output<typeof reporteSchema>;
