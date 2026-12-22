// Lectura del cuerpo de sign-upload (G-30): un objeto JSON. Sin `Deno.serve`, para poder probarla.
import { leerJson, validar, z } from '../../_shared/validation.ts';

const cuerpoSchema = z.record(z.string(), z.unknown());

/**
 * Lee el cuerpo del pedido. Un cuerpo vacío, que no es JSON o que no es un objeto queda como `{}`: la validación del
 * contrato (`parsearPedidoV3`) responde `valor_fuera_de_rango` con el campo que falta (`accion`). Así todo error de
 * sign-upload, sea cual sea el pedido, tiene la forma del contrato (código estable, mensaje y si es reintentable).
 */
export async function leerCuerpoDelPedido(req: Request): Promise<Record<string, unknown>> {
  const leido = await leerJson(req, { opcional: true });
  const objeto = leido.ok ? validar(cuerpoSchema, leido.value === undefined ? {} : leido.value) : leido;
  return objeto.ok ? (objeto.value as Record<string, unknown>) : {};
}
