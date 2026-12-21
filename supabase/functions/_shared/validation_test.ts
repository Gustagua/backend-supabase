// Tests del lector y validador de cuerpos (G-30): JSON inválido, tipos equivocados y mensajes en español.
import assert from 'node:assert/strict';
import { leerCuerpo, leerJson, validar, z } from './validation.ts';

const schema = z.object({
  nombre: z.string().min(1),
  edad: z.number().int(),
  tags: z.array(z.string()).optional(),
  uuid: z.string().uuid().optional(),
  modo: z.enum(['a', 'b']).optional(),
  propio: z.string().min(3, 'es muy corto a propósito').optional(),
});

const post = (cuerpo: string) => new Request('http://localhost/x', { method: 'POST', body: cuerpo });

Deno.test('validar: un cuerpo correcto pasa', () => {
  const r = validar(schema, { nombre: 'Ana', edad: 3 });
  assert.ok(r.ok);
});

Deno.test('validar: los mensajes dicen qué campo falla y qué se espera, en español', () => {
  const caso = (dato: unknown) => {
    const r = validar(schema, dato);
    assert.ok(!r.ok);
    return r.ok ? '' : r.error;
  };
  assert.equal(caso({ edad: 3 }), 'nombre: es obligatorio');
  assert.equal(caso({ nombre: 5, edad: 3 }), 'nombre: tiene que ser texto');
  assert.equal(caso({ nombre: '', edad: 3 }), 'nombre: no puede estar vacío');
  assert.equal(caso({ nombre: 'a', edad: 1.5 }), 'edad: tiene que ser un número entero');
  assert.equal(caso({ nombre: 'a', edad: '3' }), 'edad: tiene que ser un número');
  assert.equal(caso({ nombre: 'a', edad: 3, tags: 'x' }), 'tags: tiene que ser una lista');
  assert.equal(caso({ nombre: 'a', edad: 3, tags: ['x', 1] }), 'tags.1: tiene que ser texto');
  assert.equal(caso({ nombre: 'a', edad: 3, uuid: 'no' }), 'uuid: tiene que ser un UUID');
  assert.equal(caso({ nombre: 'a', edad: 3, modo: 'c' }), 'modo: tiene que ser uno de: a, b');
  assert.equal(caso({ nombre: 'a', edad: 3, propio: 'x' }), 'propio: es muy corto a propósito');
});

Deno.test('validar: el cuerpo entero que no es un objeto', () => {
  for (const dato of [null, [], 'texto', 7, true]) {
    const r = validar(schema, dato);
    assert.ok(!r.ok);
    if (!r.ok) assert.match(r.error, /^El cuerpo tiene que ser /);
  }
});

Deno.test('leerJson: JSON válido, inválido y vacío', async () => {
  assert.deepEqual(await leerJson(post('{"a":1}')), { ok: true, value: { a: 1 } });
  assert.deepEqual(await leerJson(post('{roto')), { ok: false, error: 'El cuerpo debe ser JSON válido' });
  const vacio = await leerJson(post('  '));
  assert.ok(!vacio.ok);
  assert.deepEqual(await leerJson(post(''), { opcional: true }), { ok: true, value: undefined });
  // Un cuerpo no vacío que no es JSON sigue siendo error aunque el cuerpo sea opcional.
  assert.equal((await leerJson(post('hola'), { opcional: true })).ok, false);
});

Deno.test('leerCuerpo: lee y valida; el cuerpo opcional vacío va al esquema como undefined', async () => {
  const ok = await leerCuerpo(post('{"nombre":"Ana","edad":4}'), schema);
  assert.ok(ok.ok);
  const mal = await leerCuerpo(post('{"nombre":"Ana"}'), schema);
  assert.deepEqual(mal, { ok: false, error: 'edad: es obligatorio' });
  const opcional = await leerCuerpo(post(''), z.object({ a: z.string() }).nullish(), { opcional: true });
  assert.deepEqual(opcional, { ok: true, value: undefined });
});
