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
//   4. Guardamos solo el SHA-256 hash en auth.worker_tokens
//   5. Si el usuario ya tiene >= 3 tokens activos, revocamos el más antiguo
//   6. Devolvemos { workerToken, expiresAt } al cliente
//
// El plaintext solo se devuelve UNA vez en el response y no se persiste.
// El cliente lo guarda en WorkerAuthStorage (Hive cifrado).

import { createClient } from 'jsr:@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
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

interface IssueRequestBody {
  device_label?: string;
}

interface IssueResponse {
  workerToken: string;
  expiresAt: string; // ISO 8601
  tokenId: string;
}

Deno.serve(async (req: Request) => {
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
    const body = (await req.json().catch(() => ({}))) as IssueRequestBody;
    const deviceLabel = typeof body.device_label === 'string'
      ? body.device_label.slice(0, 100)
      : null;

    // 3. Conectar como service role para escribir en auth.worker_tokens
    const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });

    // 4. Limitar tokens activos por usuario: revocar el más antiguo si >= MAX
    const { data: activeTokens, error: listError } = await admin
      .schema('auth')
      .from('worker_tokens')
      .select('id, created_at')
      .eq('user_id', user.id)
      .is('revoked_at', null)
      .order('created_at', { ascending: true });

    if (listError) {
      logError('issue_worker_token_list_failed', { error: listError.message });
      return errorResponse('Internal error', 500);
    }

    if (activeTokens && activeTokens.length >= MAX_ACTIVE_TOKENS_PER_USER) {
      const toRevoke = activeTokens.slice(0, activeTokens.length - MAX_ACTIVE_TOKENS_PER_USER + 1);
      const ids = toRevoke.map((t) => t.id);
      const { error: revokeError } = await admin
        .schema('auth')
        .from('worker_tokens')
        .update({ revoked_at: new Date().toISOString() })
        .in('id', ids);
      if (revokeError) {
        logError('issue_worker_token_revoke_failed', { error: revokeError.message });
      } else {
        logInfo('issue_worker_token_revoked_old', {
          user_id: user.id,
          revoked_count: ids.length,
        });
      }
    }

    // 5. Generar token plaintext + hash
    const plaintext = generateToken();
    const hash = await sha256Hex(plaintext);

    // 6. Calcular expiración
    const now = new Date();
    const expiresAt = new Date(now.getTime() + TOKEN_TTL_DAYS * 24 * 60 * 60 * 1000);

    // 7. Insertar
    const { data: inserted, error: insertError } = await admin
      .schema('auth')
      .from('worker_tokens')
      .insert({
        user_id: user.id,
        token_hash: hash,
        expires_at: expiresAt.toISOString(),
        device_label: deviceLabel,
      })
      .select('id')
      .single();

    if (insertError || !inserted) {
      logError('issue_worker_token_insert_failed', {
        error: insertError?.message ?? 'no row returned',
      });
      return errorResponse('Internal error', 500);
    }

    logInfo('issue_worker_token_success', {
      user_id: user.id,
      token_id: inserted.id,
      expires_at: expiresAt.toISOString(),
    });

    const response: IssueResponse = {
      workerToken: plaintext,
      expiresAt: expiresAt.toISOString(),
      tokenId: inserted.id,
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
    return errorResponse(message, status);
  }
});
