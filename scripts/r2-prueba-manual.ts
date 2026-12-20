// Pruebas manuales de sign-upload v3 contra el bucket REAL de R2 (SYNC-12 / backend-supabase#41). Se corre una sola vez, con
// credenciales de R2 que NO están en el repo (las carga quien corre la prueba en el entorno de su shell):
//
//   R2_ACCOUNT_ID=… R2_ACCESS_KEY_ID=… R2_SECRET_ACCESS_KEY=… R2_BUCKET=<bucket de desarrollo> \
//     deno run --allow-env --allow-net scripts/r2-prueba-manual.ts
//
// Usar el bucket de DESARROLLO, nunca el de producción. Escribe y borra objetos bajo `pruebas-manuales/<fecha>/`.
//
// Responde las dos preguntas que la documentación de R2 no aclara:
//   1. ¿Se respeta el tamaño firmado?  El PUT lleva el tamaño declarado firmado (Content-Length); se manda un cuerpo de otro
//      tamaño. Si R2 lo respeta, rechaza (403/400/501); si responde 2xx, no lo respeta.
//   2. ¿Funciona «solo si no existe» con una dirección prefirmada?  Se sube el mismo objeto dos veces con `If-None-Match: *`
//      firmado; si R2 lo respeta, el segundo PUT da 412; si responde 2xx, lo sobrescribió.
//
// Qué hacer con el resultado (ver docs/sign-upload-v3.md): si una condición NO se respeta, no se rompe nada, porque «confirmar»
// verifica el tamaño y borra lo que no coincide, y la clave es determinística. Para dejar de pedirla se apaga la variable de
// la función: SIGN_UPLOAD_V3_FIRMAR_TAMANO=false o SIGN_UPLOAD_V3_SOLO_SI_NO_EXISTE=false.
import { createR2ObjectsFromEnv } from '../supabase/functions/sign-upload/providers/r2_objects.ts';

const r2 = createR2ObjectsFromEnv();
if (!r2.isAvailable()) {
  console.error('Faltan R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY o R2_BUCKET.');
  Deno.exit(2);
}

const prefijo = `pruebas-manuales/${new Date().toISOString().replace(/[:.]/g, '-')}`;
const creados: string[] = [];

async function put(
  key: string,
  declarado: number,
  cuerpo: Uint8Array<ArrayBuffer>
): Promise<{ status: number; texto: string }> {
  const firmada = await r2.presignPut({ key, bytes: declarado, contentType: 'image/jpeg' });
  // Content-Length lo calcula fetch a partir del cuerpo: es justamente lo que se compara con lo firmado.
  const { 'Content-Length': _omitido, ...headers } = firmada.headers;
  const res = await fetch(firmada.url, { method: 'PUT', headers, body: cuerpo });
  const texto = (await res.text()).slice(0, 200);
  if (res.ok) creados.push(key);
  return { status: res.status, texto };
}

try {
  const bytes = (n: number) => new Uint8Array(n).fill(7);

  console.log('— Prueba 1: tamaño firmado');
  const exacto = await put(`${prefijo}/tamano-exacto.jpg`, 1000, bytes(1000));
  console.log(`  PUT con el tamaño firmado (1000):      HTTP ${exacto.status}  (se espera 2xx)`);
  const distinto = await put(`${prefijo}/tamano-distinto.jpg`, 1000, bytes(1500));
  console.log(`  PUT con otro tamaño (1500 vs 1000):    HTTP ${distinto.status}  ${distinto.texto}`);
  const respetaTamano = !(distinto.status >= 200 && distinto.status < 300);
  console.log(
    respetaTamano
      ? '  → R2 RESPETA el tamaño firmado.'
      : '  → R2 NO respeta el tamaño firmado: «confirmar» lo detecta igual (borra y responde tamano_no_coincide).'
  );

  console.log('— Prueba 2: «solo si no existe» (If-None-Match: *) con dirección prefirmada');
  const clave = `${prefijo}/solo-si-no-existe.jpg`;
  const primero = await put(clave, 500, bytes(500));
  const segundo = await put(clave, 500, bytes(500));
  console.log(`  1.er PUT: HTTP ${primero.status} (se espera 2xx)   2.º PUT del mismo objeto: HTTP ${segundo.status} (se espera 412)`);
  const respetaCondicion = segundo.status === 412;
  console.log(
    respetaCondicion
      ? '  → La condición «solo si no existe» FUNCIONA con dirección prefirmada.'
      : '  → La condición NO funciona: el diseño no cambia (clave determinística; sobrescribir antes de confirmar es inofensivo).'
  );

  console.log('\nResultado para anotar en el issue #41:');
  console.log(JSON.stringify({ respetaTamano, respetaCondicion, bucket: Deno.env.get('R2_BUCKET') }));
} finally {
  for (const key of creados) await r2.delete(key).catch(() => {});
  console.log(`Limpieza: ${creados.length} objeto(s) de prueba borrado(s).`);
}
