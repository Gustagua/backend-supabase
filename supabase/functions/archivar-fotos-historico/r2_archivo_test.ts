// Tests de las operaciones de R2 del archivado con un fetch falso: qué se firma y qué se manda. Sin red.
import assert from 'node:assert/strict';
import { ArchivoR2Error, clavePapelera, createR2ArchivoFromEnv, R2Archivo } from './r2_archivo.ts';

const config = {
  accessKeyId: 'AKIAARCHIVO',
  secretAccessKey: 'secreto-de-archivo',
  bucket: 'fotos',
  region: 'auto',
  host: 'cuenta.r2.test',
  fetchTimeoutMs: 1000,
};
const AHORA = new Date('2026-12-21T10:00:00Z');

function armar(responder: (url: string, init: RequestInit) => Response) {
  const pedidos: Array<{ url: string; method: string; headers: Record<string, string> }> = [];
  const fetchFalso = ((url: string, init: RequestInit) => {
    pedidos.push({ url, method: String(init.method), headers: init.headers as Record<string, string> });
    return Promise.resolve(responder(url, init));
  }) as unknown as typeof fetch;
  return { r2: new R2Archivo(config, () => AHORA, fetchFalso), pedidos };
}

Deno.test('clavePapelera antepone _papelera/', () => {
  assert.equal(clavePapelera('reportes/u/a.jpg'), '_papelera/reportes/u/a.jpg');
});

Deno.test('head: tamaño, null si no existe, y un error de R2 es un error', async () => {
  const ok = armar(() => new Response(null, { status: 200, headers: { 'content-length': '1234' } }));
  assert.deepEqual(await ok.r2.head('reportes/u 1/a.jpg'), { bytes: 1234 });
  assert.equal(ok.pedidos[0].method, 'HEAD');
  assert.equal(ok.pedidos[0].url, 'https://cuenta.r2.test/fotos/reportes/u%201/a.jpg');
  assert.match(ok.pedidos[0].headers.Authorization, /^AWS4-HMAC-SHA256 Credential=AKIAARCHIVO\/20261221\/auto\/s3\/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date,/);
  assert.equal((await armar(() => new Response(null, { status: 404 })).r2.head('x')), null);
  await assert.rejects(() => armar(() => new Response(null, { status: 403 })).r2.head('x'), ArchivoR2Error);
});

Deno.test('copy: PUT al destino con x-amz-copy-source firmado; 404 es «el origen no existe»; un 200 con <Error> falla', async () => {
  const ok = armar(() => new Response('<CopyObjectResult/>', { status: 200 }));
  assert.equal(await ok.r2.copy('reportes/u 1/a.jpg', '_papelera/reportes/u 1/a.jpg'), true);
  const p = ok.pedidos[0];
  assert.equal(p.method, 'PUT');
  assert.equal(p.url, 'https://cuenta.r2.test/fotos/_papelera/reportes/u%201/a.jpg');
  assert.equal(p.headers['x-amz-copy-source'], '/fotos/reportes/u%201/a.jpg');
  assert.match(p.headers.Authorization, /SignedHeaders=host;x-amz-content-sha256;x-amz-copy-source;x-amz-date,/);

  assert.equal(await armar(() => new Response('', { status: 404 })).r2.copy('a', 'b'), false);
  await assert.rejects(() => armar(() => new Response('<Error><Code>InternalError</Code></Error>', { status: 200 })).r2.copy('a', 'b'), /error body/);
  await assert.rejects(() => armar(() => new Response('', { status: 500 })).r2.copy('a', 'b'), ArchivoR2Error);
});

Deno.test('delete: 204 y 404 están bien; un 403 es un error', async () => {
  const ok = armar(() => new Response(null, { status: 204 }));
  await ok.r2.delete('reportes/u/a.jpg');
  assert.equal(ok.pedidos[0].method, 'DELETE');
  await armar(() => new Response(null, { status: 404 })).r2.delete('x');
  await assert.rejects(() => armar(() => new Response(null, { status: 403 })).r2.delete('x'), ArchivoR2Error);
});

Deno.test('un fallo de red es un error de R2 (no se traga)', async () => {
  const r2 = new R2Archivo(config, () => AHORA, (() => Promise.reject(new Error('conexión rechazada'))) as unknown as typeof fetch);
  await assert.rejects(() => r2.head('x'), /conexión rechazada/);
});

Deno.test('sin configuración no está disponible y nada sale a la red', async () => {
  let llamadas = 0;
  const r2 = new R2Archivo({ ...config, secretAccessKey: undefined }, () => AHORA, (() => {
    llamadas++;
    return Promise.resolve(new Response(null));
  }) as unknown as typeof fetch);
  assert.equal(r2.isAvailable(), false);
  await assert.rejects(() => r2.delete('x'), /configuration missing/);
  assert.equal(llamadas, 0);
});

Deno.test('el token del archivado es propio: nunca cae al de subida', () => {
  const claves = ['R2_ACCESS_KEY_ID', 'R2_SECRET_ACCESS_KEY', 'R2_ARCHIVO_ACCESS_KEY_ID', 'R2_ARCHIVO_SECRET_ACCESS_KEY', 'R2_BUCKET', 'R2_ACCOUNT_ID'];
  const antes = claves.map((c) => Deno.env.get(c));
  try {
    for (const c of claves) Deno.env.delete(c);
    Deno.env.set('R2_ACCESS_KEY_ID', 'token-de-subida');
    Deno.env.set('R2_SECRET_ACCESS_KEY', 'secreto-de-subida');
    Deno.env.set('R2_BUCKET', 'fotos');
    Deno.env.set('R2_ACCOUNT_ID', 'cuenta');
    assert.equal(createR2ArchivoFromEnv().isAvailable(), false, 'con solo el token de subida no hay archivado');
    Deno.env.set('R2_ARCHIVO_ACCESS_KEY_ID', 'token-de-archivo');
    Deno.env.set('R2_ARCHIVO_SECRET_ACCESS_KEY', 'secreto-de-archivo');
    assert.equal(createR2ArchivoFromEnv().isAvailable(), true);
  } finally {
    claves.forEach((c, i) => (antes[i] === undefined ? Deno.env.delete(c) : Deno.env.set(c, antes[i]!)));
  }
});
