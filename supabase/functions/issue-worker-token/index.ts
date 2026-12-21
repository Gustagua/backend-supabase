// Edge function: issue-worker-token
//
// Emite un token long-lived para que un worker de background (Workmanager
// en gpg-mobile) suba reportes sin compartir el refresh token de la sesión
// Supabase del main app.
//
// Flujo:
//   1. Cliente autenticado (con user JWT) llama POST con Authorization: Bearer
//   2. Validamos el JWT con service role getUser()
//   3. Generamos un token plaintext aleatorio (32 bytes hex)
//   4. Guardamos solo el SHA-256 hash en public.worker_tokens
//   5. Si el usuario ya tiene >= 3 tokens activos, revocamos el más antiguo
//   6. Devolvemos { workerToken, expiresAt } al cliente
//
// El plaintext solo se devuelve UNA vez en el response y no se persiste.
// El cliente lo guarda en WorkerAuthStorage (Hive cifrado).

import { createClient } from 'jsr:@supabase/supabase-js@2';
import { reportError } from '../_shared/error-reporter.ts';
import { conCors } from '../_shared/cors.ts';
import { leerCuerpo } from '../_shared/validation.ts';
import { issueSchema } from './schema.ts';

// Sin `Access-Control-Allow-Origin`: lo pone `conCors` según CORS_ALLOWED_ORIGINS (G-30).
const corsHeaders = {
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const TOKEN_TTL_DAYS = 90;
const MAX_ACTIVE_TOKENS_PER_USER = 3;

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

/**
 * Genera un token aleatorio de 32 bytes en hex (64 chars).
 */
function generateToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

/**
 * SHA-256 hex de un string.
 */
async function sha256Hex(input: string): Promise<string> {
  const data = new TextEncoder().encode(input);
  const hashBuffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(hashBuffer), (b) => b.toString(16).padStart(2, '0')).join('');
}

interface AuthenticatedUser {
  id: string;
  jwt: string;
}

/**
 * Valida el header Authorization y retorna el usuario autenticado.
 * Mismo patrón que sign-upload/infra/auth.ts.
 */
async function authenticateRequest(req: Request): Promise<AuthenticatedUser> {
  const authHeader = req.headers.get('Authorization');
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    throw new Error('Missing or invalid Authorization header');
  }

  const jwt = authHeader.slice('Bearer '.length).trim();
  if (!jwt) {
    throw new Error('Empty JWT');
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!supabaseUrl || !serviceRoleKey) {
    throw new Error('Missing supabase env');
  }

  const adminClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
  });

  const { data: { user }, error } = await adminClient.auth.getUser(jwt);
  if (error || !user?.id) {
    logWarn('issue_worker_token_auth_failed', {
      error: error?.message ?? null,
      jwt_prefix: jwt.slice(0, 16),
    });
    throw new Error('Auth fail');
  }

  return { id: user.id, jwt };
}

interface IssueResponse {
  workerToken: string;
  expiresAt: string; // ISO 8601
  tokenId: string;
}

Deno.serve(conCors(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return errorResponse('Method not allowed', 405);
  }

  try {
    // 1. Autenticar usuario
    const user = await authenticateRequest(req);

    // 2. Parsear body (opcional)
    const cuerpo = await leerCuerpo(req, issueSchema, { opcional: true });
    if (!cuerpo.ok) {
      return errorResponse(cuerpo.error, 400);
    }
    const { deviceLabel } = cuerpo.value;

    // 3. Conectar como service role para escribir en public.worker_tokens
    const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });

    // 4. Generar token plaintext + hash
    const plaintext = generateToken();
    const hash = await sha256Hex(plaintext);

    // 5. Calcular expiración
    const now = new Date();
    const expiresAt = new Date(now.getTime() + TOKEN_TTL_DAYS * 24 * 60 * 60 * 1000);

    // 6. Insert + revoke atómico vía RPC con advisory lock per-user.
    //    Reemplaza la secuencia list/update/insert que tenía un race
    //    cuando el mismo user_id corre dos issues concurrentes.
    const { data: rpcData, error: rpcError } = await admin.rpc(
      'issue_worker_token',
      {
        p_user_id: user.id,
        p_token_hash: hash,
        p_expires_at: expiresAt.toISOString(),
        p_device_label: deviceLabel,
        p_max_active: MAX_ACTIVE_TOKENS_PER_USER,
      },
    ) as { data: Array<{ token_id: string; revoked_count: number }> | null; error: unknown };

    if (rpcError || !rpcData || rpcData.length === 0) {
      logError('issue_worker_token_rpc_failed', {
        error: rpcError instanceof Error ? rpcError.message : String(rpcError),
      });
      return errorResponse('Internal error', 500);
    }

    const { token_id: tokenId, revoked_count: revokedCount } = rpcData[0];
    if (revokedCount > 0) {
      logInfo('issue_worker_token_revoked_old', {
        user_id: user.id,
        revoked_count: revokedCount,
      });
    }

    logInfo('issue_worker_token_success', {
      user_id: user.id,
      token_id: tokenId,
      expires_at: expiresAt.toISOString(),
    });

    const response: IssueResponse = {
      workerToken: plaintext,
      expiresAt: expiresAt.toISOString(),
      tokenId: tokenId,
    };

    return jsonResponse(response, 201);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    const status = message === 'Auth fail' || message.includes('Authorization') || message === 'Empty JWT'
      ? 401
      : message === 'Missing supabase env'
        ? 500
        : 500;

    logError('issue_worker_token_error', { error: message, status });
    // Los 401 son esperables (token vencido o ausente): solo se reporta lo que es del servidor.
    if (status >= 500) await reportError(error, { function: 'issue-worker-token', req });
    return errorResponse(message, status);
  }
}));
