// Validación del payload de create-worker (G-02 / SEC-02).
// Puro y sin dependencias para poder testearlo sin Supabase.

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
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface CreateWorkerInput {
  email: string;
  password: string;
  nombre: string;
  apellido: string | null;
  telefono: string | null;
  roles: string[];
  cuentas: string[];
}

export type ResultadoValidacion =
  | { ok: true; value: CreateWorkerInput }
  | { ok: false; error: string };

const fail = (error: string): ResultadoValidacion => ({ ok: false, error });

function textoOpcional(v: unknown, campo: string): { v: string | null } | { error: string } {
  if (v === undefined || v === null || v === '') return { v: null };
  if (typeof v !== 'string') return { error: `${campo} debe ser texto` };
  const t = v.trim();
  if (t.length > TEXTO_MAX) return { error: `${campo} es demasiado largo (máximo ${TEXTO_MAX} caracteres)` };
  return { v: t === '' ? null : t };
}

export function validarCreateWorker(body: unknown): ResultadoValidacion {
  if (typeof body !== 'object' || body === null || Array.isArray(body)) {
    return fail('El cuerpo debe ser un objeto JSON');
  }
  const b = body as Record<string, unknown>;

  if (typeof b.email !== 'string' || typeof b.password !== 'string' || typeof b.nombre !== 'string') {
    return fail('email, password y nombre son requeridos');
  }
  const email = b.email.trim();
  const nombre = b.nombre.trim();
  if (email === '' || b.password === '' || nombre === '') {
    return fail('email, password y nombre son requeridos');
  }
  if (email.length > EMAIL_MAX || !EMAIL_RE.test(email)) {
    return fail('El email no es válido');
  }
  if (b.password.length < PASSWORD_MIN) {
    return fail(`La contraseña debe tener al menos ${PASSWORD_MIN} caracteres`);
  }
  if (b.password.length > PASSWORD_MAX) {
    return fail(`La contraseña no puede superar los ${PASSWORD_MAX} caracteres`);
  }
  if (nombre.length > TEXTO_MAX) {
    return fail(`nombre es demasiado largo (máximo ${TEXTO_MAX} caracteres)`);
  }

  const apellido = textoOpcional(b.apellido, 'apellido');
  if ('error' in apellido) return fail(apellido.error);
  const telefono = textoOpcional(b.telefono, 'telefono');
  if ('error' in telefono) return fail(telefono.error);

  let roles: string[] = [];
  if (b.roles !== undefined && b.roles !== null) {
    if (!Array.isArray(b.roles) || b.roles.some((r) => typeof r !== 'string')) {
      return fail('roles debe ser una lista de códigos de rol');
    }
    const invalidos = [...new Set(b.roles as string[])].filter(
      (r) => !(ROLES_PERMITIDOS as readonly string[]).includes(r),
    );
    if (invalidos.length > 0) {
      return fail(
        `Roles no permitidos: ${invalidos.join(', ')}. Permitidos: ${ROLES_PERMITIDOS.join(', ')}`,
      );
    }
    roles = [...new Set(b.roles as string[])];
  }

  let cuentas: string[] = [];
  if (b.cuentas !== undefined && b.cuentas !== null) {
    if (
      !Array.isArray(b.cuentas) ||
      b.cuentas.some((c) => typeof c !== 'string' || !UUID_RE.test(c))
    ) {
      return fail('cuentas debe ser una lista de UUID');
    }
    cuentas = [...new Set(b.cuentas as string[])];
  }

  return {
    ok: true,
    value: {
      email,
      password: b.password,
      nombre,
      apellido: apellido.v,
      telefono: telefono.v,
      roles,
      cuentas,
    },
  };
}
