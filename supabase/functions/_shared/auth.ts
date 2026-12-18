/**
 * AUTENTICACIÓN SERVIDOR-A-SERVIDOR (G-03)
 *
 * Las funciones `notify`, `notify-ingreso`, `check-overdue-tasks` y
 * `check-overdue-visits` usan la service role por dentro y no tienen un
 * usuario detrás: solo las puede invocar el servidor (pg_cron / triggers vía
 * pg_net, u otra Edge Function). La anon key y los JWT de usuario son JWT
 * válidos para el gateway, así que el chequeo tiene que estar acá.
 *
 * Se acepta, y nada más:
 *   1. `Authorization: Bearer <SUPABASE_SERVICE_ROLE_KEY>` (el JWT de la service role).
 *   2. `x-cron-secret: <CRON_SECRET>` (secreto compartido; en la base vive en
 *      Vault con el nombre `cron_secret`, en la función como secret `CRON_SECRET`).
 *
 * Falla cerrado: si no hay ninguna de las dos credenciales configuradas,
 * nadie pasa. Comparación en tiempo constante.
 *
 * `notifications-inbox` NO usa esto: valida el JWT del usuario.
 */

import { jsonResponse } from './cors.ts';

export const CRON_SECRET_HEADER = 'x-cron-secret';

export interface ServerAuthConfig {
  serviceRoleKey?: string | null;
  cronSecret?: string | null;
}

/** Comparación en tiempo constante (el largo sí se filtra; los secretos son de largo fijo). */
export function timingSafeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const x = enc.encode(a);
  const y = enc.encode(b);
  if (x.length !== y.length) return false;
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

function bearerToken(req: Request): string | null {
  const header = req.headers.get('Authorization');
  if (!header) return null;
  const match = /^Bearer\s+(.+)$/i.exec(header.trim());
  return match ? match[1].trim() : null;
}

/** ¿El que llama es el servidor (service role o secreto de cron)? */
export function isServerCaller(req: Request, config: ServerAuthConfig): boolean {
  const { serviceRoleKey, cronSecret } = config;

  if (cronSecret) {
    const sent = req.headers.get(CRON_SECRET_HEADER);
    if (sent && timingSafeEqual(sent, cronSecret)) return true;
  }

  if (serviceRoleKey) {
    const token = bearerToken(req);
    if (token && timingSafeEqual(token, serviceRoleKey)) return true;
  }

  return false;
}

/**
 * Devuelve `null` si el que llama es el servidor; si no, la respuesta de rechazo:
 * 401 sin credenciales, 403 con credenciales que no son del servidor
 * (anon key, JWT de usuario, secreto equivocado).
 */
export function requireServerCaller(
  req: Request,
  config: ServerAuthConfig = {
    serviceRoleKey: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
    cronSecret: Deno.env.get('CRON_SECRET'),
  },
): Response | null {
  if (isServerCaller(req, config)) return null;

  const sinCredenciales =
    !req.headers.get('Authorization') && !req.headers.get(CRON_SECRET_HEADER);
  return sinCredenciales
    ? jsonResponse({ success: false, error: 'Authentication required' }, 401)
    : jsonResponse({ success: false, error: 'Forbidden: server-only function' }, 403);
}
