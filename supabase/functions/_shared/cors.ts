// CORS de las Edge Functions (G-30 / SEC-16).
//
// Solo los navegadores aplican CORS. Las apps nativas (mobile) y el servidor (pg_cron, triggers, otras funciones) no
// mandan `Origin` ni lo necesitan, así que el único origen que tiene que recibir `Access-Control-Allow-Origin` es el de
// las webs (panel de supervisores). La lista sale de la variable `CORS_ALLOWED_ORIGINS` de cada proyecto de Supabase
// (orígenes completos separados por coma; ver docs/edge-functions.md). Sin la variable no se habilita ningún origen.
// Nunca se responde `*` ni se refleja un origen que no está en la lista.
//
// Cada función envuelve su handler con `conCors(...)`: el envoltorio deja `Access-Control-Allow-Origin` (y `Vary: Origin`)
// bien puestos en todas las respuestas, también en las de error y en las de `requireServerCaller`.

/** Encabezados CORS que no dependen del origen. El `Allow-Origin` lo pone `conCors`, nunca el código de la función. */
export const corsHeaders = {
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, PATCH, DELETE, OPTIONS',
};

export const ENV_ORIGENES = 'CORS_ALLOWED_ORIGINS';

/** Normaliza un origen: minúsculas y sin barra final. Devuelve null si no es un origen `http(s)://host[:puerto]`. */
export function normalizarOrigen(crudo: string): string | null {
  const t = crudo.trim().replace(/\/+$/, '').toLowerCase();
  if (!/^https?:\/\/[^\s/*?#]+$/.test(t)) return null;
  return t;
}

/** Lee la lista de orígenes permitidos (texto separado por comas). Descarta lo que no es un origen válido, incluido `*`. */
export function parsearOrigenes(crudo: string | undefined | null): string[] {
  if (!crudo) return [];
  const lista: string[] = [];
  for (const parte of crudo.split(',')) {
    const origen = normalizarOrigen(parte);
    if (origen && !lista.includes(origen)) lista.push(origen);
  }
  return lista;
}

export function origenesPermitidos(): string[] {
  return parsearOrigenes(Deno.env.get(ENV_ORIGENES));
}

/** El origen de la petición (normalizado) si está en la lista, o null. */
export function origenAceptado(req: Request, permitidos: string[] = origenesPermitidos()): string | null {
  const origen = req.headers.get('Origin');
  if (!origen) return null;
  const normal = normalizarOrigen(origen);
  return normal !== null && permitidos.includes(normal) ? normal : null;
}

/**
 * Ajusta los encabezados CORS de una respuesta según el `Origin` de la petición: quita cualquier `Allow-Origin` que haya
 * puesto la función y deja solo el del origen aceptado. Siempre agrega `Vary: Origin` (la respuesta depende del origen).
 */
export function aplicarCors(req: Request, res: Response, permitidos: string[] = origenesPermitidos()): Response {
  const headers = new Headers(res.headers);
  headers.delete('Access-Control-Allow-Origin');
  headers.delete('Access-Control-Allow-Credentials');
  const origen = origenAceptado(req, permitidos);
  if (origen) headers.set('Access-Control-Allow-Origin', origen);
  const vary = headers.get('Vary');
  if (!vary) headers.set('Vary', 'Origin');
  else if (!vary.split(',').some((v) => v.trim().toLowerCase() === 'origin' || v.trim() === '*')) {
    headers.set('Vary', `${vary}, Origin`);
  }
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers });
}

/** Envuelve el handler de una función para que el CORS lo decida la lista de orígenes y no la función. */
export function conCors(
  handler: (req: Request) => Response | Promise<Response>,
): (req: Request) => Promise<Response> {
  return async (req) => aplicarCors(req, await handler(req));
}

export function handleCors(req: Request): Response | null {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  return null;
}

export function jsonResponse(data: unknown, status = 200): Response {
  return new Response(
    JSON.stringify(data),
    { status, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
  );
}

export function errorResponse(message: string, status = 400): Response {
  return jsonResponse({ success: false, error: message }, status);
}
