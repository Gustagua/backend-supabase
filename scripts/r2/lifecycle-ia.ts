// Regla de lifecycle «Infrequent Access» del histórico de fotos (issue #28, R2-11). POR DEFECTO SOLO INFORMA y la regla va DESACTIVADA.
//
// infra/r2/lifecycle-ia-historico.json es la configuración COMPLETA del bucket: `wrangler r2 bucket lifecycle set --file` (y el PUT de la
// API) REEMPLAZA todas las reglas. Por eso el archivo lleva también las que ya existen (abortar multipart a 7 días y la papelera de #27) y la
// regla nueva `ia-historico` con `enabled: false`, que pasa a Infrequent Access lo que tiene más de 120 días (más que los 90 + 30 del job
// de archivado). Solo conviene con más de 25 GB de histórico: por debajo IA sale más caro que Standard (se pierde la capa gratuita de 10 GB).
//
//   R2_BUCKET=<bucket> [R2_INVENTARIO=<csv>] \
//     deno run --allow-env --allow-read --allow-write --allow-run scripts/r2/lifecycle-ia.ts [--aplicar [--activar]] [--desactivar]
//
//   (sin opciones)         informe: valida el JSON, lista las reglas del bucket y mide el histórico. No cambia nada.
//   --aplicar              sube el archivo tal cual (la regla IA queda registrada pero DESACTIVADA).
//   --aplicar --activar    lo sube con la regla IA activada; se niega si el inventario no mide más del umbral.
//   --desactivar           saca solo la regla ia-historico (`lifecycle remove --id`) y deja las demás.
//
// Variables:
//   R2_BUCKET            bucket de las fotos (obligatoria)
//   R2_INVENTARIO        CSV de scripts/r2/inventario.sh (ruta;bytes;AAAA-MM-DD hh:mm:ss) para medir los GB con más de 120 días
//   IA_UMBRAL_GB         umbral de GB (1 GB = 1.000.000.000 bytes, como factura Cloudflare; default 25)
//   R2_CONFIRMO_APLICAR  tiene que valer el nombre del bucket para --aplicar y --desactivar
//   WRANGLER             comando de wrangler (default «npx wrangler»; ya autenticado, permiso «Workers R2 Storage Write»)
//   IA_ARCHIVO           JSON de la configuración (default infra/r2/lifecycle-ia-historico.json)
//
// Códigos de salida: 0 bien · 1 el JSON no cumple, wrangler falló o la regla no quedó · 2 uso · 3 faltó la confirmación o la medición.
// Aplicarla en el bucket real lo hace Cristian (o infra con su OK): ver infra/r2/README.md.

export const ID_IA = 'ia-historico';
export const ID_PAPELERA = 'papelera-historico';
export const PREFIJO_PAPELERA = '_papelera/';
/** El job de archivado actúa sobre fotos de más de 90 días (+30 de margen de sincronización): IA no puede esperar menos. */
export const MIN_DIAS_IA = 120;
export const UMBRAL_GB_DEFAULT = 25;
export const ARCHIVO_DEFAULT = 'infra/r2/lifecycle-ia-historico.json';
const SEGUNDOS_POR_DIA = 86400;
const BYTES_POR_GB = 1_000_000_000;

// deno-lint-ignore no-explicit-any
type Json = any;

const CLAVES_REGLA = [
  'id',
  'enabled',
  'conditions',
  'abortMultipartUploadsTransition',
  'deleteObjectsTransition',
  'storageClassTransitions',
];

function condicionValida(c: Json): boolean {
  if (!c || typeof c !== 'object') return false;
  if (c.type === 'Age') return Number.isInteger(c.maxAge) && c.maxAge > 0;
  if (c.type === 'Date') return typeof c.date === 'string' && !Number.isNaN(Date.parse(c.date));
  return false;
}

/** Valida el JSON contra el esquema de la API (PUT /accounts/{id}/r2/buckets/{bucket}/lifecycle) y las reglas de este issue. Devuelve los errores. */
export function validarConfig(cfg: Json): string[] {
  const e: string[] = [];
  if (!cfg || !Array.isArray(cfg.rules) || cfg.rules.length === 0) return ['falta «rules» (lista de reglas)'];
  const ids = new Set<string>();
  for (const [i, r] of cfg.rules.entries()) {
    const d = `regla ${i}${r?.id ? ` (${r.id})` : ''}`;
    if (typeof r?.id !== 'string' || r.id === '') e.push(`${d}: falta «id»`);
    else if (ids.has(r.id)) e.push(`${d}: «id» repetido`);
    else ids.add(r.id);
    if (typeof r?.enabled !== 'boolean') e.push(`${d}: «enabled» tiene que ser booleano`);
    if (typeof r?.conditions?.prefix !== 'string') e.push(`${d}: falta «conditions.prefix» (string; vacío = todo el bucket)`);
    for (const k of Object.keys(r ?? {})) if (!CLAVES_REGLA.includes(k)) e.push(`${d}: campo «${k}» fuera del esquema de la API`);
    for (const k of ['abortMultipartUploadsTransition', 'deleteObjectsTransition']) {
      if (r?.[k] !== undefined && !condicionValida(r[k]?.condition)) e.push(`${d}: «${k}.condition» inválida (type Age con maxAge entero en segundos, o Date)`);
    }
    if (r?.storageClassTransitions !== undefined) {
      if (!Array.isArray(r.storageClassTransitions)) e.push(`${d}: «storageClassTransitions» tiene que ser una lista`);
      else {
        for (const t of r.storageClassTransitions) {
          if (!condicionValida(t?.condition)) e.push(`${d}: transición con «condition» inválida`);
          if (t?.storageClass !== 'InfrequentAccess') e.push(`${d}: «storageClass» solo admite «InfrequentAccess» (no «STANDARD_IA», que es el nombre de la API S3)`);
        }
      }
    }
  }
  if (e.length) return e;
  const papelera = cfg.rules.find((r: Json) => r.id === ID_PAPELERA);
  if (!papelera || papelera.enabled !== true || papelera.conditions.prefix !== PREFIJO_PAPELERA) {
    e.push(`falta la regla ${ID_PAPELERA} activa con prefijo ${PREFIJO_PAPELERA}: «set» la borraría del bucket`);
  }
  if (!cfg.rules.some((r: Json) => r.abortMultipartUploadsTransition)) {
    e.push('falta una regla que aborte multipart incompletos: «set» borra la que R2 trae por defecto (7 días)');
  }
  const ia = cfg.rules.find((r: Json) => r.id === ID_IA);
  if (!ia) e.push(`falta la regla ${ID_IA}`);
  else {
    if (ia.enabled !== false) e.push(`la regla ${ID_IA} del archivo versionado tiene que estar desactivada (enabled: false); se activa con --activar`);
    const t = ia.storageClassTransitions;
    if (!Array.isArray(t) || t.length !== 1 || t[0].condition?.type !== 'Age') e.push(`${ID_IA} tiene que llevar una sola transición por edad (Age) a InfrequentAccess`);
    else if (t[0].condition.maxAge < MIN_DIAS_IA * SEGUNDOS_POR_DIA) e.push(`${ID_IA} tiene que esperar al menos ${MIN_DIAS_IA} días (${MIN_DIAS_IA * SEGUNDOS_POR_DIA} s): el job de archivado actúa sobre fotos de más de 90 días`);
    if (ia.deleteObjectsTransition) e.push(`${ID_IA} solo cambia de clase: no puede borrar`);
  }
  return e;
}

/** Días de la transición a IA del archivo (ya validado). */
export function diasIa(cfg: Json): number {
  const ia = cfg.rules.find((r: Json) => r.id === ID_IA);
  return ia.storageClassTransitions[0].condition.maxAge / SEGUNDOS_POR_DIA;
}

/** Copia de la configuración con la regla IA activada. No modifica la original. */
export function activarRegla(cfg: Json): Json {
  const copia = structuredClone(cfg);
  copia.rules.find((r: Json) => r.id === ID_IA).enabled = true;
  return copia;
}

/** GB (decimales) de los objetos del inventario con fecha anterior a `hoy - dias`, sin contar la papelera. Ignora las líneas con otro formato. */
export function medirGb(csv: string, dias: number, hoy: Date): number {
  const corte = new Date(hoy.getTime() - dias * SEGUNDOS_POR_DIA * 1000).toISOString().slice(0, 10);
  let bytes = 0;
  for (const linea of csv.split('\n')) {
    const p = linea.replace(/\r$/, '').split(';');
    if (p.length < 3 || !/^\d+$/.test(p[1]) || !/^\d{4}-\d{2}-\d{2}/.test(p[2])) continue;
    if (p[0].startsWith(PREFIJO_PAPELERA)) continue;
    if (p[2].slice(0, 10) < corte) bytes += Number(p[1]);
  }
  return bytes / BYTES_POR_GB;
}

export interface Deps {
  /** Corre wrangler con estos argumentos (ya sin el comando base). */
  wrangler(args: string[]): Promise<{ code: number; out: string }>;
  leer(ruta: string): string;
  escribirTemp(texto: string): string;
  borrar(ruta: string): void;
  ahora(): Date;
  log(linea: string): void;
  err(linea: string): void;
}

export async function ejecutar(args: string[], env: { get(n: string): string | undefined }, d: Deps): Promise<number> {
  let aplicar = false, activar = false, desactivar = false;
  for (const a of args) {
    if (a === '--aplicar') aplicar = true;
    else if (a === '--activar') activar = true;
    else if (a === '--desactivar') desactivar = true;
    else {
      d.err(`opción desconocida: ${a}`);
      return 2;
    }
  }
  if (activar && !aplicar) return d.err('--activar va junto con --aplicar'), 2;
  if (desactivar && aplicar) return d.err('--desactivar no se combina con --aplicar'), 2;
  const bucket = env.get('R2_BUCKET') ?? '';
  if (bucket === '') return d.err('falta R2_BUCKET (el bucket de las fotos)'), 2;
  if (!/^[a-z0-9][a-z0-9-]*[a-z0-9]$/.test(bucket)) return d.err('R2_BUCKET no es un nombre de bucket válido'), 2;
  const umbralTxt = env.get('IA_UMBRAL_GB') ?? String(UMBRAL_GB_DEFAULT);
  if (!/^\d+$/.test(umbralTxt)) return d.err('IA_UMBRAL_GB tiene que ser un número entero'), 2;
  const umbral = Number(umbralTxt);
  const archivo = env.get('IA_ARCHIVO') ?? ARCHIVO_DEFAULT;

  // 1. el archivo cumple el esquema de la API y las reglas de este issue
  let cfg: Json;
  try {
    cfg = JSON.parse(d.leer(archivo));
  } catch (x) {
    return d.err(`no pude leer ${archivo} como JSON: ${(x as Error).message}`), 1;
  }
  const errores = validarConfig(cfg);
  if (errores.length) {
    d.err(`${archivo} no cumple:`);
    for (const m of errores) d.err(`  - ${m}`);
    return 1;
  }
  const dias = diasIa(cfg);
  d.log(`bucket: ${bucket}`);
  d.log(`archivo: ${archivo} (esquema válido)`);
  d.log(`regla: ${ID_IA} — pasa a Infrequent Access lo que tiene más de ${dias} días (hoy en el archivo: desactivada)`);

  // 2. reglas actuales del bucket
  const actual = await d.wrangler(['r2', 'bucket', 'lifecycle', 'list', bucket]);
  if (actual.code !== 0) return d.err('no pude leer las reglas del bucket (¿wrangler autenticado?):'), d.err(actual.out), 1;
  d.log('--- reglas actuales ---');
  d.log(actual.out.trimEnd());
  d.log('-----------------------');
  d.log('OJO: aplicar el archivo REEMPLAZA todas las reglas. Si arriba hay una regla que el archivo no trae, agregala al JSON antes de aplicar.');

  // 3. medición del histórico (lo que pasaría a IA)
  let gb: number | null = null;
  const inv = env.get('R2_INVENTARIO');
  if (inv) {
    try {
      gb = medirGb(d.leer(inv), dias, d.ahora());
    } catch (x) {
      return d.err(`no pude leer R2_INVENTARIO=${inv}: ${(x as Error).message}`), 2;
    }
    d.log(`medición: ${gb.toFixed(2)} GB con más de ${dias} días (sin contar ${PREFIJO_PAPELERA}); umbral ${umbral} GB`);
    d.log(gb > umbral ? 'supera el umbral: IA conviene' : 'NO supera el umbral: IA saldría más caro que Standard, no la actives');
  } else {
    d.log('medición: sin R2_INVENTARIO no sé cuántos GB de histórico hay (scripts/r2/inventario.sh)');
  }
  const supera = gb !== null && gb > umbral;

  const confirmar = (que: string): boolean => {
    if (env.get('R2_CONFIRMO_APLICAR') === bucket) return true;
    d.err(`para ${que} repetí el nombre del bucket: R2_CONFIRMO_APLICAR=${bucket}`);
    return false;
  };

  if (desactivar) {
    if (!confirmar('--desactivar')) return 3;
    const r = await d.wrangler(['r2', 'bucket', 'lifecycle', 'remove', bucket, '--id', ID_IA]);
    if (r.code !== 0) return d.err(r.out), 1;
    d.log(`regla ${ID_IA} sacada. Lo que ya pasó a IA sigue en IA (ver el rollback de infra/r2/README.md).`);
    return 0;
  }
  if (!aplicar) {
    d.log(`MODO INFORME: no se cambió nada. Para subir el archivo: R2_CONFIRMO_APLICAR=${bucket} … --aplicar [--activar]`);
    return 0;
  }
  if (!confirmar('--aplicar')) return 3;
  if (activar) {
    if (gb === null) return d.err('no activo la regla sin medir el histórico: pasá R2_INVENTARIO'), 3;
    if (!supera) return d.err(`no activo la regla: ${gb.toFixed(2)} GB no superan el umbral de ${umbral} GB`), 3;
  }
  const tmp = d.escribirTemp(JSON.stringify(activar ? activarRegla(cfg) : cfg, null, 2) + '\n');
  try {
    const s = await d.wrangler(['r2', 'bucket', 'lifecycle', 'set', bucket, '--file', tmp]);
    if (s.code !== 0) return d.err(s.out), 1;
  } finally {
    d.borrar(tmp);
  }
  const despues = await d.wrangler(['r2', 'bucket', 'lifecycle', 'list', bucket]);
  if (despues.code !== 0) return d.err('subí la configuración pero no pude volver a leerla:'), d.err(despues.out), 1;
  if (!despues.out.includes(ID_IA)) return d.err('subí la configuración pero la regla no aparece en la lista: revisala en el panel de Cloudflare'), 1;
  d.log(activar
    ? `regla ${ID_IA} ACTIVA: lo que tiene más de ${dias} días pasa a Infrequent Access (puede tardar hasta 24 h).`
    : `regla ${ID_IA} registrada DESACTIVADA.`);
  return 0;
}

function depsReales(wranglerCmd: string[]): Deps {
  const dec = new TextDecoder();
  return {
    async wrangler(args) {
      const [cmd, ...base] = wranglerCmd;
      const r = await new Deno.Command(cmd, { args: [...base, ...args], stdout: 'piped', stderr: 'piped' }).output();
      return { code: r.code, out: dec.decode(r.stdout) + dec.decode(r.stderr) };
    },
    leer: (ruta) => Deno.readTextFileSync(ruta),
    escribirTemp(texto) {
      const ruta = Deno.makeTempFileSync({ suffix: '.json' });
      Deno.writeTextFileSync(ruta, texto);
      return ruta;
    },
    borrar: (ruta) => Deno.removeSync(ruta),
    ahora: () => new Date(),
    log: (l) => console.log(l),
    err: (l) => console.error(l),
  };
}

if (import.meta.main) {
  const w = (Deno.env.get('WRANGLER') ?? 'npx wrangler').split(/\s+/).filter(Boolean);
  Deno.exit(await ejecutar(Deno.args, { get: (n) => Deno.env.get(n) }, depsReales(w)));
}
