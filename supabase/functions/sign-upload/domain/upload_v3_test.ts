import assert from 'node:assert/strict';
import { construirClave, ErrorV3, parsearPedidoV3 } from './upload_v3.ts';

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

Deno.test('un pedido de las versiones 1 y 2 (retiradas) se rechaza con el contrato: valor_fuera_de_rango en `accion`', () => {
  for (const cuerpo of [{ filename: 'a.jpg', report_id: 'r' }, { files: ['a.jpg'], response_version: 2 }, {}]) {
    try {
      parsearPedidoV3(cuerpo);
      assert.fail('no tendría que aceptarlo');
    } catch (e) {
      assert.ok(e instanceof ErrorV3);
      assert.equal(e.codigo, 'valor_fuera_de_rango');
      assert.equal(e.status, 422);
      assert.equal(e.options.detalle, 'accion');
    }
  }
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

Deno.test('reemplazar: pide foto_id, foto_id_nueva (distinta) y reporte_local_id', () => {
  const vieja = '3F2B8C1E-9D4A-4E6F-8A1B-0C5D7E9F1A2B';
  const nueva = '4a3c9d2f-0e5b-4f70-9b2c-1d6e8f0a2b3c';
  assert.deepEqual(
    parsearPedidoV3({ accion: 'reemplazar', foto_id: vieja, foto_id_nueva: nueva, reporte_local_id: 'rep_01' }),
    { accion: 'reemplazar', fotoId: vieja.toLowerCase(), fotoNuevaId: nueva, reporteLocalId: 'rep_01' }
  );
  const malos: [Record<string, unknown>, string][] = [
    [{ foto_id_nueva: nueva, reporte_local_id: 'r' }, 'foto_id'],
    [{ foto_id: vieja, reporte_local_id: 'r' }, 'foto_id_nueva'],
    [{ foto_id: vieja, foto_id_nueva: vieja.toLowerCase(), reporte_local_id: 'r' }, 'foto_id_nueva'],
    [{ foto_id: vieja, foto_id_nueva: nueva }, 'reporte_local_id'],
    [{ foto_id: vieja, foto_id_nueva: nueva, reporte_local_id: '../x' }, 'reporte_local_id'],
  ];
  for (const [cuerpo, campo] of malos) {
    assert.throws(
      () => parsearPedidoV3({ accion: 'reemplazar', ...cuerpo }),
      (e: unknown) => e instanceof ErrorV3 && e.codigo === 'valor_fuera_de_rango' && e.options.detalle === campo,
      campo
    );
  }
});
