// Cuenta desactivada (#103): para las funciones que después trabajan con la service role, que salta la RLS.
// Se pregunta `public.cuenta_activa()` CON el JWT de quien llama (la misma regla que usan las políticas).
// Falla cerrado: si no se puede saber, lanza y la función responde un error reintentable.

/** Lo único que se usa del cliente de Supabase (así se prueba sin red). */
export interface ClienteRpc {
  rpc(fn: string): PromiseLike<{ data: unknown; error: { message: string } | null }>;
}

export const CODIGO_CUENTA_DESACTIVADA = 'cuenta_desactivada';

export async function consultarCuentaActiva(clienteDelUsuario: ClienteRpc): Promise<boolean> {
  const { data, error } = await clienteDelUsuario.rpc('cuenta_activa');
  if (error) throw new Error(`cuenta_activa: ${error.message}`);
  if (typeof data !== 'boolean') throw new Error('cuenta_activa: respuesta inesperada');
  return data;
}
