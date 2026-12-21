// Tests de CORS acotado (G-30): solo los orígenes de la lista reciben Access-Control-Allow-Origin.
import assert from 'node:assert/strict';
import { aplicarCors, conCors, ENV_ORIGENES, normalizarOrigen, origenAceptado, parsearOrigenes } from './cors.ts';

const WEB = 'https://panel.gustagua.com';
const PERMITIDOS = [WEB, 'http://localhost:8080'];

const req = (origin?: string, method = 'POST') =>
  new Request('http://localhost/functions/v1/x', { method, headers: origin ? { Origin: origin } : {} });

Deno.test('parsearOrigenes: normaliza, deduplica y descarta lo inválido y el comodín', () => {
  assert.deepEqual(parsearOrigenes(undefined), []);
  assert.deepEqual(parsearOrigenes(''), []);
  assert.deepEqual(
    parsearOrigenes(' https://Panel.Gustagua.com/ , http://localhost:8080,https://panel.gustagua.com, *, ftp://x, sin-esquema.com, https://a.com/ruta'),
    ['https://panel.gustagua.com', 'http://localhost:8080'],
  );
});

Deno.test('normalizarOrigen', () => {
  assert.equal(normalizarOrigen('HTTPS://X.com///'), 'https://x.com');
  assert.equal(normalizarOrigen('https://*.x.com'), null);
  assert.equal(normalizarOrigen('null'), null);
});

Deno.test('origenAceptado: solo el de la lista; sin Origin (mobile, servidor) no hay origen', () => {
  assert.equal(origenAceptado(req(WEB), PERMITIDOS), WEB);
  assert.equal(origenAceptado(req('https://PANEL.gustagua.com/'), PERMITIDOS), WEB);
  assert.equal(origenAceptado(req('https://malo.example'), PERMITIDOS), null);
  assert.equal(origenAceptado(req('https://panel.gustagua.com.malo.example'), PERMITIDOS), null);
  assert.equal(origenAceptado(req('null'), PERMITIDOS), null);
  assert.equal(origenAceptado(req(undefined), PERMITIDOS), null);
  assert.equal(origenAceptado(req(WEB), []), null);
});

Deno.test('aplicarCors: el origen de la lista lo recibe; uno ajeno no, aunque la función haya puesto *', () => {
  const conEstrella = () => new Response('x', { headers: { 'Access-Control-Allow-Origin': '*' } });
  const ok = aplicarCors(req(WEB), conEstrella(), PERMITIDOS);
  assert.equal(ok.headers.get('Access-Control-Allow-Origin'), WEB);
  assert.equal(ok.headers.get('Vary'), 'Origin');

  const ajeno = aplicarCors(req('https://malo.example'), conEstrella(), PERMITIDOS);
  assert.equal(ajeno.headers.get('Access-Control-Allow-Origin'), null);
  assert.equal(ajeno.headers.get('Vary'), 'Origin');

  const sinOrigen = aplicarCors(req(), conEstrella(), PERMITIDOS);
  assert.equal(sinOrigen.headers.get('Access-Control-Allow-Origin'), null);
});

Deno.test('aplicarCors: conserva estado, cuerpo y demás encabezados; suma Origin a un Vary existente', async () => {
  const res = aplicarCors(
    req(WEB),
    new Response('{"a":1}', { status: 418, headers: { 'Content-Type': 'application/json', Vary: 'Accept' } }),
    PERMITIDOS,
  );
  assert.equal(res.status, 418);
  assert.equal(res.headers.get('Content-Type'), 'application/json');
  assert.equal(res.headers.get('Vary'), 'Accept, Origin');
  assert.equal(await res.text(), '{"a":1}');
});

Deno.test('conCors lee la lista de CORS_ALLOWED_ORIGINS; sin la variable ningún origen entra', async () => {
  const handler = conCors(() => new Response('ok', { headers: { 'Access-Control-Allow-Origin': '*' } }));
  const previo = Deno.env.get(ENV_ORIGENES);
  try {
    Deno.env.delete(ENV_ORIGENES);
    assert.equal((await handler(req(WEB))).headers.get('Access-Control-Allow-Origin'), null);

    Deno.env.set(ENV_ORIGENES, `${WEB}, http://localhost:8080`);
    assert.equal((await handler(req(WEB))).headers.get('Access-Control-Allow-Origin'), WEB);
    assert.equal((await handler(req('https://malo.example'))).headers.get('Access-Control-Allow-Origin'), null);
    // El preflight de un origen ajeno tampoco recibe el permiso.
    assert.equal((await handler(req('https://malo.example', 'OPTIONS'))).headers.get('Access-Control-Allow-Origin'), null);
  } finally {
    if (previo === undefined) Deno.env.delete(ENV_ORIGENES);
    else Deno.env.set(ENV_ORIGENES, previo);
  }
});
