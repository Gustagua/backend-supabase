/**
 * REPORTE DE ERRORES DE LAS EDGE FUNCTIONS A SENTRY (G-19, issue #16)
 *
 * Decisión de Cristian (18/12/2026): Sentry para web, mobile y backend, un solo centro de información de errores.
 * Datos: se identifica al usuario con su ID real (el de la cuenta, `user.id`) y se manda la versión y el entorno;
 * nunca correo, nombre ni ubicación.
 *
 * Cómo funciona:
 *   - Manda cada evento a la API de ingesta (envelope) de Sentry con `fetch`: sin SDK ni dependencias nuevas,
 *     y sin bajar paquetes en el runtime de las Edge Functions.
 *   - Configuración por secrets de la función (valores en cada proyecto, nunca en el repo):
 *       SENTRY_DSN          DSN del proyecto. Si falta, NO se reporta y NO falla nada.
 *       SENTRY_ENVIRONMENT  develop | staging | production.
 *       SENTRY_RELEASE      versión del backend (p. ej. el sha corto del despliegue).
 *   - Nunca lanza: un error al reportar no puede romper la función ni cambiar su respuesta.
 *   - No manda cuerpo, headers ni URL del pedido; los correos que aparezcan en un mensaje se tapan.
 *
 * Uso: `await reportError(error, { function: 'check-overdue-tasks', req })` en el `catch` que devuelve el 500
 * (se espera antes de responder: el runtime puede cortar la función al devolver la respuesta).
 */

export interface SentryDsn {
  publicKey: string;
  /** URL de ingesta de envelopes ya armada. */
  envelopeUrl: string;
}

export interface ReportContext {
  /** Nombre de la Edge Function (tag `function`). */
  function: string;
  /** Pedido original: de su JWT se saca el ID del usuario (si lo hay). Nada más del pedido se manda. */
  req?: Request;
  /** ID de usuario explícito (pisa al del JWT). */
  userId?: string | null;
  /** Datos de diagnóstico sin datos personales (conteos, nombres de pasos…). */
  extra?: Record<string, unknown>;
}

export interface ReporterConfig {
  dsn?: string | null;
  environment?: string | null;
  release?: string | null;
  fetch?: typeof fetch;
  /** Para tests. */
  now?: () => number;
  eventId?: () => string;
  /** Tiempo máximo esperando a Sentry. */
  timeoutMs?: number;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/g;
const MAX_TEXTO = 1000;
const MAX_STACK = 4000;

/** `https://<clave>@<host>/<proyecto>` -> datos de ingesta. `null` si el DSN no es válido. */
export function parseDsn(dsn: string | null | undefined): SentryDsn | null {
  if (!dsn) return null;
  try {
    const url = new URL(dsn.trim());
    const publicKey = url.username;
    const segmentos = url.pathname.split('/').filter(Boolean);
    const projectId = segmentos.pop();
    if (!['http:', 'https:'].includes(url.protocol) || !publicKey || !projectId) return null;
    const prefijo = segmentos.length ? `/${segmentos.join('/')}` : '';
    return { publicKey, envelopeUrl: `${url.protocol}//${url.host}${prefijo}/api/${projectId}/envelope/` };
  } catch {
    return null;
  }
}

/** Tapa los correos y recorta: el mensaje de un error puede traer datos de la fila que falló. */
export function limpiarTexto(texto: string, max = MAX_TEXTO): string {
  return texto.replace(EMAIL, '[email]').slice(0, max);
}

/** ID de usuario (`sub`) del JWT del pedido, si es un usuario autenticado. No verifica la firma: es solo un tag. */
export function userIdFromRequest(req: Request | undefined): string | null {
  const header = req?.headers.get('Authorization');
  const token = header ? /^Bearer\s+(.+)$/i.exec(header.trim())?.[1]?.trim() : undefined;
  const payload = token?.split('.')[1];
  if (!payload) return null;
  try {
    const base64 = payload.replace(/-/g, '+').replace(/_/g, '/');
    const claims = JSON.parse(atob(base64.padEnd(Math.ceil(base64.length / 4) * 4, '=')));
    return typeof claims.sub === 'string' && UUID.test(claims.sub) && claims.role === 'authenticated'
      ? claims.sub
      : null;
  } catch {
    return null;
  }
}

function unEventoDeError(error: unknown) {
  if (error instanceof Error) {
    return {
      type: error.name || 'Error',
      value: limpiarTexto(error.message),
      stack: error.stack ? limpiarTexto(error.stack, MAX_STACK) : undefined,
    };
  }
  const value = typeof error === 'string' ? error : (() => {
    try {
      return JSON.stringify(error) ?? String(error);
    } catch {
      return String(error);
    }
  })();
  return { type: 'Error', value: limpiarTexto(value), stack: undefined };
}

export function createReporter(config: ReporterConfig = {}) {
  const doFetch = config.fetch ?? fetch;
  const now = config.now ?? (() => Date.now());
  const newEventId = config.eventId ?? (() => crypto.randomUUID().replaceAll('-', ''));
  const timeoutMs = config.timeoutMs ?? 2000;

  async function send(
    level: 'error' | 'warning',
    ctx: ReportContext,
    cuerpo: { exception?: ReturnType<typeof unEventoDeError>; message?: string },
  ): Promise<boolean> {
    try {
      const dsn = parseDsn(config.dsn);
      if (!dsn) return false;

      const userId = ctx.userId ?? userIdFromRequest(ctx.req);
      const extra: Record<string, unknown> = { ...ctx.extra };
      if (cuerpo.exception?.stack) extra.stack = cuerpo.exception.stack;

      const event = {
        event_id: newEventId(),
        timestamp: now() / 1000,
        platform: 'javascript',
        level,
        environment: config.environment || 'unknown',
        release: config.release || 'unknown',
        tags: { function: ctx.function, runtime: 'deno', component: 'edge-function' },
        // Solo el ID de la cuenta (decisión de Cristian, 18/12/2026): sin correo, nombre, IP ni ubicación.
        ...(userId ? { user: { id: userId } } : {}),
        ...(Object.keys(extra).length ? { extra } : {}),
        ...(cuerpo.exception
          ? { exception: { values: [{ type: cuerpo.exception.type, value: cuerpo.exception.value }] } }
          : { message: cuerpo.message }),
      };
      const envelope = [
        JSON.stringify({ event_id: event.event_id, sent_at: new Date(now()).toISOString() }),
        JSON.stringify({ type: 'event' }),
        JSON.stringify(event),
      ].join('\n');

      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), timeoutMs);
      try {
        const res = await doFetch(dsn.envelopeUrl, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/x-sentry-envelope',
            'X-Sentry-Auth':
              `Sentry sentry_version=7, sentry_client=gustagua-edge/1.0, sentry_key=${dsn.publicKey}`,
          },
          body: envelope,
          signal: controller.signal,
        });
        await res.body?.cancel();
        return res.ok;
      } finally {
        clearTimeout(timer);
      }
    } catch {
      // Reportar nunca rompe a la función. Lo único que queda es el log de la propia función.
      return false;
    }
  }

  return {
    /** Reporta una excepción. Devuelve si Sentry la aceptó (false también si no hay DSN). */
    reportError(error: unknown, ctx: ReportContext): Promise<boolean> {
      return send('error', ctx, { exception: unEventoDeError(error) });
    },
    /** Reporta un problema sin excepción (p. ej. un cron que terminó con errores parciales). */
    reportMessage(message: string, ctx: ReportContext, level: 'error' | 'warning' = 'error'): Promise<boolean> {
      return send(level, ctx, { message: limpiarTexto(message) });
    },
  };
}

function reporterDelEntorno() {
  return createReporter({
    dsn: Deno.env.get('SENTRY_DSN'),
    environment: Deno.env.get('SENTRY_ENVIRONMENT'),
    release: Deno.env.get('SENTRY_RELEASE'),
  });
}

/** Reporta una excepción con la configuración de los secrets de la función. Nunca lanza. */
export async function reportError(error: unknown, ctx: ReportContext): Promise<boolean> {
  try {
    return await reporterDelEntorno().reportError(error, ctx);
  } catch {
    return false;
  }
}

/** Reporta un mensaje con la configuración de los secrets de la función. Nunca lanza. */
export async function reportMessage(
  message: string,
  ctx: ReportContext,
  level: 'error' | 'warning' = 'error',
): Promise<boolean> {
  try {
    return await reporterDelEntorno().reportMessage(message, ctx, level);
  } catch {
    return false;
  }
}
