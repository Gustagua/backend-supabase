import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { DEVICE_LABEL_MAX, issueSchema } from './schema.ts';

const label = (d: unknown) => {
  const r = validar(issueSchema, d);
  return r.ok ? r.value.deviceLabel : `error: ${r.error}`;
};

Deno.test('issue: el cuerpo es opcional y sin etiqueta queda null', () => {
  assert.equal(label(undefined), null);
  assert.equal(label(null), null);
  assert.equal(label({}), null);
  assert.equal(label({ device_label: null }), null);
  assert.equal(label({ device_label: '' }), null);
});

Deno.test('issue: la etiqueta se recorta al largo máximo', () => {
  assert.equal(label({ device_label: 'Pixel 8' }), 'Pixel 8');
  assert.equal(label({ device_label: 'x'.repeat(DEVICE_LABEL_MAX + 50) }), 'x'.repeat(DEVICE_LABEL_MAX));
});

Deno.test('issue: una etiqueta que no es texto o un cuerpo que no es objeto es error', () => {
  assert.equal(label({ device_label: 5 }), 'error: device_label: tiene que ser texto');
  assert.match(String(label([])), /^error: El cuerpo tiene que ser un objeto/);
  assert.match(String(label('hola')), /^error: El cuerpo tiene que ser un objeto/);
});
