import type { UploadRequest } from './domain/upload_types.ts';
import { buildSignUploadResponse } from './application/sign_upload_usecase.ts';
import { authenticateRequest } from './infra/auth.ts';
import { createUploadSigners, loadRuntimeConfig } from './infra/config.ts';
import { logError, logInfo } from './infra/logger.ts';
import { checkHourlyRateLimit } from './infra/rate_limit.ts';
import { reportError } from '../_shared/error-reporter.ts';
import { esPedidoV3 } from './domain/upload_v3.ts';
import { ejecutarV3 } from './application/sign_upload_v3_http.ts';
import { createFotosRegistroFromEnv } from './infra/fotos_registro.ts';
import { loadV3Config } from './infra/config.ts';
import { createR2ObjectsFromEnv } from './providers/r2_objects.ts';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, x-sign-upload-version',
};

function normalizeRequest(req: Request, body: Record<string, unknown>): UploadRequest {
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
    reportId: String(body.report_id ?? body.reportId ?? 'unknown'),
    contentType: String(body.content_type ?? 'image/jpeg'),
    responseVersion: wantsV2 ? 2 : 1,
  };
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders,
      'Content-Type': 'application/json',
    },
  });
}

function jsonError(message: string, status: number, code?: string): Response {
  return json(
    {
      error: message,
      code,
    },
    status
  );
}

Deno.serve(async (req) => {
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

    const body = (await req.json().catch(() => ({}))) as Record<string, unknown>;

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

    const uploadRequest = normalizeRequest(req, body);
    const user = await authenticateRequest(req);
    const runtime = loadRuntimeConfig();

    const rateLimitExceeded = await checkHourlyRateLimit({
      jwt: user.jwt,
      maxFilesPerHour: runtime.maxFilesPerHour,
    });

    if (rateLimitExceeded) {
      return jsonError('Rate limit exceeded', 429, 'UPLOAD_RATE_LIMIT');
    }

    const signers = createUploadSigners();
    const response = await buildSignUploadResponse({
      request: uploadRequest,
      userId: user.id,
      primarySigner: signers.r2,
      fallbackSigner: signers.supabase,
      allowMultiAttemptResponse: runtime.allowMultiAttemptResponse,
      startedAt,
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
});
