import assert from 'node:assert/strict';
import { validar } from '../_shared/validation.ts';
import { reporteSchema } from './schema.ts';

const UID = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';
const base = { client_local_id: 'local-1', piscina_id: 7 };

const err = (d: unknown) => {
  const r = validar(reporteSchema, d);
  return r.ok ? 'ok' : r.error;
};

Deno.test('submit-reporte: el reporte mínimo y el completo pasan', () => {
  assert.equal(err(base), 'ok');
  assert.equal(
    err({
      ...base,
      piletero_id: UID,
      estado: 'enviado',
      observaciones: 'Todo bien',
      realizado_en: '2026-12-21T10:30:00.000',
      mediciones: [
        { medicion_tipo_id: 1, valor_decimal: 7.2 },
        { medicion_tipo_id: 2, valor_entero: 3, valor_enum: null },
      ],
      tareas: [{ tarea_id: 4, observacion: null }],
      items: [{ item_id: 5, cantidad_usada: 1.5 }],
      imagenes: ['https://cdn.gustagua.com/a.jpg'],
    }),
    'ok',
  );
  assert.equal(err({ ...base, piletero_id: '' }), 'ok');
});

Deno.test('submit-reporte: los nulos de los opcionales quedan undefined', () => {
  const r = validar(reporteSchema, { ...base, observaciones: null, mediciones: null, imagenes: null });
  assert.ok(r.ok);
  if (r.ok) {
    assert.equal(r.value.observaciones, undefined);
    assert.equal(r.value.mediciones, undefined);
    assert.equal(r.value.imagenes, undefined);
  }
});

Deno.test('submit-reporte: faltantes y tipos equivocados dan mensaje por campo', () => {
  assert.equal(err({}), 'client_local_id: es obligatorio');
  assert.equal(err({ client_local_id: '', piscina_id: 1 }), 'client_local_id: no puede estar vacío');
  assert.equal(err({ client_local_id: 'a' }), 'piscina_id: es obligatorio');
  assert.equal(err({ ...base, piscina_id: '7' }), 'piscina_id: tiene que ser un número');
  assert.equal(err({ ...base, piscina_id: 0 }), 'piscina_id: tiene que ser mayor que 0');
  assert.equal(err({ ...base, piscina_id: 1.5 }), 'piscina_id: tiene que ser un número entero');
  assert.equal(err({ ...base, piletero_id: 'no' }), 'piletero_id: tiene que ser un UUID');
  assert.equal(err({ ...base, realizado_en: 'mañana' }), 'realizado_en: tiene que ser una fecha y hora válida');
  assert.equal(err({ ...base, mediciones: [{ valor_decimal: 1 }] }), 'mediciones.0.medicion_tipo_id: es obligatorio');
  assert.equal(err({ ...base, mediciones: [{ medicion_tipo_id: 1, valor_decimal: 'x' }] }), 'mediciones.0.valor_decimal: tiene que ser un número');
  assert.equal(err({ ...base, tareas: [{ observacion: 'x' }] }), 'tareas.0.tarea_id: es obligatorio');
  assert.equal(err({ ...base, items: 'x' }), 'items: tiene que ser una lista');
  assert.equal(err({ ...base, imagenes: [3] }), 'imagenes.0: tiene que ser texto');
  assert.match(err('hola'), /^El cuerpo tiene que ser un objeto/);
});
