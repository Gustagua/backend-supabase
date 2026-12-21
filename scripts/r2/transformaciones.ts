// Aviso de uso de Cloudflare Image Transformations (issue #90, origen front-pileteria-supervisores-web#9). SOLO LECTURA: una consulta
// GraphQL a la API de analítica de Cloudflare (`imagesUniqueTransformationsAccumulatedSinceStartOfMonth`, dataset de cuenta); no toca
// nada de Cloudflare ni de la base.
//
//   CF_ACCOUNT_ID=… CF_API_TOKEN=… [CF_TRANSFORMACIONES_UMBRAL=4000] [SENTRY_DSN=…] \
//     deno run --allow-env --allow-net scripts/r2/transformaciones.ts [--solo-alerta]
//
// Qué hace:
//   - Pide cuántas transformaciones ÚNICAS lleva la cuenta en el mes en curso (el mismo conteo que factura Cloudflare: cada combinación de
//     imagen de origen y parámetros cuenta una vez por mes calendario; `format` y `quality` no cuentan).
//   - Imprime el informe: transformaciones del mes, tope gratis (5.000), umbral y % del tope.
//   - Si el conteo llega al umbral (`>=`), imprime la alerta, la manda a Sentry (si hay SENTRY_DSN) y sale con código 1.
//   - `--solo-alerta`: no imprime el informe cuando todo está bien.
//
// Variables (ningún valor va al repo):
//   CF_ACCOUNT_ID, CF_API_TOKEN   las mismas que `crecimiento.ts` (token «Account Analytics: Read», solo lectura). Obligatorias.
//   CF_TRANSFORMACIONES_UMBRAL    umbral de alerta (entero > 0). Sin definirla rige UMBRAL_TRANSFORMACIONES (4.000: el 80 % de las 5.000
//                                 gratis del mes, decisión de Cristian del 21/12/2026, igual criterio que «Umbral R2»).
//   SENTRY_DSN, SENTRY_ENVIRONMENT, SENTRY_RELEASE   opcionales: adónde mandar la alerta.
//
// Códigos de salida: 0 bajo el umbral · 1 umbral alcanzado (alerta) · 2 configuración o consulta fallida.
import { createReporter } from '../../supabase/functions/_shared/error-reporter.ts';

export const ENDPOINT_GRAPHQL = 'https://api.cloudflare.com/client/v4/graphql';
/** Transformaciones únicas gratis por mes en el plan Free de Cloudflare Images. */
export const TOPE_GRATIS = 5000;
/** Umbral por defecto (decisión de Cristian, 21/12/2026): 80 % del tope gratis. */
export const UMBRAL_TRANSFORMACIONES = 4000;

export const CONSULTA = `query TransformacionesUnicas($accountTag: string!, $desde: Date, $hasta: Date) {
  viewer {
    accounts(filter: { accountTag: $accountTag }) {
      imagesUniqueTransformationsAccumulatedSinceStartOfMonth(
        limit: 40
        filter: { date_geq: $desde, date_leq: $hasta }
        orderBy: [date_DESC]
      ) {
        date
        transformations
      }
    }
  }
}`;

export interface Muestra {
  /** AAAA-MM-DD */
  fecha: string;
  /** Únicas acumuladas desde el inicio del mes hasta esa fecha. */
  transformaciones: number;
}

export interface Evaluacion {
  superado: boolean;
  /** Transformaciones del mes sobre el tope gratis, en %. */
  porcentajeDelTope: number;
}

export class ErrorDeConfiguracion extends Error {}

/** `CF_TRANSFORMACIONES_UMBRAL` -> entero > 0. Vacío: `UMBRAL_TRANSFORMACIONES`. Acepta «4.000». */
export function parsearUmbral(crudo: string | undefined | null): number {
  const t = (crudo ?? '').trim();
  if (t === '') return UMBRAL_TRANSFORMACIONES;
  const n = Number(t.replace(/\.(?=\d{3}(\D|$))/g, ''));
  if (!Number.isInteger(n) || n <= 0) {
    throw new ErrorDeConfiguracion(`CF_TRANSFORMACIONES_UMBRAL tiene que ser un entero mayor que 0 (recibido: «${t}»).`);
  }
  return n;
}

const numero = (v: unknown): number => {
  const n = typeof v === 'string' ? Number(v) : typeof v === 'number' ? v : NaN;
  return Number.isFinite(n) ? n : 0;
};

/** Respuesta GraphQL -> muestras (la más nueva primero). Lanza si la forma no es la esperada. */
export function extraerMuestras(respuesta: unknown): Muestra[] {
  // deno-lint-ignore no-explicit-any
  const r = respuesta as any;
  if (Array.isArray(r?.errors) && r.errors.length > 0) {
    const msg = r.errors.map((e: { message?: unknown }) => String(e?.message ?? 'error sin mensaje')).join('; ');
    throw new Error(`Cloudflare respondió con errores: ${msg.slice(0, 300)}`);
  }
  const cuentas = r?.data?.viewer?.accounts;
  if (!Array.isArray(cuentas) || cuentas.length === 0) {
    throw new Error('La respuesta de Cloudflare no trae la cuenta: revisá CF_ACCOUNT_ID y que el token tenga «Account Analytics: Read».');
  }
  const filas = cuentas[0]?.imagesUniqueTransformationsAccumulatedSinceStartOfMonth;
  if (!Array.isArray(filas)) throw new Error('La respuesta de Cloudflare no trae imagesUniqueTransformationsAccumulatedSinceStartOfMonth.');
  return filas
    .map((f: { date?: unknown; transformations?: unknown }): Muestra => ({
      fecha: String(f?.date ?? ''),
      transformaciones: numero(f?.transformations),
    }))
    .filter((m) => m.fecha !== '' && !Number.isNaN(Date.parse(m.fecha)))
    .sort((a, b) => Date.parse(b.fecha) - Date.parse(a.fecha));
}

/**
 * Muestras -> la del mes en curso. Sin ninguna (el mes recién empieza o no se usó): 0 transformaciones, no un error.
 * Se ignoran las de un mes anterior a `ahora` (la ventana de la consulta puede cruzar el cambio de mes).
 */
export function delMes(muestras: Muestra[], ahora: Date): Muestra {
  const mes = ahora.toISOString().slice(0, 7);
  const delMes = muestras.filter((m) => m.fecha.slice(0, 7) === mes);
  if (delMes.length === 0) return { fecha: ahora.toISOString().slice(0, 10), transformaciones: 0 };
  return delMes.reduce((a, b) => (Date.parse(b.fecha) > Date.parse(a.fecha) ? b : a));
}

export function evaluar(muestra: Muestra, umbral: number): Evaluacion {
  return { superado: muestra.transformaciones >= umbral, porcentajeDelTope: (muestra.transformaciones / TOPE_GRATIS) * 100 };
}

const entero = (n: number) => Math.round(n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, '.');

/** Mensaje de la alerta: qué pasa y qué hacer. */
export function mensajeAlerta(muestra: Muestra, umbral: number): string {
  const resta = Math.max(TOPE_GRATIS - muestra.transformaciones, 0);
  return (
    `Las Image Transformations de Cloudflare van en ${entero(muestra.transformaciones)} únicas este mes (aviso desde ${entero(umbral)}; tope gratis ${entero(TOPE_GRATIS)}, ` +
    `quedan ${entero(resta)}). Al pasar el tope, las miniaturas nuevas devuelven el error 9422 y la web muestra la foto original. ` +
    'Qué hacer: revisar si algo genera tamaños de más (docs/miniaturas-fotos.md del repo de la web de supervisores) o decidir pasar a un plan pago de Images; ' +
    'el conteo se reinicia el primer día del mes.'
  );
}

export function formatearInforme(muestra: Muestra, umbral: number, evaluacion: Evaluacion): string {
  const L: string[] = [];
  L.push('== Uso de Cloudflare Image Transformations ==');
  L.push(`medido: ${muestra.fecha}`);
  L.push(`transformaciones_unicas_del_mes: ${entero(muestra.transformaciones)} de ${entero(TOPE_GRATIS)} gratis (${evaluacion.porcentajeDelTope.toFixed(1)} %)`);
  L.push(`umbral_de_aviso: ${entero(umbral)}`);
  L.push(evaluacion.superado ? `ALERTA: ${mensajeAlerta(muestra, umbral)}` : 'estado: ok (por debajo del umbral)');
  return L.join('\n');
}

export interface ParametrosConsulta {
  cuenta: string;
  token: string;
  desde: Date;
  hasta: Date;
  fetch?: typeof fetch;
}

const dia = (d: Date) => d.toISOString().slice(0, 10);

/** Hace la consulta GraphQL. Nunca incluye el token en un error. */
export async function consultarTransformaciones(p: ParametrosConsulta): Promise<Muestra[]> {
  const doFetch = p.fetch ?? fetch;
  let res: Response;
  try {
    res = await doFetch(ENDPOINT_GRAPHQL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${p.token}` },
      body: JSON.stringify({
        query: CONSULTA,
        variables: { accountTag: p.cuenta, desde: dia(p.desde), hasta: dia(p.hasta) },
      }),
    });
  } catch (e) {
    throw new Error(`No se pudo llamar a Cloudflare: ${e instanceof Error ? e.message : String(e)}`);
  }
  if (!res.ok) {
    await res.body?.cancel();
    const pista = res.status === 401 || res.status === 403 ? ' (revisá CF_API_TOKEN: necesita «Account Analytics: Read»)' : '';
    throw new Error(`Cloudflare respondió HTTP ${res.status}${pista}.`);
  }
  let cuerpo: unknown;
  try {
    cuerpo = await res.json();
  } catch {
    throw new Error('Cloudflare respondió algo que no es JSON.');
  }
  return extraerMuestras(cuerpo);
}

export interface Entorno {
  get(nombre: string): string | undefined;
}

export interface Dependencias {
  fetch?: typeof fetch;
  ahora?: () => Date;
  salida?: (texto: string) => void;
  error?: (texto: string) => void;
}

/** Corrida completa. Devuelve el código de salida (0, 1 o 2). */
export async function ejecutar(args: string[], env: Entorno, deps: Dependencias = {}): Promise<number> {
  const salida = deps.salida ?? ((t: string) => console.log(t));
  const error = deps.error ?? ((t: string) => console.error(t));
  const ahora = deps.ahora ?? (() => new Date());
  try {
    const soloAlerta = args.includes('--solo-alerta');
    const desconocidos = args.filter((a) => a !== '--solo-alerta');
    if (desconocidos.length > 0) throw new ErrorDeConfiguracion(`Argumento desconocido: ${desconocidos.join(' ')}. Solo existe --solo-alerta.`);
    const faltan = ['CF_ACCOUNT_ID', 'CF_API_TOKEN'].filter((n) => !(env.get(n) ?? '').trim());
    if (faltan.length > 0) throw new ErrorDeConfiguracion(`Falta configurar: ${faltan.join(', ')} (ver el encabezado de scripts/r2/transformaciones.ts).`);
    const umbral = parsearUmbral(env.get('CF_TRANSFORMACIONES_UMBRAL'));
    const hasta = ahora();
    // Desde 7 días atrás alcanza para dar con la última fecha del mes; delMes descarta lo del mes anterior.
    const desde = new Date(hasta.getTime() - 7 * 86_400_000);

    const muestras = await consultarTransformaciones({
      cuenta: env.get('CF_ACCOUNT_ID')!.trim(),
      token: env.get('CF_API_TOKEN')!.trim(),
      desde,
      hasta,
      fetch: deps.fetch,
    });
    const muestra = delMes(muestras, hasta);
    const evaluacion = evaluar(muestra, umbral);

    if (evaluacion.superado) {
      const texto = mensajeAlerta(muestra, umbral);
      salida(formatearInforme(muestra, umbral, evaluacion));
      const reporter = createReporter({
        dsn: env.get('SENTRY_DSN'),
        environment: env.get('SENTRY_ENVIRONMENT'),
        release: env.get('SENTRY_RELEASE'),
        fetch: deps.fetch,
      });
      const enviada = await reporter.reportMessage(texto, {
        function: 'cf-transformaciones',
        extra: { transformaciones: muestra.transformaciones, umbral, tope_gratis: TOPE_GRATIS },
      });
      salida(enviada ? 'alerta enviada a Sentry.' : 'alerta no enviada a Sentry (falta SENTRY_DSN o Sentry no la aceptó); queda en el código de salida 1.');
      return 1;
    }
    if (!soloAlerta) salida(formatearInforme(muestra, umbral, evaluacion));
    return 0;
  } catch (e) {
    error(`r2/transformaciones: ${e instanceof Error ? e.message : String(e)}`);
    return 2;
  }
}

if (import.meta.main) {
  Deno.exit(await ejecutar(Deno.args, { get: (n) => Deno.env.get(n) }));
}
