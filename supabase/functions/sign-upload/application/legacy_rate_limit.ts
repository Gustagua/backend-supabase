// Límite de firmas por usuario y hora de sign-upload versiones 1 y 2 (R2-03 / #21, SEC-13).
// Cuenta los archivos de cada pedido de firma aceptado (no las filas de reporte_imagenes: lo que se firma y no se envía
// también cuenta) y **falla cerrado**: si el registro no responde, el pedido se rechaza.
import { ErrorLegacy } from '../domain/legacy_guards.ts';

export type ResultadoSolicitar =
  | { readonly resultado: 'ok' }
  | { readonly resultado: 'limite'; readonly retryAfterSeg: number }
  | { readonly resultado: 'excede' };

export interface FirmasRegistro {
  solicitar(piletero: string, cantidad: number, limitePorHora: number): Promise<ResultadoSolicitar>;
}

export async function aplicarLimiteDeFirmas(
  registro: FirmasRegistro,
  userId: string,
  cantidad: number,
  limitePorHora: number
): Promise<void> {
  let r: ResultadoSolicitar;
  try {
    r = await registro.solicitar(userId, cantidad, limitePorHora);
  } catch (error) {
    if (error instanceof ErrorLegacy) throw error;
    throw new ErrorLegacy(
      503,
      'UPLOAD_RATE_LIMIT_UNAVAILABLE',
      `No se pudo comprobar el límite de subidas: ${error instanceof Error ? error.message : String(error)}`
    );
  }

  if (r.resultado === 'ok') return;
  if (r.resultado === 'excede') {
    throw new ErrorLegacy(
      400,
      'TOO_MANY_FILES',
      `Un pedido no puede firmar más de ${limitePorHora} archivos por hora.`
    );
  }
  throw new ErrorLegacy(429, 'UPLOAD_RATE_LIMIT', 'Rate limit exceeded', r.retryAfterSeg);
}
