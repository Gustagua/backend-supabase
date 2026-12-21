// Validación del payload de create-worker (G-02 / SEC-02; esquema zod en G-30 / SEC-17).
// Puro para poder testearlo sin Supabase.
import { type Parseado, validar, z } from '../_shared/validation.ts';

/**
 * Roles que create-worker puede asignar: los de `worker.roles` (semilla de
 * 20260119000001_initial_schema.sql). Un código fuera de esta lista se rechaza
 * con 400; antes se ignoraba en silencio. Solo un admin llega a esta validación
 * (decisión de Cristian, 18/12/2026), así que `admin` es asignable.
 */
export const ROLES_PERMITIDOS = [
  'admin',
  'piletero',
  'supervisor_pileteria',
  'gestor_stock',
] as const;

/** Largo mínimo de la contraseña (la recomendada por Supabase; el piso de config.toml es 6). */
export const PASSWORD_MIN = 8;
export const PASSWORD_MAX = 72; // límite de bcrypt
const TEXTO_MAX = 200;
const EMAIL_MAX = 254;
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
/** Misma regla que `worker.validar_telefono_perfil` (disparador de worker.profiles): dígitos, espacios, +, - y paréntesis, 6 a 20. */
const TELEFONO_RE = /^[0-9 +()-]{6,20}$/;

/** Texto opcional: vacío o solo espacios queda en null. */
const textoOpcional = z
  .string()
  .trim()
  .max(TEXTO_MAX, `es demasiado largo (máximo ${TEXTO_MAX} caracteres)`)
  .nullish()
  .transform((v) => (v ? v : null));

const sinRepetidos = <T>(lista: T[] | null | undefined): T[] => [...new Set(lista ?? [])];

export const createWorkerSchema = z.object({
  email: z
    .string()
    .trim()
    .min(1, 'es obligatorio')
    .max(EMAIL_MAX, 'no es válido')
    .regex(EMAIL_RE, 'no es un email válido'),
  password: z
    .string()
    .min(1, 'es obligatoria')
    .min(PASSWORD_MIN, `debe tener al menos ${PASSWORD_MIN} caracteres`)
    .max(PASSWORD_MAX, `no puede superar los ${PASSWORD_MAX} caracteres`),
  nombre: z
    .string()
    .trim()
    .min(1, 'es obligatorio')
    .max(TEXTO_MAX, `es demasiado largo (máximo ${TEXTO_MAX} caracteres)`),
  apellido: textoOpcional,
  // Vacío o solo espacios queda en null; si trae algo, solo números, espacios, +, - y paréntesis (6 a 20).
  telefono: z
    .string()
    .trim()
    .max(TEXTO_MAX, `es demasiado largo (máximo ${TEXTO_MAX} caracteres)`)
    .refine((v) => v === '' || TELEFONO_RE.test(v), {
      message: 'solo puede tener números, espacios, +, - y paréntesis (entre 6 y 20)',
    })
    .nullish()
    .transform((v) => (v ? v : null)),
  roles: z
    .array(z.string())
    .nullish()
    .superRefine((roles, ctx) => {
      const invalidos = sinRepetidos(roles).filter(
        (r) => !(ROLES_PERMITIDOS as readonly string[]).includes(r),
      );
      if (invalidos.length > 0) {
        ctx.addIssue({
          code: 'custom',
          message: `Roles no permitidos: ${invalidos.join(', ')}. Permitidos: ${ROLES_PERMITIDOS.join(', ')}`,
        });
      }
    })
    .transform(sinRepetidos),
  cuentas: z.array(z.string().uuid()).nullish().transform(sinRepetidos),
});

export type CreateWorkerInput = z.output<typeof createWorkerSchema>;

export type ResultadoValidacion = Parseado<CreateWorkerInput>;

export function validarCreateWorker(body: unknown): ResultadoValidacion {
  return validar(createWorkerSchema, body);
}
