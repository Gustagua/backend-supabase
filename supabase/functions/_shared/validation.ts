// Validación de entradas de las Edge Functions (G-30 / SEC-17).
//
// Todas las funciones con cuerpo lo validan con un esquema zod antes de usarlo: nada se castea con `as`. Un cuerpo que no
// es JSON, que no es un objeto o que no cumple el esquema da 400 con un mensaje que dice qué campo falla y qué se espera.
// Este módulo es puro (sin red ni Supabase) para poder testearlo.
//
// zod va fijado a una versión exacta: se importa por `npm:` y Supabase lo empaqueta al desplegar.
import { z } from 'npm:zod@3.25.76';

export { z };

export type Parseado<T> = { ok: true; value: T } | { ok: false; error: string };

const ESPERADO: Record<string, string> = {
  string: 'texto',
  number: 'un número',
  integer: 'un número entero',
  float: 'un número',
  boolean: 'verdadero o falso',
  array: 'una lista',
  object: 'un objeto',
  bigint: 'un número entero',
  date: 'una fecha',
  null: 'nulo',
  undefined: 'vacío',
};

/**
 * Mensajes por defecto en español. Va como `errorMap` de cada `safeParse`: un mensaje que el esquema trae propio
 * (`z.string().min(1, 'no puede estar vacío')`) tiene prioridad sobre este.
 */
export const mapaDeErrores: z.ZodErrorMap = (issue) => {
  switch (issue.code) {
    case 'invalid_type':
      if (issue.received === 'undefined') return { message: 'es obligatorio' };
      return { message: `tiene que ser ${ESPERADO[issue.expected] ?? issue.expected}` };
    case 'invalid_enum_value':
      return { message: `tiene que ser uno de: ${issue.options.join(', ')}` };
    case 'invalid_literal':
      return { message: `tiene que ser ${JSON.stringify(issue.expected)}` };
    case 'unrecognized_keys':
      return { message: `tiene campos que no existen: ${issue.keys.join(', ')}` };
    case 'invalid_union':
    case 'invalid_union_discriminator':
      return { message: 'no tiene un formato válido' };
    case 'too_small':
      if (issue.type === 'string') {
        return {
          message: issue.minimum === 1
            ? 'no puede estar vacío'
            : `tiene que tener al menos ${issue.minimum} caracteres`,
        };
      }
      if (issue.type === 'array') {
        return {
          message: issue.minimum === 1
            ? 'tiene que tener al menos un elemento'
            : `tiene que tener al menos ${issue.minimum} elementos`,
        };
      }
      return {
        message: issue.inclusive ? `tiene que ser como mínimo ${issue.minimum}` : `tiene que ser mayor que ${issue.minimum}`,
      };
    case 'too_big':
      if (issue.type === 'string') return { message: `tiene que tener como máximo ${issue.maximum} caracteres` };
      if (issue.type === 'array') return { message: `tiene que tener como máximo ${issue.maximum} elementos` };
      return {
        message: issue.inclusive ? `tiene que ser como máximo ${issue.maximum}` : `tiene que ser menor que ${issue.maximum}`,
      };
    case 'invalid_string':
      return { message: issue.validation === 'uuid' ? 'tiene que ser un UUID' : 'no tiene un formato válido' };
    default:
      return { message: 'no es válido' };
  }
};

/** «campo: detalle» del primer problema; si el problema es del cuerpo entero, «El cuerpo <detalle>». */
export function mensajeDeZod(error: z.ZodError): string {
  const issue = error.issues[0];
  if (!issue) return 'El cuerpo no es válido';
  const ruta = issue.path.map(String).join('.');
  return ruta ? `${ruta}: ${issue.message}` : `El cuerpo ${issue.message}`;
}

/** Valida un valor ya leído contra un esquema. Nunca lanza. */
export function validar<T>(schema: z.ZodType<T, z.ZodTypeDef, unknown>, dato: unknown): Parseado<T> {
  const r = schema.safeParse(dato, { errorMap: mapaDeErrores });
  return r.success ? { ok: true, value: r.data } : { ok: false, error: mensajeDeZod(r.error) };
}

export const ERROR_NO_JSON = 'El cuerpo debe ser JSON válido';

/**
 * Lee el cuerpo como JSON. Con `opcional`, un cuerpo vacío es válido (queda `undefined`); un cuerpo que no es JSON es
 * siempre un error: antes varias funciones lo convertían en `{}` y seguían.
 */
export async function leerJson(
  req: Request,
  opciones: { opcional?: boolean } = {},
): Promise<Parseado<unknown>> {
  let texto: string;
  try {
    texto = await req.text();
  } catch {
    return { ok: false, error: ERROR_NO_JSON };
  }
  if (texto.trim() === '') {
    return opciones.opcional
      ? { ok: true, value: undefined }
      : { ok: false, error: 'El cuerpo es obligatorio y tiene que ser JSON' };
  }
  try {
    return { ok: true, value: JSON.parse(texto) };
  } catch {
    return { ok: false, error: ERROR_NO_JSON };
  }
}

/** Lee el cuerpo como JSON y lo valida contra el esquema. */
export async function leerCuerpo<T>(
  req: Request,
  schema: z.ZodType<T, z.ZodTypeDef, unknown>,
  opciones: { opcional?: boolean } = {},
): Promise<Parseado<T>> {
  const json = await leerJson(req, opciones);
  if (!json.ok) return json;
  return validar(schema, json.value);
}

/** Campo opcional que también acepta `null` (el cliente lo manda así) y queda `undefined`. */
export const opt = <T extends z.ZodTypeAny>(schema: T) =>
  schema.nullish().transform((v): z.output<T> | undefined => v ?? undefined);

/** Fecha y hora en texto (ISO 8601, con o sin zona: la app manda la hora local sin zona). */
export const fechaHora = () =>
  z.string().refine((v) => !Number.isNaN(Date.parse(v)), { message: 'tiene que ser una fecha y hora válida' });

/** Id entero positivo (clave numérica de la base). */
export const idEntero = () => z.number().int().positive();
