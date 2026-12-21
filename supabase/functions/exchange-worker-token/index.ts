// Edge function: exchange-worker-token
//
// Canjea un worker_token (long-lived, emitido por issue-worker-token) por un
// access token corto compatible con Supabase Auth.
//
// Firma el JWT manualmente con SUPABASE_JWT_SECRET (HS256). NO crea una
// session row en auth.sessions — el token es stateless. Esto evita la
// inflación de sesiones que producía admin.createSession (cada Workmanager
// task creaba una sesión nueva, ~96/día/dispositivo) y simplifica el
// modelo: el worker_token (90 días) es la ÚNICA credencial persistente, y
// el access token (1h) se re-canjea cuando expira.
//
// Tradeoffs aceptados (ver doc del refactor):
//   - No hay refresh_token: el cliente debe re-canjear antes de la expiración
//     del access token (timer de auto-renovación implementado en
//     AuthRepositoryImpl del lado mobile).
//   - Custom access token hooks NO se aplican — si en el futuro se agrega
//     uno, hay que mover la firma de claims a este código.
//
// Esta función NO requiere que el cliente envíe Authorization (no necesita
// estar autenticado todavía — está intentando obtener su access token).
// Solo requiere el header `apikey` (publishable o anon).

import { createClient } from 'jsr:@supabase/supabase-js@2';
import { estadoUsuario } from './user_status.ts';
import { reportError } from '../_shared/error-reporter.ts';
import { conCors } from '../_shared/cors.ts';
import { leerCuerpo } from '../_shared/validation.ts';
import { exchangeSchema } from './schema.ts';

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30).
const corsHeaders = {
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

// TTL del access token firmado. Debe coincidir con `auth.jwt_expiry` del
// proyecto (default 3600s). Si difieren, RLS sigue funcionando (verifica
// `exp`), pero los logs de "expirado" pueden ser inconsistentes.
const ACCESS_TOKEN_TTL_SECONDS = 3600;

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

function base64UrlEncode(input: string | Uint8Array): string {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : input;
  let binary = '';
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
}

interface JwtClaims {
  userId: string;
  email: string;
  phone: string;
  appMetadata: Record<string, unknown>;
  userMetadata: Record<string, unknown>;
  issuer: string;
  secret: string;
  ttlSeconds: number;
}

interface SignedJwt {
  token: string;
  expiresAt: Date;
}

async function signAccessTokenJwt(claims: JwtClaims): Promise<SignedJwt> {
  const nowSec = Math.floor(Date.now() / 1000);
  const expSec = nowSec + claims.ttlSeconds;

  const header = { alg: 'HS256', typ: 'JWT' };
  const payload = {
    aud: 'authenticated',
    exp: expSec,
    iat: nowSec,
    iss: claims.issuer,
    sub: claims.userId,
    email: claims.email,
    phone: claims.phone,
    app_metadata: claims.appMetadata,
    user_metadata: claims.userMetadata,
    role: 'authenticated',
    aal: 'aal1',
    amr: [{ method: 'worker_token', timestamp: nowSec }],
    session_id: crypto.randomUUID(),
    is_anonymous: false,
  };

  const headerB64 = base64UrlEncode(JSON.stringify(header));
  const payloadB64 = base64UrlEncode(JSON.stringify(payload));
  const signingInput = `${headerB64}.${payloadB64}`;

  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(claims.secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sigBuffer = await crypto.subtle.sign(
    'HMAC',
    key,
    new TextEncoder().encode(signingInput),
  );
  const sigB64 = base64UrlEncode(new Uint8Array(sigBuffer));

  return {
    token: `${signingInput}.${sigB64}`,
    expiresAt: new Date(expSec * 1000),
  };
}

interface ExchangeResponse {
  accessToken: string;
  expiresAt: string; // ISO 8601
  userId: string;
}

Deno.serve(conCors(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return errorResponse('Method not allowed', 405);
  }

  try {
    // 1. Parsear body
    const cuerpo = await leerCuerpo(req, exchangeSchema);
    if (!cuerpo.ok) {
      return errorResponse(cuerpo.error, 400);
    }
    const { workerToken } = cuerpo.value;

    // 2. Validar env.
    //    SUPABASE_JWT_SECRET es auto-inyectado por la plataforma Supabase
    //    cloud en todos los deployments. En desarrollo local (CLI v2.x con
    //    edge runtime Docker) NO se inyecta automáticamente — usamos el valor
    //    default del Supabase CLI local SOLO si detectamos un SUPABASE_URL
    //    apuntando a loopback. En cualquier otro caso, ausencia de
    //    SUPABASE_JWT_SECRET es un misconfig (devolvemos 500) — nunca firmar
    //    con un secreto público en cloud.
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');

    if (!supabaseUrl || !serviceRoleKey) {
      logError('exchange_worker_token_missing_env', {
        has_url: Boolean(supabaseUrl),
        has_service_key: Boolean(serviceRoleKey),
      });
      return errorResponse('Server misconfigured', 500);
    }

    const envJwtSecret = Deno.env.get('SUPABASE_JWT_SECRET');
    const isLocalRuntime = /^https?:\/\/(localhost|127\.0\.0\.1|host\.docker\.internal|kong:|0\.0\.0\.0)/i
      .test(supabaseUrl);
    const jwtSecret = envJwtSecret ??
      (isLocalRuntime
        ? 'super-secret-jwt-token-with-at-least-32-characters-long'
        : null);

    if (!jwtSecret) {
      logError('exchange_worker_token_missing_jwt_secret', {
        supabase_url_host: new URL(supabaseUrl).host,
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

    const tokenExpiresAt = new Date(tokenRow.expires_at);
    if (tokenExpiresAt.getTime() <= Date.now()) {
      logWarn('exchange_worker_token_expired', {
        token_id: tokenRow.id,
        expired_at: tokenRow.expires_at,
      });
      return errorResponse('Token expired', 401);
    }

    // 4. Obtener datos del usuario para poblar claims (email, app_metadata,
    //    user_metadata). Necesario para que las políticas RLS que leen
    //    `auth.jwt() ->> 'email'` o `app_metadata` funcionen.
    const { data: userData, error: userError } = await admin.auth.admin.getUserById(
      tokenRow.user_id as string,
    );

    if (userError || !userData?.user) {
      logError('exchange_worker_token_user_lookup_failed', {
        token_id: tokenRow.id,
        error: userError instanceof Error ? userError.message : String(userError),
      });
      return errorResponse('Internal error', 500);
    }

    const user = userData.user;

    // 4b. El usuario tiene que seguir activo y sin baneo (G-09 / SEC-11): un
    //     trabajador dado de baja no canjea aunque su token no esté revocado.
    const { data: perfil, error: perfilError } = await admin
      .schema('worker')
      .from('profiles')
      .select('activo')
      .eq('id', user.id)
      .maybeSingle();

    if (perfilError) {
      logError('exchange_worker_token_profile_lookup_failed', {
        token_id: tokenRow.id,
        error: perfilError.message,
      });
      return errorResponse('Internal error', 500);
    }

    const estado = estadoUsuario({
      perfilActivo: perfil ? perfil.activo === true : null,
      bannedUntil: (user as { banned_until?: string | null }).banned_until,
    });
    if (estado !== 'ok') {
      logWarn('exchange_worker_token_user_not_allowed', {
        token_id: tokenRow.id,
        user_id: user.id,
        estado,
      });
      return errorResponse('User inactive', 401, 'user_inactive');
    }

    // 5. Firmar el access token JWT con HS256.
    const signed = await signAccessTokenJwt({
      userId: user.id,
      email: user.email ?? '',
      phone: user.phone ?? '',
      appMetadata: (user.app_metadata ?? {}) as Record<string, unknown>,
      userMetadata: (user.user_metadata ?? {}) as Record<string, unknown>,
      issuer: `${supabaseUrl.replace(/\/$/, '')}/auth/v1`,
      secret: jwtSecret,
      ttlSeconds: ACCESS_TOKEN_TTL_SECONDS,
    });

    // 6. Actualizar last_used_at (best-effort)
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
      user_id: user.id,
      access_token_expires_at: signed.expiresAt.toISOString(),
    });

    const response: ExchangeResponse = {
      accessToken: signed.token,
      expiresAt: signed.expiresAt.toISOString(),
      userId: user.id,
    };

    return jsonResponse(response);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    logError('exchange_worker_token_error', { error: message });
    await reportError(error, { function: 'exchange-worker-token', req });
    return errorResponse(message, 500);
  }
}));
