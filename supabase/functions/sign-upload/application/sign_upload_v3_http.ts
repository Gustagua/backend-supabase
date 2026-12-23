// Capa HTTP de sign-upload v3: autentica, valida el pedido, ejecuta el caso de uso y traduce todo error al contrato
// (código estable + estado HTTP + si es reintentable). Sin `Deno.serve`, para poder probarla.
import { ErrorV3, parsearPedidoV3 } from '../domain/upload_v3.ts';
import type { SignUploadV3Deps } from './sign_upload_v3_usecase.ts';
import { handleSignUploadV3 } from './sign_upload_v3_usecase.ts';

export interface ContextoV3 {
  /** Valida el JWT del pedido; lanza `Error('Missing auth' | 'Auth fail')` si no hay sesión válida. */
  readonly autenticar: () => Promise<{ readonly id: string }>;
  /** ¿La cuenta de quien llama sigue activa? (#103). Si no se puede saber, lanza. */
  readonly cuentaActiva: () => Promise<boolean>;
  readonly crearDeps: (userId: string) => SignUploadV3Deps;
  /** Se llama con los errores inesperados (los 5xx que no son del almacenamiento), para Sentry. */
  readonly reportar?: (error: unknown) => Promise<unknown>;
}

export interface RespuestaHttpV3 {
  readonly status: number;
  readonly body: Record<string, unknown>;
  readonly headers: Record<string, string>;
}

const SIN_SESION = new Set(['Missing auth', 'Auth fail']);

function deError(error: ErrorV3): RespuestaHttpV3 {
  const headers: Record<string, string> = {};
  if (error.options.retryAfterSeg !== undefined) {
    headers['Retry-After'] = String(error.options.retryAfterSeg);
  }
  return {
    status: error.status,
    headers,
    body: {
      codigo: error.codigo,
      mensaje: error.message,
      reintentable: error.reintentable,
      // El detalle de un 5xx puede traer texto interno: solo se devuelve el de los errores del pedido.
      ...(error.options.detalle && error.status < 500 ? { detalle: error.options.detalle } : {}),
      ...(error.options.retryAfterSeg !== undefined
        ? { retry_after: error.options.retryAfterSeg }
        : {}),
    },
  };
}

export async function ejecutarV3(
  cuerpo: Record<string, unknown>,
  ctx: ContextoV3
): Promise<RespuestaHttpV3> {
  try {
    let usuario: { readonly id: string };
    try {
      usuario = await ctx.autenticar();
    } catch (error) {
      const msg = error instanceof Error ? error.message : String(error);
      if (SIN_SESION.has(msg)) {
        throw new ErrorV3('sin_sesion', 'Tu sesión venció. Iniciá sesión de nuevo.');
      }
      throw new ErrorV3('error_interno', 'No se pudo validar la sesión.', { detalle: msg });
    }

    // Va antes de validar el pedido y de armar las dependencias: una cuenta desactivada no llega al registro ni a R2.
    if (!(await ctx.cuentaActiva())) {
      throw new ErrorV3(
        'cuenta_desactivada',
        'Tu cuenta está desactivada, así que no se puede enviar. Lo que cargaste sigue en este teléfono. Avisá a tu supervisor.'
      );
    }

    const pedido = parsearPedidoV3(cuerpo);
    const respuesta = await handleSignUploadV3(pedido, ctx.crearDeps(usuario.id));
    return { status: 200, headers: {}, body: { ...respuesta } };
  } catch (error) {
    if (error instanceof ErrorV3) {
      if (error.codigo === 'error_interno') await ctx.reportar?.(error);
      return deError(error);
    }
    await ctx.reportar?.(error);
    return deError(new ErrorV3('error_interno', 'Error interno. Se reintenta solo.'));
  }
}
