// Lógica de create-worker (G-02 / SEC-02), con las dependencias inyectadas para
// poder testearla sin Supabase. `index.ts` la conecta a Supabase.
//
// Orden de los chequeos (falla cerrado):
//   método -> Authorization -> JWT válido -> el que llama es admin -> payload.
// Un no-admin recibe 403 sin enterarse de si su payload era válido.
// Decisión de Cristian (18/12/2026): solo un admin crea trabajadores y da roles, incluido admin.

import { conCors, errorResponse, handleCors, jsonResponse } from '../_shared/cors.ts';
import { reportError } from '../_shared/error-reporter.ts';
import { leerJson } from '../_shared/validation.ts';
import { type CreateWorkerInput, validarCreateWorker } from './validate.ts';

export interface CreateWorkerDeps {
  /** Usuario del JWT, o null si el token no es válido. */
  getUser(authHeader: string): Promise<{ id: string } | null>;
  /** ¿El que llama tiene el rol admin? (RPC `has_any_role` con su propio JWT). null si no se pudo verificar. */
  esAdmin(authHeader: string): Promise<boolean | null>;
  /** Crea usuario, perfil, roles y cuentas (con rollback si algo falla). */
  crear(
    input: CreateWorkerInput,
    creadoPor: string,
  ): Promise<{ ok: true; userId: string } | { ok: false; error: string; status: number }>;
}

export function crearHandler(deps: CreateWorkerDeps): (req: Request) => Promise<Response> {
  return conCors(async (req) => {
    const cors = handleCors(req);
    if (cors) return cors;

    try {
      if (req.method !== 'POST') return errorResponse('Method not allowed', 405);

      const authHeader = req.headers.get('Authorization');
      if (!authHeader) return errorResponse('No authorization header', 401);

      const user = await deps.getUser(authHeader);
      if (!user) return errorResponse('Invalid token', 401);

      const admin = await deps.esAdmin(authHeader);
      if (admin === null) {
        return errorResponse('No se pudo verificar tu rol. Reintentá en unos minutos.', 500);
      }
      if (!admin) {
        return errorResponse('Solo un administrador puede crear trabajadores', 403);
      }

      const json = await leerJson(req);
      if (!json.ok) return errorResponse(json.error, 400);
      const valido = validarCreateWorker(json.value);
      if (!valido.ok) return errorResponse(valido.error, 400);

      const res = await deps.crear(valido.value, user.id);
      if (!res.ok) return errorResponse(res.error, res.status);
      return jsonResponse({ success: true, user_id: res.userId });
    } catch (error) {
      console.error('Error en create-worker:', error);
      await reportError(error, { function: 'create-worker', req });
      return errorResponse('Error interno creando el trabajador', 500);
    }
  });
}
