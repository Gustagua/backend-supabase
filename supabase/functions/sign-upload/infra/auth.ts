import { createClient } from 'jsr:@supabase/supabase-js@2';

import { consultarCuentaActiva } from '../../_shared/cuenta_activa.ts';
import { logWarn } from './logger.ts';

export interface AuthenticatedUser {
  readonly id: string;
  readonly jwt: string;
}

export async function authenticateRequest(req: Request): Promise<AuthenticatedUser> {
  const authHeader = req.headers.get('Authorization');
  if (!authHeader) {
    logWarn('sign-upload auth missing Authorization header', {
      event: 'sign_upload_auth_missing_header',
      has_claim_sub: Boolean(req.headers.get('x-jwt-claim-sub')),
    });
    throw new Error('Missing auth');
  }

  if (!authHeader.startsWith('Bearer ')) {
    logWarn('sign-upload auth invalid scheme', {
      event: 'sign_upload_auth_invalid_scheme',
      // Ni un pedazo de la credencial va al log (G-30 / SEC-18): solo el esquema que mandó.
      authorization_scheme: authHeader.split(' ', 1)[0].slice(0, 16),
    });
    throw new Error('Auth fail');
  }

  const jwt = authHeader.slice('Bearer '.length).trim();
  if (!jwt) {
    throw new Error('Auth fail');
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const supabaseServiceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!supabaseUrl || !supabaseServiceRoleKey) {
    logWarn('sign-upload auth missing env', {
      event: 'sign_upload_auth_missing_env',
      has_supabase_url: Boolean(supabaseUrl),
      has_service_role_key: Boolean(supabaseServiceRoleKey),
    });
    throw new Error('Missing supabase env');
  }

  const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });

  const {
    data: { user },
    error,
  } = await adminClient.auth.getUser(jwt);

  if (error || !user?.id) {
    logWarn('sign-upload auth validation failed', {
      event: 'sign_upload_auth_validation_failed',
      error: error?.message ?? null,
      has_claim_sub: Boolean(req.headers.get('x-jwt-claim-sub')),
    });
    throw new Error('Auth fail');
  }

  return {
    id: user.id,
    jwt,
  };
}

/** ¿Sigue activa la cuenta de quien llama? (#103). Con su propio JWT; va después de `authenticateRequest`. */
export async function cuentaActivaDelPedido(req: Request): Promise<boolean> {
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!supabaseUrl || !anonKey) {
    throw new Error('Missing supabase env');
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: req.headers.get('Authorization') ?? '' } },
    auth: {
      persistSession: false,
      autoRefreshToken: false,
      detectSessionInUrl: false,
    },
  });
  return await consultarCuentaActiva(userClient);
}
