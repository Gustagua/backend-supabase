// Tests del chequeo servidor-a-servidor (G-03). Corren con scripts/functions-test.sh (Deno en Docker).
import assert from 'node:assert/strict';
import { CRON_SECRET_HEADER, isServerCaller, requireServerCaller, timingSafeEqual } from './auth.ts';

const SERVICE = 'service.role.jwt.de-prueba';
const CRON = 'cron-secret-de-prueba';
const config = { serviceRoleKey: SERVICE, cronSecret: CRON };

const req = (headers: Record<string, string> = {}) =>
  new Request('http://localhost/functions/v1/notify', { method: 'POST', headers });

Deno.test('timingSafeEqual', () => {
  assert.equal(timingSafeEqual('abc', 'abc'), true);
  assert.equal(timingSafeEqual('abc', 'abd'), false);
  assert.equal(timingSafeEqual('abc', 'abcd'), false);
  assert.equal(timingSafeEqual('', ''), true);
});

Deno.test('la service role pasa', () => {
  assert.equal(requireServerCaller(req({ Authorization: `Bearer ${SERVICE}` }), config), null);
  assert.equal(requireServerCaller(req({ authorization: `bearer ${SERVICE}` }), config), null);
});

Deno.test('el secreto de cron pasa, sin Authorization o con la anon key', () => {
  assert.equal(requireServerCaller(req({ [CRON_SECRET_HEADER]: CRON }), config), null);
  assert.equal(
    requireServerCaller(req({ [CRON_SECRET_HEADER]: CRON, Authorization: 'Bearer anon.key' }), config),
    null,
  );
});

Deno.test('sin credenciales: 401', async () => {
  const res = requireServerCaller(req(), config);
  assert.equal(res?.status, 401);
  assert.equal((await res!.json()).success, false);
});

Deno.test('anon key o JWT de usuario: 403', () => {
  assert.equal(requireServerCaller(req({ Authorization: 'Bearer anon.key.publica' }), config)?.status, 403);
  assert.equal(requireServerCaller(req({ Authorization: 'Bearer user.jwt.authenticated' }), config)?.status, 403);
  assert.equal(requireServerCaller(req({ Authorization: 'Basic abc' }), config)?.status, 403);
});

Deno.test('secreto de cron equivocado: 403', () => {
  assert.equal(requireServerCaller(req({ [CRON_SECRET_HEADER]: 'otro' }), config)?.status, 403);
});

Deno.test('falla cerrado: sin secretos configurados nadie pasa, ni con cabecera vacía', () => {
  const vacia = { serviceRoleKey: undefined, cronSecret: '' };
  assert.equal(isServerCaller(req({ [CRON_SECRET_HEADER]: '' }), vacia), false);
  assert.equal(isServerCaller(req({ Authorization: 'Bearer ' }), vacia), false);
  assert.equal(isServerCaller(req({ Authorization: `Bearer ${SERVICE}` }), vacia), false);
  assert.equal(requireServerCaller(req({ [CRON_SECRET_HEADER]: CRON }), vacia)?.status, 403);
});

Deno.test('el secreto de cron no se acepta como Bearer ni la service role como x-cron-secret', () => {
  assert.equal(isServerCaller(req({ Authorization: `Bearer ${CRON}` }), config), false);
  assert.equal(isServerCaller(req({ [CRON_SECRET_HEADER]: SERVICE }), config), false);
});
