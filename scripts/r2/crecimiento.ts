// Informe y alerta de crecimiento del bucket de fotos de R2 (issue #22, R2-13). SOLO LECTURA: una consulta GraphQL a la API de
// analítica de Cloudflare (`r2StorageAdaptiveGroups`); no toca el bucket ni la base.
//
//   CF_ACCOUNT_ID=… CF_API_TOKEN=… R2_BUCKET=… [R2_UMBRAL_GB=8] [SENTRY_DSN=…] \
//     deno run --allow-env --allow-net scripts/r2/crecimiento.ts [--solo-alerta]
//
// Qué hace:
//   - Pide el almacenamiento del bucket de los últimos `R2_DIAS_INFORME` días (default 30; Cloudflare permite hasta 31).
//   - Imprime el informe: GB (datos + metadatos) y objetos de hoy y del inicio de la ventana, y cuánto crecieron.
//   - Compara los GB de hoy con el umbral `R2_UMBRAL_GB`. Si lo supera, imprime la alerta, la manda a Sentry (si hay SENTRY_DSN) y sale
//     con código 1, así un job programado queda en rojo.
//   - `--solo-alerta`: no imprime el informe cuando todo está bien (para la corrida semanal; el informe es el de la mensual).
//
// Variables (ningún valor va al repo; el token y el DSN son secretos de quien corre el script o de los secrets del CI):
//   CF_ACCOUNT_ID    id de la cuenta de Cloudflare (obligatoria)
//   CF_API_TOKEN     token de API con el permiso «Account Analytics: Read» (obligatoria; solo lectura)
//   R2_BUCKET        nombre del bucket de fotos (obligatoria)
//   R2_UMBRAL_GB     umbral de alerta en GB (1 GB = 1.000.000.000 bytes). Lo fija Cristian: mientras no lo defina rige un valor
//                    PROVISORIO (UMBRAL_GB_PROVISORIO, 80 % de la capa gratuita de 10 GB de R2) y el informe lo dice.
//   R2_DIAS_INFORME  ventana del informe en días (1 a 31, default 30)
//   SENTRY_DSN, SENTRY_ENVIRONMENT, SENTRY_RELEASE   opcionales: adónde mandar la alerta (misma configuración que las Edge Functions)
//
// Códigos de salida: 0 todo bien · 1 umbral superado (alerta) · 2 configuración o consulta fallida.
import { createReporter } from '../../supabase/functions/_shared/error-reporter.ts';

export const ENDPOINT_GRAPHQL = 'https://api.cloudflare.com/client/v4/graphql';
/** Valor provisorio hasta que Cristian defina el umbral: 80 % de los 10 GB-mes gratis de R2 Standard. */
export const UMBRAL_GB_PROVISORIO = 8;
export const DIAS_INFORME_DEFAULT = 30;
export const DIAS_INFORME_MAX = 31;
const BYTES_POR_GB = 1_000_000_000;

export const CONSULTA = `query R2Almacenamiento($accountTag: string!, $startDate: Time, $endDate: Time, $bucketName: string) {
  viewer {
    accounts(filter: { accountTag: $accountTag }) {
      r2StorageAdaptiveGroups(
        limit: 10000
        filter: { datetime_geq: $startDate, datetime_leq: $endDate, bucketName: $bucketName }
        orderBy: [datetime_DESC]
      ) {
        max { objectCount payloadSize metadataSize }
        dimensions { datetime }
      }
    }
  }
}`;

export interface Muestra {
  /** ISO 8601 */
  fecha: string;
  objetos: number;
  /** payloadSize + metadataSize */
  bytes: number;
  bytesDatos: number;
  bytesMetadatos: number;
}

export interface Resumen {
  actual: Muestra;
  inicial: Muestra;
  /** Días reales entre las dos muestras (puede ser menos que la ventana pedida). */
  dias: number;
}

export interface Umbral {
  gb: number;
  /** true si es el valor por defecto porque nadie definió R2_UMBRAL_GB. */
  provisorio: boolean;
}

export class ErrorDeConfiguracion extends Error {}

export const aGb = (bytes: number): number => bytes / BYTES_POR_GB;

/** `R2_UMBRAL_GB` -> umbral. Vacío: el provisorio. Acepta coma decimal («8,5»). */
export function parsearUmbral(crudo: string | undefined | null): Umbral {
  const t = (crudo ?? '').trim();
  if (t === '') return { gb: UMBRAL_GB_PROVISORIO, provisorio: true };
  const n = Number(t.replace(',', '.'));
  if (!Number.isFinite(n) || n <= 0) {
    throw new ErrorDeConfiguracion(`R2_UMBRAL_GB tiene que ser un número de GB mayor que 0 (recibido: «${t}»).`);
  }
  return { gb: n, provisorio: false };
}

/** `R2_DIAS_INFORME` -> días (entero de 1 a 31). Vacío: 30. */
export function parsearDias(crudo: string | undefined | null): number {
  const t = (crudo ?? '').trim();
  if (t === '') return DIAS_INFORME_DEFAULT;
  const n = Number(t);
  if (!Number.isInteger(n) || n < 1 || n > DIAS_INFORME_MAX) {
    throw new ErrorDeConfiguracion(
      `R2_DIAS_INFORME tiene que ser un entero de 1 a ${DIAS_INFORME_MAX} (Cloudflare no deja consultar más; recibido: «${t}»).`
    );
  }
  return n;
}

const numero = (v: unknown): number => {
  const n = typeof v === 'string' ? Number(v) : typeof v === 'number' ? v : NaN;
  return Number.isFinite(n) ? n : 0;
};

/** Filas de la respuesta GraphQL (como vienen: más nuevas primero) -> muestras. Lanza si la forma no es la esperada. */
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
  const filas = cuentas[0]?.r2StorageAdaptiveGroups;
  if (!Array.isArray(filas)) throw new Error('La respuesta de Cloudflare no trae r2StorageAdaptiveGroups.');
  return filas
    .map((f: { max?: Record<string, unknown>; dimensions?: { datetime?: unknown } }): Muestra => {
      const datos = numero(f.max?.payloadSize);
      const meta = numero(f.max?.metadataSize);
      return {
        fecha: String(f.dimensions?.datetime ?? ''),
        objetos: numero(f.max?.objectCount),
        bytes: datos + meta,
        bytesDatos: datos,
        bytesMetadatos: meta,
      };
    })
    .filter((m) => m.fecha !== '' && !Number.isNaN(Date.parse(m.fecha)))
    .sort((a, b) => Date.parse(b.fecha) - Date.parse(a.fecha));
}

/** Muestras (más nuevas primero) -> la actual y la del inicio de la ventana. Lanza si no hay datos. */
export function resumir(muestras: Muestra[]): Resumen {
  if (muestras.length === 0) {
    throw new Error(
      'Cloudflare no devolvió datos de almacenamiento para esa ventana: revisá R2_BUCKET (nombre exacto) o si el bucket ya tiene objetos. Los datos pueden demorar unas horas.'
    );
  }
  const ordenadas = [...muestras].sort((a, b) => Date.parse(b.fecha) - Date.parse(a.fecha));
  const actual = ordenadas[0];
  const inicial = ordenadas[ordenadas.length - 1];
  const dias = Math.round((Date.parse(actual.fecha) - Date.parse(inicial.fecha)) / 86_400_000);
  return { actual, inicial, dias };
}

export interface Evaluacion {
  superado: boolean;
  /** GB actuales sobre el umbral, en %. */
  porcentaje: number;
}

export function evaluar(resumen: Resumen, umbral: Umbral): Evaluacion {
  const gb = aGb(resumen.actual.bytes);
  return { superado: gb > umbral.gb, porcentaje: (gb / umbral.gb) * 100 };
}

const f2 = (n: number) => n.toFixed(2);
const entero = (n: number) => Math.round(n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, '.');
const conSigno = (n: number, texto: string) => (n >= 0 ? `+${texto}` : `-${texto.replace('-', '')}`);

/** Mensaje de la alerta: qué pasa y qué hacer. */
export function mensajeAlerta(bucket: string, resumen: Resumen, umbral: Umbral): string {
  const gb = aGb(resumen.actual.bytes);
  return (
    `El bucket de R2 «${bucket}» ocupa ${f2(gb)} GB (${entero(resumen.actual.objetos)} objetos) y supera el umbral de ${f2(umbral.gb)} GB` +
    `${umbral.provisorio ? ' (valor provisorio: Cristian todavía no definió R2_UMBRAL_GB)' : ''}. ` +
    'Qué hacer: revisar el crecimiento con scripts/r2/inventario.sh y la política de retención de fotos (docs/ciclo-archivo-fotos.md); ' +
    'si el umbral ya no es el que se quiere, definir R2_UMBRAL_GB.'
  );
}

export function formatearInforme(bucket: string, resumen: Resumen, umbral: Umbral, evaluacion: Evaluacion): string {
  const { actual, inicial, dias } = resumen;
  const gb = aGb(actual.bytes);
  const gb0 = aGb(inicial.bytes);
  const dGb = gb - gb0;
  const dObj = actual.objetos - inicial.objetos;
  const pct = gb0 > 0 ? `${conSigno(dGb, f2((dGb / gb0) * 100).replace('-', ''))} %` : 'sin base de comparación';
  const L: string[] = [];
  L.push(`== Informe de crecimiento de R2: bucket ${bucket} ==`);
  L.push(`medido: ${actual.fecha}`);
  L.push(`almacenamiento_actual: ${f2(gb)} GB (datos ${f2(aGb(actual.bytesDatos))} GB + metadatos ${f2(aGb(actual.bytesMetadatos))} GB)`);
  L.push(`objetos_actual: ${entero(actual.objetos)}`);
  L.push(`hace_${dias}_dias (${inicial.fecha}): ${f2(gb0)} GB, ${entero(inicial.objetos)} objetos`);
  L.push(`crecimiento: ${conSigno(dGb, f2(Math.abs(dGb)))} GB (${pct}), ${conSigno(dObj, entero(Math.abs(dObj)))} objetos en ${dias} días`);
  L.push(
    `umbral: ${f2(umbral.gb)} GB${umbral.provisorio ? ' (PROVISORIO: lo define Cristian con R2_UMBRAL_GB)' : ''} — usado ${f2(evaluacion.porcentaje)} %`
  );
  L.push(evaluacion.superado ? `ALERTA: ${mensajeAlerta(bucket, resumen, umbral)}` : 'estado: ok (por debajo del umbral)');
  return L.join('\n');
}

export interface ParametrosConsulta {
  cuenta: string;
  token: string;
  bucket: string;
  desde: Date;
  hasta: Date;
  fetch?: typeof fetch;
}

/** Hace la consulta GraphQL. Nunca incluye el token en un error. */
export async function consultarAlmacenamiento(p: ParametrosConsulta): Promise<Muestra[]> {
  const doFetch = p.fetch ?? fetch;
  let res: Response;
  try {
    res = await doFetch(ENDPOINT_GRAPHQL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${p.token}` },
      body: JSON.stringify({
        query: CONSULTA,
        variables: {
          accountTag: p.cuenta,
          startDate: p.desde.toISOString(),
          endDate: p.hasta.toISOString(),
          bucketName: p.bucket,
        },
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
    const faltan = ['CF_ACCOUNT_ID', 'CF_API_TOKEN', 'R2_BUCKET'].filter((n) => !(env.get(n) ?? '').trim());
    if (faltan.length > 0) throw new ErrorDeConfiguracion(`Falta configurar: ${faltan.join(', ')} (ver el encabezado de scripts/r2/crecimiento.ts).`);
    const umbral = parsearUmbral(env.get('R2_UMBRAL_GB'));
    const dias = parsearDias(env.get('R2_DIAS_INFORME'));
    const bucket = env.get('R2_BUCKET')!.trim();
    const hasta = ahora();
    const desde = new Date(hasta.getTime() - dias * 86_400_000);

    const muestras = await consultarAlmacenamiento({
      cuenta: env.get('CF_ACCOUNT_ID')!.trim(),
      token: env.get('CF_API_TOKEN')!.trim(),
      bucket,
      desde,
      hasta,
      fetch: deps.fetch,
    });
    const resumen = resumir(muestras);
    const evaluacion = evaluar(resumen, umbral);

    if (evaluacion.superado) {
      const texto = mensajeAlerta(bucket, resumen, umbral);
      salida(formatearInforme(bucket, resumen, umbral, evaluacion));
      const reporter = createReporter({
        dsn: env.get('SENTRY_DSN'),
        environment: env.get('SENTRY_ENVIRONMENT'),
        release: env.get('SENTRY_RELEASE'),
        fetch: deps.fetch,
      });
      const enviada = await reporter.reportMessage(texto, {
        function: 'r2-crecimiento',
        extra: {
          gb: Number(aGb(resumen.actual.bytes).toFixed(3)),
          umbral_gb: umbral.gb,
          umbral_provisorio: umbral.provisorio,
          objetos: resumen.actual.objetos,
        },
      });
      salida(enviada ? 'alerta enviada a Sentry.' : 'alerta no enviada a Sentry (falta SENTRY_DSN o Sentry no la aceptó); queda en el código de salida 1.');
      return 1;
    }
    if (!soloAlerta) salida(formatearInforme(bucket, resumen, umbral, evaluacion));
    return 0;
  } catch (e) {
    error(`r2/crecimiento: ${e instanceof Error ? e.message : String(e)}`);
    return 2;
  }
}

if (import.meta.main) {
  Deno.exit(await ejecutar(Deno.args, { get: (n) => Deno.env.get(n) }));
}
