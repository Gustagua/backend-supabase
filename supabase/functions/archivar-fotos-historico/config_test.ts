import assert from 'node:assert/strict';
import { OPCIONES_POR_DEFECTO } from './archivador.ts';
import { leerLimites, opcionesDe, PRESUPUESTO_MAXIMO_MS, TOPE_MAXIMO } from './config.ts';

const env = (valores: Record<string, string>) => ({ get: (n: string) => valores[n] });

Deno.test('límites: valores por defecto, topes duros y basura ignorada', () => {
  const d = leerLimites(env({}));
  assert.equal(d.tope, OPCIONES_POR_DEFECTO.tope);
  assert.equal(d.presupuestoMs, OPCIONES_POR_DEFECTO.presupuestoMs);
  const l = leerLimites(env({ ARCHIVO_TOPE_POR_EJECUCION: '999999', ARCHIVO_PRESUPUESTO_MS: '9999999', ARCHIVO_MAX_ERRORES_SEGUIDOS: 'x' }));
  assert.equal(l.tope, TOPE_MAXIMO);
  assert.equal(l.presupuestoMs, PRESUPUESTO_MAXIMO_MS);
  assert.equal(l.maxErroresSeguidos, OPCIONES_POR_DEFECTO.maxErroresSeguidos);
  assert.equal(leerLimites(env({ ARCHIVO_TOPE_POR_EJECUCION: '0' })).tope, 1);
  assert.equal(leerLimites(env({ ARCHIVO_TOPE_POR_EJECUCION: '25' })).tope, 25);
});

Deno.test('opcionesDe: el límite del pedido solo baja el tope', () => {
  const l = leerLimites(env({ ARCHIVO_TOPE_POR_EJECUCION: '50' }));
  assert.equal(opcionesDe(l, true).dryRun, true);
  assert.equal(opcionesDe(l, false).tope, 50);
  assert.equal(opcionesDe(l, false, 10).tope, 10);
  assert.equal(opcionesDe(l, false, 500).tope, 50);
});
