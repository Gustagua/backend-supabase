// Límites del archivado, de las variables de entorno de la función. Puro (recibe el entorno) para poder probarlo.
import { OPCIONES_POR_DEFECTO, type Opciones } from './archivador.ts';

/** Tope duro de fotos por ejecución, pida lo que pida el cuerpo. */
export const TOPE_MAXIMO = 1000;
/** La Edge Function corta a los 150 s: el presupuesto nunca pasa de acá. */
export const PRESUPUESTO_MAXIMO_MS = 120_000;

function entero(valor: string | undefined, porDefecto: number, minimo: number, maximo: number): number {
  const n = Number(valor);
  if (valor === undefined || valor.trim() === '' || !Number.isFinite(n)) return porDefecto;
  return Math.min(maximo, Math.max(minimo, Math.floor(n)));
}

export interface LimitesArchivado {
  readonly tope: number;
  readonly presupuestoMs: number;
  readonly maxErroresSeguidos: number;
  readonly maxFilasPlan: number;
  readonly maxReanudar: number;
}

export function leerLimites(env: { get(nombre: string): string | undefined }): LimitesArchivado {
  const d = OPCIONES_POR_DEFECTO;
  return {
    tope: entero(env.get('ARCHIVO_TOPE_POR_EJECUCION'), d.tope, 1, TOPE_MAXIMO),
    presupuestoMs: entero(env.get('ARCHIVO_PRESUPUESTO_MS'), d.presupuestoMs, 5_000, PRESUPUESTO_MAXIMO_MS),
    maxErroresSeguidos: entero(env.get('ARCHIVO_MAX_ERRORES_SEGUIDOS'), d.maxErroresSeguidos, 1, 50),
    maxFilasPlan: entero(env.get('ARCHIVO_MAX_FILAS_PLAN'), d.maxFilasPlan, 100, 20_000),
    maxReanudar: entero(env.get('ARCHIVO_MAX_REANUDAR'), d.maxReanudar, 0, 500),
  };
}

export function opcionesDe(limites: LimitesArchivado, dryRun: boolean, limitePedido?: number): Opciones {
  return {
    dryRun,
    // El cuerpo puede bajar el tope, nunca subirlo por encima del de la función.
    tope: limitePedido === undefined ? limites.tope : Math.min(limitePedido, limites.tope),
    presupuestoMs: limites.presupuestoMs,
    maxErroresSeguidos: limites.maxErroresSeguidos,
    maxFilasPlan: limites.maxFilasPlan,
    maxReanudar: limites.maxReanudar,
  };
}
