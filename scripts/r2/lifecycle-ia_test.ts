import nodeAssert from 'node:assert/strict';
import {
  activarRegla,
  ARCHIVO_DEFAULT,
  type Deps,
  diasIa,
  ejecutar,
  ID_IA,
  medirGb,
  validarConfig,
} from './lifecycle-ia.ts';

// deno-lint-ignore no-explicit-any
type Json = any;

const assert = (cond: unknown, msg?: string) => nodeAssert.ok(cond, msg);
const assertEquals = (a: unknown, b: unknown, msg?: string) => nodeAssert.deepEqual(a, b, msg);

/** El JSON versionado tal cual está en el repo. */
const real = (): Json => JSON.parse(Deno.readTextFileSync(ARCHIVO_DEFAULT));
const iaDe = (cfg: Json): Json => cfg.rules.find((r: Json) => r.id === ID_IA);
const conErrores = (cfg: Json, parte: string) => {
  const e = validarConfig(cfg);
  assert(e.some((m) => m.includes(parte)), `esperaba un error con «${parte}»; hubo: ${JSON.stringify(e)}`);
};

Deno.test('el JSON versionado cumple el esquema, trae la IA desactivada a 120 días y las reglas que set no puede pisar', () => {
  const cfg = real();
  assertEquals(validarConfig(cfg), []);
  assertEquals(cfg.rules.map((r: Json) => r.id), ['default-abort-multipart', 'papelera-historico', ID_IA]);
  assertEquals(iaDe(cfg).enabled, false);
  assertEquals(diasIa(cfg), 120);
  assertEquals(iaDe(cfg).storageClassTransitions, [{ condition: { type: 'Age', maxAge: 10368000 }, storageClass: 'InfrequentAccess' }]);
  assertEquals(iaDe(cfg).conditions.prefix, '');
  assertEquals(cfg.rules[1].conditions.prefix, '_papelera/');
  assertEquals(cfg.rules[1].deleteObjectsTransition.condition.maxAge, 7 * 86400);
});

Deno.test('validarConfig rechaza lo que la API o este issue no admiten', () => {
  conErrores({}, 'rules');
  conErrores({ rules: [] }, 'rules');
  let c = real();
  c.rules = c.rules.filter((r: Json) => r.id !== 'papelera-historico');
  conErrores(c, 'papelera-historico');
  c = real();
  c.rules = c.rules.filter((r: Json) => r.id !== 'default-abort-multipart');
  conErrores(c, 'multipart');
  c = real();
  c.rules = c.rules.filter((r: Json) => r.id !== ID_IA);
  conErrores(c, `falta la regla ${ID_IA}`);
  c = real();
  iaDe(c).enabled = true;
  conErrores(c, 'desactivada');
  c = real();
  iaDe(c).storageClassTransitions[0].condition.maxAge = 90 * 86400;
  conErrores(c, 'al menos 120 días');
  c = real();
  iaDe(c).storageClassTransitions[0].storageClass = 'STANDARD_IA';
  conErrores(c, 'InfrequentAccess');
  c = real();
  iaDe(c).storageClassTransitions[0].condition.maxAge = '120d';
  conErrores(c, 'condition');
  c = real();
  iaDe(c).storageClassTransitions[0].condition = { type: 'Age', maxAge: 1.5 };
  conErrores(c, 'condition');
  c = real();
  c.rules.push(structuredClone(c.rules[0]));
  conErrores(c, 'repetido');
  c = real();
  c.rules[0].extra = 1;
  conErrores(c, 'fuera del esquema');
  c = real();
  c.rules[0].enabled = 'si';
  conErrores(c, 'enabled');
  c = real();
  delete c.rules[0].conditions;
  conErrores(c, 'conditions.prefix');
  c = real();
  iaDe(c).deleteObjectsTransition = { condition: { type: 'Age', maxAge: 10368000 } };
  conErrores(c, 'no puede borrar');
  c = real();
  iaDe(c).storageClassTransitions[0].condition = { type: 'Date', date: '2027-01-01T00:00:00Z' };
  conErrores(c, 'una sola transición por edad');
});

Deno.test('activarRegla activa solo la IA y no toca la original', () => {
  const cfg = real();
  const act = activarRegla(cfg);
  assertEquals(iaDe(act).enabled, true);
  assertEquals(iaDe(cfg).enabled, false);
  assertEquals(act.rules.filter((r: Json) => r.enabled).length, 3);
  assertEquals(validarConfig(act).some((m) => m.includes('desactivada')), true);
});

Deno.test('medirGb cuenta solo lo anterior al corte, sin la papelera ni las líneas rotas', () => {
  const csv = [
    'reportes/u/r1/a.jpg;30000000000;2026-01-10 10:00:00',
    'reportes/u/r2/b.jpg;2000000000;2026-12-15 10:00:00',
    '_papelera/reportes/u/r3/c.jpg;40000000000;2026-01-10 10:00:00',
    'u/r4/d.jpg;1000000000;2026-08-01 08:00:00\r',
    'linea rota',
    'x;abc;2026-01-01 00:00:00',
    '',
  ].join('\n');
  // hoy 21/12/2026 − 120 días = 2026-08-23: entran a.jpg y d.jpg
  assertEquals(medirGb(csv, 120, new Date('2026-12-21T12:00:00Z')), 31);
  // justo en el corte no entra (tiene que ser más viejo)
  assertEquals(medirGb('a;1000000000;2026-08-23 00:00:00', 120, new Date('2026-12-21T12:00:00Z')), 0);
  assertEquals(medirGb('', 120, new Date('2026-12-21T12:00:00Z')), 0);
});

// ---- ejecutar() con un wrangler falso que reemplaza toda la configuración, como el real
function entorno(vars: Record<string, string> = {}, inicial: Json = { rules: [{ id: 'regla-ajena', enabled: true, conditions: { prefix: 'temporal/' } }] }) {
  const estado = { cfg: inicial as Json, llamadas: [] as string[][], salida: [] as string[], errores: [] as string[], archivos: new Map<string, string>(), temps: 0, caido: false };
  const deps: Deps = {
    wrangler(args) {
      estado.llamadas.push(args);
      if (estado.caido) return Promise.resolve({ code: 1, out: 'no autenticado' });
      const sub = args[3];
      if (sub === 'list') return Promise.resolve({ code: 0, out: estado.cfg.rules.map((r: Json) => `name: ${r.id} enabled: ${r.enabled}`).join('\n') });
      if (sub === 'set') {
        estado.cfg = JSON.parse(estado.archivos.get(args[6])!);
        return Promise.resolve({ code: 0, out: '' });
      }
      if (sub === 'remove') {
        estado.cfg = { rules: estado.cfg.rules.filter((r: Json) => r.id !== args[6]) };
        return Promise.resolve({ code: 0, out: '' });
      }
      return Promise.resolve({ code: 9, out: `subcomando no esperado: ${sub}` });
    },
    leer(ruta) {
      if (estado.archivos.has(ruta)) return estado.archivos.get(ruta)!;
      if (ruta === ARCHIVO_DEFAULT) return Deno.readTextFileSync(ruta);
      throw new Error(`no existe ${ruta}`);
    },
    escribirTemp(texto) {
      const r = `/tmp/falso-${++estado.temps}.json`;
      estado.archivos.set(r, texto);
      return r;
    },
    borrar(ruta) {
      estado.archivos.delete(ruta);
    },
    ahora: () => new Date('2026-12-21T12:00:00Z'),
    log: (l) => estado.salida.push(l),
    err: (l) => estado.errores.push(l),
  };
  const all: Record<string, string> = { R2_BUCKET: 'fotos-prueba', ...vars };
  const env = { get: (n: string) => all[n] };
  return { estado, deps, env };
}
const todo = (e: { salida: string[]; errores: string[] }) => [...e.salida, ...e.errores].join('\n');
const invGrande = 'reportes/u/r1/a.jpg;30000000000;2026-01-10 10:00:00\n_papelera/x/c.jpg;40000000000;2026-01-10 10:00:00\n';
const invChico = 'reportes/u/r1/a.jpg;1000000000;2026-01-10 10:00:00\n';

Deno.test('ejecutar: por defecto solo informa y solo usa list', async () => {
  const { estado, deps, env } = entorno();
  assertEquals(await ejecutar([], env, deps), 0);
  assertEquals(estado.llamadas.map((l) => l[3]), ['list']);
  const t = todo(estado);
  for (
    const parte of ['esquema válido', 'más de 120 días (hoy en el archivo: desactivada)', 'REEMPLAZA todas las reglas', 'name: regla-ajena enabled: true', 'sin R2_INVENTARIO', 'MODO INFORME: no se cambió nada']
  ) assert(t.includes(parte), `falta «${parte}» en:\n${t}`);
  assertEquals(estado.cfg.rules.length, 1);
});

Deno.test('ejecutar: mide el histórico y compara con el umbral', async () => {
  let r = entorno({ R2_INVENTARIO: 'inv.csv' });
  r.estado.archivos.set('inv.csv', invGrande);
  await ejecutar([], r.env, r.deps);
  assert(todo(r.estado).includes('30.00 GB con más de 120 días'));
  assert(todo(r.estado).includes('supera el umbral: IA conviene'));
  r = entorno({ R2_INVENTARIO: 'inv.csv' });
  r.estado.archivos.set('inv.csv', invChico);
  await ejecutar([], r.env, r.deps);
  assert(todo(r.estado).includes('NO supera el umbral'));
  r = entorno({ R2_INVENTARIO: 'inv.csv', IA_UMBRAL_GB: '0' });
  r.estado.archivos.set('inv.csv', invChico);
  await ejecutar([], r.env, r.deps);
  assert(todo(r.estado).includes('supera el umbral: IA conviene'));
});

Deno.test('ejecutar --aplicar: pide confirmar, reemplaza la configuración por la del archivo y deja la IA desactivada', async () => {
  const sin = entorno();
  assertEquals(await ejecutar(['--aplicar'], sin.env, sin.deps), 3);
  assertEquals(sin.estado.cfg.rules.length, 1);
  assertEquals(sin.estado.llamadas.filter((l) => l[3] === 'set').length, 0);

  const { estado, deps, env } = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba' });
  assertEquals(await ejecutar(['--aplicar'], env, deps), 0);
  assertEquals(estado.cfg.rules.map((r: Json) => r.id), ['default-abort-multipart', 'papelera-historico', ID_IA]);
  assertEquals(iaDe(estado.cfg).enabled, false);
  assert(todo(estado).includes('registrada DESACTIVADA'));
  assertEquals(estado.archivos.size, 0, 'borra el archivo temporal');
  assertEquals(estado.llamadas.map((l) => l[3]), ['list', 'set', 'list']);
});

Deno.test('ejecutar --aplicar --activar: exige medir más del umbral y activa solo con eso', async () => {
  let r = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba' });
  assertEquals(await ejecutar(['--aplicar', '--activar'], r.env, r.deps), 3, 'sin inventario');
  r = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba', R2_INVENTARIO: 'inv.csv' });
  r.estado.archivos.set('inv.csv', invChico);
  assertEquals(await ejecutar(['--aplicar', '--activar'], r.env, r.deps), 3, 'menos del umbral');
  assertEquals(r.estado.llamadas.filter((l) => l[3] === 'set').length, 0);
  assertEquals(r.estado.cfg.rules.length, 1);

  r = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba', R2_INVENTARIO: 'inv.csv' });
  r.estado.archivos.set('inv.csv', invGrande);
  assertEquals(await ejecutar(['--aplicar', '--activar'], r.env, r.deps), 0);
  assertEquals(iaDe(r.estado.cfg).enabled, true);
  assertEquals(iaDe(r.estado.cfg).storageClassTransitions[0].storageClass, 'InfrequentAccess');
  assertEquals(iaDe(r.estado.cfg).storageClassTransitions[0].condition.maxAge, 10368000);
  assert(todo(r.estado).includes('ACTIVA'));
  assertEquals(iaDe(real()).enabled, false, 'el JSON versionado no se edita');
});

Deno.test('ejecutar --desactivar: pide confirmar y saca solo la regla IA', async () => {
  const { estado, deps, env } = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba' }, real());
  iaDe(estado.cfg).enabled = true;
  const sin = entorno({}, structuredClone(estado.cfg));
  assertEquals(await ejecutar(['--desactivar'], sin.env, sin.deps), 3);
  assertEquals(sin.estado.cfg.rules.length, 3);
  assertEquals(await ejecutar(['--desactivar'], env, deps), 0);
  assertEquals(estado.cfg.rules.map((r: Json) => r.id), ['default-abort-multipart', 'papelera-historico']);
  assertEquals(estado.llamadas.at(-1), ['r2', 'bucket', 'lifecycle', 'remove', 'fotos-prueba', '--id', ID_IA]);
});

Deno.test('ejecutar: errores de uso, archivo inválido y wrangler caído no cambian nada', async () => {
  let r = entorno();
  assertEquals(await ejecutar(['--nada'], r.env, r.deps), 2);
  assertEquals(await ejecutar(['--activar'], r.env, r.deps), 2);
  assertEquals(await ejecutar(['--aplicar', '--desactivar'], r.env, r.deps), 2);
  r = entorno({ R2_BUCKET: '' });
  assertEquals(await ejecutar([], r.env, r.deps), 2);
  r = entorno({ R2_BUCKET: 'Mal Nombre' });
  assertEquals(await ejecutar([], r.env, r.deps), 2);
  r = entorno({ IA_UMBRAL_GB: 'abc' });
  assertEquals(await ejecutar([], r.env, r.deps), 2);
  r = entorno({ IA_ARCHIVO: 'mala.json' });
  r.estado.archivos.set('mala.json', JSON.stringify({ rules: [{ id: 'x', enabled: true, conditions: { prefix: '' } }] }));
  assertEquals(await ejecutar(['--aplicar'], r.env, r.deps), 1);
  assertEquals(r.estado.llamadas.length, 0, 'no llega a tocar wrangler');
  r = entorno({ IA_ARCHIVO: 'roto.json' });
  r.estado.archivos.set('roto.json', '{no es json');
  assertEquals(await ejecutar([], r.env, r.deps), 1);
  r = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba' });
  r.estado.caido = true;
  assertEquals(await ejecutar(['--aplicar'], r.env, r.deps), 1);
  assertEquals(r.estado.llamadas.map((l) => l[3]), ['list']);
});

Deno.test('ejecutar --aplicar: si la regla no aparece al releer, falla', async () => {
  const r = entorno({ R2_CONFIRMO_APLICAR: 'fotos-prueba' });
  const base = r.deps.wrangler;
  let listas = 0;
  r.deps.wrangler = async (a) => {
    const res = await base(a);
    return a[3] === 'list' && ++listas === 2 ? { code: 0, out: 'name: otra' } : res;
  };
  assertEquals(await ejecutar(['--aplicar'], r.env, r.deps), 1);
});
