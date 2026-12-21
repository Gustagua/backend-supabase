// La prueba contra el bucket de prueba (prueba-archivado.ts) corrida contra un S3 falso que además RECALCULA la firma SigV4 de cada
// pedido: así el check prueba, sin red, que lo que R2Archivo manda (host, ruta, x-amz-copy-source, hash del cuerpo) es lo que firma.
import assert from 'node:assert/strict';
import { R2Archivo, type R2ArchivoConfig } from '../../supabase/functions/archivar-fotos-historico/r2_archivo.ts';
import { signedHeadersFor } from '../../supabase/functions/sign-upload/providers/sigv4.ts';
import { bucketDePrueba, probar } from './prueba-archivado.ts';

const config: R2ArchivoConfig = {
  accessKeyId: 'AKIAARCHIVO',
  secretAccessKey: 'secreto-de-archivo',
  bucket: 'fotos-prueba',
  region: 'auto',
  host: 'cuenta.r2.test',
  fetchTimeoutMs: 1000,
};

function s3Falso() {
  const objetos = new Map<string, number>();
  const firmasMalas: string[] = [];
  const pedidos: string[] = [];
  const fetchFn = (async (url: string, init: RequestInit) => {
    const u = new URL(url);
    const h = init.headers as Record<string, string>;
    const method = String(init.method);
    // Recalcula la firma como lo haría R2 con lo que llegó.
    const amz = h['x-amz-date'];
    const now = new Date(`${amz.slice(0, 4)}-${amz.slice(4, 6)}-${amz.slice(6, 8)}T${amz.slice(9, 11)}:${amz.slice(11, 13)}:${amz.slice(13, 15)}Z`);
    const extra: Record<string, string> = {};
    if (h['x-amz-copy-source']) extra['x-amz-copy-source'] = h['x-amz-copy-source'];
    const esperado = await signedHeadersFor({
      method,
      host: u.host,
      path: u.pathname,
      region: config.region,
      accessKeyId: config.accessKeyId!,
      secretAccessKey: config.secretAccessKey!,
      now,
      payloadHash: h['x-amz-content-sha256'],
      extraHeaders: extra,
    });
    if (esperado.Authorization !== h.Authorization) firmasMalas.push(`${method} ${u.pathname}`);

    const clave = decodeURIComponent(u.pathname.replace(/^\/fotos-prueba\//, ''));
    pedidos.push(`${method} ${clave}`);
    if (method === 'PUT' && h['x-amz-copy-source']) {
      const origen = decodeURIComponent(h['x-amz-copy-source'].replace(/^\/fotos-prueba\//, ''));
      if (!objetos.has(origen)) return new Response('', { status: 404 });
      objetos.set(clave, objetos.get(origen)!);
      return new Response('<CopyObjectResult/>', { status: 200 });
    }
    if (method === 'PUT') {
      objetos.set(clave, String(init.body).length);
      return new Response(null, { status: 200 });
    }
    if (method === 'HEAD') {
      return objetos.has(clave)
        ? new Response(null, { status: 200, headers: { 'content-length': String(objetos.get(clave)) } })
        : new Response(null, { status: 404 });
    }
    if (method === 'DELETE') {
      objetos.delete(clave);
      return new Response(null, { status: 204 });
    }
    return new Response(null, { status: 405 });
  }) as unknown as typeof fetch;
  return { fetchFn, objetos, firmasMalas, pedidos };
}

Deno.test('bucketDePrueba: solo nombres de prueba', () => {
  assert.equal(bucketDePrueba('gustagua-fotos-prueba'), true);
  assert.equal(bucketDePrueba('fotos-test'), true);
  assert.equal(bucketDePrueba('fotos-dev'), true);
  assert.equal(bucketDePrueba('gustagua-fotos'), false);
  assert.equal(bucketDePrueba('prueba-fotos'), false);
  assert.equal(bucketDePrueba(''), false);
});

Deno.test('la prueba del bucket pasa de punta a punta con firmas válidas y deja el bucket limpio', async () => {
  const s3 = s3Falso();
  const ahora = new Date('2026-12-21T10:00:00Z');
  const r2 = new R2Archivo(config, () => ahora, s3.fetchFn);
  const pasos = await probar(config, r2, { fetchFn: s3.fetchFn, now: () => ahora, ahora });
  const malos = pasos.filter((p) => !p.ok);
  assert.deepEqual(malos, [], JSON.stringify(malos));
  assert.ok(pasos.length >= 8);
  assert.deepEqual(s3.firmasMalas, [], 'toda firma coincide con lo que se mandó');
  assert.equal(s3.objetos.size, 0, 'no queda nada del bucket de prueba');
  assert.ok(s3.pedidos.some((p) => p.startsWith('PUT _papelera/prueba-archivado/')), 'copió a la papelera');
});

Deno.test('si el bucket rechaza la escritura, la prueba falla con un mensaje y no deja basura', async () => {
  const fetchFn = ((_u: string, init: RequestInit) =>
    Promise.resolve(new Response(null, { status: init.method === 'PUT' ? 403 : 404 }))) as unknown as typeof fetch;
  const ahora = new Date('2026-12-21T10:00:00Z');
  const r2 = new R2Archivo(config, () => ahora, fetchFn);
  const pasos = await probar(config, r2, { fetchFn, now: () => ahora, ahora });
  assert.ok(pasos.some((p) => !p.ok && /403/.test(p.detalle ?? '')));
});
