import assert from 'node:assert/strict';
import { leerCuerpoDelPedido } from './cuerpo_pedido.ts';

const pedir = (cuerpo: string | undefined, url = 'https://f.test/sign-upload', headers: Record<string, string> = {}) =>
  new Request(url, { method: 'POST', body: cuerpo, headers });

Deno.test('cuerpo del pedido: un objeto JSON pasa; vacío es {}', async () => {
  assert.deepEqual(await leerCuerpoDelPedido(pedir('{"files":["a.jpg"]}')), { ok: true, body: { files: ['a.jpg'] } });
  assert.deepEqual(await leerCuerpoDelPedido(pedir(undefined)), { ok: true, body: {} });
  assert.deepEqual(await leerCuerpoDelPedido(pedir('  ')), { ok: true, body: {} });
});

Deno.test('cuerpo del pedido: JSON roto o que no es un objeto es error con mensaje', async () => {
  const roto = await leerCuerpoDelPedido(pedir('{roto'));
  assert.deepEqual(roto, { ok: false, error: 'El cuerpo debe ser JSON válido' });
  for (const cuerpo of ['[1,2]', '"texto"', '7', 'null', 'true']) {
    const r = await leerCuerpoDelPedido(pedir(cuerpo));
    assert.ok(!r.ok, cuerpo);
    if (!r.ok) assert.match(r.error, /^El cuerpo tiene que ser un objeto/);
  }
});

Deno.test('cuerpo del pedido: con v3 por encabezado o query, un cuerpo inválido sigue como {} (lo responde el contrato v3)', async () => {
  const porEncabezado = await leerCuerpoDelPedido(pedir('{roto', 'https://f.test/sign-upload', { 'x-sign-upload-version': '3' }));
  assert.deepEqual(porEncabezado, { ok: true, body: {} });
  const porQuery = await leerCuerpoDelPedido(pedir('[1]', 'https://f.test/sign-upload?v=3'));
  assert.deepEqual(porQuery, { ok: true, body: {} });
});
