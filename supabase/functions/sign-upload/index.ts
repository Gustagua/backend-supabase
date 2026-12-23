import { authenticateRequest, cuentaActivaDelPedido } from './infra/auth.ts';
import { logError, logInfo } from './infra/logger.ts';
import { reportError } from '../_shared/error-reporter.ts';
import { conCors } from '../_shared/cors.ts';
import { leerCuerpoDelPedido } from './application/cuerpo_pedido.ts';
import { ejecutarV3 } from './application/sign_upload_v3_http.ts';
import { createFotosRegistroFromEnv } from './infra/fotos_registro.ts';
import { loadV3Config } from './infra/config.ts';
import { createR2ObjectsFromEnv } from './providers/r2_objects.ts';

// sign-upload: una sola versión, la 3 (acciones subir, confirmar, descartar y reemplazar). Las versiones 1 y 2 se retiraron (#43).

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

Deno.serve(conCors(async (req) => {
  const startedAt = Date.now();

  if (req.method === 'OPTIONS') {
    return new Response(null, { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return json({ error: 'Method not allowed' }, 405);
  }

  try {
    logInfo('sign-upload request received', {
      event: 'sign_upload_request_received',
      has_authorization_header: Boolean(req.headers.get('Authorization')),
      has_claim_sub_header: Boolean(req.headers.get('x-jwt-claim-sub')),
      content_length: req.headers.get('content-length') ?? null,
    });

    // Un cuerpo vacío o que no es un objeto JSON queda como {}: lo responde el contrato (valor_fuera_de_rango).
    const body = await leerCuerpoDelPedido(req);
    const v3 = loadV3Config();
    const respuesta = await ejecutarV3(body, {
      autenticar: () => authenticateRequest(req),
      cuentaActiva: () => cuentaActivaDelPedido(req),
      crearDeps: (userId) => ({
        userId,
        registro: createFotosRegistroFromEnv(),
        storage: createR2ObjectsFromEnv(),
        publicBase: v3.publicBase,
        limitePorHora: v3.maxFirmasPorHora,
      }),
      reportar: (error) => reportError(error, { function: 'sign-upload', req }),
    });
    logInfo('sign-upload response', {
      event: 'sign_upload_response',
      accion: typeof body.accion === 'string' ? body.accion : null,
      status: respuesta.status,
      codigo: (respuesta.body as { codigo?: string }).codigo ?? null,
      duration_ms: Date.now() - startedAt,
    });
    return new Response(JSON.stringify(respuesta.body), {
      status: respuesta.status,
      headers: {
        ...corsHeaders,
        'Content-Type': 'application/json',
        ...respuesta.headers,
      },
    });
  } catch (error) {
    // ejecutarV3 traduce sus errores al contrato; esto solo atrapa lo que pasa fuera de él (config, lectura del pedido).
    logError('sign-upload error', {
      event: 'sign_upload_error',
      error: error instanceof Error ? error.message : String(error),
      duration_ms: Date.now() - startedAt,
    });
    await reportError(error, { function: 'sign-upload', req });
    return json(
      { codigo: 'error_interno', mensaje: 'Error interno. Se reintenta solo.', reintentable: true },
      500
    );
  }
}));
