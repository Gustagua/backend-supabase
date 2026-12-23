import { strict as assert } from 'node:assert';
import { type ClienteRpc, consultarCuentaActiva } from './cuenta_activa.ts';

const cliente = (data: unknown, error: { message: string } | null = null, llamadas: string[] = []): ClienteRpc => ({
  rpc(fn) {
    llamadas.push(fn);
    return Promise.resolve({ data, error });
  },
});

Deno.test('consultarCuentaActiva: devuelve lo que dice public.cuenta_activa()', async () => {
  const llamadas: string[] = [];
  assert.equal(await consultarCuentaActiva(cliente(true, null, llamadas)), true);
  assert.equal(await consultarCuentaActiva(cliente(false, null, llamadas)), false);
  assert.deepEqual(llamadas, ['cuenta_activa', 'cuenta_activa']);
});

Deno.test('consultarCuentaActiva: falla cerrado ante un error o una respuesta rara', async () => {
  await assert.rejects(consultarCuentaActiva(cliente(null, { message: 'caida' })), /caida/);
  await assert.rejects(consultarCuentaActiva(cliente(null)), /inesperada/);
});
