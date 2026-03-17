import { createClient } from 'jsr:@supabase/supabase-js@2';

import type { AuthenticatedUser } from '../domain/upload_types.ts';

export async function authenticateRequest(req: Request): Promise<AuthenticatedUser> {
  const authHeader = req.headers.get('Authorization');
  if (!authHeader) {
    throw new Error('Missing auth');
  }

  const jwt = authHeader.replace('Bearer ', '').trim();
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const supabaseAnonKey = Deno.env.get('SUPABASE_ANON_KEY');

  if (!supabaseUrl || !supabaseAnonKey) {
    throw new Error('Missing supabase env');
  }

  const userClient = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: `Bearer ${jwt}` } },
  });

  const {
    data: { user },
    error,
  } = await userClient.auth.getUser(jwt);

  if (error || !user) {
    throw new Error('Auth fail');
  }

  return {
    id: user.id,
    jwt,
  };
}
