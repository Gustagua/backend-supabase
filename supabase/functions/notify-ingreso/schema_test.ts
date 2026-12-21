import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { ingresoSchema } from './schema.ts';

const UID = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';
const base = {
  tipo: 'entrada',
  visita_id: UID,
  piletero_id: UID,
  cuenta_id: UID,
  piletero_nombre: 'Ana Pérez',
  cuenta_nombre: 'Hotel Sol',
  timestamp: '2026-12-21T10:30:00+00:00',
};

const err = (d: unknown) => {
  const r = validar(ingresoSchema, d);
  return r.ok ? 'ok' : r.error;
};

Deno.test('notify-ingreso: el cuerpo que arma el trigger pasa', () => {
  assert.equal(err(base), 'ok');
  assert.equal(err({ ...base, tipo: 'salida', timestamp: '2026-12-21T10:30:00.123456+00:00' }), 'ok');
});

Deno.test('notify-ingreso: faltantes y valores inválidos dan mensaje por campo', () => {
  assert.equal(err({}), 'tipo: es obligatorio');
  assert.equal(err({ ...base, tipo: 'paso' }), 'tipo: tiene que ser uno de: entrada, salida');
  assert.equal(err({ ...base, visita_id: 'x' }), 'visita_id: tiene que ser un UUID');
  assert.equal(err({ ...base, cuenta_id: undefined }), 'cuenta_id: es obligatorio');
  assert.equal(err({ ...base, piletero_nombre: '' }), 'piletero_nombre: no puede estar vacío');
  assert.equal(err({ ...base, timestamp: 'ayer' }), 'timestamp: tiene que ser una fecha y hora válida');
  assert.equal(err({ ...base, timestamp: 5 }), 'timestamp: tiene que ser texto');
  assert.match(err([]), /^El cuerpo tiene que ser un objeto/);
});
