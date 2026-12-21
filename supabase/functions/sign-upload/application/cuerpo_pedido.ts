// Lectura del cuerpo de sign-upload (G-30): un objeto JSON. Sin `Deno.serve`, para poder probarla.
import { leerJson, validar, z } from '../../_shared/validation.ts';
import { esPedidoV3 } from '../domain/upload_v3.ts';

const cuerpoSchema = z.record(z.string(), z.unknown());

export type CuerpoDelPedido =
  | { readonly ok: true; readonly body: Record<string, unknown> }
  | { readonly ok: false; readonly error: string };

/**
 * Lee el cuerpo del pedido. Un cuerpo vacío es `{}` (cada versión pide lo suyo y responde su propio error). Uno que no es
 * JSON o no es un objeto es un error 400, salvo que el pedido sea v3 por encabezado o query: ahí sigue como `{}` y la
 * validación v3 responde con el contrato (`valor_fuera_de_rango`).
 */
export async function leerCuerpoDelPedido(req: Request): Promise<CuerpoDelPedido> {
  const leido = await leerJson(req, { opcional: true });
  const objeto = leido.ok ? validar(cuerpoSchema, leido.value === undefined ? {} : leido.value) : leido;
  if (objeto.ok) return { ok: true, body: objeto.value as Record<string, unknown> };
  if (esPedidoV3(req, {})) return { ok: true, body: {} };
  return { ok: false, error: objeto.error };
}
