import nodeAssert from 'node:assert/strict';
import {
  CONSULTA,
  ENDPOINT_GRAPHQL,
  ejecutar,
  evaluar,
  extraerMuestras,
  formatearInforme,
  mensajeAlerta,
  parsearDias,
  parsearUmbral,
  resumir,
  UMBRAL_GB_PROVISORIO,
} from './crecimiento.ts';

const GB = 1_000_000_000;

// Ayudas con la misma forma que @std/assert, sobre node:assert (el repo no baja paquetes de la red en los tests).
const assert = (cond: unknown, msg?: string) => nodeAssert.ok(cond, msg);
const assertEquals = (a: unknown, b: unknown) => nodeAssert.deepEqual(a, b);
const assertStringIncludes = (texto: string, parte: string) =>
  nodeAssert.ok(texto.includes(parte), `falta «${parte}» en:\n${texto}`);
const assertThrows = (fn: () => unknown, _tipo: unknown, parte?: string) => {
  nodeAssert.throws(fn, (e: unknown) => e instanceof Error && (!parte || e.message.includes(parte)));
};

function fila(datetime: string, objetos: number, datos: number, meta = 0) {
  return { max: { objectCount: objetos, payloadSize: datos, metadataSize: meta }, dimensions: { datetime } };
}

function respuesta(filas: unknown[]) {
  return { data: { viewer: { accounts: [{ r2StorageAdaptiveGroups: filas }] } } };
}

const JSON_OK = (cuerpo: unknown) =>
  new Response(JSON.stringify(cuerpo), { status: 200, headers: { 'Content-Type': 'application/json' } });

const entorno = (v: Record<string, string>) => ({ get: (n: string) => v[n] });

const BASE = { CF_ACCOUNT_ID: 'cuenta1', CF_API_TOKEN: 'token-secreto-de-prueba', R2_BUCKET: 'fotos' };
const AHORA = new Date('2026-12-21T12:00:00Z');

/** Un fetch falso: Cloudflare responde `cf`, Sentry responde 200 y se anota lo que le llega. */
function fetchFalso(cf: () => Response) {
  const llamadas: { url: string; init?: RequestInit }[] = [];
  const f = ((url: string | URL | Request, init?: RequestInit) => {
    const u = String(url);
    llamadas.push({ url: u, init });
    return Promise.resolve(u === ENDPOINT_GRAPHQL ? cf() : new Response('{}', { status: 200 }));
  }) as typeof fetch;
  return { f, llamadas };
}

Deno.test('parsearUmbral: vacío es el provisorio; un valor lo fija; coma decimal; inválido falla', () => {
  assertEquals(parsearUmbral(undefined), { gb: UMBRAL_GB_PROVISORIO, provisorio: true });
  assertEquals(parsearUmbral('  '), { gb: UMBRAL_GB_PROVISORIO, provisorio: true });
  assertEquals(parsearUmbral('25'), { gb: 25, provisorio: false });
  assertEquals(parsearUmbral('7,5'), { gb: 7.5, provisorio: false });
  for (const malo of ['0', '-3', 'abc', 'NaN', 'Infinity']) {
    assertThrows(() => parsearUmbral(malo), Error, 'R2_UMBRAL_GB');
  }
});

Deno.test('parsearDias: default 30, rango 1 a 31', () => {
  assertEquals(parsearDias(undefined), 30);
  assertEquals(parsearDias('31'), 31);
  assertEquals(parsearDias('1'), 1);
  for (const malo of ['0', '32', '2.5', 'x']) assertThrows(() => parsearDias(malo), Error, 'R2_DIAS_INFORME');
});

Deno.test('extraerMuestras: suma datos y metadatos, acepta números como texto y ordena de más nueva a más vieja', () => {
  const m = extraerMuestras(
    respuesta([
      fila('2026-12-01T00:00:00Z', 10, 1 * GB, 0.1 * GB),
      { max: { objectCount: '30', payloadSize: String(3 * GB), metadataSize: '0' }, dimensions: { datetime: '2026-12-20T00:00:00Z' } },
    ])
  );
  assertEquals(m.map((x) => x.fecha), ['2026-12-20T00:00:00Z', '2026-12-01T00:00:00Z']);
  assertEquals(m[0].objetos, 30);
  assertEquals(m[0].bytes, 3 * GB);
  assertEquals(m[1].bytes, 1.1 * GB);
  assertEquals(m[1].bytesMetadatos, 0.1 * GB);
});

Deno.test('extraerMuestras: errores de GraphQL, cuenta ausente y forma inesperada', () => {
  assertThrows(() => extraerMuestras({ errors: [{ message: 'no autorizado' }] }), Error, 'no autorizado');
  assertThrows(() => extraerMuestras({ data: { viewer: { accounts: [] } } }), Error, 'CF_ACCOUNT_ID');
  assertThrows(() => extraerMuestras({ data: { viewer: { accounts: [{}] } } }), Error, 'r2StorageAdaptiveGroups');
  assertThrows(() => extraerMuestras(null), Error);
  // una fila sin fecha válida se descarta
  assertEquals(extraerMuestras(respuesta([fila('no-es-fecha', 1, 1)])), []);
});

Deno.test('resumir: sin datos falla con una pista; con una sola muestra los días son 0', () => {
  assertThrows(() => resumir([]), Error, 'R2_BUCKET');
  const r = resumir(extraerMuestras(respuesta([fila('2026-12-20T00:00:00Z', 5, GB)])));
  assertEquals(r.dias, 0);
  assertEquals(r.actual, r.inicial);
});

Deno.test('evaluar: el umbral se supera solo con más GB que el umbral', () => {
  const r = resumir(extraerMuestras(respuesta([fila('2026-12-20T00:00:00Z', 5, 8 * GB)])));
  assertEquals(evaluar(r, { gb: 8, provisorio: false }).superado, false);
  assertEquals(evaluar(r, { gb: 7.99, provisorio: false }).superado, true);
  assertEquals(evaluar(r, { gb: 16, provisorio: false }).porcentaje, 50);
});

Deno.test('formatearInforme: GB y objetos de hoy y de hace N días, crecimiento y estado', () => {
  const r = resumir(
    extraerMuestras(respuesta([fila('2026-12-20T00:00:00Z', 5200, 5 * GB, 0.2 * GB), fila('2026-11-20T00:00:00Z', 4000, 4 * GB)]))
  );
  const umbral = { gb: 10, provisorio: false };
  const t = formatearInforme('fotos', r, umbral, evaluar(r, umbral));
  assertStringIncludes(t, 'bucket fotos');
  assertStringIncludes(t, 'almacenamiento_actual: 5.20 GB');
  assertStringIncludes(t, 'objetos_actual: 5.200');
  assertStringIncludes(t, 'hace_30_dias (2026-11-20T00:00:00Z): 4.00 GB, 4.000 objetos');
  assertStringIncludes(t, 'crecimiento: +1.20 GB (+30.00 %), +1.200 objetos en 30 días');
  assertStringIncludes(t, 'umbral: 10.00 GB — usado 52.00 %');
  assertStringIncludes(t, 'estado: ok');
  assert(!t.includes('PROVISORIO'));
  const tp = formatearInforme('fotos', r, { gb: 8, provisorio: true }, evaluar(r, { gb: 8, provisorio: true }));
  assertStringIncludes(tp, 'PROVISORIO');
});

Deno.test('mensajeAlerta: dice qué pasa y qué hacer', () => {
  const r = resumir(extraerMuestras(respuesta([fila('2026-12-20T00:00:00Z', 5, 9 * GB)])));
  const t = mensajeAlerta('fotos', r, { gb: 8, provisorio: true });
  assertStringIncludes(t, 'supera el umbral de 8.00 GB');
  assertStringIncludes(t, 'valor provisorio');
  assertStringIncludes(t, 'Qué hacer');
});

Deno.test('ejecutar: por debajo del umbral sale 0, imprime el informe y manda el pedido correcto a Cloudflare', async () => {
  const { f, llamadas } = fetchFalso(() =>
    JSON_OK(respuesta([fila('2026-12-20T00:00:00Z', 100, 2 * GB), fila('2026-11-21T00:00:00Z', 80, 1.5 * GB)]))
  );
  const salida: string[] = [];
  const cod = await ejecutar([], entorno({ ...BASE, R2_UMBRAL_GB: '10' }), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 0);
  assertStringIncludes(salida.join('\n'), 'estado: ok');
  assertEquals(llamadas.length, 1);
  assertEquals(llamadas[0].url, ENDPOINT_GRAPHQL);
  const init = llamadas[0].init!;
  assertEquals(init.method, 'POST');
  assertEquals((init.headers as Record<string, string>).Authorization, 'Bearer token-secreto-de-prueba');
  const cuerpo = JSON.parse(String(init.body));
  assertEquals(cuerpo.query, CONSULTA);
  assertEquals(cuerpo.variables, {
    accountTag: 'cuenta1',
    startDate: '2026-11-21T12:00:00.000Z',
    endDate: '2026-12-21T12:00:00.000Z',
    bucketName: 'fotos',
  });
});

Deno.test('ejecutar --solo-alerta: sin superar el umbral no imprime nada', async () => {
  const { f } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20T00:00:00Z', 100, 2 * GB)])));
  const salida: string[] = [];
  const cod = await ejecutar(['--solo-alerta'], entorno(BASE), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 0);
  assertEquals(salida, []);
});

Deno.test('ejecutar: al superar el umbral (provisorio) sale 1, avisa a Sentry y no filtra secretos', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20T00:00:00Z', 9000, 9 * GB), fila('2026-11-21T00:00:00Z', 8000, 7 * GB)])));
  const salida: string[] = [];
  const cod = await ejecutar(
    ['--solo-alerta'],
    entorno({ ...BASE, SENTRY_DSN: 'https://clave-publica@sentry.example.com/42', SENTRY_ENVIRONMENT: 'production' }),
    { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) }
  );
  assertEquals(cod, 1);
  const texto = salida.join('\n');
  assertStringIncludes(texto, 'ALERTA');
  assertStringIncludes(texto, 'PROVISORIO');
  assertStringIncludes(texto, 'alerta enviada a Sentry');
  const sentry = llamadas.find((l) => l.url.startsWith('https://sentry.example.com/api/42/envelope/'));
  assert(sentry, 'tiene que llamar a Sentry');
  const envelope = String(sentry!.init!.body);
  assertStringIncludes(envelope, 'r2-crecimiento');
  assertStringIncludes(envelope, 'supera el umbral');
  for (const secreto of ['token-secreto-de-prueba', 'cuenta1']) {
    assert(!envelope.includes(secreto), `el envelope de Sentry no puede llevar «${secreto}»`);
    assert(!texto.includes(secreto), `la salida no puede llevar «${secreto}»`);
  }
});

Deno.test('ejecutar: umbral superado sin DSN sigue siendo alerta (código 1)', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20T00:00:00Z', 9000, 9 * GB)])));
  const salida: string[] = [];
  const cod = await ejecutar([], entorno({ ...BASE, R2_UMBRAL_GB: '5' }), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 1);
  assertEquals(llamadas.length, 1);
  assertStringIncludes(salida.join('\n'), 'alerta no enviada a Sentry');
  assert(!salida.join('\n').includes('PROVISORIO'));
});

Deno.test('ejecutar: configuración faltante o inválida sale 2 sin llamar a nadie', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([])));
  const errores: string[] = [];
  const caso = async (args: string[], v: Record<string, string>) => {
    errores.length = 0;
    const cod = await ejecutar(args, entorno(v), { fetch: f, ahora: () => AHORA, salida: () => {}, error: (t) => errores.push(t) });
    return { cod, error: errores.join('\n') };
  };
  let r = await caso([], {});
  assertEquals(r.cod, 2);
  assertStringIncludes(r.error, 'CF_ACCOUNT_ID, CF_API_TOKEN, R2_BUCKET');
  r = await caso([], { ...BASE, R2_UMBRAL_GB: 'mucho' });
  assertEquals(r.cod, 2);
  r = await caso([], { ...BASE, R2_DIAS_INFORME: '90' });
  assertEquals(r.cod, 2);
  r = await caso(['--otra'], BASE);
  assertEquals(r.cod, 2);
  assertEquals(llamadas.length, 0);
});

Deno.test('ejecutar: HTTP 403, sin datos y red caída salen 2', async () => {
  const errores: string[] = [];
  const correr = async (cf: () => Response | Promise<Response>) => {
    errores.length = 0;
    const f = (() => Promise.resolve().then(cf)) as typeof fetch;
    return await ejecutar([], entorno(BASE), { fetch: f, ahora: () => AHORA, salida: () => {}, error: (t) => errores.push(t) });
  };
  assertEquals(await correr(() => new Response('prohibido', { status: 403 })), 2);
  assertStringIncludes(errores.join(), 'HTTP 403');
  assertStringIncludes(errores.join(), 'Account Analytics');
  assertEquals(await correr(() => JSON_OK(respuesta([]))), 2);
  assertStringIncludes(errores.join(), 'no devolvió datos');
  assertEquals(await correr(() => new Response('<html>', { status: 200 })), 2);
  assertStringIncludes(errores.join(), 'no es JSON');
  assertEquals(
    await correr(() => {
      throw new Error('fallo de red');
    }),
    2
  );
  assertStringIncludes(errores.join(), 'No se pudo llamar a Cloudflare');
});
