// Edge function: exchange-worker-token
//
// Canjea un worker_token (long-lived, emitido por issue-worker-token) por un
// access token corto compatible con Supabase Auth.
//
// Usa admin.createSession(userId) para generar el token — no requiere
// SUPABASE_JWT_SECRET, solo SUPABASE_SERVICE_ROLE_KEY (auto-inyectado).
//
// El cliente (worker) usa el access token resultante como Authorization: Bearer
// para todas las llamadas a Supabase durante la siguiente hora (TTL de sesión).
//
// Esta función NO requiere que el cliente envíe Authorization (no necesita
// estar autenticado todavía — está intentando obtener su access token).
// Solo requiere el header `apikey` (publishable o anon).

import { createClient } from 'jsr:@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

function errorResponse(message: string, status: number, code?: string): Response {
  return jsonResponse({ error: message, code }, status);
}

function logInfo(event: string, ctx: Record<string, unknown> = {}): void {
  console.log(JSON.stringify({ level: 'info', event, ...ctx }));
}

function logWarn(event: string, ctx: Record<string, unknown> = {}): void {
  console.warn(JSON.stringify({ level: 'warn', event, ...ctx }));
}

function logError(event: string, ctx: Record<string, unknown> = {}): void {
  console.error(JSON.stringify({ level: 'error', event, ...ctx }));
}

async function sha256Hex(input: string): Promise<string> {
  const data = new TextEncoder().encode(input);
  const hashBuffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(hashBuffer), (b) => b.toString(16).padStart(2, '0')).join('');
}

interface ExchangeRequestBody {
  workerToken?: string;
  // Si true, devolvemos también `refreshToken` para que el main app pueda
  // hacer `setSession(refreshToken)` y obtener una sesión SDK completa (con
  // auto-refresh). El worker isolate no lo pide: sólo necesita el access
  // token para inyectarlo en el header global de su cliente HTTP.
  requestSession?: boolean;
}

interface ExchangeResponse {
  accessToken: string;
  expiresAt: string; // ISO 8601
  userId: string;
  refreshToken?: string;
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return errorResponse('Method not allowed', 405);
  }

  try {
    // 1. Parsear body
    const body = (await req.json().catch(() => ({}))) as ExchangeRequestBody;
    const workerToken = typeof body.workerToken === 'string' ? body.workerToken.trim() : '';
    if (!workerToken) {
      return errorResponse('Missing workerToken', 400);
    }
    const requestSession = body.requestSession === true;

    // 2. Validar env (solo URL + service role, no se necesita JWT secret)
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!supabaseUrl || !serviceRoleKey) {
      logError('exchange_worker_token_missing_env', {
        has_url: Boolean(supabaseUrl),
        has_service_key: Boolean(serviceRoleKey),
      });
      return errorResponse('Server misconfigured', 500);
    }

    // 3. Hash del worker token + lookup en public.worker_tokens
    const hash = await sha256Hex(workerToken);
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });

    const { data: tokenRow, error: lookupError } = await admin
      .from('worker_tokens')
      .select('id, user_id, expires_at, revoked_at')
      .eq('token_hash', hash)
      .maybeSingle();

    if (lookupError) {
      logError('exchange_worker_token_lookup_failed', { error: lookupError.message });
      return errorResponse('Internal error', 500);
    }

    if (!tokenRow) {
      logWarn('exchange_worker_token_not_found', { hash_prefix: hash.slice(0, 8) });
      return errorResponse('Invalid token', 401);
    }

    if (tokenRow.revoked_at) {
      logWarn('exchange_worker_token_revoked', { token_id: tokenRow.id });
      return errorResponse('Token revoked', 401);
    }

    const expiresAt = new Date(tokenRow.expires_at);
    if (expiresAt.getTime() <= Date.now()) {
      logWarn('exchange_worker_token_expired', {
        token_id: tokenRow.id,
        expired_at: tokenRow.expires_at,
      });
      return errorResponse('Token expired', 401);
    }

    // 4. Crear sesión real para el usuario via admin API.
    //    admin.createSession no requiere SUPABASE_JWT_SECRET — usa service role.
    const { data: sessionData, error: sessionError } = await admin.auth.admin.createSession(
      { userId: tokenRow.user_id as string }
    ) as {
      data: {
        session: {
          access_token: string;
          refresh_token?: string;
          expires_in: number;
        }
      } | null,
      error: unknown
    };

    if (sessionError || !sessionData?.session?.access_token) {
      logError('exchange_worker_token_session_failed', {
        token_id: tokenRow.id,
        error: sessionError instanceof Error ? sessionError.message : String(sessionError),
      });
      return errorResponse('Internal error', 500);
    }

    const {
      access_token: accessToken,
      refresh_token: refreshToken,
      expires_in: expiresIn,
    } = sessionData.session;
    const accessTokenExpiresAt = new Date(Date.now() + expiresIn * 1000).toISOString();

    // 5. Actualizar last_used_at (best-effort)
    const { error: updateError } = await admin
      .from('worker_tokens')
      .update({ last_used_at: new Date().toISOString() })
      .eq('id', tokenRow.id);

    if (updateError) {
      logWarn('exchange_worker_token_update_failed', {
        token_id: tokenRow.id,
        error: updateError.message,
      });
    }

    logInfo('exchange_worker_token_success', {
      token_id: tokenRow.id,
      user_id: tokenRow.user_id,
      access_token_expires_at: accessTokenExpiresAt,
    });

    const response: ExchangeResponse = {
      accessToken,
      expiresAt: accessTokenExpiresAt,
      userId: tokenRow.user_id as string,
    };
    if (requestSession && refreshToken) {
      response.refreshToken = refreshToken;
    }

    return jsonResponse(response);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    logError('exchange_worker_token_error', { error: message });
    return errorResponse(message, 500);
  }
});
