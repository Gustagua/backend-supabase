// Prueba del archivado del histórico (backend-supabase#27) contra un bucket de PRUEBA de R2: corre el mismo código de la Edge
// Function (R2Archivo + ejecutar) con una base en memoria. Es la prueba que no se puede hacer en el check: el check usa un R2
// falso. Se corre a mano, una vez por token/bucket, y NO toca la base de nadie.
//
//   deno run --allow-env --allow-net scripts/r2/prueba-archivado.ts
//
// Variables de entorno (las carga quien corre la prueba en su shell; ningún valor va al repo): R2_ACCOUNT_ID, R2_BUCKET (el bucket de
// PRUEBA), R2_ARCHIVO_ACCESS_KEY_ID y R2_ARCHIVO_SECRET_ACCESS_KEY (el token del archivado) y R2_PRUEBA_CONFIRMO (el mismo nombre del bucket).
//
// Reglas de seguridad: el nombre del bucket tiene que terminar en `-prueba`, `-test` o `-dev`, y R2_PRUEBA_CONFIRMO tiene que ser ese
// mismo nombre. Solo escribe y borra bajo `prueba-archivado/<fecha>/` y `_papelera/prueba-archivado/<fecha>/`, y limpia todo al terminar.
// Sirve también para confirmar que el token del archivado tiene los permisos justos (leer, copiar, borrar) y que R2 respeta el COPY.
//
// Qué verifica: (1) las fotos a archivar quedan en `_papelera/` con el mismo tamaño y su original desaparece; (2) la conservada y un
// objeto ajeno no se tocan; (3) una segunda corrida no cambia nada; (4) si la conservada no está, no se borra nada.
import { ejecutar, type FilaPlan, OPCIONES_POR_DEFECTO } from '../../supabase/functions/archivar-fotos-historico/archivador.ts';
import {
  clavePapelera,
  createR2ArchivoFromEnv,
  type R2Archivo,
  type R2ArchivoConfig,
} from '../../supabase/functions/archivar-fotos-historico/r2_archivo.ts';
import { ORIGEN, RepoFalso } from '../../supabase/functions/archivar-fotos-historico/testing.ts';
import { encodePath, signedHeadersFor, sha256Hex } from '../../supabase/functions/sign-upload/providers/sigv4.ts';

export interface Paso {
  readonly nombre: string;
  readonly ok: boolean;
  readonly detalle?: string;
}

export function bucketDePrueba(nombre: string): boolean {
  return /-(prueba|test|dev)$/.test(nombre);
}

/** Sube un objeto de prueba con el mismo token del archivado (PUT firmado con el hash del cuerpo). */
async function subir(c: R2ArchivoConfig, clave: string, cuerpo: string, fetchFn: typeof fetch, now: () => Date) {
  const path = encodePath(`/${c.bucket}/${clave}`);
  const hash = await sha256Hex(cuerpo);
  const headers = await signedHeadersFor({
    method: 'PUT',
    host: c.host,
    path,
    region: c.region,
    accessKeyId: c.accessKeyId!,
    secretAccessKey: c.secretAccessKey!,
    now: now(),
    payloadHash: hash,
  });
  const res = await fetchFn(`https://${c.host}${path}`, { method: 'PUT', headers, body: cuerpo });
  await res.body?.cancel();
  if (!res.ok) throw new Error(`PUT de prueba respondió ${res.status} (¿el token puede escribir en el bucket?)`);
}

export async function probar(
  config: R2ArchivoConfig,
  r2: R2Archivo,
  opciones: { fetchFn?: typeof fetch; now?: () => Date; ahora?: Date } = {},
): Promise<Paso[]> {
  const fetchFn = opciones.fetchFn ?? fetch;
  const now = opciones.now ?? (() => new Date());
  const pasos: Paso[] = [];
  const marcar = (nombre: string, ok: boolean, detalle?: string) => pasos.push({ nombre, ok, detalle });

  const base = `prueba-archivado/${(opciones.ahora ?? new Date()).toISOString().replace(/[:.]/g, '-')}`;
  const k = { conservada: `${base}/conservada.jpg`, a1: `${base}/a1.jpg`, a2: `${base}/a2.jpg`, ajeno: `${base}/ajeno.jpg` };
  const cuerpo = (n: number) => 'x'.repeat(n); // ASCII: un byte por carácter
  const tam = { conservada: 1500, a1: 2500, a2: 3500, ajeno: 99 };
  const limpiar = async () => {
    for (const clave of Object.values(k)) {
      await r2.delete(clave).catch(() => {});
      await r2.delete(clavePapelera(clave)).catch(() => {});
    }
  };

  try {
    for (const [n, clave] of Object.entries(k)) await subir(config, clave, cuerpo(tam[n as keyof typeof tam]), fetchFn, now);
    marcar('subir 4 objetos de prueba', true);

    const repo = new RepoFalso([
      { id: 1, clave: k.conservada, bytes: tam.conservada },
      { id: 2, clave: k.a1, bytes: tam.a1 },
      { id: 3, clave: k.a2, bytes: tam.a2 },
    ]);
    const f = (imagen_id: number, accion: FilaPlan['accion']): FilaPlan => ({
      imagen_id,
      reporte_id: imagen_id * 10,
      piscina_id: 1,
      semana: '2026-06-01',
      accion,
      motivo: accion === 'archivar' ? 'otra_foto_conservada_en_la_semana' : 'mas_reciente_de_la_semana',
      imagen_id_conservada: 1,
      criterio: 'mas_reciente',
    });
    repo.plan = [f(1, 'conservar'), f(2, 'archivar'), f(3, 'archivar')];
    const deps = { repo, r2, origen: ORIGEN };
    const real = { ...OPCIONES_POR_DEFECTO, dryRun: false };

    // Conservada ausente: no se borra nada.
    await r2.delete(k.conservada);
    const sinConservada = await ejecutar(deps, real);
    const intactos = (await r2.head(k.a1))?.bytes === tam.a1 && (await r2.head(k.a2))?.bytes === tam.a2;
    marcar('sin la foto conservada no se borra nada', sinConservada.archivadas === 0 && intactos,
      `archivadas=${sinConservada.archivadas}, omitidas=${sinConservada.omitidas}`);
    await subir(config, k.conservada, cuerpo(tam.conservada), fetchFn, now);
    // Una semana omitida no vuelve a salir del plan hasta que se borra su registro `omitida` (como haría un admin en la base real).
    repo.log.splice(0);

    const r = await ejecutar(deps, real);
    marcar('primera corrida: archiva las dos fotos', r.archivadas === 2 && r.errores === 0, `archivadas=${r.archivadas}, errores=${r.errores}`);
    for (const n of ['a1', 'a2'] as const) {
      const original = await r2.head(k[n]);
      const copia = await r2.head(clavePapelera(k[n]));
      marcar(`${n}: el original se borró y la copia quedó en la papelera con el mismo tamaño`, original === null && copia?.bytes === tam[n],
        `original=${original?.bytes ?? 'ausente'}, copia=${copia?.bytes ?? 'ausente'}`);
    }
    marcar('la conservada y el objeto ajeno no se tocaron',
      (await r2.head(k.conservada))?.bytes === tam.conservada && (await r2.head(k.ajeno))?.bytes === tam.ajeno);

    const foto = JSON.stringify([...repo.fotos.entries()]);
    const r2da = await ejecutar(deps, real);
    marcar('segunda corrida: no cambia nada', r2da.archivadas === 0 && r2da.errores === 0 && JSON.stringify([...repo.fotos.entries()]) === foto,
      `archivadas=${r2da.archivadas}`);
  } catch (error) {
    marcar('la prueba terminó sin excepciones', false, error instanceof Error ? error.message : String(error));
  } finally {
    await limpiar();
    marcar('limpieza: se borró todo lo de prueba', (await Promise.all(Object.values(k).map((c) => r2.head(c).catch(() => 'x')))).every((h) => h === null));
  }
  return pasos;
}

if (import.meta.main) {
  const bucket = Deno.env.get('R2_BUCKET') ?? '';
  if (!bucketDePrueba(bucket) || Deno.env.get('R2_PRUEBA_CONFIRMO') !== bucket) {
    console.error('Solo corre en un bucket de PRUEBA: R2_BUCKET termina en -prueba, -test o -dev y R2_PRUEBA_CONFIRMO repite su nombre.');
    Deno.exit(2);
  }
  const r2 = createR2ArchivoFromEnv();
  if (!r2.isAvailable()) {
    console.error('Faltan R2_ACCOUNT_ID, R2_BUCKET, R2_ARCHIVO_ACCESS_KEY_ID o R2_ARCHIVO_SECRET_ACCESS_KEY.');
    Deno.exit(2);
  }
  const accountId = Deno.env.get('R2_ACCOUNT_ID');
  const config: R2ArchivoConfig = {
    accessKeyId: Deno.env.get('R2_ARCHIVO_ACCESS_KEY_ID'),
    secretAccessKey: Deno.env.get('R2_ARCHIVO_SECRET_ACCESS_KEY'),
    bucket,
    region: Deno.env.get('R2_REGION') || 'auto',
    host: Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`,
    fetchTimeoutMs: 15_000,
  };
  const pasos = await probar(config, r2);
  for (const p of pasos) console.log(`${p.ok ? 'ok    ' : 'FALLÓ '} ${p.nombre}${p.detalle ? ` (${p.detalle})` : ''}`);
  const fallos = pasos.filter((p) => !p.ok).length;
  console.log(fallos === 0 ? `\n${pasos.length} pasos ok` : `\n${fallos} de ${pasos.length} pasos fallaron`);
  Deno.exit(fallos === 0 ? 0 : 1);
}
