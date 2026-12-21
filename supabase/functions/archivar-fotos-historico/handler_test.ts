// Tests de la capa HTTP del archivado: quién puede llamarla, el valor por defecto (dry_run) y las respuestas.
import assert from 'node:assert/strict';
import { requireServerCaller } from '../_shared/auth.ts';
import { crearHandler } from './handler.ts';
import { OPCIONES_POR_DEFECTO } from './archivador.ts';
import { leerLimites } from './config.ts';
import { clavePapelera } from './r2_archivo.ts';
import { fila, ORIGEN, R2Falso, RepoFalso } from './testing.ts';

const SERVICE = 'service-role-de-prueba';
const limites = leerLimites({ get: () => undefined });

function armar(opts: { r2?: R2Falso | null; plan?: boolean; limites?: typeof limites } = {}) {
  const repo = new RepoFalso([
    { id: 1, clave: 'reportes/u/1.jpg', bytes: 100 },
    { id: 2, clave: 'reportes/u/2.jpg', bytes: 200 },
  ]);
  if (opts.plan !== false) {
    repo.plan = [fila({ imagen_id: 1, accion: 'conservar' }), fila({ imagen_id: 2, accion: 'archivar' })];
  }
  const r2 = opts.r2 === undefined ? new R2Falso({ 'reportes/u/1.jpg': 100, 'reportes/u/2.jpg': 200 }) : opts.r2;
  const reportados: string[] = [];
  const handler = crearHandler({
    autorizar: (req) => requireServerCaller(req, { serviceRoleKey: SERVICE, cronSecret: 'secreto-de-cron' }),
    repo,
    r2,
    origen: ORIGEN,
    limites: opts.limites ?? limites,
    reportarError: (e) => {
      reportados.push(`error:${e instanceof Error ? e.message : e}`);
      return Promise.resolve();
    },
    reportarMensaje: (m) => {
      reportados.push(m);
      return Promise.resolve();
    },
  });
  return { handler, repo, r2, reportados };
}

const pedir = (cuerpo?: unknown, headers: Record<string, string> = { Authorization: `Bearer ${SERVICE}` }, method = 'POST') =>
  new Request('http://f.test/archivar-fotos-historico', {
    method,
    headers: { 'Content-Type': 'application/json', ...headers },
    body: cuerpo === undefined || method === 'GET' ? undefined : typeof cuerpo === 'string' ? cuerpo : JSON.stringify(cuerpo),
  });

Deno.test('solo el servidor: sin credenciales 401; con otro JWT 403; con la service role o el secreto de cron entra', async () => {
  const { handler } = armar();
  assert.equal((await handler(pedir({}, {}))).status, 401);
  assert.equal((await handler(pedir({}, { Authorization: 'Bearer un-jwt-de-usuario' }))).status, 403);
  assert.equal((await handler(pedir({}, { 'x-cron-secret': 'otro' }))).status, 403);
  assert.equal((await handler(pedir({}, { 'x-cron-secret': 'secreto-de-cron' }))).status, 200);
  assert.equal((await handler(pedir({}))).status, 200);
});

Deno.test('solo POST', async () => {
  const { handler } = armar();
  assert.equal((await handler(pedir(undefined, undefined, 'GET'))).status, 405);
});

Deno.test('sin cuerpo o con {}: es dry_run y no toca R2 ni la base', async () => {
  for (const cuerpo of [undefined, {}]) {
    const { handler, repo, r2 } = armar();
    const res = await handler(pedir(cuerpo));
    assert.equal(res.status, 200);
    const j = await res.json();
    assert.equal(j.success, true);
    assert.equal(j.modo, 'dry_run');
    assert.equal(j.plan.a_archivar, 1);
    assert.equal(j.bytes, 200);
    assert.deepEqual(r2!.llamadas, []);
    assert.equal(repo.log.length, 0);
    assert.equal(res.headers.get('Cache-Control'), 'no-store');
  }
});

Deno.test('solo un false explícito archiva; cualquier otro valor es un 400', async () => {
  const { handler, r2 } = armar();
  for (const dry of ['false', 0, null, 'no']) {
    const res = await handler(pedir({ dry_run: dry }));
    assert.equal(res.status, 400, `dry_run=${JSON.stringify(dry)}`);
    assert.match((await res.json()).error, /dry_run/);
  }
  assert.deepEqual(r2!.llamadas, []);
  assert.equal((await handler(pedir('no es json'))).status, 400);
  assert.equal((await handler(pedir({ limite: 0 }))).status, 400);
  assert.equal((await handler(pedir({ limite: 1001 }))).status, 400);
  assert.equal((await handler(pedir({ limite: 1.5 }))).status, 400);
});

Deno.test('dry_run:false archiva de verdad', async () => {
  const { handler, repo, r2 } = armar();
  const res = await handler(pedir({ dry_run: false }));
  assert.equal(res.status, 200);
  const j = await res.json();
  assert.equal(j.modo, 'ejecucion');
  assert.equal(j.archivadas, 1);
  assert.equal(r2!.objetos.has('reportes/u/2.jpg'), false);
  assert.equal(r2!.objetos.get(clavePapelera('reportes/u/2.jpg')), 200);
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'archivada');
});

Deno.test('dry_run:false sin el token de R2 del archivado: 503 y no hace nada', async () => {
  const { handler, repo } = armar({ r2: null });
  const res = await handler(pedir({ dry_run: false }));
  assert.equal(res.status, 503);
  assert.match((await res.json()).error, /R2_ARCHIVO_ACCESS_KEY_ID/);
  assert.equal(repo.log.length, 0);
  // Y el dry_run sigue andando sin token.
  assert.equal((await handler(pedir({}))).status, 200);
});

Deno.test('el límite del cuerpo baja el tope pero no lo sube por encima del de la función', async () => {
  const lim = { ...OPCIONES_POR_DEFECTO, tope: 1, maxFilasPlan: 1000, maxReanudar: 5, presupuestoMs: 90_000, maxErroresSeguidos: 3 };
  const r2 = new R2Falso({ 'reportes/u/1.jpg': 1, 'reportes/u/2.jpg': 2, 'reportes/u/3.jpg': 3 });
  const repo = new RepoFalso([
    { id: 1, clave: 'reportes/u/1.jpg' },
    { id: 2, clave: 'reportes/u/2.jpg' },
    { id: 3, clave: 'reportes/u/3.jpg' },
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'conservar' }),
    fila({ imagen_id: 2, accion: 'archivar' }),
    fila({ imagen_id: 3, accion: 'archivar' }),
  ];
  const handler = crearHandler({
    autorizar: () => null,
    repo,
    r2,
    origen: ORIGEN,
    limites: lim,
  });
  const j = await (await handler(pedir({ dry_run: false, limite: 500 }))).json();
  assert.equal(j.archivadas, 1, 'el tope de la función (1) gana');
  assert.equal(j.detenida, 'tope');
});

Deno.test('con errores de R2 responde 207, success false y avisa a Sentry', async () => {
  const r2 = new R2Falso({ 'reportes/u/1.jpg': 100, 'reportes/u/2.jpg': 200 });
  r2.fallaEn = { operacion: 'delete' };
  const { handler, reportados } = armar({ r2 });
  const res = await handler(pedir({ dry_run: false }));
  assert.equal(res.status, 207);
  const j = await res.json();
  assert.equal(j.success, false);
  assert.equal(j.errores, 1);
  assert.equal(reportados.length, 1);
  assert.match(reportados[0], /1 error/);
});

Deno.test('un fallo inesperado es 500, se reporta y no filtra el mensaje', async () => {
  const { handler, repo, reportados } = armar();
  repo.leerPlan = () => Promise.reject(new Error('postgres: password=secreto'));
  const res = await handler(pedir({}));
  assert.equal(res.status, 500);
  const texto = await res.text();
  assert.doesNotMatch(texto, /secreto/);
  assert.deepEqual(reportados, ['error:postgres: password=secreto']);
});

Deno.test('una semana omitida por conservada ausente se avisa a Sentry una sola vez entre corridas', async () => {
  const r2 = new R2Falso({ 'reportes/u/2.jpg': 200 }); // falta la conservada (1)
  const { handler, reportados } = armar({ r2 });
  const j1 = await (await handler(pedir({ dry_run: false }))).json();
  assert.equal(j1.omitidas, 1);
  assert.equal(j1.errores, 0);
  assert.equal(reportados.length, 1);
  assert.match(reportados[0], /se salta la semana 2026-06-01 .*conservada_ausente_en_r2/);
  await handler(pedir({ dry_run: false }));
  assert.equal(reportados.length, 1, 'la segunda corrida no vuelve a avisar');
  assert.equal(r2.objetos.get('reportes/u/2.jpg'), 200, 'no se borró nada');
});
