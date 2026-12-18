// Decide si un usuario puede canjear su worker_token (G-09 / SEC-11).
// Puro y sin dependencias para poder testearlo sin Supabase.

export type EstadoUsuario = 'ok' | 'sin-perfil' | 'inactivo' | 'baneado';

export interface DatosUsuario {
  /** worker.profiles.activo; null si el usuario no tiene perfil. */
  perfilActivo: boolean | null;
  /** auth.users.banned_until (ISO 8601) o null/undefined si no está baneado. */
  bannedUntil?: string | null;
  now?: Date;
}

export function estadoUsuario(datos: DatosUsuario): EstadoUsuario {
  const now = datos.now ?? new Date();

  if (datos.bannedUntil) {
    const hasta = new Date(datos.bannedUntil).getTime();
    // Una fecha ilegible se trata como baneo vigente: ante la duda se bloquea.
    if (Number.isNaN(hasta) || hasta > now.getTime()) return 'baneado';
  }
  if (datos.perfilActivo === null) return 'sin-perfil';
  if (datos.perfilActivo !== true) return 'inactivo';
  return 'ok';
}
