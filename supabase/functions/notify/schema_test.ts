import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { loteSchema, notificacionSchema, plantillaSchema } from './schema.ts';

const UID = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';
const base = { recipient_id: UID, title: 'Hola', body: 'Mundo' };

const err = (schema: Parameters<typeof validar>[0], d: unknown) => {
  const r = validar(schema, d);
  return r.ok ? 'ok' : r.error;
};

Deno.test('notify: una notificación mínima pasa y los opcionales nulos quedan undefined', () => {
  const r = validar(notificacionSchema, { ...base, priority: null, channels: null, data: null });
  assert.ok(r.ok);
  if (r.ok) {
    assert.equal(r.value.priority, undefined);
    assert.equal(r.value.channels, undefined);
    assert.equal(r.value.data, undefined);
  }
});

Deno.test('notify: completa con todos sus campos', () => {
  const r = validar(notificacionSchema, {
    ...base,
    priority: 'high',
    channels: ['inapp', 'push'],
    category: 'tareas',
    action_url: '/tareas/1',
    data: { a: 1 },
    source: 'cron',
    source_ref: 'x:1',
  });
  assert.ok(r.ok);
});

Deno.test('notify: faltantes y tipos equivocados dan 400 con mensaje', () => {
  assert.equal(err(notificacionSchema, {}), 'recipient_id: es obligatorio');
  assert.equal(err(notificacionSchema, { ...base, recipient_id: 'no-uuid' }), 'recipient_id: tiene que ser un UUID');
  assert.equal(err(notificacionSchema, { ...base, title: '' }), 'title: no puede estar vacío');
  assert.equal(err(notificacionSchema, { ...base, body: 3 }), 'body: tiene que ser texto');
  assert.equal(err(notificacionSchema, { ...base, priority: 'urgente' }), 'priority: tiene que ser uno de: low, normal, high, critical');
  assert.equal(err(notificacionSchema, { ...base, channels: ['fax'] }), 'channels.0: tiene que ser uno de: inapp, push, email, whatsapp, sms');
  assert.equal(err(notificacionSchema, { ...base, channels: 'push' }), 'channels: tiene que ser una lista');
  assert.equal(err(notificacionSchema, { ...base, data: [1] }), 'data: tiene que ser un objeto');
  assert.match(err(notificacionSchema, 'hola'), /^El cuerpo tiene que ser un objeto/);
});

Deno.test('plantilla: template_code y recipient_id son obligatorios; variables son texto', () => {
  assert.equal(err(plantillaSchema, { recipient_id: UID }), 'template_code: es obligatorio');
  assert.equal(err(plantillaSchema, { template_code: 't' }), 'recipient_id: es obligatorio');
  assert.equal(err(plantillaSchema, { template_code: 't', recipient_id: UID, variables: { a: 1 } }), 'variables.a: tiene que ser texto');
  assert.equal(err(plantillaSchema, { template_code: 't', recipient_id: UID, variables: { a: 'x' }, channels: ['sms'] }), 'ok');
});

Deno.test('lote: exige la lista y valida cada notificación con su posición', () => {
  assert.equal(err(loteSchema, {}), 'notifications: es obligatorio');
  assert.equal(err(loteSchema, { notifications: 'x' }), 'notifications: tiene que ser una lista');
  assert.equal(err(loteSchema, { notifications: [base, { ...base, title: '' }] }), 'notifications.1.title: no puede estar vacío');
  assert.equal(err(loteSchema, { notifications: [] }), 'ok');
  assert.equal(err(loteSchema, { notifications: [base] }), 'ok');
});
