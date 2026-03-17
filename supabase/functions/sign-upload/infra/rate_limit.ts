import { createClient } from 'jsr:@supabase/supabase-js@2';

interface CheckRateLimitInput {
  readonly jwt: string;
  readonly maxFilesPerHour: number;
}

export async function checkHourlyRateLimit(input: CheckRateLimitInput): Promise<boolean> {
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const supabaseAnonKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!supabaseUrl || !supabaseAnonKey) {
    return false;
  }

  const userClient = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: `Bearer ${input.jwt}` } },
  });

  const since = new Date(Date.now() - 1000 * 60 * 60).toISOString();

  const { count, error } = await userClient
    .from('pileteria.reporte_imagenes')
    .select('id', { count: 'exact', head: true })
    .gte('created_at', since);

  if (error) {
    return false;
  }

  return (count ?? 0) >= input.maxFilesPerHour;
}
