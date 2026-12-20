import assert from 'node:assert/strict';
import { claveValida, propietarioDeClave, resolverObjeto } from './resolver.ts';

const cfg = {
  r2PublicBase: 'https://cdn.gustagua.test/',
  supabaseUrl: 'http://sb.test',
  storageBucket: 'reportes',
};
const UID = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';

Deno.test('una clave del servidor se firma tal cual, en R2', () => {
  const clave = `reportes/${UID}/loc-1/aaaa.jpg`;
  assert.deepEqual(resolverObjeto({ clave, url: 'https://otro.test/x.jpg' }, cfg), { origen: 'r2', clave });
});

Deno.test('una clave con salida de carpeta o caracteres raros no se firma', () => {
  for (const clave of ['../x.jpg', 'a/../b.jpg', '/a.jpg', 'a//b.jpg', 'a/./b', 'a\\b', 'a\nb', '']) {
    assert.equal(claveValida(clave), false, JSON.stringify(clave));
  }
  assert.equal(resolverObjeto({ clave: '../x.jpg', url: null }, cfg), null);
});

Deno.test('una URL vieja de R2 se resuelve a su clave (sin query y decodificada)', () => {
  const r = resolverObjeto({ clave: null, url: `https://cdn.gustagua.test/${UID}/rep%201/1_a.jpg?v=2#x` }, cfg);
  assert.deepEqual(r, { origen: 'r2', clave: `${UID}/rep 1/1_a.jpg` });
  // El host tiene que coincidir entero.
  assert.equal(resolverObjeto({ clave: null, url: 'https://cdn.gustagua.test.evil.com/a.jpg' }, cfg), null);
  assert.equal(resolverObjeto({ clave: null, url: 'https://cdn.gustagua.test@evil.com/a.jpg' }, cfg), null);
});

Deno.test('una URL vieja del Storage propio solo se firma si es del bucket de reportes', () => {
  const ok = resolverObjeto(
    { clave: null, url: `http://sb.test/storage/v1/object/public/reportes/${UID}/9/1_a.jpg` },
    cfg,
  );
  assert.deepEqual(ok, { origen: 'storage', bucket: 'reportes', clave: `${UID}/9/1_a.jpg` });
  for (const variante of ['authenticated', 'sign']) {
    assert.notEqual(
      resolverObjeto({ clave: null, url: `http://sb.test/storage/v1/object/${variante}/reportes/a/b.jpg` }, cfg),
      null,
    );
  }
  // Otro bucket del proyecto (podría tener datos que no son fotos): no.
  assert.equal(
    resolverObjeto({ clave: null, url: 'http://sb.test/storage/v1/object/public/privado/secreto.pdf' }, cfg),
    null,
  );
  // Otros caminos del mismo host: no.
  assert.equal(resolverObjeto({ clave: null, url: 'http://sb.test/rest/v1/reportes/a.jpg' }, cfg), null);
  assert.equal(
    resolverObjeto({ clave: null, url: 'http://sb.test/storage/v1/object/public/reportes/../privado/x' }, cfg),
    null,
  );
  assert.equal(resolverObjeto({ clave: null, url: 'http://sb.test/storage/v1/object/public/reportes' }, cfg), null);
});

Deno.test('una URL de otro lado, vacía o con porcentaje roto no se resuelve', () => {
  assert.equal(resolverObjeto({ clave: null, url: 'https://evil.test/a.jpg' }, cfg), null);
  assert.equal(resolverObjeto({ clave: null, url: '' }, cfg), null);
  assert.equal(resolverObjeto({ clave: null, url: null }, cfg), null);
  assert.equal(resolverObjeto({ clave: null, url: 'https://cdn.gustagua.test/%E0%A4%A.jpg' }, cfg), null);
  // Sin configuración no hay nada que reconocer.
  const vacia = { r2PublicBase: null, supabaseUrl: null, storageBucket: 'reportes' };
  assert.equal(resolverObjeto({ clave: null, url: 'https://cdn.gustagua.test/a.jpg' }, vacia), null);
});

Deno.test('propietarioDeClave reconoce las dos carpetas de usuario', () => {
  assert.equal(propietarioDeClave(`${UID.toUpperCase()}/9/a.jpg`), UID);
  assert.equal(propietarioDeClave(`reportes/${UID}/loc/f.jpg`), UID);
  assert.equal(propietarioDeClave('gmg/2021/foto.jpg'), null);
  assert.equal(propietarioDeClave('reportes/no-uuid/f.jpg'), null);
});
