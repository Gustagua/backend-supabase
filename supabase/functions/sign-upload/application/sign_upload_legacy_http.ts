// Flujo de sign-upload versiones 1 y 2 (el de siempre) con las defensas de R2-03 / #21: tipo de archivo permitido (400) y
// límite de firmas por usuario y hora que cuenta solicitudes de firma y falla cerrado. Sin tope de tamaño por foto
// (decisión de Cristian, 18/12/2026, «Tope foto»).
// Los errores salen como ErrorLegacy (con estado y código) o como Error común ('Missing auth', 'Auth fail', …); los
// traduce index.ts.
import type { UploadRequest } from '../domain/upload_types.ts';
import { sanearReportId, validarContentType } from '../domain/legacy_guards.ts';
import { aplicarLimiteDeFirmas } from './legacy_rate_limit.ts';
import type { FirmasRegistro } from './legacy_rate_limit.ts';

export function normalizarPedidoLegacy(req: Request, body: Record<string, unknown>): UploadRequest {
  const files = Array.isArray(body.files)
    ? body.files.map((file) => String(file))
    : body.filename
      ? [String(body.filename)]
      : [];

  if (files.length === 0) {
    throw new Error('Missing filename or files');
  }

  const url = new URL(req.url);
  const queryVersion = url.searchParams.get('v');
  const headerVersion = req.headers.get('x-sign-upload-version');
  const bodyVersion = body.response_version;
  const wantsV2 =
    queryVersion === '2' || headerVersion === '2' || Number(bodyVersion ?? 1) === 2;

  return {
    files,
    reportId: sanearReportId(String(body.report_id ?? body.reportId ?? 'unknown')),
    contentType: validarContentType(body.content_type ?? 'image/jpeg'),
    responseVersion: wantsV2 ? 2 : 1,
  };
}

export interface DepsLegacy<R> {
  autenticar(): Promise<{ readonly id: string }>;
  /** Se pide después de autenticar; puede lanzar ErrorLegacy 503 si falta la configuración (falla cerrado). */
  registro(): FirmasRegistro;
  readonly limitePorHora: number;
  firmar(pedido: UploadRequest, userId: string): Promise<R>;
}

export async function ejecutarLegacy<R>(
  req: Request,
  body: Record<string, unknown>,
  deps: DepsLegacy<R>
): Promise<{ readonly pedido: UploadRequest; readonly respuesta: R }> {
  const pedido = normalizarPedidoLegacy(req, body);
  const user = await deps.autenticar();
  await aplicarLimiteDeFirmas(deps.registro(), user.id, pedido.files.length, deps.limitePorHora);
  return { pedido, respuesta: await deps.firmar(pedido, user.id) };
}
