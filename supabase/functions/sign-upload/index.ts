import { buildSignUploadResponse } from './application/sign_upload_usecase.ts';
import { authenticateRequest } from './infra/auth.ts';
import { createUploadSigners, loadRuntimeConfig } from './infra/config.ts';
import { logError, logInfo } from './infra/logger.ts';
import { createFirmasRegistroFromEnv } from './infra/rate_limit.ts';
import { ErrorLegacy } from './domain/legacy_guards.ts';
import { ejecutarLegacy } from './application/sign_upload_legacy_http.ts';
import { reportError } from '../_shared/error-reporter.ts';
import { conCors } from '../_shared/cors.ts';
import { leerCuerpoDelPedido } from './application/cuerpo_pedido.ts';
import { esPedidoV3 } from './domain/upload_v3.ts';
import { ejecutarV3 } from './application/sign_upload_v3_http.ts';
import { createFotosRegistroFromEnv } from './infra/fotos_registro.ts';
import { loadV3Config } from './infra/config.ts';
import { createR2ObjectsFromEnv } from './providers/r2_objects.ts';

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30).
const corsHeaders = {
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, x-sign-upload-version',
  'Access-Control-Expose-Headers': 'Retry-After',
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders,
      'Content-Type': 'application/json',
    },
  });
}

function jsonError(
  message: string,
  status: number,
  code?: string,
  retryAfterSeg?: number
): Response {
  const response = json(
    {
      error: message,
      code,
      ...(retryAfterSeg === undefined ? {} : { retry_after: retryAfterSeg }),
    },
    status
  );
  if (retryAfterSeg !== undefined) response.headers.set('Retry-After', String(retryAfterSeg));
  return response;
}

Deno.serve(conCors(async (req) => {
  const startedAt = Date.now();

  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return jsonError('Method not allowed', 405);
  }

  try {
    logInfo('sign-upload request received', {
      event: 'sign_upload_request_received',
      has_authorization_header: Boolean(req.headers.get('Authorization')),
      has_claim_sub_header: Boolean(req.headers.get('x-jwt-claim-sub')),
      content_length: req.headers.get('content-length') ?? null,
    });

    // Un cuerpo que no es un objeto JSON es 400 (ver leerCuerpoDelPedido); vacío es {}.
    const leido = await leerCuerpoDelPedido(req);
    if (!leido.ok) return jsonError(leido.error, 400, 'INVALID_BODY');
    const body = leido.body;

    // Versión 3 (acciones subir, confirmar y descartar): camino aparte; las versiones 1 y 2 siguen por acá sin cambios.
    if (esPedidoV3(req, body)) {
      const v3 = loadV3Config();
      const respuesta = await ejecutarV3(body, {
        autenticar: () => authenticateRequest(req),
        crearDeps: (userId) => ({
          userId,
          registro: createFotosRegistroFromEnv(),
          storage: createR2ObjectsFromEnv(),
          publicBase: v3.publicBase,
          limitePorHora: v3.maxFirmasPorHora,
        }),
        reportar: (error) => reportError(error, { function: 'sign-upload', req }),
      });
      logInfo('sign-upload v3 response', {
        event: 'sign_upload_v3_response',
        accion: typeof body.accion === 'string' ? body.accion : null,
        status: respuesta.status,
        codigo: (respuesta.body as { codigo?: string }).codigo ?? null,
        duration_ms: Date.now() - startedAt,
      });
      return new Response(JSON.stringify(respuesta.body), {
        status: respuesta.status,
        headers: {
          ...corsHeaders,
          'Access-Control-Expose-Headers': 'Retry-After',
          'Content-Type': 'application/json',
          ...respuesta.headers,
        },
      });
    }

    const runtime = loadRuntimeConfig();
    const { pedido: uploadRequest, respuesta: response } = await ejecutarLegacy(req, body, {
      autenticar: () => authenticateRequest(req),
      // Cuenta pedidos de firma (no filas de reporte_imagenes) y falla cerrado: sin registro, no se firma.
      registro: createFirmasRegistroFromEnv,
      limitePorHora: runtime.maxFilesPerHour,
      firmar: (pedido, userId) => {
        const signers = createUploadSigners();
        return buildSignUploadResponse({
          request: pedido,
          userId,
          primarySigner: signers.r2,
          fallbackSigner: signers.supabase,
          allowMultiAttemptResponse: runtime.allowMultiAttemptResponse,
          startedAt,
        });
      },
    });

    logInfo('sign-upload success', {
      event: 'sign_upload_success',
      provider_selected: (response as { providerSelected?: string }).providerSelected ?? 'r2',
      fallback_used: (response as { fallbackUsed?: boolean }).fallbackUsed ?? false,
      file_count: uploadRequest.files.length,
      duration_ms: Date.now() - startedAt,
      response_version: uploadRequest.responseVersion,
    });

    return json(response);
  } catch (error) {
    if (error instanceof ErrorLegacy) {
      logError('sign-upload rejected', {
        event: 'sign_upload_rejected',
        status: error.status,
        code: error.code,
        duration_ms: Date.now() - startedAt,
      });
      if (error.status >= 500) await reportError(error, { function: 'sign-upload', req });
      return jsonError(error.message, error.status, error.code, error.retryAfterSeg);
    }

    const message = error instanceof Error ? error.message : String(error);

    const status =
      message === 'Missing auth' || message === 'Auth fail'
        ? 401
        : message === 'Missing supabase env'
          ? 500
        : message === 'Missing filename or files'
          ? 400
          : 500;

    const code =
      message.includes('configuration') || message.includes('config')
        ? 'UPLOAD_SIGNING_UNAVAILABLE'
        : undefined;

    logError('sign-upload error', {
      event: 'sign_upload_error',
      status,
      error: message,
      duration_ms: Date.now() - startedAt,
    });
    if (status >= 500) await reportError(error, { function: 'sign-upload', req });

    return jsonError(message, status, code);
  }
}));
