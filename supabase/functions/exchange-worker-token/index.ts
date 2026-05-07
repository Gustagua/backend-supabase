// Edge function: exchange-worker-token
//
// Canjea un worker_token (long-lived, emitido por issue-worker-token) por un
// JWT corto (1 hora) compatible con Supabase Auth. El JWT se firma con
// SUPABASE_JWT_SECRET (HS256) e incluye los claims estándar
// (aud, role, sub, exp, iat) que getUser() del SDK valida.
//
// El cliente (worker) usa el JWT resultante como Authorization: Bearer
// para todas las llamadas a Supabase durante la siguiente hora.
//
// Esta función NO requiere que el cliente envíe Authorization (no necesita
// estar autenticado todavía — está intentando obtener su access token).
// Solo requiere el header `apikey` (publishable o anon).

import { create as createJwt, getNumericDate } from 'jsr:@zaubrik/djwt@^3.0.2';
import { createClient } from 'jsr:@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const ACCESS_TOKEN_TTL_SECONDS = 60 * 60; // 1 hora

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

/**
 * Importa el JWT secret de Supabase como CryptoKey HMAC-SHA256.
 */
async function importJwtSecret(secret: string): Promise<CryptoKey> {
  return await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign', 'verify']
  );
}

interface ExchangeRequestBody {
  workerToken?: string;
}

interface ExchangeResponse {
  accessToken: string;
  expiresAt: string; // ISO 8601
  userId: string;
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

    // 2. Validar env
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    const jwtSecret = Deno.env.get('SUPABASE_JWT_SECRET');
    if (!supabaseUrl || !serviceRoleKey || !jwtSecret) {
      logError('exchange_worker_token_missing_env', {
        has_url: Boolean(supabaseUrl),
        has_service_key: Boolean(serviceRoleKey),
        has_jwt_secret: Boolean(jwtSecret),
      });
      return errorResponse('Server misconfigured', 500);
    }

    // 3. Hash del worker token + lookup
    const hash = await sha256Hex(workerToken);
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });

    const { data: tokenRow, error: lookupError } = await admin
      .schema('auth')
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

    // 4. Firmar JWT corto compatible con Supabase
    //    Claims requeridos por getUser() del SDK:
    //      - sub: user_id
    //      - role: 'authenticated'
    //      - aud: 'authenticated'
    //      - exp / iat: timestamps
    const issuedAt = getNumericDate(0);
    const expiresAtJwt = getNumericDate(ACCESS_TOKEN_TTL_SECONDS);
    const cryptoKey = await importJwtSecret(jwtSecret);

    const accessToken = await createJwt(
      { alg: 'HS256', typ: 'JWT' },
      {
        aud: 'authenticated',
        role: 'authenticated',
        sub: tokenRow.user_id,
        iat: issuedAt,
        exp: expiresAtJwt,
        // Claim custom para identificar tokens de worker en logs/analytics.
        amr: [{ method: 'worker_token', timestamp: issuedAt }],
      },
      cryptoKey
    );

    // 5. Actualizar last_used_at (best-effort, no fallar si error)
    const { error: updateError } = await admin
      .schema('auth')
      .from('worker_tokens')
      .update({ last_used_at: new Date().toISOString() })
      .eq('id', tokenRow.id);

    if (updateError) {
      logWarn('exchange_worker_token_update_failed', {
        token_id: tokenRow.id,
        error: updateError.message,
      });
    }

    const accessTokenExpiresAt = new Date(expiresAtJwt * 1000).toISOString();
    logInfo('exchange_worker_token_success', {
      token_id: tokenRow.id,
      user_id: tokenRow.user_id,
      access_token_expires_at: accessTokenExpiresAt,
    });

    const response: ExchangeResponse = {
      accessToken,
      expiresAt: accessTokenExpiresAt,
      userId: tokenRow.user_id,
    };

    return jsonResponse(response);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    logError('exchange_worker_token_error', { error: message });
    return errorResponse(message, 500);
  }
});
