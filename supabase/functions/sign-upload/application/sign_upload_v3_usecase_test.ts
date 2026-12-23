// Tests de sign-upload v3 con almacenamiento y registro falsos (criterios de aceptación de SYNC-12 / issue #41).
import assert from 'node:assert/strict';
import { ejecutarV3 } from './sign_upload_v3_http.ts';
import type { RespuestaHttpV3 } from './sign_upload_v3_http.ts';
import { FakeRegistro, FakeStorage } from '../testing/fakes.ts';

const USER = '11111111-1111-4111-8111-111111111111';
const OTRO = '22222222-2222-4222-8222-222222222222';
const FOTO = '3f2b8c1e-9d4a-4e6f-8a1b-0c5d7e9f1a2b';
const FOTO2 = '4a3c9d2f-0e5b-4f70-9b2c-1d6e8f0a2b3c';
const BASE = 'https://cdn.test';

function entorno(
  opciones: { limite?: number; usuario?: string; sinSesion?: string; cuentaActiva?: () => Promise<boolean> } = {}
) {
  const storage = new FakeStorage();
  const registro = new FakeRegistro();
  const reportados: unknown[] = [];
  const llamar = (cuerpo: Record<string, unknown>, usuario = opciones.usuario ?? USER) =>
    ejecutarV3(cuerpo, {
      autenticar: () =>
        opciones.sinSesion
          ? Promise.reject(new Error(opciones.sinSesion))
          : Promise.resolve({ id: usuario }),
      cuentaActiva: opciones.cuentaActiva ?? (() => Promise.resolve(true)),
      crearDeps: (userId) => ({
        userId,
        registro,
        storage,
        publicBase: BASE,
        limitePorHora: opciones.limite ?? 100,
      }),
      reportar: (e) => {
        reportados.push(e);
        return Promise.resolve();
      },
    });
  return { storage, registro, llamar, reportados };
}

const subir = (extra: Record<string, unknown> = {}) => ({
  accion: 'subir',
  foto_id: FOTO,
  reporte_local_id: 'rep_01',
  bytes: 5000,
  tipo: 'image/jpeg',
  ...extra,
});
const claveDe = (r: RespuestaHttpV3) => new URL(String(r.body.url)).pathname;

Deno.test('T-03: dos pedidos «subir» para la misma foto devuelven la misma clave', async () => {
  const { llamar } = entorno();
  const a = await llamar(subir());
  const b = await llamar(subir());
  assert.equal(a.status, 200);
  assert.equal(a.body.estado, 'subir');
  assert.equal(claveDe(a), `/bucket/reportes/${USER}/rep_01/${FOTO}.jpg`);
  assert.equal(claveDe(a), claveDe(b));
  assert.equal(typeof a.body.vence_en, 'string');
  assert.deepEqual(Object.keys(a.body.encabezados as object).sort(), ['Content-Length', 'Content-Type']);
});

Deno.test('la clave sale del token, no del pedido: otro usuario con el mismo foto_id no comparte clave', async () => {
  const { llamar } = entorno();
  const mia = await llamar(subir());
  // Un campo `usuario` en el pedido se ignora.
  const intento = await llamar(subir({ foto_id: FOTO2, usuario: OTRO, user_id: OTRO }));
  assert.ok(claveDe(mia).includes(USER));
  assert.ok(claveDe(intento).includes(`/${USER}/`));
  assert.ok(!claveDe(intento).includes(OTRO));
});

Deno.test('subir → PUT → confirmar: «subida»; repetir confirmar da el mismo resultado; subir otra vez es «ya_subida»', async () => {
  const { llamar, storage } = entorno();
  await llamar(subir());
  storage.subirObjeto(`reportes/${USER}/rep_01/${FOTO}.jpg`, 5000);
  const c1 = await llamar({ accion: 'confirmar', foto_id: FOTO });
  const c2 = await llamar({ accion: 'confirmar', foto_id: FOTO });
  assert.deepEqual(c1.body, { estado: 'subida' });
  assert.deepEqual(c2.body, { estado: 'subida' });
  const otra = await llamar(subir());
  assert.deepEqual(otra.body, { estado: 'ya_subida' });
});

Deno.test('confirmar con el reporte ya declarado: «vinculada»', async () => {
  const { llamar, storage, registro } = entorno();
  await llamar(subir());
  registro.enReporte.set(FOTO, 'pendiente');
  storage.subirObjeto(`reportes/${USER}/rep_01/${FOTO}.jpg`, 5000);
  const c = await llamar({ accion: 'confirmar', foto_id: FOTO });
  assert.deepEqual(c.body, { estado: 'vinculada' });
  assert.equal(registro.enReporte.get(FOTO), 'vinculada');
});

Deno.test('confirmar con un tamaño distinto borra el objeto y responde 409 tamano_no_coincide (reintentable)', async () => {
  const { llamar, storage } = entorno();
  await llamar(subir());
  const clave = `reportes/${USER}/rep_01/${FOTO}.jpg`;
  storage.subirObjeto(clave, 4999);
  const c = await llamar({ accion: 'confirmar', foto_id: FOTO });
  assert.equal(c.status, 409);
  assert.equal(c.body.codigo, 'tamano_no_coincide');
  assert.equal(c.body.reintentable, true);
  assert.deepEqual(storage.borrados, [clave]);
  assert.equal(storage.objetos.has(clave), false);
  // El teléfono vuelve a medir y declara de nuevo; esta vez coincide.
  const de_nuevo = await llamar(subir({ bytes: 4999 }));
  assert.equal(de_nuevo.body.estado, 'subir');
  storage.subirObjeto(clave, 4999);
  assert.deepEqual((await llamar({ accion: 'confirmar', foto_id: FOTO })).body, { estado: 'subida' });
});

Deno.test('un «subir» con otro tamaño antes de confirmar reemplaza al declarado (y borra lo que hubiera subido)', async () => {
  const { llamar, storage } = entorno();
  const clave = `reportes/${USER}/rep_01/${FOTO}.jpg`;
  await llamar(subir({ bytes: 5000 }));
  storage.subirObjeto(clave, 5000);
  const r = await llamar(subir({ bytes: 7000 }));
  assert.equal(r.body.estado, 'subir');
  assert.equal(storage.firmas.at(-1)!.bytes, 7000);
  assert.equal((r.body.encabezados as Record<string, string>)['Content-Length'], '7000');
  assert.deepEqual(storage.borrados, [clave]);
  storage.subirObjeto(clave, 7000);
  assert.deepEqual((await llamar({ accion: 'confirmar', foto_id: FOTO })).body, { estado: 'subida' });
});

Deno.test('cambiar el tipo antes de confirmar cambia la clave y borra el objeto anterior', async () => {
  const { llamar, storage } = entorno();
  await llamar(subir({ tipo: 'image/jpeg' }));
  const r = await llamar(subir({ tipo: 'image/png' }));
  assert.equal(claveDe(r), `/bucket/reportes/${USER}/rep_01/${FOTO}.png`);
  assert.deepEqual(storage.borrados, [`reportes/${USER}/rep_01/${FOTO}.jpg`]);
});

Deno.test('el exceso de firmas da 429 con Retry-After y respeta las ráfagas hasta el límite', async () => {
  const { llamar, registro } = entorno({ limite: 3 });
  const id = (n: number) => `00000000-0000-4000-8000-00000000000${n}`;
  for (const n of [1, 2, 3]) assert.equal((await llamar(subir({ foto_id: id(n) }))).status, 200);
  registro.reloj += 600_000; // pasaron 10 minutos; la más vieja sale de la ventana a los 50 minutos
  const r = await llamar(subir({ foto_id: id(4) }));
  assert.equal(r.status, 429);
  assert.equal(r.body.codigo, 'limite');
  assert.equal(r.body.reintentable, true);
  assert.equal(r.headers['Retry-After'], '3000');
  assert.equal(r.body.retry_after, 3000);
  // Reintentar una foto que ya está en el registro no gasta cupo.
  assert.equal((await llamar(subir({ foto_id: id(1) }))).status, 200);
  // Pasada la ventana, vuelve a haber cupo.
  registro.reloj += 3_000_000;
  assert.equal((await llamar(subir({ foto_id: id(4) }))).status, 200);
});

Deno.test('una ráfaga de 100 fotos pasa con el límite por defecto (100 por hora) y la 101 recibe 429', async () => {
  const { llamar } = entorno();
  const foto = (i: number) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`;
  for (let i = 0; i < 100; i++) {
    assert.equal((await llamar(subir({ foto_id: foto(i) }))).status, 200);
  }
  assert.equal((await llamar(subir({ foto_id: foto(100) }))).status, 429);
});

Deno.test('«descartar»: la foto deja de contar como pendiente, se borra el objeto y no se puede revivir', async () => {
  const { llamar, storage, registro } = entorno();
  const clave = `reportes/${USER}/rep_01/${FOTO}.jpg`;
  await llamar(subir());
  storage.subirObjeto(clave, 5000);
  registro.enReporte.set(FOTO, 'pendiente');
  const d = await llamar({ accion: 'descartar', foto_id: FOTO });
  assert.deepEqual(d.body, { estado: 'descartada' });
  assert.equal(registro.enReporte.get(FOTO), 'descartada');
  assert.deepEqual(storage.borrados, [clave]);
  // Idempotente.
  assert.deepEqual((await llamar({ accion: 'descartar', foto_id: FOTO })).body, { estado: 'descartada' });
  // No se revive ni por «subir» ni por «confirmar».
  const s = await llamar(subir());
  assert.equal(s.status, 409);
  assert.equal(s.body.codigo, 'foto_descartada');
  assert.equal((await llamar({ accion: 'confirmar', foto_id: FOTO })).body.codigo, 'foto_descartada');
});

Deno.test('descartar una foto que nunca se firmó deja constancia igual', async () => {
  const { llamar, registro, storage } = entorno();
  const d = await llamar({ accion: 'descartar', foto_id: FOTO2 });
  assert.deepEqual(d.body, { estado: 'descartada' });
  assert.equal(registro.filas.get(`${USER}/${FOTO2}`)?.estado, 'descartada');
  assert.deepEqual(storage.borrados, []);
});

Deno.test('descartar una foto ya vinculada no la pierde: responde «vinculada»', async () => {
  const { llamar, storage, registro } = entorno();
  await llamar(subir());
  registro.enReporte.set(FOTO, 'pendiente');
  storage.subirObjeto(`reportes/${USER}/rep_01/${FOTO}.jpg`, 5000);
  await llamar({ accion: 'confirmar', foto_id: FOTO });
  const d = await llamar({ accion: 'descartar', foto_id: FOTO });
  assert.deepEqual(d.body, { estado: 'vinculada' });
  assert.deepEqual(storage.borrados, []);
});

Deno.test('«faltante»: la foto figuraba subida pero su objeto ya no está; se firma de nuevo y vuelve a pendiente', async () => {
  const { llamar, storage, registro } = entorno();
  const clave = `reportes/${USER}/rep_01/${FOTO}.jpg`;
  await llamar(subir());
  registro.enReporte.set(FOTO, 'pendiente');
  storage.subirObjeto(clave, 5000);
  await llamar({ accion: 'confirmar', foto_id: FOTO });
  assert.equal(registro.enReporte.get(FOTO), 'vinculada');
  storage.objetos.delete(clave); // alguien lo borró del bucket
  const r = await llamar(subir());
  assert.equal(r.body.estado, 'subir');
  assert.equal(r.body.motivo, 'faltante');
  assert.equal(registro.enReporte.get(FOTO), 'pendiente');
  storage.subirObjeto(clave, 5000);
  assert.deepEqual((await llamar({ accion: 'confirmar', foto_id: FOTO })).body, { estado: 'vinculada' });
});

Deno.test('confirmar sin objeto: no_encontrada (hay que subir de nuevo); foto desconocida: no_encontrada', async () => {
  const { llamar } = entorno();
  assert.equal((await llamar({ accion: 'confirmar', foto_id: FOTO })).body.codigo, 'no_encontrada');
  await llamar(subir());
  const r = await llamar({ accion: 'confirmar', foto_id: FOTO });
  assert.equal(r.status, 404);
  assert.equal(r.body.codigo, 'no_encontrada');
  assert.equal(r.body.reintentable, true);
});

Deno.test('el mismo foto_id con otro reporte es dato_repetido (409, inválido)', async () => {
  const { llamar } = entorno();
  await llamar(subir());
  const r = await llamar(subir({ reporte_local_id: 'otro_reporte' }));
  assert.equal(r.status, 409);
  assert.equal(r.body.codigo, 'dato_repetido');
  assert.equal(r.body.reintentable, false);
});

Deno.test('errores con código estable y estado HTTP', async () => {
  const sinSesion = entorno({ sinSesion: 'Auth fail' });
  const a = await sinSesion.llamar(subir());
  assert.equal(a.status, 401);
  assert.equal(a.body.codigo, 'sin_sesion');
  assert.equal((await entorno({ sinSesion: 'Missing auth' }).llamar(subir())).status, 401);

  const { llamar } = entorno();
  const tipo = await llamar(subir({ tipo: 'application/pdf' }));
  assert.equal(tipo.status, 415);
  assert.equal(tipo.body.codigo, 'tipo_no_permitido');
  assert.equal(tipo.body.reintentable, false);
  const rango = await llamar(subir({ reporte_local_id: '../../otro' }));
  assert.equal(rango.status, 422);
  assert.equal(rango.body.codigo, 'valor_fuera_de_rango');
  assert.equal(rango.body.detalle, 'reporte_local_id');
});

Deno.test('sin respaldo en Supabase Storage: si el almacenamiento falla, la respuesta es «reintentar» (503)', async () => {
  const e = entorno();
  e.storage.caido = true;
  const r = await e.llamar(subir());
  assert.equal(r.status, 503);
  assert.equal(r.body.codigo, 'almacenamiento_no_disponible');
  assert.equal(r.body.reintentable, true);

  const e2 = entorno();
  e2.storage.disponible = false;
  const r2 = await e2.llamar(subir());
  assert.equal(r2.status, 503);
  assert.equal(r2.body.codigo, 'almacenamiento_no_disponible');
});

Deno.test('un fallo inesperado responde 500 error_interno sin filtrar el detalle y se reporta', async () => {
  const e = entorno();
  e.registro.firmar = () => Promise.reject(new Error('password authentication failed for user postgres'));
  const r = await e.llamar(subir());
  assert.equal(r.status, 500);
  assert.equal(r.body.codigo, 'error_interno');
  assert.equal(r.body.reintentable, true);
  assert.ok(!JSON.stringify(r.body).includes('password'));
  assert.equal(e.reportados.length, 1);
});

Deno.test('un usuario no ve ni confirma las fotos de otro', async () => {
  const { llamar, storage } = entorno();
  await llamar(subir());
  storage.subirObjeto(`reportes/${USER}/rep_01/${FOTO}.jpg`, 5000);
  const r = await llamar({ accion: 'confirmar', foto_id: FOTO }, OTRO);
  assert.equal(r.body.codigo, 'no_encontrada');
});

// ---- «reemplazar» (#100): la base real la prueba pgTAP (9n_reemplazar_foto.sql); acá, la capa HTTP y el objeto.

const reemplazar = (extra: Record<string, unknown> = {}) => ({
  accion: 'reemplazar',
  foto_id: FOTO,
  foto_id_nueva: FOTO2,
  reporte_local_id: 'rep_01',
  ...extra,
});

Deno.test('«reemplazar»: la vieja deja de esperarse, se borra su objeto, la nueva queda declarada y repetirlo da lo mismo', async () => {
  const { llamar, storage, registro } = entorno();
  const vieja = await llamar(subir());
  const clave = claveDe(vieja).replace('/bucket/', '');
  storage.subirObjeto(clave, 123); // lo que haya llegado de la foto que falló
  registro.enReporte.set(FOTO, 'pendiente');

  const r = await llamar(reemplazar());
  assert.equal(r.status, 200);
  assert.deepEqual(r.body, { estado: 'reemplazada' });
  assert.ok(storage.borrados.includes(clave));
  assert.equal(registro.enReporte.has(FOTO), false);
  assert.equal(registro.enReporte.get(FOTO2), 'pendiente');
  assert.deepEqual((await llamar(reemplazar())).body, { estado: 'reemplazada' });

  // La vieja no vuelve: ni firma ni confirmación.
  assert.equal((await llamar(subir())).body.codigo, 'foto_descartada');
  assert.equal((await llamar({ accion: 'confirmar', foto_id: FOTO })).body.codigo, 'foto_descartada');
});

Deno.test('«reemplazar» con la nueva ya subida: queda vinculada', async () => {
  const { llamar, storage, registro } = entorno();
  await llamar(subir());
  registro.enReporte.set(FOTO, 'pendiente');
  const nueva = await llamar(subir({ foto_id: FOTO2 }));
  storage.subirObjeto(claveDe(nueva).replace('/bucket/', ''), 5000);
  assert.equal((await llamar({ accion: 'confirmar', foto_id: FOTO2 })).body.estado, 'subida');

  assert.equal((await llamar(reemplazar())).body.estado, 'reemplazada');
  assert.equal(registro.enReporte.get(FOTO2), 'vinculada');
});

Deno.test('«reemplazar» antes de que la nueva se haya pedido: al confirmarla se vincula', async () => {
  const { llamar, storage, registro } = entorno();
  await llamar(subir());
  registro.enReporte.set(FOTO, 'pendiente');
  assert.equal((await llamar(reemplazar())).body.estado, 'reemplazada');

  const nueva = await llamar(subir({ foto_id: FOTO2 }));
  storage.subirObjeto(claveDe(nueva).replace('/bucket/', ''), 5000);
  assert.equal((await llamar({ accion: 'confirmar', foto_id: FOTO2 })).body.estado, 'vinculada');
});

Deno.test('«reemplazar» una foto ya vinculada no toca nada: responde «vinculada»', async () => {
  const { llamar, storage, registro } = entorno();
  const vieja = await llamar(subir());
  storage.subirObjeto(claveDe(vieja).replace('/bucket/', ''), 5000);
  registro.enReporte.set(FOTO, 'pendiente');
  await llamar({ accion: 'confirmar', foto_id: FOTO });

  const r = await llamar(reemplazar());
  assert.equal(r.status, 200);
  assert.deepEqual(r.body, { estado: 'vinculada' });
  assert.equal(storage.borrados.length, 0);
  assert.equal(registro.enReporte.get(FOTO), 'vinculada');
});

Deno.test('«reemplazar»: errores del contrato (descartada, otra ya la reemplazó, sin sesión, almacenamiento caído)', async () => {
  const { llamar, storage } = entorno();
  await llamar({ accion: 'descartar', foto_id: FOTO });
  const descartada = await llamar(reemplazar());
  assert.equal(descartada.status, 409);
  assert.equal(descartada.body.codigo, 'foto_descartada');

  const otra = entorno();
  const vieja = await otra.llamar(subir());
  assert.equal((await otra.llamar(reemplazar())).status, 200);
  const repetida = await otra.llamar(reemplazar({ foto_id_nueva: '5b4d0e3a-1f6c-4a81-8c3d-2e7f9a1b3c4d' }));
  assert.equal(repetida.status, 409);
  assert.equal(repetida.body.codigo, 'dato_repetido');

  // Con el almacenamiento caído el reemplazo queda hecho y el borrado se reintenta.
  otra.storage.caido = true;
  const caido = await otra.llamar(reemplazar());
  assert.equal(caido.status, 503);
  assert.equal(caido.body.reintentable, true);
  otra.storage.caido = false;
  assert.equal((await otra.llamar(reemplazar())).status, 200);
  assert.ok(otra.storage.borrados.includes(claveDe(vieja).replace('/bucket/', '')));

  const sinSesion = entorno({ sinSesion: 'Missing auth' });
  assert.equal((await sinSesion.llamar(reemplazar())).status, 401);
  assert.equal(storage.borrados.length, 0);
});

Deno.test('«reemplazar» la foto del reporte de otro: 403 sin_acceso, no reintentable', async () => {
  const { llamar, registro } = entorno();
  registro.reemplazar = () => Promise.resolve({ resultado: 'sin_acceso', clave: null });
  const r = await llamar(reemplazar());
  assert.equal(r.status, 403);
  assert.equal(r.body.codigo, 'sin_acceso');
  assert.equal(r.body.reintentable, false);
});

Deno.test('#103: cuenta desactivada: toda acción responde 403 cuenta_desactivada, no reintentable, sin tocar registro ni R2', async () => {
  let activa = true;
  const { llamar, registro, storage, reportados } = entorno({ cuentaActiva: () => Promise.resolve(activa) });
  await llamar(subir());
  storage.subirObjeto(`reportes/${USER}/rep_01/${FOTO}.jpg`, 5000);
  activa = false;

  const pedidos = [
    subir(),
    subir({ foto_id: FOTO2 }),
    { accion: 'confirmar', foto_id: FOTO },
    { accion: 'descartar', foto_id: FOTO },
    { accion: 'reemplazar', foto_id: FOTO, foto_nueva_id: FOTO2, reporte_local_id: 'rep_01' },
    {}, // ni siquiera se mira el pedido
  ];
  for (const pedido of pedidos) {
    const r = await llamar(pedido);
    assert.equal(r.status, 403);
    assert.equal(r.body.codigo, 'cuenta_desactivada');
    assert.equal(r.body.reintentable, false);
    assert.ok(String(r.body.mensaje).includes('desactivada'));
  }
  assert.equal(reportados.length, 0);
  assert.equal((await registro.obtener(USER, FOTO))?.estado, 'firmada', 'la foto quedó como estaba');
  assert.equal(await registro.obtener(USER, FOTO2), null);

  // Reactivada, sigue donde estaba.
  activa = true;
  assert.deepEqual((await llamar({ accion: 'confirmar', foto_id: FOTO })).body, { estado: 'subida' });
});

Deno.test('#103: si no se puede saber si la cuenta está activa, falla cerrado y reintentable', async () => {
  const { llamar, registro, reportados } = entorno({ cuentaActiva: () => Promise.reject(new Error('cuenta_activa: caida')) });
  const r = await llamar(subir());
  assert.equal(r.status, 500);
  assert.equal(r.body.codigo, 'error_interno');
  assert.equal(r.body.reintentable, true);
  assert.equal(reportados.length, 1);
  assert.equal(await registro.obtener(USER, FOTO), null);
});

Deno.test('#103: sin sesión sigue siendo sin_sesion, no se consulta la cuenta', async () => {
  let consultas = 0;
  const { llamar } = entorno({
    sinSesion: 'Auth fail',
    cuentaActiva: () => {
      consultas++;
      return Promise.resolve(false);
    },
  });
  const r = await llamar(subir());
  assert.equal(r.status, 401);
  assert.equal(r.body.codigo, 'sin_sesion');
  assert.equal(consultas, 0);
});
