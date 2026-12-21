import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { listaQuerySchema, marcarLeidasSchema } from './schema.ts';

const ids = (d: unknown) => {
  const r = validar(marcarLeidasSchema, d);
  return r.ok ? r.value.ids : `error: ${r.error}`;
};

Deno.test('marcar leídas: id suelto o lista; con los dos manda la lista', () => {
  assert.deepEqual(ids({ id: 4 }), [4]);
  assert.deepEqual(ids({ ids: [1, 2, 3] }), [1, 2, 3]);
  assert.deepEqual(ids({ id: 9, ids: [1] }), [1]);
});

Deno.test('marcar leídas: sin id, lista vacía o valores que no son ids dan mensaje', () => {
  assert.match(String(ids({})), /^error: El cuerpo tiene que traer id o ids/);
  assert.equal(ids({ ids: [] }), 'error: ids: tiene que tener al menos un elemento');
  assert.equal(ids({ ids: ['1'] }), 'error: ids.0: tiene que ser un número');
  assert.equal(ids({ ids: [1.5] }), 'error: ids.0: tiene que ser un número entero');
  assert.equal(ids({ id: 0 }), 'error: id: tiene que ser mayor que 0');
  assert.equal(ids({ id: -3 }), 'error: id: tiene que ser mayor que 0');
  assert.match(String(ids([])), /^error: El cuerpo tiene que ser un objeto/);
});

Deno.test('lista: valores por defecto, tope de 100 y errores de formato', () => {
  const q = (d: unknown) => {
    const r = validar(listaQuerySchema, d);
    return r.ok ? r.value : `error: ${r.error}`;
  };
  assert.deepEqual(q({}), { limit: 20, offset: 0 });
  assert.deepEqual(q({ limit: '50', offset: '10' }), { limit: 50, offset: 10 });
  assert.deepEqual(q({ limit: '500' }), { limit: 100, offset: 0 });
  assert.equal(q({ limit: 'abc' }), 'error: limit: tiene que ser un número');
  assert.equal(q({ limit: '0' }), 'error: limit: tiene que ser como mínimo 1');
  assert.equal(q({ offset: '-1' }), 'error: offset: tiene que ser como mínimo 0');
  assert.equal(q({ offset: '1.5' }), 'error: offset: tiene que ser un número entero');
});
