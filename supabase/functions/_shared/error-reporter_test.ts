// Tests del reporte de errores a Sentry (G-19, issue #16). Sin red: `fetch` es un doble.
import assert from 'node:assert/strict';
import { createReporter, limpiarTexto, parseDsn, userIdFromRequest } from './error-reporter.ts';

const DSN = 'https://clavepublica@sentry.ejemplo.test/42';
const USER_ID = '11111111-2222-4333-8444-555555555555';

function jwt(claims: Record<string, unknown>): string {
  const b64 = (o: unknown) => btoa(JSON.stringify(o)).replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
  return `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64(claims)}.firma`;
}

function reqConJwt(claims: Record<string, unknown>): Request {
  return new Request('https://funcion.test/x', { headers: { Authorization: `Bearer ${jwt(claims)}` } });
}

interface Captura {
  url: string;
  headers: Record<string, string>;
  lineas: Array<Record<string, unknown>>;
}

function dobleFetch(respuesta: () => Response | Promise<Response> = () => new Response('{}', { status: 200 })) {
  const capturas: Captura[] = [];
  const fn = ((url: string, init: RequestInit) => {
    capturas.push({
      url,
      headers: init.headers as Record<string, string>,
      lineas: String(init.body).split('\n').map((l) => JSON.parse(l)),
    });
    return Promise.resolve(respuesta());
  }) as unknown as typeof fetch;
  return { fn, capturas };
}

const base = { environment: 'staging', release: 'abc1234', now: () => 1_700_000_000_000, eventId: () => 'e'.repeat(32) };

Deno.test('parseDsn arma la URL de ingesta y rechaza lo inválido', () => {
  assert.deepEqual(parseDsn(DSN), { publicKey: 'clavepublica', envelopeUrl: 'https://sentry.ejemplo.test/api/42/envelope/' });
  assert.equal(parseDsn('https://clave@host.test/ruta/previa/7')?.envelopeUrl, 'https://host.test/ruta/previa/api/7/envelope/');
  assert.equal(parseDsn(undefined), null);
  assert.equal(parseDsn(''), null);
  assert.equal(parseDsn('no es una url'), null);
  assert.equal(parseDsn('https://host.test/42'), null, 'sin clave pública');
  assert.equal(parseDsn('https://clave@host.test/'), null, 'sin proyecto');
});

Deno.test('limpiarTexto tapa correos y recorta', () => {
  assert.equal(limpiarTexto('falló para ana.perez+x@correo.com.ar en la fila'), 'falló para [email] en la fila');
  assert.equal(limpiarTexto('a'.repeat(5000)).length, 1000);
});

Deno.test('userIdFromRequest: solo el sub de un usuario autenticado', () => {
  assert.equal(userIdFromRequest(reqConJwt({ sub: USER_ID, role: 'authenticated' })), USER_ID);
  assert.equal(userIdFromRequest(reqConJwt({ role: 'service_role' })), null, 'la service role no es un usuario');
  assert.equal(userIdFromRequest(reqConJwt({ sub: 'ana@correo.com', role: 'authenticated' })), null, 'un sub que no es UUID no se manda');
  assert.equal(userIdFromRequest(reqConJwt({ sub: USER_ID, role: 'anon' })), null);
  assert.equal(userIdFromRequest(new Request('https://x.test', { headers: { Authorization: 'Bearer basura' } })), null);
  assert.equal(userIdFromRequest(new Request('https://x.test')), null);
  assert.equal(userIdFromRequest(undefined), null);
});

Deno.test('reportError manda un envelope con versión, entorno, función y el ID de usuario', async () => {
  const { fn, capturas } = dobleFetch();
  const reporter = createReporter({ ...base, dsn: DSN, fetch: fn });

  const ok = await reporter.reportError(new Error('boom'), {
    function: 'check-overdue-tasks',
    req: reqConJwt({ sub: USER_ID, role: 'authenticated' }),
    extra: { tasks_found: 3 },
  });

  assert.equal(ok, true);
  assert.equal(capturas.length, 1);
  const [captura] = capturas;
  assert.equal(captura.url, 'https://sentry.ejemplo.test/api/42/envelope/');
  assert.match(captura.headers['X-Sentry-Auth'], /sentry_key=clavepublica/);
  const [cabecera, itemHeader, evento] = captura.lineas;
  assert.equal(cabecera.event_id, 'e'.repeat(32));
  assert.equal(itemHeader.type, 'event');
  assert.equal(evento.environment, 'staging');
  assert.equal(evento.release, 'abc1234');
  assert.equal(evento.level, 'error');
  assert.deepEqual(evento.user, { id: USER_ID });
  assert.equal((evento.tags as Record<string, string>).function, 'check-overdue-tasks');
  const excepcion = (evento.exception as { values: Array<{ type: string; value: string }> }).values[0];
  assert.deepEqual([excepcion.type, excepcion.value], ['Error', 'boom']);
  assert.equal((evento.extra as Record<string, unknown>).tasks_found, 3);
});

Deno.test('no manda correo, nombre, headers ni URL del pedido', async () => {
  const { fn, capturas } = dobleFetch();
  const reporter = createReporter({ ...base, dsn: DSN, fetch: fn });
  const req = new Request('https://funcion.test/ruta?email=ana@correo.com', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${jwt({ sub: USER_ID, role: 'authenticated', email: 'ana@correo.com', user_metadata: { nombre: 'Ana' } })}`,
      'x-forwarded-for': '200.1.2.3',
    },
    body: JSON.stringify({ email: 'ana@correo.com' }),
  });

  await reporter.reportError(new Error('No se pudo notificar a ana@correo.com'), { function: 'notify', req });

  const texto = JSON.stringify(capturas[0].lineas);
  assert.equal(texto.includes('ana@correo.com'), false, 'ningún correo en el envelope');
  assert.equal(texto.includes('200.1.2.3'), false, 'ninguna IP');
  assert.equal(texto.includes('Ana'), false, 'ningún nombre');
  assert.equal(texto.includes('funcion.test'), false, 'ninguna URL del pedido');
  const evento = capturas[0].lineas[2];
  assert.deepEqual(evento.user, { id: USER_ID });
  assert.equal(evento.request, undefined);
});

Deno.test('sin DSN no reporta y no falla', async () => {
  const { fn, capturas } = dobleFetch();
  for (const dsn of [undefined, null, '', 'roto']) {
    const reporter = createReporter({ ...base, dsn, fetch: fn });
    assert.equal(await reporter.reportError(new Error('x'), { function: 'f' }), false);
    assert.equal(await reporter.reportMessage('x', { function: 'f' }), false);
  }
  assert.equal(capturas.length, 0);
});

Deno.test('si Sentry falla o no responde, reportar no lanza', async () => {
  const caido = createReporter({ ...base, dsn: DSN, fetch: (() => Promise.reject(new Error('sin red'))) as typeof fetch });
  assert.equal(await caido.reportError(new Error('x'), { function: 'f' }), false);

  const rechaza = createReporter({ ...base, dsn: DSN, fetch: dobleFetch(() => new Response('no', { status: 429 })).fn });
  assert.equal(await rechaza.reportError(new Error('x'), { function: 'f' }), false);

  const colgado = createReporter({
    ...base,
    dsn: DSN,
    timeoutMs: 20,
    fetch: ((_url: string, init: RequestInit) =>
      new Promise((_resolve, reject) => {
        init.signal?.addEventListener('abort', () => reject(new Error('abortado')));
      })) as unknown as typeof fetch,
  });
  assert.equal(await colgado.reportError(new Error('x'), { function: 'f' }), false, 'el timeout corta la espera');
});

Deno.test('reportMessage y valores que no son Error', async () => {
  const { fn, capturas } = dobleFetch();
  const reporter = createReporter({ ...base, dsn: DSN, fetch: fn });

  await reporter.reportMessage('check-overdue-visits terminó con 2 error(es)', { function: 'check-overdue-visits' }, 'warning');
  await reporter.reportError('texto suelto', { function: 'f' });
  await reporter.reportError({ code: 'X' }, { function: 'f' });

  const [mensaje, texto, objeto] = capturas.map((c) => c.lineas[2]);
  assert.equal(mensaje.level, 'warning');
  assert.equal(mensaje.message, 'check-overdue-visits terminó con 2 error(es)');
  assert.equal(mensaje.user, undefined, 'sin pedido ni usuario no hay user');
  assert.equal((texto.exception as { values: Array<{ value: string }> }).values[0].value, 'texto suelto');
  assert.equal((objeto.exception as { values: Array<{ value: string }> }).values[0].value, '{"code":"X"}');
});

Deno.test('sin entorno ni versión configurados se marca unknown', async () => {
  const { fn, capturas } = dobleFetch();
  const reporter = createReporter({ dsn: DSN, fetch: fn });
  await reporter.reportError(new Error('x'), { function: 'f' });
  assert.equal(capturas[0].lineas[2].environment, 'unknown');
  assert.equal(capturas[0].lineas[2].release, 'unknown');
});
