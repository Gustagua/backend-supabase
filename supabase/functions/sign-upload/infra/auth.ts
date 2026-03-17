import { createClient } from 'jsr:@supabase/supabase-js@2';

import type { AuthenticatedUser } from '../domain/upload_types.ts';
import { logWarn } from './logger.ts';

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
      authorization_prefix: authHeader.slice(0, 12),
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
      jwt_prefix: jwt.slice(0, 16),
      has_claim_sub: Boolean(req.headers.get('x-jwt-claim-sub')),
    });
    throw new Error('Auth fail');
  }

  return {
    id: user.id,
    jwt,
  };
}
