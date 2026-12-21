// Tests de sign-upload v1 y v2 con las defensas de R2-03 / #21: tipo de archivo permitido, límite de firmas real
// (que no depende de que se envíe el reporte) y falla cerrada. Sin tope de tamaño (decisión de Cristian, «Tope foto»).
import assert from 'node:assert/strict';
import { ejecutarLegacy, normalizarPedidoLegacy } from './sign_upload_legacy_http.ts';
import type { FirmasRegistro, ResultadoSolicitar } from './legacy_rate_limit.ts';
import { ErrorLegacy, sanearReportId, validarContentType } from '../domain/legacy_guards.ts';

const USER = '11111111-1111-4111-8111-111111111111';

function pedido(cuerpo: Record<string, unknown>, url = 'https://f.test/sign-upload'): [Request, Record<string, unknown>] {
  return [new Request(url, { method: 'POST' }), cuerpo];
}

/** Registro falso con la misma regla que `pileteria.firmas_solicitar`: suma lo firmado en la hora y rechaza lo que pasa del límite. */
class RegistroFalso implements FirmasRegistro {
  usadas = 0;
  llamadas = 0;
  falla: Error | null = null;
  async solicitar(_p: string, cantidad: number, limite: number): Promise<ResultadoSolicitar> {
    this.llamadas++;
    if (this.falla) throw this.falla;
    if (cantidad > limite) return { resultado: 'excede' };
    if (this.usadas + cantidad > limite) return { resultado: 'limite', retryAfterSeg: 1800 };
    this.usadas += cantidad;
    return { resultado: 'ok' };
  }
}

function entorno(limite = 3) {
  const registro = new RegistroFalso();
  const firmados: string[][] = [];
  const deps = {
    autenticar: () => Promise.resolve({ id: USER }),
    registro: () => registro,
    limitePorHora: limite,
    firmar: (p: { files: string[] }) => {
      firmados.push(p.files);
      return Promise.resolve({ ok: true });
    },
  };
  return { registro, firmados, deps };
}

async function errorDe(fn: () => Promise<unknown>): Promise<ErrorLegacy> {
  try {
    await fn();
  } catch (e) {
    assert.ok(e instanceof ErrorLegacy, `se esperaba ErrorLegacy y llegó ${String(e)}`);
    return e;
  }
  throw new Error('se esperaba un error y no hubo');
}

Deno.test('legacy: un tipo no permitido devuelve 400 y no firma ni gasta cupo', async () => {
  for (const tipo of ['application/pdf', 'text/html', 'image/svg+xml', 'image/gif', 'image/jpeg; charset=x', '', 42, 'constructor', 'toString', '__proto__', 'hasOwnProperty']) {
    const { registro, firmados, deps } = entorno();
    const [req, body] = pedido({ files: ['a.jpg'], content_type: tipo });
    const e = await errorDe(() => ejecutarLegacy(req, body, deps));
    assert.equal(e.status, 400, String(tipo));
    assert.equal(e.code, 'CONTENT_TYPE_NOT_ALLOWED');
    assert.equal(registro.llamadas, 0);
    assert.equal(firmados.length, 0);
  }
});

Deno.test('legacy: acepta jpeg, png, webp, heic y heif (sin distinguir mayúsculas) y usa jpeg si no viene tipo', async () => {
  for (const tipo of ['image/jpeg', 'IMAGE/PNG', ' image/webp ', 'image/heic', 'image/heif']) {
    const [req, body] = pedido({ files: ['a'], content_type: tipo });
    const r = await ejecutarLegacy(req, body, entorno().deps);
    assert.equal(r.pedido.contentType, tipo.trim().toLowerCase());
  }
  const [req, body] = pedido({ files: ['a'] });
  assert.equal((await ejecutarLegacy(req, body, entorno().deps)).pedido.contentType, 'image/jpeg');
});

Deno.test('legacy: el límite cuenta las firmas pedidas aunque nunca se envíe el reporte (429 con Retry-After)', async () => {
  const { registro, firmados, deps } = entorno(3);
  for (let i = 0; i < 3; i++) {
    const [req, body] = pedido({ files: [`f${i}.jpg`] });
    await ejecutarLegacy(req, body, deps);
  }
  const [req, body] = pedido({ files: ['f4.jpg'] });
  const e = await errorDe(() => ejecutarLegacy(req, body, deps));
  assert.equal(e.status, 429);
  assert.equal(e.code, 'UPLOAD_RATE_LIMIT');
  assert.equal(e.retryAfterSeg, 1800);
  assert.equal(registro.usadas, 3);
  assert.equal(firmados.length, 3, 'el pedido rechazado no firma nada');
});

Deno.test('legacy: un pedido con varios archivos gasta uno por archivo y se rechaza entero si pasa del límite', async () => {
  const { registro, firmados, deps } = entorno(5);
  const [r1, b1] = pedido({ files: ['a', 'b', 'c'] });
  await ejecutarLegacy(r1, b1, deps);
  assert.equal(registro.usadas, 3);
  const [r2, b2] = pedido({ files: ['d', 'e', 'f'] });
  const e = await errorDe(() => ejecutarLegacy(r2, b2, deps));
  assert.equal(e.status, 429);
  assert.equal(registro.usadas, 3, 'no se registra nada de un pedido rechazado');
  assert.equal(firmados.length, 1);
});

Deno.test('legacy: un pedido que por sí solo pasa del límite es 400 (reintentar no sirve)', async () => {
  const { deps } = entorno(2);
  const [req, body] = pedido({ files: ['a', 'b', 'c'] });
  const e = await errorDe(() => ejecutarLegacy(req, body, deps));
  assert.equal(e.status, 400);
  assert.equal(e.code, 'TOO_MANY_FILES');
});

Deno.test('legacy: falla cerrado, si el registro no responde no se firma (503)', async () => {
  const { registro, firmados, deps } = entorno();
  registro.falla = new Error('boom');
  const [req, body] = pedido({ files: ['a.jpg'] });
  const e = await errorDe(() => ejecutarLegacy(req, body, deps));
  assert.equal(e.status, 503);
  assert.equal(e.code, 'UPLOAD_RATE_LIMIT_UNAVAILABLE');
  assert.equal(firmados.length, 0);
});

Deno.test('legacy: sin configuración del registro tampoco se firma (503)', async () => {
  const { firmados, deps } = entorno();
  const [req, body] = pedido({ files: ['a.jpg'] });
  const e = await errorDe(() =>
    ejecutarLegacy(req, body, {
      ...deps,
      registro: () => {
        throw new ErrorLegacy(503, 'UPLOAD_RATE_LIMIT_UNAVAILABLE', 'Falta la configuración');
      },
    })
  );
  assert.equal(e.status, 503);
  assert.equal(firmados.length, 0);
});

Deno.test('legacy: sin sesión no se mira el límite ni se firma', async () => {
  const { registro, firmados, deps } = entorno();
  const [req, body] = pedido({ files: ['a.jpg'] });
  await assert.rejects(
    () => ejecutarLegacy(req, body, { ...deps, autenticar: () => Promise.reject(new Error('Auth fail')) }),
    /Auth fail/
  );
  assert.equal(registro.llamadas, 0);
  assert.equal(firmados.length, 0);
});

Deno.test('legacy: normaliza el pedido como siempre (archivos, versión 1 o 2) y exige al menos un archivo', () => {
  const [r1, b1] = pedido({ filename: 'x.jpg', report_id: 'rep-1' });
  assert.deepEqual(normalizarPedidoLegacy(r1, b1), {
    files: ['x.jpg'],
    reportId: 'rep-1',
    contentType: 'image/jpeg',
    responseVersion: 1,
  });
  const [r2, b2] = pedido({ files: ['a', 'b'], reportId: 'r2' }, 'https://f.test/sign-upload?v=2');
  const p2 = normalizarPedidoLegacy(r2, b2);
  assert.equal(p2.responseVersion, 2);
  assert.deepEqual(p2.files, ['a', 'b']);
  const [r3, b3] = pedido({});
  assert.throws(() => normalizarPedidoLegacy(r3, b3), /Missing filename or files/);
});

Deno.test('legacy: el id de reporte no puede armar una ruta ajena en la clave del objeto', () => {
  assert.equal(sanearReportId('rep-1_ok'), 'rep-1_ok');
  assert.equal(sanearReportId('../otro-usuario'), '___otro-usuario');
  assert.equal(sanearReportId('..'), '__');
  assert.equal(sanearReportId('a/b c?d#e'), 'a_b_c_d_e');
  assert.equal(sanearReportId(''), 'unknown');
  assert.equal(sanearReportId('x'.repeat(500)).length, 100);
  const [req, body] = pedido({ files: ['a'], report_id: '../../etc' });
  assert.equal(normalizarPedidoLegacy(req, body).reportId, '______etc');
});

Deno.test('legacy: validarContentType usa la misma lista que la versión 3', () => {
  assert.equal(validarContentType('image/heif'), 'image/heif');
  assert.throws(() => validarContentType('video/mp4'), ErrorLegacy);
});

Deno.test('legacy: un cuerpo con tipos equivocados es 400 INVALID_BODY con mensaje (G-30)', async () => {
  const casos: Array<Record<string, unknown>> = [
    { files: 'a.jpg' },
    { files: [1, 2] },
    { filename: 5 },
    { files: ['a.jpg'], report_id: { x: 1 } },
    { files: ['a.jpg'], response_version: [2] },
  ];
  for (const cuerpo of casos) {
    const { registro, firmados, deps } = entorno();
    const [req, body] = pedido(cuerpo);
    const e = await errorDe(() => ejecutarLegacy(req, body, deps));
    assert.equal(e.status, 400, JSON.stringify(cuerpo));
    assert.equal(e.code, 'INVALID_BODY');
    assert.match(e.message, /^(files|filename|report_id|response_version)(\.\d+)?: (tiene que ser|no tiene un formato válido)/);
    assert.equal(registro.llamadas, 0);
    assert.equal(firmados.length, 0);
  }
});

Deno.test('legacy: los formatos válidos de siempre siguen pasando (filename suelto, report_id numérico, version como texto)', () => {
  const [req, body] = pedido({ filename: 'a.jpg', report_id: 15, response_version: '2', content_type: null });
  const p = normalizarPedidoLegacy(req, body);
  assert.deepEqual(p.files, ['a.jpg']);
  assert.equal(p.reportId, '15');
  assert.equal(p.responseVersion, 2);
  assert.equal(p.contentType, 'image/jpeg');
  const [req2, body2] = pedido({ files: ['a'], reportId: 'r-1' });
  assert.equal(normalizarPedidoLegacy(req2, body2).reportId, 'r-1');
});
