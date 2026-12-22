import assert from 'node:assert/strict';
import { leerCuerpoDelPedido } from './cuerpo_pedido.ts';

const pedir = (cuerpo: string | undefined) =>
  new Request('https://f.test/sign-upload', { method: 'POST', body: cuerpo });

Deno.test('cuerpo del pedido: un objeto JSON pasa; vacío es {}', async () => {
  assert.deepEqual(await leerCuerpoDelPedido(pedir('{"accion":"subir"}')), { accion: 'subir' });
  assert.deepEqual(await leerCuerpoDelPedido(pedir(undefined)), {});
  assert.deepEqual(await leerCuerpoDelPedido(pedir('  ')), {});
});

Deno.test('cuerpo del pedido: JSON roto o que no es un objeto queda como {} (lo responde el contrato con valor_fuera_de_rango)', async () => {
  for (const cuerpo of ['{roto', '[1,2]', '"texto"', '7', 'null', 'true']) {
    assert.deepEqual(await leerCuerpoDelPedido(pedir(cuerpo)), {}, cuerpo);
  }
});
