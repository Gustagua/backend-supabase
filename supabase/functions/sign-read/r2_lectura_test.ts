import assert from 'node:assert/strict';
import { AlmacenamientoNoDisponibleError, leerTtl, R2Lectura } from './r2_lectura.ts';

const config = {
  accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
  secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
  bucket: 'fotos',
  region: 'auto',
  host: 'cuenta.r2.cloudflarestorage.com',
  ttlSeconds: 300,
};
const AHORA = new Date('2026-12-20T12:00:00Z');

Deno.test('firma un GET con vida corta y devuelve cuándo vence', async () => {
  const r2 = new R2Lectura(config, () => AHORA);
  const link = await r2.firmar('reportes/u 1/loc/f.jpg');
  const url = new URL(link.url);
  assert.equal(url.host, 'cuenta.r2.cloudflarestorage.com');
  assert.equal(url.pathname, '/fotos/reportes/u%201/loc/f.jpg');
  assert.equal(url.searchParams.get('X-Amz-Expires'), '300');
  assert.equal(url.searchParams.get('X-Amz-Date'), '20261220T120000Z');
  assert.equal(url.searchParams.get('X-Amz-SignedHeaders'), 'host');
  assert.match(url.searchParams.get('X-Amz-Signature') ?? '', /^[0-9a-f]{64}$/);
  assert.equal(link.venceEn.toISOString(), '2026-12-20T12:05:00.000Z');
  // El secreto nunca viaja en el link.
  assert.equal(link.url.includes(config.secretAccessKey), false);
});

Deno.test('la firma es determinística y cambia con la clave', async () => {
  const r2 = new R2Lectura(config, () => AHORA);
  const a = await r2.firmar('a.jpg');
  const b = await r2.firmar('a.jpg');
  const c = await r2.firmar('b.jpg');
  assert.equal(a.url, b.url);
  assert.notEqual(a.url, c.url);
});

Deno.test('sin credenciales no firma: almacenamiento no disponible', async () => {
  const r2 = new R2Lectura({ ...config, secretAccessKey: undefined }, () => AHORA);
  await assert.rejects(() => r2.firmar('a.jpg'), AlmacenamientoNoDisponibleError);
});

Deno.test('leerTtl: 5 minutos por defecto, tope de 1 hora, valores raros vuelven al default', () => {
  assert.equal(leerTtl(undefined), 300);
  assert.equal(leerTtl('120'), 120);
  assert.equal(leerTtl('999999'), 3600);
  assert.equal(leerTtl('0'), 300);
  assert.equal(leerTtl('abc'), 300);
});
