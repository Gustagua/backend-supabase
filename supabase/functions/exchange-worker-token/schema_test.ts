import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { exchangeSchema } from './schema.ts';

Deno.test('exchange: acepta el token y lo recorta', () => {
  const r = validar(exchangeSchema, { workerToken: '  abc123 ', otro: 1 });
  assert.deepEqual(r, { ok: true, value: { workerToken: 'abc123' } });
});

Deno.test('exchange: sin token, vacío o de otro tipo da un mensaje claro', () => {
  const caso = (d: unknown) => {
    const r = validar(exchangeSchema, d);
    return r.ok ? 'ok' : r.error;
  };
  assert.equal(caso({}), 'workerToken: es obligatorio');
  assert.equal(caso({ workerToken: '   ' }), 'workerToken: es obligatorio');
  assert.equal(caso({ workerToken: 5 }), 'workerToken: tiene que ser texto');
  assert.equal(caso({ workerToken: null }), 'workerToken: tiene que ser texto');
  assert.match(caso([]), /^El cuerpo tiene que ser un objeto/);
  assert.match(caso(null), /^El cuerpo tiene que ser un objeto/);
});
