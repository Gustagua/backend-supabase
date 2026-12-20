import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { reportError } from '../_shared/error-reporter.ts';
import { crearHandler, type FotoLeida } from './handler.ts';
import { AlmacenamientoNoDisponibleError, createR2LecturaFromEnv, leerTtl } from './r2_lectura.ts';

// Lectura firmada de fotos (backend-supabase#44): ver docs/sign-read.md.

const supabaseUrl = () => Deno.env.get('SUPABASE_URL') ?? '';
const storageBucket = Deno.env.get('SUPABASE_STORAGE_BUCKET') || 'reportes';

const clienteDeUsuario = (authHeader: string) =>
  createClient(supabaseUrl(), Deno.env.get('SUPABASE_ANON_KEY') ?? '', {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

Deno.serve(crearHandler({
  async getUser(authHeader) {
    const { data: { user }, error } = await clienteDeUsuario(authHeader).auth.getUser();
    return error || !user ? null : { id: user.id };
  },

  async leerFoto(authHeader, id) {
    // Con el JWT de quien llama, no con la service role: lo que la RLS de reporte_imagenes no le deja ver, no llega.
    const { data, error } = await clienteDeUsuario(authHeader)
      .schema('pileteria')
      .from('reporte_imagenes')
      .select('id, url, clave, estado_foto, reporte:reporte_id(piletero_id)')
      .eq('id', id)
      .maybeSingle();
    if (error) {
      if (error.code === '42501') return { ok: false as const, denegado: true };
      throw new Error(`leerFoto: ${error.code ?? ''} ${error.message}`);
    }
    if (!data) return { ok: true as const, foto: null };
    const reporte = Array.isArray(data.reporte) ? data.reporte[0] : data.reporte;
    const foto: FotoLeida = {
      id: Number(data.id),
      url: data.url ?? null,
      clave: data.clave ?? null,
      estado_foto: String(data.estado_foto),
      piletero_id: (reporte as { piletero_id?: string } | null)?.piletero_id ?? null,
    };
    return { ok: true as const, foto };
  },

  origen: {
    r2PublicBase: (Deno.env.get('R2_PUBLIC_BASE') || '').trim() || null,
    supabaseUrl: supabaseUrl() || null,
    storageBucket,
  },

  async firmar(objeto) {
    if (objeto.origen === 'r2') return await createR2LecturaFromEnv().firmar(objeto.clave);

    // Storage propio (fotos viejas del respaldo): service role, solo del bucket de reportes y de una clave ya validada.
    const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!supabaseUrl() || !serviceKey) {
      throw new AlmacenamientoNoDisponibleError('Supabase env missing');
    }
    const ttl = leerTtl(Deno.env.get('SIGN_READ_URL_TTL_SECONDS'));
    const admin = createClient(supabaseUrl(), serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const ahora = Date.now();
    const { data, error } = await admin.storage.from(objeto.bucket).createSignedUrl(objeto.clave, ttl);
    if (error || !data?.signedUrl) {
      throw new AlmacenamientoNoDisponibleError(`Storage signed url failed: ${error?.message ?? 'sin url'}`);
    }
    const url = data.signedUrl.startsWith('http') ? data.signedUrl : `${supabaseUrl()}${data.signedUrl}`;
    return { url, venceEn: new Date(ahora + ttl * 1000) };
  },

  reportar: (error, req) => reportError(error, { function: 'sign-read', req }),
}));
