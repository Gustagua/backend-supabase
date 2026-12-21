// Tests de sign-read: quién recibe un link y de qué objeto. Sin red ni Supabase.
import assert from 'node:assert/strict';
import { crearHandler, type FotoLeida, leerId, type LecturaFoto, type SignReadDeps } from './handler.ts';
import { AlmacenamientoNoDisponibleError } from './r2_lectura.ts';
import type { ObjetoFoto } from './resolver.ts';

const PILETERO = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';
const OTRO = '9c1d2e3f-4a5b-4c6d-8e7f-0a1b2c3d4e5f';
const VENCE = new Date('2026-12-20T12:05:00.000Z');

const v3: FotoLeida = {
  id: 7,
  url: 'https://cdn.gustagua.test/x.jpg',
  clave: `reportes/${PILETERO}/loc-1/f1.jpg`,
  estado_foto: 'vinculada',
  piletero_id: PILETERO,
};
const vieja: FotoLeida = {
  id: 8,
  url: `https://cdn.gustagua.test/${PILETERO}/9/1_a.jpg`,
  clave: null,
  estado_foto: 'vinculada',
  piletero_id: PILETERO,
};

interface Espias {
  firmadas: ObjetoFoto[];
  leidas: Array<{ authHeader: string; id: number }>;
  reportados: unknown[];
}

function armar(
  fotos: FotoLeida[],
  opts: { tokenValido?: boolean; lectura?: LecturaFoto; firmar?: SignReadDeps['firmar']; lanza?: Error } = {},
) {
  const espias: Espias = { firmadas: [], leidas: [], reportados: [] };
  const handler = crearHandler({
    getUser: (_h) => Promise.resolve(opts.tokenValido === false ? null : { id: 'uid-llamador' }),
    leerFoto: (authHeader, id) => {
      espias.leidas.push({ authHeader, id });
      if (opts.lanza) return Promise.reject(opts.lanza);
      if (opts.lectura) return Promise.resolve(opts.lectura);
      return Promise.resolve({ ok: true as const, foto: fotos.find((f) => f.id === id) ?? null });
    },
    origen: {
      r2PublicBase: 'https://cdn.gustagua.test',
      supabaseUrl: 'http://sb.test',
      storageBucket: 'reportes',
    },
    firmar: opts.firmar ?? ((objeto) => {
      espias.firmadas.push(objeto);
      return Promise.resolve({ url: `https://r2.test/firmado/${objeto.clave}`, venceEn: VENCE });
    }),
    reportar: (e) => {
      espias.reportados.push(e);
      return Promise.resolve();
    },
  });
  return { handler, espias };
}

const post = (body: unknown, headers: Record<string, string> = { Authorization: 'Bearer jwt' }) =>
  new Request('http://localhost/functions/v1/sign-read', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });

async function codigo(res: Response): Promise<string> {
  return ((await res.json()) as { codigo: string }).codigo;
}

Deno.test('una foto visible devuelve link y vencimiento, firmado sobre la clave del servidor', async () => {
  const { handler, espias } = armar([v3]);
  const res = await handler(post({ id: 7 }));
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('Cache-Control'), 'no-store');
  assert.deepEqual(await res.json(), {
    url: `https://r2.test/firmado/${v3.clave}`,
    expires_at: '2026-12-20T12:05:00.000Z',
  });
  assert.deepEqual(espias.firmadas, [{ origen: 'r2', clave: v3.clave }]);
});

Deno.test('la foto se lee con el JWT de quien llama, para que decida la RLS', async () => {
  const { handler, espias } = armar([v3]);
  await handler(post({ id: 7 }, { Authorization: 'Bearer mi-jwt' }));
  assert.deepEqual(espias.leidas, [{ authHeader: 'Bearer mi-jwt', id: 7 }]);
});

Deno.test('el id puede venir como texto de dígitos', async () => {
  const { handler } = armar([v3]);
  assert.equal((await handler(post({ id: '7' }))).status, 200);
});

Deno.test('una foto que la RLS no deja ver da 403 sin_acceso y no se firma nada', async () => {
  const { handler, espias } = armar([]); // la RLS devolvió 0 filas
  const res = await handler(post({ id: 7 }));
  assert.equal(res.status, 403);
  assert.equal(await codigo(res), 'sin_acceso');
  assert.equal(espias.firmadas.length, 0);
});

Deno.test('un privilegio rechazado (42501) también es 403', async () => {
  const { handler } = armar([], { lectura: { ok: false, denegado: true } });
  const res = await handler(post({ id: 7 }));
  assert.equal(res.status, 403);
});

Deno.test('«no existe» y «no es tuya» responden igual (no se pueden recorrer ids)', async () => {
  const a = await armar([]).handler(post({ id: 1 }));
  const b = await armar([], { lectura: { ok: true, foto: null } }).handler(post({ id: 99999 }));
  assert.equal(a.status, b.status);
  assert.deepEqual(await a.json(), await b.json());
});

Deno.test('sin sesión, con token inválido o con esquema raro: 401 sin leer nada', async () => {
  const { handler, espias } = armar([v3]);
  for (const headers of [{}, { Authorization: 'Basic abc' }, { Authorization: 'Bearer ' }] as Array<Record<string, string>>) {
    const res = await handler(post({ id: 7 }, headers));
    assert.equal(res.status, 401);
    assert.equal(await codigo(res), 'sin_sesion');
  }
  const invalido = armar([v3], { tokenValido: false });
  assert.equal((await invalido.handler(post({ id: 7 }))).status, 401);
  assert.equal(espias.leidas.length + invalido.espias.leidas.length, 0);
});

Deno.test('un id que no es entero positivo da 422; una URL que mande el cliente se ignora', async () => {
  const { handler, espias } = armar([v3]);
  for (const body of [{}, { id: 0 }, { id: -1 }, { id: 1.5 }, { id: 'abc' }, { id: '1e3' }, { id: [7] }, null, 'no es json']) {
    const res = await handler(post(body));
    assert.equal(res.status, 422, JSON.stringify(body));
    assert.equal(await codigo(res), 'valor_fuera_de_rango');
  }
  const res = await handler(post({ url: 'https://cdn.gustagua.test/otra.jpg' }));
  assert.equal(res.status, 422);
  assert.equal(espias.leidas.length, 0);
  assert.equal(leerId(2 ** 53), null);
});

Deno.test('GET y otros métodos dan 405; OPTIONS responde el preflight', async () => {
  const { handler } = armar([v3]);
  assert.equal((await handler(new Request('http://localhost/', { method: 'GET' }))).status, 405);
  assert.equal((await handler(new Request('http://localhost/', { method: 'OPTIONS' }))).status, 200);
});

Deno.test('una foto pendiente o descartada (sin objeto) da 404 no_encontrada', async () => {
  for (const estado of ['pendiente', 'descartada']) {
    const { handler, espias } = armar([{ ...v3, estado_foto: estado, url: null, clave: null }]);
    const res = await handler(post({ id: 7 }));
    assert.equal(res.status, 404);
    assert.equal(await codigo(res), 'no_encontrada');
    assert.equal(espias.firmadas.length, 0);
  }
});

Deno.test('una foto vieja se firma por la clave sacada de su URL', async () => {
  const { handler, espias } = armar([vieja]);
  const res = await handler(post({ id: 8 }));
  assert.equal(res.status, 200);
  assert.deepEqual(espias.firmadas, [{ origen: 'r2', clave: `${PILETERO}/9/1_a.jpg` }]);
});

Deno.test('una foto vieja del Storage propio se firma en el bucket de reportes', async () => {
  const foto = { ...vieja, url: `http://sb.test/storage/v1/object/public/reportes/${PILETERO}/9/1_a.jpg` };
  const { handler, espias } = armar([foto]);
  assert.equal((await handler(post({ id: 8 }))).status, 200);
  assert.deepEqual(espias.firmadas, [{ origen: 'storage', bucket: 'reportes', clave: `${PILETERO}/9/1_a.jpg` }]);
});

Deno.test('una URL vieja que apunta a la carpeta de otro usuario no se firma (403)', async () => {
  const ajena = { ...vieja, url: `https://cdn.gustagua.test/${OTRO}/5/1_a.jpg` };
  const { handler, espias } = armar([ajena]);
  const res = await handler(post({ id: 8 }));
  assert.equal(res.status, 403);
  assert.equal(await codigo(res), 'sin_acceso');
  assert.equal(espias.firmadas.length, 0);
});

Deno.test('una foto vieja en un bucket ajeno o en otro host da 422 origen_no_firmable', async () => {
  for (const url of [
    'http://sb.test/storage/v1/object/public/privado/x.pdf',
    'https://evil.test/a.jpg',
    'https://cdn.gustagua.test/../otro/a.jpg',
  ]) {
    const { handler, espias } = armar([{ ...vieja, url }]);
    const res = await handler(post({ id: 8 }));
    assert.equal(res.status, 422, url);
    assert.equal(await codigo(res), 'origen_no_firmable');
    assert.equal(espias.firmadas.length, 0);
  }
});

Deno.test('si el almacenamiento no responde: 503 reintentable, sin reporte a Sentry', async () => {
  const { handler, espias } = armar([v3], {
    firmar: () => Promise.reject(new AlmacenamientoNoDisponibleError('R2 configuration missing')),
  });
  const res = await handler(post({ id: 7 }));
  assert.equal(res.status, 503);
  const cuerpo = await res.json() as { codigo: string; reintentable: boolean };
  assert.equal(cuerpo.codigo, 'almacenamiento_no_disponible');
  assert.equal(cuerpo.reintentable, true);
  assert.equal(espias.reportados.length, 0);
});

Deno.test('un fallo inesperado da 500 error_interno, se reporta y no filtra el detalle', async () => {
  const { handler, espias } = armar([v3], { lanza: new Error('boom: secreto-interno') });
  const res = await handler(post({ id: 7 }));
  assert.equal(res.status, 500);
  const texto = JSON.stringify(await res.json());
  assert.match(texto, /error_interno/);
  assert.equal(texto.includes('secreto-interno'), false);
  assert.equal(espias.reportados.length, 1);
});

Deno.test('dos pedidos seguidos de fotos distintas no se pisan', async () => {
  const { handler } = armar([v3, vieja]);
  const [a, b] = await Promise.all([handler(post({ id: 7 })), handler(post({ id: 8 }))]);
  const [ua, ub] = [(await a.json()).url as string, (await b.json()).url as string];
  assert.ok(ua.endsWith('f1.jpg'));
  assert.ok(ub.endsWith('1_a.jpg'));
});

Deno.test('CORS: un origen ajeno no recibe Access-Control-Allow-Origin; el de la lista, sí (G-30)', async () => {
  const { handler } = armar([v3]);
  const previo = Deno.env.get('CORS_ALLOWED_ORIGINS');
  Deno.env.set('CORS_ALLOWED_ORIGINS', 'https://panel.example');
  try {
    const pedir = (origin: string, method = 'POST') =>
      new Request('http://localhost/', {
        method,
        headers: { Origin: origin, Authorization: 'Bearer jwt', 'Content-Type': 'application/json' },
        body: method === 'POST' ? JSON.stringify({ id: 7 }) : undefined,
      });
    assert.equal((await handler(pedir('https://panel.example'))).headers.get('Access-Control-Allow-Origin'), 'https://panel.example');
    const ajeno = await handler(pedir('https://malo.example'));
    assert.equal(ajeno.headers.get('Access-Control-Allow-Origin'), null);
    assert.equal((await handler(pedir('https://malo.example', 'OPTIONS'))).headers.get('Access-Control-Allow-Origin'), null);
    // Una respuesta de error tampoco lo lleva.
    const sinAuth = await handler(new Request('http://localhost/', { method: 'POST', headers: { Origin: 'https://malo.example' } }));
    assert.equal(sinAuth.status, 401);
    assert.equal(sinAuth.headers.get('Access-Control-Allow-Origin'), null);
  } finally {
    if (previo === undefined) Deno.env.delete('CORS_ALLOWED_ORIGINS');
    else Deno.env.set('CORS_ALLOWED_ORIGINS', previo);
  }
});
