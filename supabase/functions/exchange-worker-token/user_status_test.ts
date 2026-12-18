import assert from 'node:assert/strict';
import { estadoUsuario } from './user_status.ts';

const now = new Date('2026-12-18T12:00:00Z');

Deno.test('usuario activo y sin baneo: ok', () => {
  assert.equal(estadoUsuario({ perfilActivo: true, bannedUntil: null, now }), 'ok');
  assert.equal(estadoUsuario({ perfilActivo: true, now }), 'ok');
});

Deno.test('perfil desactivado: inactivo', () => {
  assert.equal(estadoUsuario({ perfilActivo: false, now }), 'inactivo');
});

Deno.test('sin perfil: se rechaza', () => {
  assert.equal(estadoUsuario({ perfilActivo: null, now }), 'sin-perfil');
});

Deno.test('baneado hasta el futuro: baneado, aunque el perfil esté activo', () => {
  assert.equal(
    estadoUsuario({ perfilActivo: true, bannedUntil: '2026-12-19T00:00:00Z', now }),
    'baneado',
  );
  assert.equal(
    estadoUsuario({ perfilActivo: true, bannedUntil: '2126-01-01T00:00:00Z', now }),
    'baneado',
  );
});

Deno.test('baneo vencido: ok', () => {
  assert.equal(
    estadoUsuario({ perfilActivo: true, bannedUntil: '2026-12-17T00:00:00Z', now }),
    'ok',
  );
});

Deno.test('fecha de baneo ilegible: se bloquea', () => {
  assert.equal(estadoUsuario({ perfilActivo: true, bannedUntil: 'no-es-fecha', now }), 'baneado');
});
