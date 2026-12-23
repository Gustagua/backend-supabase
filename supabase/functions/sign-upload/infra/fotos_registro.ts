import { createClient } from 'jsr:@supabase/supabase-js@2';

import type {
  FirmarInput,
  FotoRegistrada,
  FotosRegistro,
  ReemplazarInput,
  ResultadoFirmar,
  ResultadoReemplazar,
} from '../domain/fotos_registro.ts';
import { ErrorV3 } from '../domain/upload_v3.ts';

// deno-lint-ignore no-explicit-any
type Cliente = any;

/** Registro de subidas sobre las funciones `pileteria.fotos_*`, que solo ejecuta la service_role (ver la migración 20261220140000). */
export class SupabaseFotosRegistro implements FotosRegistro {
  constructor(private readonly client: Cliente) {}

  private async rpc(nombre: string, args: Record<string, unknown>): Promise<Record<string, unknown>> {
    const { data, error } = await this.client.schema('pileteria').rpc(nombre, args);
    if (error) {
      throw new ErrorV3('error_interno', 'No se pudo leer o escribir el registro de subidas.', {
        detalle: `${nombre}: ${error.message ?? String(error)}`,
      });
    }
    return (data ?? {}) as Record<string, unknown>;
  }

  async firmar(input: FirmarInput): Promise<ResultadoFirmar> {
    const d = await this.rpc('fotos_firmar', {
      p_piletero_id: input.piletero,
      p_foto_id: input.fotoId,
      p_reporte_local_id: input.reporteLocalId,
      p_clave: input.clave,
      p_url: input.url,
      p_tipo: input.tipo,
      p_bytes: input.bytes,
      p_limite: input.limitePorHora,
    });
    switch (d.resultado) {
      case 'firmada':
        return {
          resultado: 'firmada',
          clave: String(d.clave),
          tipo: String(d.tipo),
          bytes: Number(d.bytes),
          reemplazo: d.reemplazo === true,
          claveAnterior: d.clave_anterior ? String(d.clave_anterior) : null,
        };
      case 'subida':
      case 'vinculada':
        return {
          resultado: d.resultado,
          clave: String(d.clave),
          tipo: String(d.tipo),
          bytes: Number(d.bytes),
        };
      case 'descartada':
      case 'conflicto':
        return { resultado: d.resultado };
      case 'limite':
        return { resultado: 'limite', retryAfterSeg: Number(d.retry_after) || 60 };
      default:
        throw new ErrorV3('error_interno', 'Respuesta inesperada del registro de subidas.', {
          detalle: `fotos_firmar: ${String(d.resultado)}`,
        });
    }
  }

  async obtener(piletero: string, fotoId: string): Promise<FotoRegistrada | null> {
    const { data, error } = await this.client
      .schema('pileteria')
      .rpc('fotos_obtener', { p_piletero_id: piletero, p_foto_id: fotoId });
    if (error) {
      throw new ErrorV3('error_interno', 'No se pudo leer el registro de subidas.', {
        detalle: `fotos_obtener: ${error.message ?? String(error)}`,
      });
    }
    if (!data) return null;
    return {
      estado: data.estado,
      clave: data.clave ?? null,
      url: data.url ?? null,
      tipo: data.tipo ?? null,
      bytes: data.bytes === null || data.bytes === undefined ? null : Number(data.bytes),
      reporteLocalId: data.reporte_local_id ?? null,
    };
  }

  async confirmar(piletero: string, fotoId: string) {
    const d = await this.rpc('fotos_confirmar', { p_piletero_id: piletero, p_foto_id: fotoId });
    return { resultado: d.resultado as 'subida' | 'vinculada' | 'descartada' | 'no_encontrada' };
  }

  async descartar(piletero: string, fotoId: string) {
    const d = await this.rpc('fotos_descartar', { p_piletero_id: piletero, p_foto_id: fotoId });
    return {
      resultado: d.resultado as 'descartada' | 'vinculada',
      clave: d.clave ? String(d.clave) : null,
    };
  }

  async marcarFaltante(piletero: string, fotoId: string): Promise<void> {
    await this.rpc('fotos_marcar_faltante', { p_piletero_id: piletero, p_foto_id: fotoId });
  }

  async reemplazar(input: ReemplazarInput): Promise<ResultadoReemplazar> {
    const d = await this.rpc('fotos_reemplazar', {
      p_piletero_id: input.piletero,
      p_foto_id: input.fotoId,
      p_foto_nueva_id: input.fotoNuevaId,
      p_reporte_local_id: input.reporteLocalId,
    });
    switch (d.resultado) {
      case 'reemplazada':
      case 'vinculada':
      case 'descartada':
      case 'conflicto':
      case 'sin_acceso':
        return { resultado: d.resultado, clave: d.clave ? String(d.clave) : null };
      default:
        throw new ErrorV3('error_interno', 'Respuesta inesperada del registro de subidas.', {
          detalle: `fotos_reemplazar: ${String(d.resultado)}`,
        });
    }
  }
}

export function createFotosRegistroFromEnv(): SupabaseFotosRegistro {
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) {
    throw new ErrorV3('error_interno', 'Falta la configuración de Supabase de la función.');
  }
  return new SupabaseFotosRegistro(
    createClient(url, key, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    })
  );
}
