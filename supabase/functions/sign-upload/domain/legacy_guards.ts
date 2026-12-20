// Defensas de sign-upload versiones 1 y 2 (R2-03 / #21): tipo de archivo permitido, nombre seguro del reporte y error propio.
// La versión 3 tiene las suyas en upload_v3.ts; la lista de tipos es la misma.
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
