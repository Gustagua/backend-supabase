import { createClient } from 'jsr:@supabase/supabase-js@2';

import type { FirmasRegistro, ResultadoSolicitar } from '../application/legacy_rate_limit.ts';
import { ErrorLegacy } from '../domain/legacy_guards.ts';

// deno-lint-ignore no-explicit-any
type Cliente = any;

/** Registro de solicitudes de firma sobre `pileteria.firmas_solicitar`, que solo ejecuta la service_role. */
export class SupabaseFirmasRegistro implements FirmasRegistro {
  constructor(private readonly client: Cliente) {}

  async solicitar(
    piletero: string,
    cantidad: number,
    limitePorHora: number
  ): Promise<ResultadoSolicitar> {
    const { data, error } = await this.client.schema('pileteria').rpc('firmas_solicitar', {
      p_piletero_id: piletero,
      p_cantidad: cantidad,
      p_limite: limitePorHora,
    });
    if (error) {
      throw new Error(`firmas_solicitar: ${error.message ?? String(error)}`);
    }
    const resultado = (data as { resultado?: string; retry_after?: number } | null)?.resultado;
    if (resultado === 'ok') return { resultado: 'ok' };
    if (resultado === 'excede') return { resultado: 'excede' };
    if (resultado === 'limite') {
      return { resultado: 'limite', retryAfterSeg: Number(data.retry_after) || 60 };
    }
    throw new Error(`firmas_solicitar: respuesta inesperada (${String(resultado)})`);
  }
}

export function createFirmasRegistroFromEnv(): SupabaseFirmasRegistro {
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) {
    throw new ErrorLegacy(
      503,
      'UPLOAD_RATE_LIMIT_UNAVAILABLE',
      'Falta la configuración de Supabase para comprobar el límite de subidas.'
    );
  }
  return new SupabaseFirmasRegistro(
    createClient(url, key, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    })
  );
}
