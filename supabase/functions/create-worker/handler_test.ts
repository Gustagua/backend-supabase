// Tests de create-worker (G-02): quién puede crear trabajadores y qué se valida. Sin red ni Supabase.
import assert from 'node:assert/strict';
import { type CreateWorkerDeps, crearHandler } from './handler.ts';
import { PASSWORD_MIN, ROLES_PERMITIDOS, validarCreateWorker } from './validate.ts';

const CUENTA = '0b6c3a7e-1d2f-4c5b-9a8e-3f4d5c6b7a89';
const valido = {
  email: 'nuevo@example.com',
  password: 'clave-larga-1',
  nombre: 'Nuevo',
  roles: ['piletero'],
};

interface Espias {
  crearLlamadas: number;
  ultimoInput?: unknown;
  ultimoCreadoPor?: string;
}

/** Arma un handler donde `rol` es el único rol del que llama (como lo resolvería has_any_role). */
function armar(
  rol: string | null,
  opts: { tokenValido?: boolean; rpcFalla?: boolean; crear?: CreateWorkerDeps['crear'] } = {},
) {
  const espias: Espias = { crearLlamadas: 0 };
  const handler = crearHandler({
    getUser: (_h) => Promise.resolve(opts.tokenValido === false ? null : { id: 'uid-llamador' }),
    esAdmin: (_h) => Promise.resolve(opts.rpcFalla ? null : rol === 'admin'),
    crear: opts.crear ?? ((input, creadoPor) => {
      espias.crearLlamadas++;
      espias.ultimoInput = input;
      espias.ultimoCreadoPor = creadoPor;
      return Promise.resolve({ ok: true as const, userId: 'uid-nuevo' });
    }),
  });
  return { handler, espias };
}

const post = (body: unknown, headers: Record<string, string> = { Authorization: 'Bearer jwt' }) =>
  new Request('http://localhost/functions/v1/create-worker', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...headers },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });

Deno.test('un piletero recibe 403 y no se crea nada', async () => {
  const { handler, espias } = armar('piletero');
  const res = await handler(post(valido));
  assert.equal(res.status, 403);
  assert.equal(espias.crearLlamadas, 0);
});

Deno.test('un supervisor recibe 403 al crear un admin (y cualquier otro rol)', async () => {
  const { handler, espias } = armar('supervisor_pileteria');
  for (const roles of [['admin'], ['piletero']]) {
    const res = await handler(post({ ...valido, roles }));
    assert.equal(res.status, 403);
  }
  assert.equal(espias.crearLlamadas, 0);
});

Deno.test('un gestor de stock y un usuario sin roles reciben 403', async () => {
  for (const rol of ['gestor_stock', null]) {
    const { handler, espias } = armar(rol);
    assert.equal((await handler(post(valido))).status, 403);
    assert.equal(espias.crearLlamadas, 0);
  }
});

Deno.test('el 403 no depende de que el payload sea válido (no filtra validaciones)', async () => {
  const { handler } = armar('piletero');
  assert.equal((await handler(post({ email: 'x' }))).status, 403);
  assert.equal((await handler(post('no es json'))).status, 403);
});

Deno.test('un admin crea un piletero', async () => {
  const { handler, espias } = armar('admin');
  const res = await handler(post({ ...valido, cuentas: [CUENTA], apellido: 'Pérez' }));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { success: true, user_id: 'uid-nuevo' });
  assert.equal(espias.crearLlamadas, 1);
  assert.equal(espias.ultimoCreadoPor, 'uid-llamador');
  assert.deepEqual(espias.ultimoInput, {
    email: 'nuevo@example.com',
    password: 'clave-larga-1',
    nombre: 'Nuevo',
    apellido: 'Pérez',
    telefono: null,
    roles: ['piletero'],
    cuentas: [CUENTA],
  });
});

Deno.test('un admin puede dar el rol admin (decisión de Cristian, 18/12/2026)', async () => {
  const { handler } = armar('admin');
  assert.equal((await handler(post({ ...valido, roles: ['admin'] }))).status, 200);
});

Deno.test('sin Authorization: 401; token inválido: 401', async () => {
  const { handler, espias } = armar('admin');
  assert.equal((await handler(post(valido, {}))).status, 401);
  const { handler: h2 } = armar('admin', { tokenValido: false });
  assert.equal((await h2(post(valido))).status, 401);
  assert.equal(espias.crearLlamadas, 0);
});

Deno.test('si no se puede verificar el rol, falla cerrado (no crea)', async () => {
  const { handler, espias } = armar('admin', { rpcFalla: true });
  const res = await handler(post(valido));
  assert.equal(res.status, 500);
  assert.equal(espias.crearLlamadas, 0);
});

Deno.test('método distinto de POST: 405; OPTIONS (CORS) pasa sin auth', async () => {
  const { handler } = armar('admin');
  const get = new Request('http://localhost/functions/v1/create-worker', {
    method: 'GET',
    headers: { Authorization: 'Bearer jwt' },
  });
  assert.equal((await handler(get)).status, 405);
  const opt = new Request('http://localhost/functions/v1/create-worker', { method: 'OPTIONS' });
  assert.equal((await handler(opt)).status, 200);
});

Deno.test('el admin recibe 400 con payload inválido y no se crea nada', async () => {
  const { handler, espias } = armar('admin');
  const casos: unknown[] = [
    'no es json',
    [],
    {},
    { ...valido, email: 'sin-arroba' },
    { ...valido, password: 'x'.repeat(PASSWORD_MIN - 1) },
    { ...valido, nombre: '   ' },
    { ...valido, roles: ['superusuario'] },
    { ...valido, roles: 'admin' },
    { ...valido, roles: [1] },
    { ...valido, cuentas: ['no-es-uuid'] },
  ];
  for (const c of casos) {
    const res = await handler(post(c));
    assert.equal(res.status, 400, JSON.stringify(c));
    const j = await res.json();
    assert.equal(j.success, false);
    assert.ok(typeof j.error === 'string' && j.error.length > 0);
  }
  assert.equal(espias.crearLlamadas, 0);
});

Deno.test('los errores de creación se propagan con su status', async () => {
  const { handler } = armar('admin', {
    crear: () => Promise.resolve({ ok: false as const, error: 'User already registered', status: 400 }),
  });
  const res = await handler(post(valido));
  assert.equal(res.status, 400);
  assert.equal((await res.json()).error, 'User already registered');
});

Deno.test('una excepción inesperada da 500 sin filtrar el detalle', async () => {
  const { handler } = armar('admin', {
    crear: () => Promise.reject(new Error('conexión secreta rota')),
  });
  const res = await handler(post(valido));
  assert.equal(res.status, 500);
  assert.ok(!(await res.text()).includes('secreta'));
});

Deno.test('validar: normaliza, deduplica y acepta todos los roles permitidos', () => {
  const r = validarCreateWorker({
    email: '  a@b.co ',
    password: 'abcdefgh',
    nombre: ' Ana ',
    apellido: '  ',
    roles: [...ROLES_PERMITIDOS, 'piletero'],
    cuentas: [CUENTA, CUENTA],
  });
  assert.ok(r.ok);
  if (r.ok) {
    assert.equal(r.value.email, 'a@b.co');
    assert.equal(r.value.nombre, 'Ana');
    assert.equal(r.value.apellido, null);
    assert.deepEqual(r.value.roles, [...ROLES_PERMITIDOS]);
    assert.deepEqual(r.value.cuentas, [CUENTA]);
  }
});

Deno.test('validar: roles y cuentas son opcionales', () => {
  const r = validarCreateWorker({ email: 'a@b.co', password: 'abcdefgh', nombre: 'Ana' });
  assert.ok(r.ok);
  if (r.ok) {
    assert.deepEqual(r.value.roles, []);
    assert.deepEqual(r.value.cuentas, []);
  }
});

Deno.test('validar: largos máximos', () => {
  const base = { email: 'a@b.co', password: 'abcdefgh', nombre: 'Ana' };
  assert.equal(validarCreateWorker({ ...base, password: 'x'.repeat(73) }).ok, false);
  assert.equal(validarCreateWorker({ ...base, nombre: 'x'.repeat(201) }).ok, false);
  assert.equal(validarCreateWorker({ ...base, telefono: 123 }).ok, false);
});

Deno.test('teléfono: solo números, espacios, +, - y paréntesis (6 a 20); vacío permitido', () => {
  const base = { email: 'a@b.co', password: 'abcdefgh', nombre: 'Ana' };
  for (const ok of ['+54 (11) 4567-8901', '123456', '12345678901234567890']) {
    assert.equal(validarCreateWorker({ ...base, telefono: ok }).ok, true, ok);
  }
  for (const vacio of ['', '   ', null, undefined]) {
    const r = validarCreateWorker({ ...base, telefono: vacio });
    assert.equal(r.ok, true);
    if (r.ok) assert.equal(r.value.telefono, null);
  }
  const malos = ['llamar mañana', '12345', '123456789012345678901', '📮123456', 'x'.repeat(500), '12345.67'];
  for (const mal of malos) {
    const r = validarCreateWorker({ ...base, telefono: mal });
    assert.equal(r.ok, false, mal);
    if (!r.ok) assert.match(r.error, /telefono/);
  }
});

Deno.test('400 de payload inválido dice qué campo falla (mensaje en el cuerpo)', async () => {
  const { handler } = armar('admin');
  const mensaje = async (c: unknown) => ((await (await handler(post(c))).json()) as { error: string }).error;
  assert.equal(await mensaje('no es json'), 'El cuerpo debe ser JSON válido');
  assert.equal(await mensaje({ ...valido, email: 'sin-arroba' }), 'email: no es un email válido');
  assert.equal(await mensaje({ ...valido, password: 'corta' }), `password: debe tener al menos ${PASSWORD_MIN} caracteres`);
  assert.equal(await mensaje({ ...valido, roles: 'admin' }), 'roles: tiene que ser una lista');
  assert.equal(await mensaje({ ...valido, cuentas: ['x'] }), 'cuentas.0: tiene que ser un UUID');
  assert.match(await mensaje({ ...valido, roles: ['superusuario'] }), /^roles: Roles no permitidos: superusuario/);
  assert.match(await mensaje([]), /^El cuerpo tiene que ser un objeto/);
});

Deno.test('CORS: solo un origen de CORS_ALLOWED_ORIGINS recibe Access-Control-Allow-Origin (G-30)', async () => {
  const { handler } = armar('admin');
  const previo = Deno.env.get('CORS_ALLOWED_ORIGINS');
  Deno.env.set('CORS_ALLOWED_ORIGINS', 'https://panel.example');
  try {
    const conOrigen = (origin: string, method = 'POST') =>
      new Request('http://localhost/functions/v1/create-worker', {
        method,
        headers: { Origin: origin, Authorization: 'Bearer jwt', 'Content-Type': 'application/json' },
        body: method === 'POST' ? JSON.stringify(valido) : undefined,
      });
    const propio = await handler(conOrigen('https://panel.example'));
    assert.equal(propio.headers.get('Access-Control-Allow-Origin'), 'https://panel.example');
    const ajeno = await handler(conOrigen('https://malo.example'));
    assert.equal(ajeno.status, 200, 'el origen ajeno no cambia la lógica, solo no recibe el permiso');
    assert.equal(ajeno.headers.get('Access-Control-Allow-Origin'), null);
    const preflightAjeno = await handler(conOrigen('https://malo.example', 'OPTIONS'));
    assert.equal(preflightAjeno.headers.get('Access-Control-Allow-Origin'), null);
    const preflightPropio = await handler(conOrigen('https://panel.example', 'OPTIONS'));
    assert.equal(preflightPropio.headers.get('Access-Control-Allow-Origin'), 'https://panel.example');
  } finally {
    if (previo === undefined) Deno.env.delete('CORS_ALLOWED_ORIGINS');
    else Deno.env.set('CORS_ALLOWED_ORIGINS', previo);
  }
});
