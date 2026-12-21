import nodeAssert from 'node:assert/strict';
import {
  CONSULTA,
  ENDPOINT_GRAPHQL,
  TOPE_GRATIS,
  UMBRAL_TRANSFORMACIONES,
  delMes,
  ejecutar,
  evaluar,
  extraerMuestras,
  formatearInforme,
  mensajeAlerta,
  parsearUmbral,
} from './transformaciones.ts';

// Ayudas con la misma forma que @std/assert, sobre node:assert (el repo no baja paquetes de la red en los tests).
const assert = (cond: unknown, msg?: string) => nodeAssert.ok(cond, msg);
const assertEquals = (a: unknown, b: unknown) => nodeAssert.deepEqual(a, b);
const assertStringIncludes = (texto: string, parte: string) =>
  nodeAssert.ok(texto.includes(parte), `falta «${parte}» en:\n${texto}`);
const assertThrows = (fn: () => unknown, _tipo: unknown, parte?: string) => {
  nodeAssert.throws(fn, (e: unknown) => e instanceof Error && (!parte || e.message.includes(parte)));
};

const respuesta = (filas: unknown[]) => ({
  data: { viewer: { accounts: [{ imagesUniqueTransformationsAccumulatedSinceStartOfMonth: filas }] } },
});
const fila = (date: string, transformations: number | string) => ({ date, transformations });

const JSON_OK = (cuerpo: unknown) =>
  new Response(JSON.stringify(cuerpo), { status: 200, headers: { 'Content-Type': 'application/json' } });

const entorno = (v: Record<string, string>) => ({ get: (n: string) => v[n] });

const BASE = { CF_ACCOUNT_ID: 'cuenta1', CF_API_TOKEN: 'token-secreto-de-prueba' };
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

Deno.test('parsearUmbral: vacío es 4000 (80 % de 5000); un valor lo fija; separador de miles; inválido falla', () => {
  assertEquals(TOPE_GRATIS, 5000);
  assertEquals(UMBRAL_TRANSFORMACIONES, 4000);
  assertEquals(parsearUmbral(undefined), 4000);
  assertEquals(parsearUmbral('  '), 4000);
  assertEquals(parsearUmbral('3000'), 3000);
  assertEquals(parsearUmbral('4.500'), 4500);
  for (const malo of ['0', '-3', 'abc', '2.5', '4,5', 'NaN']) {
    assertThrows(() => parsearUmbral(malo), Error, 'CF_TRANSFORMACIONES_UMBRAL');
  }
});

Deno.test('extraerMuestras: acepta números como texto, ordena de más nueva a más vieja y descarta fechas inválidas', () => {
  const m = extraerMuestras(respuesta([fila('2026-12-19', 3800), fila('2026-12-21', '4100'), fila('xx', 1)]));
  assertEquals(m, [
    { fecha: '2026-12-21', transformaciones: 4100 },
    { fecha: '2026-12-19', transformaciones: 3800 },
  ]);
});

Deno.test('extraerMuestras: errores de GraphQL, cuenta ausente y forma inesperada', () => {
  assertThrows(() => extraerMuestras({ errors: [{ message: 'no autorizado' }] }), Error, 'no autorizado');
  assertThrows(() => extraerMuestras({ data: { viewer: { accounts: [] } } }), Error, 'CF_ACCOUNT_ID');
  assertThrows(() => extraerMuestras({ data: { viewer: { accounts: [{}] } } }), Error, 'imagesUniqueTransformationsAccumulatedSinceStartOfMonth');
  assertThrows(() => extraerMuestras(null), Error);
});

Deno.test('delMes: toma la última fecha del mes en curso; las del mes anterior no cuentan; sin datos es 0', () => {
  const ms = extraerMuestras(respuesta([fila('2026-11-30', 4900), fila('2026-12-02', 120), fila('2026-12-01', 80)]));
  assertEquals(delMes(ms, new Date('2026-12-03T10:00:00Z')), { fecha: '2026-12-02', transformaciones: 120 });
  assertEquals(delMes(ms, new Date('2026-12-31T23:59:00Z')).transformaciones, 120);
  // primer día del mes sin muestras del mes nuevo: 0, no los 4.900 de noviembre
  assertEquals(delMes([{ fecha: '2026-11-30', transformaciones: 4900 }], new Date('2026-12-01T01:00:00Z')), {
    fecha: '2026-12-01',
    transformaciones: 0,
  });
  assertEquals(delMes([], AHORA).transformaciones, 0);
});

Deno.test('evaluar: avisa desde el umbral inclusive; el porcentaje es sobre el tope gratis', () => {
  assertEquals(evaluar({ fecha: '2026-12-20', transformaciones: 3999 }, 4000).superado, false);
  assertEquals(evaluar({ fecha: '2026-12-20', transformaciones: 4000 }, 4000).superado, true);
  assertEquals(evaluar({ fecha: '2026-12-20', transformaciones: 4000 }, 4000).porcentajeDelTope, 80);
  assertEquals(evaluar({ fecha: '2026-12-20', transformaciones: 5200 }, 4000).porcentajeDelTope, 104);
});

Deno.test('mensajeAlerta e informe: dicen qué pasa y qué hacer', () => {
  const m = { fecha: '2026-12-20', transformaciones: 4210 };
  const t = mensajeAlerta(m, 4000);
  assertStringIncludes(t, '4.210 únicas este mes');
  assertStringIncludes(t, 'tope gratis 5.000');
  assertStringIncludes(t, 'quedan 790');
  assertStringIncludes(t, 'Qué hacer');
  const sobre = mensajeAlerta({ fecha: '2026-12-20', transformaciones: 5300 }, 4000);
  assertStringIncludes(sobre, 'quedan 0');
  const inf = formatearInforme(m, 4000, evaluar(m, 4000));
  assertStringIncludes(inf, 'transformaciones_unicas_del_mes: 4.210 de 5.000 gratis (84.2 %)');
  assertStringIncludes(inf, 'ALERTA');
  assertStringIncludes(formatearInforme({ fecha: '2026-12-20', transformaciones: 10 }, 4000, evaluar({ fecha: '2026-12-20', transformaciones: 10 }, 4000)), 'estado: ok');
});

Deno.test('ejecutar: bajo el umbral sale 0, imprime el informe y manda el pedido correcto a Cloudflare', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20', 1200), fila('2026-12-19', 1100)])));
  const salida: string[] = [];
  const cod = await ejecutar([], entorno(BASE), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 0);
  assertStringIncludes(salida.join('\n'), '1.200 de 5.000 gratis');
  assertStringIncludes(salida.join('\n'), 'estado: ok');
  assertEquals(llamadas.length, 1);
  assertEquals(llamadas[0].url, ENDPOINT_GRAPHQL);
  const init = llamadas[0].init!;
  assertEquals(init.method, 'POST');
  assertEquals((init.headers as Record<string, string>).Authorization, 'Bearer token-secreto-de-prueba');
  const cuerpo = JSON.parse(String(init.body));
  assertEquals(cuerpo.query, CONSULTA);
  assertEquals(cuerpo.variables, { accountTag: 'cuenta1', desde: '2026-12-14', hasta: '2026-12-21' });
});

Deno.test('ejecutar --solo-alerta: bajo el umbral no imprime nada', async () => {
  const { f } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20', 100)])));
  const salida: string[] = [];
  const cod = await ejecutar(['--solo-alerta'], entorno(BASE), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 0);
  assertEquals(salida, []);
});

Deno.test('ejecutar: al llegar al umbral sale 1, avisa a Sentry y no filtra secretos', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20', 4000)])));
  const salida: string[] = [];
  const cod = await ejecutar(['--solo-alerta'], entorno({ ...BASE, SENTRY_DSN: 'https://clavepublica@o1.ingest.sentry.io/123' }), {
    fetch: f,
    ahora: () => AHORA,
    salida: (t) => salida.push(t),
  });
  assertEquals(cod, 1);
  const texto = salida.join('\n');
  assertStringIncludes(texto, 'ALERTA');
  assertStringIncludes(texto, 'alerta enviada a Sentry');
  assertEquals(llamadas.length, 2);
  const sentry = llamadas[1];
  assert(sentry.url.includes('sentry.io'));
  assertStringIncludes(String(sentry.init?.body), 'cf-transformaciones');
  for (const l of llamadas) assert(!String(l.init?.body).includes('token-secreto-de-prueba'), 'el token no va al cuerpo');
  assert(!texto.includes('token-secreto-de-prueba'));
});

Deno.test('ejecutar: umbral propio por variable, y alcanzado sin DSN sigue siendo alerta (código 1)', async () => {
  const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([fila('2026-12-20', 900)])));
  const salida: string[] = [];
  const cod = await ejecutar([], entorno({ ...BASE, CF_TRANSFORMACIONES_UMBRAL: '800' }), {
    fetch: f,
    ahora: () => AHORA,
    salida: (t) => salida.push(t),
  });
  assertEquals(cod, 1);
  assertEquals(llamadas.length, 1);
  assertStringIncludes(salida.join('\n'), 'alerta no enviada a Sentry');
});

Deno.test('ejecutar: mes sin datos es 0 transformaciones (sale 0)', async () => {
  const { f } = fetchFalso(() => JSON_OK(respuesta([])));
  const salida: string[] = [];
  const cod = await ejecutar([], entorno(BASE), { fetch: f, ahora: () => AHORA, salida: (t) => salida.push(t) });
  assertEquals(cod, 0);
  assertStringIncludes(salida.join('\n'), '0 de 5.000 gratis');
});

Deno.test('ejecutar: configuración faltante o inválida sale 2 sin llamar a nadie', async () => {
  const casos: [string[], Record<string, string>, string][] = [
    [[], {}, 'CF_ACCOUNT_ID'],
    [[], { CF_ACCOUNT_ID: 'c' }, 'CF_API_TOKEN'],
    [[], { ...BASE, CF_TRANSFORMACIONES_UMBRAL: 'mucho' }, 'CF_TRANSFORMACIONES_UMBRAL'],
    [['--otra'], BASE, 'Argumento desconocido'],
  ];
  for (const [args, env, parte] of casos) {
    const { f, llamadas } = fetchFalso(() => JSON_OK(respuesta([])));
    const errores: string[] = [];
    const cod = await ejecutar(args, entorno(env), { fetch: f, ahora: () => AHORA, error: (t) => errores.push(t) });
    assertEquals(cod, 2);
    assertStringIncludes(errores.join('\n'), parte);
    assertEquals(llamadas.length, 0);
  }
});

Deno.test('ejecutar: HTTP 403, errores de GraphQL y red caída salen 2 sin filtrar el token', async () => {
  const fallos: [() => Response | Promise<Response>, string][] = [
    [() => new Response('no', { status: 403 }), 'Account Analytics: Read'],
    [() => JSON_OK({ errors: [{ message: 'unknown field' }] }), 'unknown field'],
    [() => { throw new Error('sin red'); }, 'sin red'],
  ];
  for (const [cf, parte] of fallos) {
    const f = ((url: string | URL | Request) => {
      if (String(url) === ENDPOINT_GRAPHQL) {
        try { return Promise.resolve(cf()); } catch (e) { return Promise.reject(e); }
      }
      return Promise.resolve(new Response('{}', { status: 200 }));
    }) as typeof fetch;
    const errores: string[] = [];
    const cod = await ejecutar([], entorno(BASE), { fetch: f, ahora: () => AHORA, error: (t) => errores.push(t) });
    assertEquals(cod, 2);
    assertStringIncludes(errores.join('\n'), parte);
    assert(!errores.join('\n').includes('token-secreto-de-prueba'));
  }
});
