// Defensas de sign-upload versiones 1 y 2 (R2-03 / #21): tipo de archivo permitido, nombre seguro del reporte y error propio.
// La versión 3 tiene las suyas en upload_v3.ts; la lista de tipos es la misma.
import { z } from '../../_shared/validation.ts';
import { TIPOS_PERMITIDOS } from './upload_v3.ts';

/** Error de los pedidos v1 y v2 con su estado HTTP y un código estable (`{error, code}` en el cuerpo). */
export class ErrorLegacy extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly retryAfterSeg?: number
  ) {
    super(message);
    this.name = 'ErrorLegacy';
  }
}

/** Valida el `content_type` del pedido: solo imágenes JPEG, PNG, WebP, HEIC o HEIF. Devuelve el valor normalizado. */
export function validarContentType(crudo: unknown): string {
  const tipo = typeof crudo === 'string' ? crudo.trim().toLowerCase() : '';
  if (!Object.hasOwn(TIPOS_PERMITIDOS, tipo)) {
    throw new ErrorLegacy(
      400,
      'CONTENT_TYPE_NOT_ALLOWED',
      'Solo se pueden subir imágenes JPEG, PNG, WebP, HEIC o HEIF.'
    );
  }
  return tipo;
}

/**
 * El id de reporte entra en la clave del objeto: nada de `/`, `.` ni espacios (un `..` o un `/` armaría una ruta
 * ajena). Lo que no sea letra, número, guion o guion bajo pasa a `_`; el largo se acota.
 */
export function sanearReportId(crudo: string): string {
  const limpio = crudo.replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 100);
  return limpio === '' ? 'unknown' : limpio;
}

const textoONumero = z.union([z.string(), z.number()]);

/**
 * Cuerpo de los pedidos v1 y v2 (G-30): `files` (lista de nombres) o `filename`, `report_id` o `reportId`, `content_type`
 * y `response_version`. Los campos que no se usan se ignoran. El tipo de archivo y el id del reporte se validan y
 * sanean después (`validarContentType`, `sanearReportId`).
 */
export const pedidoLegacySchema = z.object({
  files: z.array(z.string()).nullish().transform((v) => v ?? undefined),
  filename: z.string().nullish().transform((v) => v ?? undefined),
  report_id: textoONumero.nullish().transform((v) => v ?? undefined),
  reportId: textoONumero.nullish().transform((v) => v ?? undefined),
  // Cualquier valor: `validarContentType` rechaza lo que no sea un tipo permitido, con su propio código.
  content_type: z.unknown(),
  response_version: textoONumero.nullish().transform((v) => v ?? undefined),
});
