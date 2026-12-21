import assert from 'node:assert/strict';
import { construirClave, ErrorV3, esPedidoV3, parsearPedidoV3 } from './upload_v3.ts';

const FOTO = '3f2b8c1e-9d4a-4e6f-8a1b-0c5d7e9f1a2b';

function codigo(fn: () => unknown): string | undefined {
  try {
    fn();
  } catch (e) {
    return e instanceof ErrorV3 ? e.codigo : 'otro';
  }
  return undefined;
}

Deno.test('subir válido: normaliza el tipo y el id de la foto', () => {
  const p = parsearPedidoV3({
    accion: 'subir',
    foto_id: FOTO.toUpperCase(),
    reporte_local_id: 'rep_01-A',
    bytes: 4_200_000,
    tipo: ' Image/JPEG ',
  });
  assert.deepEqual(p, {
    accion: 'subir',
    fotoId: FOTO,
    reporteLocalId: 'rep_01-A',
    bytes: 4_200_000,
    tipo: 'image/jpeg',
  });
});

Deno.test('sin tope de tamaño: una foto enorme se acepta (decisión «Tope foto»)', () => {
  const p = parsearPedidoV3({
    accion: 'subir',
    foto_id: FOTO,
    reporte_local_id: 'r1',
    bytes: 900_000_000,
    tipo: 'image/heic',
  });
  assert.equal(p.accion === 'subir' && p.bytes, 900_000_000);
});

Deno.test('subir inválido: cada campo mal da su código', () => {
  const base = { accion: 'subir', foto_id: FOTO, reporte_local_id: 'r1', bytes: 10, tipo: 'image/png' };
  assert.equal(codigo(() => parsearPedidoV3({ ...base, foto_id: 'no-es-uuid' })), 'valor_fuera_de_rango');
  assert.equal(codigo(() => parsearPedidoV3({ ...base, foto_id: undefined })), 'valor_fuera_de_rango');
  for (const mal of ['../x', 'a/b', 'a b', 'a.b', '', 'x'.repeat(101), 5, null]) {
    assert.equal(codigo(() => parsearPedidoV3({ ...base, reporte_local_id: mal })), 'valor_fuera_de_rango');
  }
  for (const mal of [0, -1, 1.5, '10', null, Number.NaN, Infinity]) {
    assert.equal(codigo(() => parsearPedidoV3({ ...base, bytes: mal })), 'valor_fuera_de_rango');
  }
  assert.equal(codigo(() => parsearPedidoV3({ ...base, tipo: '' })), 'valor_fuera_de_rango');
  assert.equal(codigo(() => parsearPedidoV3({ ...base, tipo: 'application/pdf' })), 'tipo_no_permitido');
  assert.equal(codigo(() => parsearPedidoV3({ ...base, tipo: 'image/svg+xml' })), 'tipo_no_permitido');
  assert.equal(codigo(() => parsearPedidoV3({ ...base, accion: 'borrar' })), 'valor_fuera_de_rango');
});

Deno.test('confirmar y descartar solo piden foto_id', () => {
  assert.deepEqual(parsearPedidoV3({ accion: 'confirmar', foto_id: FOTO }), { accion: 'confirmar', fotoId: FOTO });
  assert.deepEqual(parsearPedidoV3({ accion: 'descartar', foto_id: FOTO }), { accion: 'descartar', fotoId: FOTO });
  assert.equal(codigo(() => parsearPedidoV3({ accion: 'confirmar' })), 'valor_fuera_de_rango');
});

Deno.test('la clave la arma el servidor: usuario del token, reporte, foto y extensión del tipo', () => {
  assert.equal(
    construirClave('user-1', 'rep_01', FOTO, 'image/jpeg'),
    `reportes/user-1/rep_01/${FOTO}.jpg`
  );
  assert.equal(construirClave('u', 'r', FOTO, 'image/heif'), `reportes/u/r/${FOTO}.heif`);
  assert.equal(codigo(() => construirClave('u', 'r', FOTO, 'image/gif')), 'tipo_no_permitido');
});

Deno.test('esPedidoV3: las versiones 1 y 2 no se confunden con la 3', () => {
  const req = (url = 'http://x/sign-upload', headers: Record<string, string> = {}) =>
    new Request(url, { method: 'POST', headers });
  assert.equal(esPedidoV3(req(), { filename: 'a.jpg', report_id: 'r' }), false);
  assert.equal(esPedidoV3(req(), { files: ['a.jpg'], response_version: 2 }), false);
  assert.equal(esPedidoV3(req('http://x/sign-upload?v=2'), { files: ['a.jpg'] }), false);
  assert.equal(esPedidoV3(req('http://x/sign-upload', { 'x-sign-upload-version': '2' }), { files: ['a.jpg'] }), false);
  assert.equal(esPedidoV3(req(), { accion: 'subir' }), true);
  assert.equal(esPedidoV3(req('http://x/sign-upload?v=3'), {}), true);
  assert.equal(esPedidoV3(req('http://x/sign-upload', { 'x-sign-upload-version': '3' }), {}), true);
  assert.equal(esPedidoV3(req(), { response_version: 3 }), true);
});

Deno.test('tipo: los nombres del prototipo de Object no cuentan como tipos permitidos', () => {
  const base = { accion: 'subir', foto_id: FOTO, reporte_local_id: 'r1', bytes: 10 };
  for (const mal of ['constructor', 'toString', '__proto__', 'hasownproperty']) {
    assert.equal(codigo(() => parsearPedidoV3({ ...base, tipo: mal })), 'tipo_no_permitido', mal);
    assert.equal(codigo(() => construirClave('u', 'r1', FOTO, mal)), 'tipo_no_permitido', mal);
  }
});

Deno.test('parsearPedidoV3: cuando fallan varios campos informa el primero (foto_id, reporte_local_id, bytes, tipo)', () => {
  const todoMal = { accion: 'subir', foto_id: 'x', reporte_local_id: '../x', bytes: -1, tipo: '' };
  const detalle = (c: Record<string, unknown>) => {
    try {
      parsearPedidoV3(c);
    } catch (e) {
      return (e as ErrorV3).options.detalle;
    }
    return undefined;
  };
  assert.equal(detalle(todoMal), 'foto_id');
  assert.equal(detalle({ ...todoMal, foto_id: FOTO }), 'reporte_local_id');
  assert.equal(detalle({ ...todoMal, foto_id: FOTO, reporte_local_id: 'r1' }), 'bytes');
  assert.equal(detalle({ ...todoMal, foto_id: FOTO, reporte_local_id: 'r1', bytes: 5 }), 'tipo');
});
