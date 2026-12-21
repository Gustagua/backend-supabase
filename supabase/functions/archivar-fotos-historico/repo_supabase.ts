// Puerto `RepoArchivo` sobre Supabase con la service role (solo el servidor). No se importa en los tests: la lógica está en
// archivador.ts y se prueba con un repo en memoria.
import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import type { EntradaRegistro, FilaPlan, FotoInfo, PendienteBorrado, RepoArchivo, SemanaCerrada } from './archivador.ts';

const MAX_FILAS_API = 1000; // max_rows de la API (supabase/config.toml)

function falla(contexto: string, error: { code?: string; message: string }): Error {
  return new Error(`${contexto}: ${error.code ?? ''} ${error.message}`.trim());
}

const numero = (v: unknown): number | null => (v === null || v === undefined ? null : Number(v));

export function crearRepoSupabase(admin: SupabaseClient): RepoArchivo {
  const pileteria = () => admin.schema('pileteria');
  return {
    async leerPlan(maxFilas) {
      // Una sola llamada: la función ya filtra (solo `archivar`, sin lo omitido) y ordena; la API no devuelve más de 1000 filas.
      const { data, error } = await pileteria().rpc('historico_fotos_a_archivar', { p_limite: Math.min(maxFilas, MAX_FILAS_API) });
      if (error) throw falla('historico_fotos_a_archivar', error);
      return ((data ?? []) as Array<Record<string, unknown>>).map((r): FilaPlan => ({
        imagen_id: Number(r.imagen_id),
        reporte_id: Number(r.reporte_id),
        piscina_id: Number(r.piscina_id),
        semana: String(r.semana),
        accion: 'archivar',
        motivo: String(r.motivo),
        imagen_id_conservada: numero(r.imagen_id_conservada),
        criterio: r.criterio === 'hallazgo' || r.criterio === 'mas_reciente' ? r.criterio : null,
      }));
    },

    async filasConObjeto(clave) {
      const { data, error } = await pileteria().rpc('historico_filas_con_objeto', { p_clave: clave });
      if (error) throw falla('historico_filas_con_objeto', error);
      return ((data ?? []) as Array<Record<string, unknown>>).map((r): FotoInfo => ({
        id: Number(r.id),
        url: (r.url as string | null) ?? null,
        clave: (r.clave as string | null) ?? null,
        estado_archivo: String(r.estado_archivo),
        bytes_original: null,
        bytes_actual: null,
      }));
    },

    async leerFotos(ids) {
      const fotos = new Map<number, FotoInfo>();
      if (ids.length === 0) return fotos;
      const { data, error } = await pileteria()
        .from('reporte_imagenes')
        .select('id, url, clave, estado_archivo, bytes_original, bytes_actual')
        .in('id', [...ids]);
      if (error) throw falla('leer reporte_imagenes', error);
      for (const r of data ?? []) {
        fotos.set(Number(r.id), {
          id: Number(r.id),
          url: r.url ?? null,
          clave: r.clave ?? null,
          estado_archivo: String(r.estado_archivo),
          bytes_original: numero(r.bytes_original),
          bytes_actual: numero(r.bytes_actual),
        });
      }
      return fotos;
    },

    async cerrarSemana(s: SemanaCerrada) {
      const { error } = await pileteria()
        .from('foto_historico_semana')
        .upsert(
          { piscina_id: s.piscina_id, semana: s.semana, imagen_id_conservada: s.imagen_id_conservada, criterio: s.criterio },
          { onConflict: 'piscina_id,semana', ignoreDuplicates: true },
        );
      if (error) throw falla('cerrar semana', error);
    },

    async marcarArchivada(imagenId) {
      const { data, error } = await pileteria()
        .from('reporte_imagenes')
        .update({ estado_archivo: 'archivada', archivada_en: new Date().toISOString() })
        .eq('id', imagenId)
        .in('estado_archivo', ['activa', 'recomprimida'])
        .select('id');
      if (error) throw falla('marcar archivada', error);
      return (data ?? []).length > 0;
    },

    async registrar(e: EntradaRegistro) {
      const { data, error } = await pileteria()
        .from('foto_historico_log')
        .insert({ imagen_id: e.imagen_id, accion: e.accion, resultado: e.resultado, detalle: e.detalle ?? null })
        .select('id')
        .single();
      if (error) throw falla('registrar en foto_historico_log', error);
      return Number(data.id);
    },

    async actualizarRegistro(id, resultado, detalle) {
      const { error } = await pileteria().from('foto_historico_log').update({ resultado, detalle }).eq('id', id);
      if (error) throw falla('actualizar foto_historico_log', error);
    },

    async registroPrevio(imagenId, accion, resultado) {
      const { data, error } = await pileteria()
        .from('foto_historico_log')
        .select('id')
        .eq('imagen_id', imagenId)
        .eq('accion', accion)
        .eq('resultado', resultado)
        .limit(1);
      if (error) throw falla('leer foto_historico_log', error);
      return (data ?? []).length > 0;
    },

    async pendientesDeBorrado(limite): Promise<PendienteBorrado[]> {
      const { data, error } = await pileteria()
        .from('foto_historico_log')
        .select('id, imagen_id')
        .eq('accion', 'archivar')
        .eq('resultado', 'borrado_pendiente')
        .order('id', { ascending: true })
        .limit(limite);
      if (error) throw falla('leer borrados pendientes', error);
      return (data ?? []).map((r) => ({ log_id: Number(r.id), imagen_id: Number(r.imagen_id) }));
    },
  };
}
