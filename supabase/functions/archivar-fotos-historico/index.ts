import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';
import { requireServerCaller } from '../_shared/auth.ts';
import { reportError, reportMessage } from '../_shared/error-reporter.ts';
import { crearHandler } from './handler.ts';
import { leerLimites } from './config.ts';
import { createR2ArchivoFromEnv } from './r2_archivo.ts';
import { crearRepoSupabase } from './repo_supabase.ts';

// Archivado del histórico de fotos con papelera (backend-supabase#27): ver docs/archivado-historico.md.
// Solo el servidor la invoca (pg_cron por pg_net, o a mano con la service role). `dry_run` es el valor por defecto.

const supabaseUrl = Deno.env.get('SUPABASE_URL') ?? '';
const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';

const admin = createClient(supabaseUrl, serviceKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const r2 = createR2ArchivoFromEnv();

Deno.serve(crearHandler({
  autorizar: (req) => requireServerCaller(req),
  repo: crearRepoSupabase(admin),
  r2: r2.isAvailable() ? r2 : null,
  origen: {
    r2PublicBase: (Deno.env.get('R2_PUBLIC_BASE') || '').trim() || null,
    supabaseUrl: supabaseUrl || null,
    storageBucket: Deno.env.get('SUPABASE_STORAGE_BUCKET') || 'reportes',
  },
  limites: leerLimites(Deno.env),
  reportarError: (error, req) => reportError(error, { function: 'archivar-fotos-historico', req }),
  reportarMensaje: (mensaje, req, extra) => reportMessage(mensaje, { function: 'archivar-fotos-historico', req, extra }),
}));
