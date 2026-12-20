// Manda un error de prueba a Sentry con el mismo código que usan las Edge Functions (G-19).
// Sirve para verificar un DSN nuevo: el evento tiene que aparecer en el panel con entorno, versión y el usuario de prueba.
//
//   SENTRY_DSN=... SENTRY_ENVIRONMENT=develop SENTRY_RELEASE=prueba \
//     deno run --allow-env --allow-net scripts/probar-reporte-errores.ts
//
// El DSN va por entorno: nunca en un archivo ni en un comentario.
import { reportError } from '../supabase/functions/_shared/error-reporter.ts';

const ok = await reportError(new Error('Error de prueba del backend (probar-reporte-errores)'), {
  function: 'prueba-manual',
  userId: '00000000-0000-4000-8000-000000000000',
  extra: { origen: 'scripts/probar-reporte-errores.ts' },
});
console.log(ok ? 'Sentry aceptó el evento.' : 'Sentry NO aceptó el evento (¿falta SENTRY_DSN o es inválido?).');
Deno.exit(ok ? 0 : 1);
