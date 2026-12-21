// Tests del caso de uso del archivado (backend-supabase#27): sin red ni Supabase, con R2 y base en memoria.
import assert from 'node:assert/strict';
import { agruparPlan, ejecutar, type FilaPlan, OPCIONES_POR_DEFECTO, type Opciones } from './archivador.ts';
import { clavePapelera } from './r2_archivo.ts';
import { fila, ORIGEN, R2Falso, RepoFalso } from './testing.ts';

const A = (n: number) => `reportes/u1/r${n}/f${n}.jpg`;

const real: Opciones = { ...OPCIONES_POR_DEFECTO, dryRun: false };
const seco: Opciones = { ...OPCIONES_POR_DEFECTO, dryRun: true };

/** Una semana abierta: la foto 1 se conserva y las 2 y 3 se archivan. */
function escenario() {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1000 },
    { id: 2, clave: A(2), bytes: 2000 },
    { id: 3, clave: A(3), bytes: 3000 },
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'conservar' }),
    fila({ imagen_id: 2, accion: 'archivar' }),
    fila({ imagen_id: 3, accion: 'archivar' }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1000, [A(2)]: 2000, [A(3)]: 3000, 'reportes/ajeno/otra.jpg': 7 });
  return { repo, r2, deps: { repo, r2, origen: ORIGEN } };
}

Deno.test('dry_run: cuenta el plan, no toca R2 ni escribe nada en la base', async () => {
  const { repo, deps } = escenario();
  const r = await ejecutar({ ...deps, r2: null }, seco);
  assert.equal(r.modo, 'dry_run');
  assert.deepEqual(r.plan, { filas: 2, truncado: false, semanas: 1, a_archivar: 2 });
  assert.equal(r.bytes, 5000);
  assert.equal(r.fotos_sin_bytes, 0);
  assert.equal(r.archivadas, 0);
  assert.equal(r.quedan, 2);
  assert.deepEqual(r.muestra?.map((m) => m.imagen_id), [2, 3]);
  assert.equal(repo.log.length, 0);
  assert.equal(repo.semanas.length, 0);
  assert.ok([...repo.fotos.values()].every((f) => f.estado_archivo === 'activa'));
});

Deno.test('dry_run: las fotos sin tamaño en la base se cuentan aparte', async () => {
  const { repo, deps } = escenario();
  repo.fotos.set(3, { ...repo.fotos.get(3)!, bytes_original: null, bytes_actual: null });
  const r = await ejecutar({ ...deps, r2: null }, seco);
  assert.equal(r.bytes, 2000);
  assert.equal(r.fotos_sin_bytes, 1);
});

Deno.test('ejecución: copia a la papelera, marca, borra el original y registra; la conservada y lo ajeno no se tocan', async () => {
  const { repo, r2, deps } = escenario();
  const r = await ejecutar(deps, real);
  assert.equal(r.modo, 'ejecucion');
  assert.equal(r.archivadas, 2);
  assert.equal(r.errores, 0);
  assert.equal(r.omitidas, 0);
  assert.equal(r.quedan, 0);
  assert.equal(r.detenida, null);
  assert.equal(r.bytes, 5000);
  // R2: los originales de las archivadas salen, sus copias quedan en la papelera con el mismo tamaño.
  assert.equal(r2.objetos.has(A(2)), false);
  assert.equal(r2.objetos.has(A(3)), false);
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000);
  assert.equal(r2.objetos.get(clavePapelera(A(3))), 3000);
  assert.equal(r2.objetos.get(A(1)), 1000, 'la conservada sigue');
  assert.equal(r2.objetos.get('reportes/ajeno/otra.jpg'), 7, 'un objeto fuera del plan no se toca');
  assert.deepEqual(r2.borrados().sort(), [A(2), A(3)].sort());
  assert.deepEqual(r2.violaciones, []);
  // Base: marcadas, semana cerrada con la conservada, registro ok.
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'archivada');
  assert.equal(repo.fotos.get(3)!.estado_archivo, 'archivada');
  assert.equal(repo.fotos.get(1)!.estado_archivo, 'activa');
  assert.deepEqual(repo.semanas, [{ piscina_id: 1, semana: '2026-06-01', imagen_id_conservada: 1, criterio: 'mas_reciente' }]);
  assert.deepEqual(repo.log.map((l) => [l.imagen_id, l.accion, l.resultado]), [[2, 'archivar', 'ok'], [3, 'archivar', 'ok']]);
  assert.equal(repo.log[0].detalle?.papelera, clavePapelera(A(2)));
});

Deno.test('una segunda corrida no cambia nada', async () => {
  const { repo, r2, deps } = escenario();
  await ejecutar(deps, real);
  const objetos = JSON.stringify([...r2.objetos.entries()].sort());
  const log = JSON.stringify(repo.log);
  const fotos = JSON.stringify([...repo.fotos.entries()]);
  const llamadas = r2.llamadas.length;
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.plan.a_archivar, 0);
  assert.equal(r.errores, 0);
  assert.equal(JSON.stringify([...r2.objetos.entries()].sort()), objetos);
  assert.equal(JSON.stringify(repo.log), log);
  assert.equal(JSON.stringify([...repo.fotos.entries()]), fotos);
  assert.equal(r2.llamadas.length, llamadas, 'ni siquiera toca R2');
});

Deno.test('ningún borrado sin foto conservada verificada: si falta en R2 se omite la semana entera y no se cierra', async () => {
  const { repo, r2, deps } = escenario();
  r2.objetos.delete(A(1));
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.omitidas, 2);
  assert.equal(r.quedan, 0, 'omitidas cuentan como resueltas: se vuelven a ver en la corrida siguiente, no en esta');
  assert.deepEqual(r2.borrados(), []);
  assert.equal(r2.objetos.get(A(2)), 2000);
  assert.equal(r2.objetos.get(A(3)), 3000);
  assert.equal([...r2.objetos.keys()].some((k) => k.startsWith('_papelera/')), false, 'ni copia a la papelera');
  assert.equal(repo.semanas.length, 0);
  assert.ok([...repo.fotos.values()].every((f) => f.estado_archivo === 'activa'));
  assert.deepEqual(repo.log.map((l) => [l.accion, l.resultado, l.detalle?.motivo]), [
    ['verificar_conservada', 'omitida', 'conservada_ausente_en_r2'],
  ]);
});

Deno.test('ningún borrado si la conservada no es un objeto de R2 (foto vieja del Storage propio)', async () => {
  const { repo, r2, deps } = escenario();
  repo.fotos.set(1, { ...repo.fotos.get(1)!, clave: null, url: 'http://sb.test/storage/v1/object/public/reportes/x/y.jpg' });
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.omitidas, 2);
  assert.deepEqual(r2.borrados(), []);
  assert.equal(repo.log[0].detalle?.motivo, 'conservada_no_es_de_r2');
});

Deno.test('no se borra si la copia de la papelera no coincide en tamaño', async () => {
  const { repo, r2, deps } = escenario();
  r2.copiaCorta = true;
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.ok(r.errores >= 1);
  assert.deepEqual(r2.borrados(), []);
  assert.equal(r2.objetos.get(A(2)), 2000);
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'activa', 'sin copia verificada no se marca');
  assert.deepEqual(r2.violaciones, []);
  assert.match(String(repo.log[0].detalle?.error), /no coincide/);
});

Deno.test('si el borrado del original falla, la foto queda marcada con el borrado pendiente y la corrida siguiente lo retoma', async () => {
  const { repo, r2, deps } = escenario();
  r2.fallaEn = { operacion: 'delete', clave: A(2) };
  const r1 = await ejecutar(deps, real);
  assert.equal(r1.archivadas, 1, 'la 3 sí se archivó');
  assert.equal(r1.errores, 1);
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'archivada');
  assert.equal(r2.objetos.get(A(2)), 2000, 'el original sigue');
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000, 'y su copia verificada también');
  assert.deepEqual(repo.log.filter((l) => l.resultado === 'borrado_pendiente').map((l) => l.imagen_id), [2]);

  r2.fallaEn = null;
  const r2da = await ejecutar(deps, real);
  assert.equal(r2da.reanudadas, 1);
  assert.equal(r2da.errores, 0);
  assert.equal(r2.objetos.has(A(2)), false);
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000);
  assert.deepEqual(repo.log.filter((l) => l.resultado === 'borrado_pendiente'), []);
  assert.equal(repo.log.find((l) => l.imagen_id === 2)!.resultado, 'ok');
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('retoma una foto cuya copia ya estaba en la papelera pero cuyo original ya no (el proceso cayó después del borrado)', async () => {
  const { repo, r2, deps } = escenario();
  r2.objetos.delete(A(2));
  r2.objetos.set(clavePapelera(A(2)), 2000);
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 2);
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'archivada');
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000);
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('una copia vieja de otro tamaño en la papelera se rehace antes de borrar', async () => {
  const { r2, deps } = escenario();
  r2.objetos.set(clavePapelera(A(2)), 5);
  await ejecutar(deps, real);
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000);
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('si ni el original ni la copia existen, la foto se omite y no se marca', async () => {
  const { repo, r2, deps } = escenario();
  r2.objetos.delete(A(2));
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 1);
  assert.equal(r.omitidas, 1);
  assert.equal(repo.fotos.get(2)!.estado_archivo, 'activa');
  assert.equal(repo.log.find((l) => l.imagen_id === 2)!.detalle?.motivo, 'objeto_ausente');
});

Deno.test('si la foto cambió de estado entre el plan y la marca, no se borra nada', async () => {
  const { repo, r2, deps } = escenario();
  repo.marcaPosible = false;
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.omitidas, 2);
  assert.deepEqual(r2.borrados(), []);
  assert.deepEqual(repo.log.map((l) => l.resultado), ['abandonada', 'abandonada']);
});

Deno.test('tope por ejecución: se detiene y dice cuántas quedan; la semana ya está cerrada y la próxima corrida sigue', async () => {
  const { repo, r2, deps } = escenario();
  const r = await ejecutar(deps, { ...real, tope: 1 });
  assert.equal(r.archivadas, 1);
  assert.equal(r.detenida, 'tope');
  assert.equal(r.quedan, 1);
  assert.equal(repo.semanas.length, 1);
  // La corrida siguiente ve la semana cerrada (así la devuelve el plan) y archiva el resto sin cerrarla de nuevo.
  repo.plan = repo.plan.map((f) =>
    f.accion === 'archivar' ? { ...f, motivo: 'semana_ya_cerrada' } : { ...f, motivo: 'conservada_en_semana_cerrada' }
  );
  const cierres = repo.cierres;
  const r2da = await ejecutar(deps, real);
  assert.equal(r2da.archivadas, 1);
  assert.equal(r2da.detenida, null);
  assert.equal(repo.cierres, cierres, 'una semana cerrada no se cierra otra vez');
  assert.deepEqual(r2.borrados().sort(), [A(2), A(3)].sort());
});

Deno.test('presupuesto de tiempo: no empieza otra foto cuando se agotó', async () => {
  const { r2, deps } = escenario();
  let t = 0;
  const r = await ejecutar({ ...deps, ahoraMs: () => (t += 40_000) }, { ...real, presupuestoMs: 90_000 });
  assert.equal(r.detenida, 'presupuesto');
  assert.ok(r.archivadas < 2);
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('R2 caído: tras varios errores seguidos se corta la corrida', async () => {
  const repo = new RepoFalso([{ id: 1, clave: A(1), bytes: 1 }]);
  const ids = [2, 3, 4, 5, 6];
  const r2 = new R2Falso({ [A(1)]: 1 });
  repo.plan = [fila({ imagen_id: 1, accion: 'conservar' })];
  for (const id of ids) {
    repo.fotos.set(id, { id, clave: A(id), url: null, estado_archivo: 'activa', bytes_original: 10, bytes_actual: 10 });
    r2.objetos.set(A(id), 10);
    repo.plan.push(fila({ imagen_id: id, accion: 'archivar' }));
  }
  r2.fallaEn = { operacion: 'copy' };
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, { ...real, maxErroresSeguidos: 3 });
  assert.equal(r.detenida, 'errores_seguidos');
  assert.equal(r.errores, 3);
  assert.equal(r.archivadas, 0);
  assert.equal(r.quedan, 5, 'las que fallaron siguen pendientes');
  assert.deepEqual(r2.borrados(), []);
});

Deno.test('una semana cerrada con fotos tardías: se verifica la conservada, no se vuelve a cerrar y la conservada no se toca', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1000 },
    { id: 7, clave: A(7), bytes: 700 },
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'conservar', motivo: 'conservada_en_semana_cerrada' }),
    fila({ imagen_id: 7, accion: 'archivar', motivo: 'semana_ya_cerrada' }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1000, [A(7)]: 700 });
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, real);
  assert.equal(r.archivadas, 1);
  assert.equal(repo.cierres, 0);
  assert.equal(r2.objetos.get(A(1)), 1000);
  assert.deepEqual(r2.borrados(), [A(7)]);
});

Deno.test('las fotos «tardía con hallazgo» (conservar) nunca se archivan ni se tocan', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1000 },
    { id: 8, clave: A(8), bytes: 800 },
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'conservar', motivo: 'conservada_en_semana_cerrada' }),
    fila({ imagen_id: 8, accion: 'conservar', motivo: 'tardia_con_hallazgo', imagen_id_conservada: 8, criterio: 'hallazgo' }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1000, [A(8)]: 800 });
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, real);
  assert.equal(r.plan.a_archivar, 0);
  assert.deepEqual(r2.llamadas, []);
});

Deno.test('retoma un borrado pendiente solo si la foto ya está marcada; si no, lo abandona sin borrar', async () => {
  const { repo, r2, deps } = escenario();
  repo.plan = []; // nada nuevo en el plan
  // 2: pendiente pero nunca se marcó (el proceso cayó antes). 3: marcada, con el original todavía en R2.
  repo.log.push({ id: 1, imagen_id: 2, accion: 'archivar', resultado: 'borrado_pendiente' });
  repo.log.push({ id: 2, imagen_id: 3, accion: 'archivar', resultado: 'borrado_pendiente' });
  repo.fotos.set(3, { ...repo.fotos.get(3)!, estado_archivo: 'archivada' });
  const r = await ejecutar(deps, real);
  assert.equal(r.reanudadas, 1);
  assert.equal(repo.log.find((l) => l.id === 1)!.resultado, 'abandonada');
  assert.equal(r2.objetos.get(A(2)), 2000, 'la 2 no se borra');
  assert.equal(r2.objetos.has(A(3)), false);
  assert.equal(r2.objetos.get(clavePapelera(A(3))), 3000);
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('una foto vieja con URL de R2 se resuelve a su clave; una de otro host se omite', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1 },
    { id: 2, clave: null, url: 'https://cdn.gustagua.test/u1/9/1_a.jpg', bytes: 20 },
    { id: 3, clave: null, url: 'https://otro-host.test/u1/9/1_b.jpg', bytes: 30 },
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'conservar' }),
    fila({ imagen_id: 2, accion: 'archivar' }),
    fila({ imagen_id: 3, accion: 'archivar' }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1, 'u1/9/1_a.jpg': 20, 'u1/9/1_b.jpg': 30 });
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, real);
  assert.equal(r.archivadas, 1);
  assert.equal(r.omitidas, 1);
  assert.equal(r2.objetos.has('u1/9/1_a.jpg'), false);
  assert.equal(r2.objetos.get(clavePapelera('u1/9/1_a.jpg')), 20);
  assert.equal(r2.objetos.get('u1/9/1_b.jpg'), 30, 'lo que no es nuestro no se toca');
});

Deno.test('una clave que ya está en la papelera no se archiva otra vez', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1 },
    { id: 2, clave: '_papelera/reportes/u1/x.jpg', bytes: 5 },
  ]);
  repo.plan = [fila({ imagen_id: 1, accion: 'conservar' }), fila({ imagen_id: 2, accion: 'archivar' })];
  const r2 = new R2Falso({ [A(1)]: 1, '_papelera/reportes/u1/x.jpg': 5 });
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.omitidas, 1);
  assert.deepEqual(r2.borrados(), []);
});

Deno.test('sin token de R2 la ejecución falla antes de tocar nada', async () => {
  const { repo, deps } = escenario();
  await assert.rejects(() => ejecutar({ ...deps, r2: null }, real), /R2 configuration missing/);
  assert.equal(repo.log.length, 0);
});

Deno.test('agruparPlan: agrupa por piscina y semana, ignora las filas conservar y marca las semanas cerradas', () => {
  const filas: FilaPlan[] = [
    fila({ imagen_id: 1, accion: 'conservar' }),
    fila({ imagen_id: 2, accion: 'archivar' }),
    fila({ imagen_id: 3, accion: 'archivar', piscina_id: 2, semana: '2026-06-08', imagen_id_conservada: 9, motivo: 'semana_ya_cerrada' }),
    fila({ imagen_id: 4, accion: 'archivar' }),
  ];
  const g = agruparPlan(filas);
  assert.equal(g.length, 2);
  assert.deepEqual(g[0].fotos.map((f) => f.imagen_id), [2, 4]);
  assert.equal(g[0].cerrada, false);
  assert.equal(g[1].cerrada, true);
  assert.equal(g[1].conservada, 9);
});

Deno.test('semana omitida (conservada ausente en R2): se avisa una sola vez y sale del plan; no se borra nada ni se elige otra foto', async () => {
  const { repo, r2, deps } = escenario();
  r2.objetos.delete(A(1));
  const avisos: Array<{ piscina_id: number; semana: string; motivo: string; fotos_omitidas: number }> = [];
  const conAviso = { ...deps, avisarSemanaOmitida: (s: (typeof avisos)[number]) => { avisos.push(s); return Promise.resolve(); } };

  const r1 = await ejecutar(conAviso, real);
  assert.equal(r1.omitidas, 2);
  assert.equal(avisos.length, 1);
  assert.deepEqual(avisos[0], { piscina_id: 1, semana: '2026-06-01', imagen_id_conservada: 1, motivo: 'conservada_ausente_en_r2', fotos_omitidas: 2 });
  assert.equal(repo.log.length, 1);

  const r2da = await ejecutar(conAviso, real);
  assert.equal(r2da.plan.a_archivar, 0, 'la semana omitida ya no sale del plan (no tapa a las demás)');
  assert.equal(avisos.length, 1, 'y no se vuelve a avisar');
  assert.equal(repo.log.length, 1, 'ni a registrar');
  assert.deepEqual(r2.borrados(), []);
  assert.equal(repo.semanas.length, 0, 'nunca se elige otra foto ni se cierra la semana');
  assert.ok([...repo.fotos.values()].every((f) => f.estado_archivo === 'activa'));

  // Otra semana con la conservada ausente: aviso propio.
  repo.fotos.set(11, { id: 11, clave: A(11), url: null, estado_archivo: 'activa', bytes_original: 1, bytes_actual: 1 });
  repo.fotos.set(12, { id: 12, clave: A(12), url: null, estado_archivo: 'activa', bytes_original: 1, bytes_actual: 1 });
  repo.plan.push(
    fila({ imagen_id: 12, accion: 'archivar', semana: '2026-06-08', imagen_id_conservada: 11 }),
  );
  await ejecutar(conAviso, real);
  assert.equal(avisos.length, 2);
  assert.equal(avisos[1].semana, '2026-06-08');
});

Deno.test('un fallo del aviso a Sentry no tira la corrida', async () => {
  const { r2, deps } = escenario();
  r2.objetos.delete(A(1));
  const r = await ejecutar({ ...deps, avisarSemanaOmitida: () => Promise.reject(new Error('Sentry caído')) }, real);
  assert.equal(r.omitidas, 2);
  assert.equal(r.errores, 0);
});

Deno.test('dos filas con el mismo objeto: no se borra el objeto de la foto conservada (reporte duplicado)', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1000 },
    { id: 2, clave: A(1), bytes: 1000 }, // la conservada apunta al mismo objeto que la que se archiva
    { id: 3, clave: null, url: `https://cdn.gustagua.test/${A(1)}`, bytes: 1000 }, // y una fila vieja, por url
  ]);
  repo.plan = [
    fila({ imagen_id: 1, accion: 'archivar', imagen_id_conservada: 2 }),
    fila({ imagen_id: 3, accion: 'archivar', imagen_id_conservada: 2 }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1000 });
  const deps = { repo, r2, origen: ORIGEN };
  const r = await ejecutar(deps, real);
  assert.equal(r.archivadas, 0);
  assert.equal(r.omitidas, 2);
  assert.equal(r2.objetos.get(A(1)), 1000, 'el objeto de la conservada sigue');
  assert.deepEqual(r2.borrados(), []);
  assert.equal([...r2.objetos.keys()].some((k) => k.startsWith('_papelera/')), false, 'ni copia a la papelera');
  assert.ok([...repo.fotos.values()].every((f) => f.estado_archivo === 'activa'));
  assert.deepEqual(repo.log.map((l) => [l.imagen_id, l.resultado, l.detalle?.motivo]), [[1, 'omitida', 'objeto_compartido'], [3, 'omitida', 'objeto_compartido']]);
  // La corrida siguiente ya no las ve (quedaron omitidas) y no repite el registro.
  const r2da = await ejecutar(deps, real);
  assert.equal(r2da.plan.a_archivar, 0);
  assert.equal(repo.log.length, 2);
});

Deno.test('dos filas de la MISMA semana que se archivan y comparten objeto: es la misma foto, se archiva sin perder la copia', async () => {
  const repo = new RepoFalso([
    { id: 1, clave: A(1), bytes: 1000 },
    { id: 2, clave: A(2), bytes: 2000 },
    { id: 3, clave: A(2), bytes: 2000 },
  ]);
  repo.plan = [
    fila({ imagen_id: 2, accion: 'archivar' }),
    fila({ imagen_id: 3, accion: 'archivar' }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1000, [A(2)]: 2000 });
  const r = await ejecutar({ repo, r2, origen: ORIGEN }, real);
  assert.equal(r.archivadas, 2);
  assert.equal(r2.objetos.has(A(2)), false);
  assert.equal(r2.objetos.get(clavePapelera(A(2))), 2000);
  assert.deepEqual(r2.violaciones, []);
});

Deno.test('lo que queda omitido no tapa al resto: con una ventana chica, la corrida siguiente llega a las fotos archivables', async () => {
  const STORAGE = (n: number) => `http://sb.test/storage/v1/object/public/reportes/x/${n}.jpg`;
  const repo = new RepoFalso([
    { id: 11, clave: null, url: STORAGE(11) }, { id: 12, clave: null, url: STORAGE(12) }, // semana 1: la conservada no es de R2
    { id: 21, clave: null, url: STORAGE(21) }, { id: 22, clave: null, url: STORAGE(22) }, // semana 2
    { id: 31, clave: null, url: STORAGE(31) }, { id: 32, clave: null, url: STORAGE(32) }, // semana 3
    { id: 1, clave: A(1), bytes: 1 }, { id: 2, clave: A(2), bytes: 2 },                    // semana buena
  ]);
  repo.plan = [
    fila({ imagen_id: 12, accion: 'archivar', piscina_id: 1, imagen_id_conservada: 11 }),
    fila({ imagen_id: 22, accion: 'archivar', piscina_id: 2, imagen_id_conservada: 21 }),
    fila({ imagen_id: 32, accion: 'archivar', piscina_id: 3, imagen_id_conservada: 31 }),
    fila({ imagen_id: 2, accion: 'archivar', piscina_id: 4, imagen_id_conservada: 1 }),
  ];
  const r2 = new R2Falso({ [A(1)]: 1, [A(2)]: 2 });
  const deps = { repo, r2, origen: ORIGEN };
  const chica = { ...real, maxFilasPlan: 3 };

  const r1 = await ejecutar(deps, chica);
  assert.equal(r1.archivadas, 0);
  assert.equal(r1.plan.truncado, true);
  assert.equal(r1.detenida, 'plan_truncado', 'dice que hay más, no que terminó');
  assert.equal(r1.omitidas, 3);
  const r2da = await ejecutar(deps, chica);
  assert.equal(r2da.archivadas, 1, 'las tres semanas omitidas ya no ocupan la ventana');
  assert.equal(r2da.detenida, null);
  assert.equal(r2.objetos.has(A(2)), false);
  assert.deepEqual(r2.violaciones, []);
});
