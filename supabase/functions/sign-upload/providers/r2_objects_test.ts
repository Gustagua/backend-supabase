import assert from 'node:assert/strict';
import { R2Objects } from './r2_objects.ts';
import type { R2ObjectsConfig } from './r2_objects.ts';
import { StorageUnavailableError } from './object_storage.ts';

const CONFIG: R2ObjectsConfig = {
  accountId: 'acc',
  accessKeyId: 'AKTEST',
  secretAccessKey: 'secreto-de-prueba',
  bucket: 'fotos',
  region: 'auto',
  host: 'acc.r2.cloudflarestorage.com',
  urlTtlSeconds: 900,
  firmarTamano: true,
  soloSiNoExiste: true,
  fetchTimeoutMs: 1000,
};
const AHORA = () => new Date('2026-12-20T12:00:00Z');

Deno.test('presignPut: ata tipo, tamaño y «solo si no existe»; vence a los 15 minutos', async () => {
  const r2 = new R2Objects(CONFIG, AHORA);
  const p = await r2.presignPut({ key: 'reportes/u/r/f.jpg', bytes: 1234, contentType: 'image/jpeg' });
  const url = new URL(p.url);
  assert.equal(url.host, 'acc.r2.cloudflarestorage.com');
  assert.equal(url.pathname, '/fotos/reportes/u/r/f.jpg');
  assert.equal(url.searchParams.get('X-Amz-Expires'), '900');
  assert.equal(
    url.searchParams.get('X-Amz-SignedHeaders'),
    'content-length;content-type;host;if-none-match'
  );
  assert.deepEqual(p.headers, {
    'Content-Type': 'image/jpeg',
    'Content-Length': '1234',
    'If-None-Match': '*',
  });
  assert.equal(p.venceEn.toISOString(), '2026-12-20T12:15:00.000Z');
});

Deno.test('presignPut: la misma foto da la misma dirección y otro tamaño cambia la firma', async () => {
  const r2 = new R2Objects(CONFIG, AHORA);
  const a = await r2.presignPut({ key: 'k/f.jpg', bytes: 10, contentType: 'image/jpeg' });
  const b = await r2.presignPut({ key: 'k/f.jpg', bytes: 10, contentType: 'image/jpeg' });
  const c = await r2.presignPut({ key: 'k/f.jpg', bytes: 11, contentType: 'image/jpeg' });
  assert.equal(a.url, b.url);
  assert.notEqual(a.url, c.url);
  assert.equal(new URL(a.url).pathname, new URL(c.url).pathname);
});

Deno.test('presignPut: las pruebas manuales pueden apagar tamaño y «solo si no existe»', async () => {
  const r2 = new R2Objects({ ...CONFIG, firmarTamano: false, soloSiNoExiste: false }, AHORA);
  const p = await r2.presignPut({ key: 'k/f.jpg', bytes: 10, contentType: 'image/png' });
  assert.deepEqual(p.headers, { 'Content-Type': 'image/png' });
  assert.equal(new URL(p.url).searchParams.get('X-Amz-SignedHeaders'), 'content-type;host');
});

Deno.test('head: tamaño del objeto, o null si no existe; otro error es «almacenamiento no disponible»', async () => {
  const llamadas: Array<{ url: string; method?: string; auth?: string }> = [];
  const respuestas = [
    new Response(null, { status: 200, headers: { 'content-length': '777' } }),
    new Response(null, { status: 404 }),
    new Response(null, { status: 500 }),
  ];
  const fetchFalso = ((url: string, init: RequestInit) => {
    llamadas.push({ url, method: init.method, auth: (init.headers as Record<string, string>).Authorization });
    return Promise.resolve(respuestas.shift()!);
  }) as unknown as typeof fetch;
  const r2 = new R2Objects(CONFIG, AHORA, fetchFalso);
  assert.deepEqual(await r2.head('a/b.jpg'), { bytes: 777 });
  assert.equal(await r2.head('a/b.jpg'), null);
  await assert.rejects(() => r2.head('a/b.jpg'), StorageUnavailableError);
  assert.equal(llamadas[0].url, 'https://acc.r2.cloudflarestorage.com/fotos/a/b.jpg');
  assert.equal(llamadas[0].method, 'HEAD');
  assert.match(llamadas[0].auth!, /^AWS4-HMAC-SHA256 Credential=AKTEST\//);
});

Deno.test('delete: 204 y 404 están bien; un fallo de red o 5xx es «almacenamiento no disponible»', async () => {
  const respuestas: Array<Response | Error> = [
    new Response(null, { status: 204 }),
    new Response(null, { status: 404 }),
    new Response(null, { status: 503 }),
    new Error('timeout'),
  ];
  const fetchFalso = (() => {
    const r = respuestas.shift()!;
    return r instanceof Error ? Promise.reject(r) : Promise.resolve(r);
  }) as unknown as typeof fetch;
  const r2 = new R2Objects(CONFIG, AHORA, fetchFalso);
  await r2.delete('k');
  await r2.delete('k');
  await assert.rejects(() => r2.delete('k'), StorageUnavailableError);
  await assert.rejects(() => r2.delete('k'), StorageUnavailableError);
});

Deno.test('sin configuración: no está disponible y firmar falla como «no disponible»', async () => {
  const r2 = new R2Objects({ ...CONFIG, secretAccessKey: undefined }, AHORA);
  assert.equal(r2.isAvailable(), false);
  await assert.rejects(
    () => r2.presignPut({ key: 'k', bytes: 1, contentType: 'image/png' }),
    StorageUnavailableError
  );
});
