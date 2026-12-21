// HTTP de `archivar-fotos-historico` (backend-supabase#27), con las dependencias inyectadas para probarlo sin Supabase ni R2.
// `index.ts` lo conecta.
//
//   POST { dry_run?: boolean (por defecto true), limite?: entero }
//   Solo el servidor (service role o x-cron-secret). `dry_run` es true salvo que el cuerpo diga `false` a propósito.
//   200 con el resumen; 207 si hubo errores o la corrida se cortó por errores de R2; 503 si falta el token de R2 del
//   archivado y no es dry_run; 500 ante un fallo inesperado (se reporta a Sentry).

import { conCors, corsHeaders } from '../_shared/cors.ts';
import { leerCuerpo, z } from '../_shared/validation.ts';
import type { ConfigOrigen } from '../sign-read/resolver.ts';
import { type Dependencias, ejecutar, type RepoArchivo, type Resumen } from './archivador.ts';
import { type LimitesArchivado, opcionesDe, TOPE_MAXIMO } from './config.ts';
import type { ArchivoR2 } from './r2_archivo.ts';

export interface ArchivarDeps {
  /** null si el que llama es el servidor; si no, la respuesta de rechazo (`requireServerCaller`). */
  autorizar(req: Request): Response | null;
  readonly repo: RepoArchivo;
  /** null si el token de R2 del archivado no está configurado. */
  readonly r2: ArchivoR2 | null;
  readonly origen: ConfigOrigen;
  readonly limites: LimitesArchivado;
  readonly ahoraMs?: () => number;
  reportarError?(error: unknown, req: Request): Promise<unknown>;
  reportarMensaje?(mensaje: string, req: Request, extra: Record<string, unknown>): Promise<unknown>;
}

export const pedidoSchema = z.object({
  dry_run: z.boolean().optional(),
  limite: z.number().int().min(1).max(TOPE_MAXIMO).optional(),
});

function json(status: number, cuerpo: unknown): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
  });
}

export function crearHandler(deps: ArchivarDeps): (req: Request) => Promise<Response> {
  return conCors(async (req: Request): Promise<Response> => {
    const denegado = deps.autorizar(req);
    if (denegado) return denegado;
    if (req.method !== 'POST') return json(405, { success: false, error: 'Method not allowed' });

    const cuerpo = await leerCuerpo(req, pedidoSchema.optional(), { opcional: true });
    if (!cuerpo.ok) return json(400, { success: false, error: cuerpo.error });
    const pedido = cuerpo.value ?? {};
    // Solo un `false` explícito saca el modo de solo plan.
    const dryRun = pedido.dry_run !== false;

    if (!dryRun && !deps.r2) {
      return json(503, {
        success: false,
        error: 'almacenamiento_no_disponible: falta el token de R2 del archivado (R2_ARCHIVO_ACCESS_KEY_ID y R2_ARCHIVO_SECRET_ACCESS_KEY)',
      });
    }

    const inicio = (deps.ahoraMs ?? Date.now)();
    try {
      const dependencias: Dependencias = {
        repo: deps.repo,
        r2: dryRun ? null : deps.r2,
        origen: deps.origen,
        ahoraMs: deps.ahoraMs,
        avisarSemanaOmitida: (s) =>
          deps.reportarMensaje?.(
            `archivar-fotos-historico: se salta la semana ${s.semana} de la piscina ${s.piscina_id} (${s.motivo}); no se borró nada de esa semana`,
            req,
            { ...s },
          ) ?? Promise.resolve(),
      };
      const resumen: Resumen = await ejecutar(dependencias, opcionesDe(deps.limites, dryRun, pedido.limite));
      const parcial = resumen.errores > 0 || resumen.detenida === 'errores_seguidos';
      if (parcial) {
        await deps.reportarMensaje?.(
          `archivar-fotos-historico terminó con ${resumen.errores} error(es)${resumen.detenida ? ` y se detuvo por ${resumen.detenida}` : ''}`,
          req,
          { archivadas: resumen.archivadas, errores: resumen.errores, omitidas: resumen.omitidas },
        );
      }
      return json(parcial ? 207 : 200, {
        success: !parcial,
        ...resumen,
        duration_ms: (deps.ahoraMs ?? Date.now)() - inicio,
      });
    } catch (error) {
      await deps.reportarError?.(error, req);
      return json(500, { success: false, error: 'Error interno al archivar las fotos del histórico' });
    }
  });
}
