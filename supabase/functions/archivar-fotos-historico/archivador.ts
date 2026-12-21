// Caso de uso del archivado del histórico de fotos (backend-supabase#27, R2-08). Sin red ni Supabase: la base y R2 entran por
// los puertos `RepoArchivo` y `ArchivoR2`, así los tests corren con fakes en memoria.
//
// Qué fotos se archivan lo decide la base, no este código: `pileteria.plan_historico_fotos()` (#25) devuelve una fila por foto con
// `accion` = conservar | archivar. Este módulo solo ejecuta las filas `archivar`, y con estas garantías:
//
//   · dry_run (el valor por defecto): lee el plan y lo cuenta. No toca R2 ni escribe nada en la base.
//   · NINGÚN borrado sin foto conservada verificada: antes de tocar una semana se hace HEAD de su foto conservada en R2. Si no
//     está (o no es un objeto de R2), la semana se omite entera y no se cierra.
//   · Orden por foto: copia a `_papelera/<clave>` -> HEAD de la copia con el mismo tamaño -> marca `archivada` en la base ->
//     borrado del original -> registro. Cada paso se puede repetir: si el proceso cae a mitad, la corrida siguiente lo retoma
//     (foto sin marcar: vuelve a salir en el plan; foto marcada con borrado pendiente: queda en `foto_historico_log` con
//     resultado `borrado_pendiente`).
//   · Una segunda corrida no cambia nada: las fotos archivadas ya no están en el plan y las semanas cerradas no se reevalúan.
//   · Tope por ejecución, presupuesto de tiempo y corte tras errores de R2 seguidos.

import { type ConfigOrigen, resolverObjeto } from '../sign-read/resolver.ts';
import { type ArchivoR2, ArchivoR2Error, clavePapelera, PREFIJO_PAPELERA } from './r2_archivo.ts';

export interface FilaPlan {
  readonly imagen_id: number;
  readonly reporte_id: number;
  readonly piscina_id: number;
  /** Lunes de la semana (YYYY-MM-DD, hora de Argentina). */
  readonly semana: string;
  readonly accion: 'conservar' | 'archivar';
  readonly motivo: string;
  readonly imagen_id_conservada: number | null;
  readonly criterio: 'hallazgo' | 'mas_reciente' | null;
}

export interface FotoInfo {
  readonly id: number;
  readonly url: string | null;
  readonly clave: string | null;
  readonly estado_archivo: string;
  readonly bytes_original: number | null;
  readonly bytes_actual: number | null;
}

export interface EntradaRegistro {
  readonly imagen_id: number;
  readonly accion: string;
  readonly resultado: string;
  readonly detalle?: Record<string, unknown>;
}

export interface SemanaCerrada {
  readonly piscina_id: number;
  readonly semana: string;
  readonly imagen_id_conservada: number;
  readonly criterio: 'hallazgo' | 'mas_reciente';
}

/** Un borrado que quedó a medias: la foto ya está marcada `archivada` pero el original puede seguir en R2. */
export interface PendienteBorrado {
  readonly log_id: number;
  readonly imagen_id: number;
}

export interface RepoArchivo {
  /**
   * Las filas `archivar` del plan que todavía se pueden hacer (hasta `maxFilas`, y nunca más de las 1000 de la API): sin las
   * que una corrida anterior omitió. Las `conservar` no se leen: la conservada de cada semana viene en cada fila.
   */
  leerPlan(maxFilas: number): Promise<FilaPlan[]>;
  /** Filas de `reporte_imagenes` que parecen usar el objeto de esa clave (candidatas: quien llama confirma). */
  filasConObjeto(clave: string): Promise<FotoInfo[]>;
  leerFotos(ids: readonly number[]): Promise<Map<number, FotoInfo>>;
  /** Cierra la semana de la piscina (no hace nada si ya estaba cerrada). */
  cerrarSemana(semana: SemanaCerrada): Promise<void>;
  /** Marca la foto `archivada` solo si estaba activa o recomprimida. false si ya no lo estaba. */
  marcarArchivada(imagenId: number): Promise<boolean>;
  registrar(entrada: EntradaRegistro): Promise<number>;
  actualizarRegistro(id: number, resultado: string, detalle: Record<string, unknown>): Promise<void>;
  pendientesDeBorrado(limite: number): Promise<PendienteBorrado[]>;
  /** ¿Ya hay un registro de esa foto con esa acción y ese resultado? (para avisar una sola vez de una semana omitida). */
  registroPrevio(imagenId: number, accion: string, resultado: string): Promise<boolean>;
}

/** Una semana que se salta porque su foto conservada no se puede verificar en R2 (se avisa una sola vez). */
export interface SemanaOmitida {
  readonly piscina_id: number;
  readonly semana: string;
  readonly imagen_id_conservada: number | null;
  readonly motivo: string;
  readonly fotos_omitidas: number;
}

export interface Opciones {
  readonly dryRun: boolean;
  /** Máximo de fotos que se intentan archivar en esta ejecución. */
  readonly tope: number;
  /** Tiempo a partir del cual no se empieza otra foto (la Edge Function corta a los 150 s). */
  readonly presupuestoMs: number;
  /** Errores de R2 seguidos que cortan la corrida (R2 caído o token sin permiso). */
  readonly maxErroresSeguidos: number;
  /** Filas `archivar` que se leen como máximo por corrida (tope de la API: 1000). */
  readonly maxFilasPlan: number;
  /** Borrados pendientes de corridas anteriores que se retoman antes del plan. */
  readonly maxReanudar: number;
}

export const OPCIONES_POR_DEFECTO: Omit<Opciones, 'dryRun'> = {
  tope: 100,
  presupuestoMs: 90_000,
  maxErroresSeguidos: 3,
  maxFilasPlan: 1000,
  maxReanudar: 50,
};

export interface Dependencias {
  readonly repo: RepoArchivo;
  /** null en dry_run (no toca R2) o si el token de archivado no está configurado. */
  readonly r2: ArchivoR2 | null;
  readonly origen: ConfigOrigen;
  /** Reloj en milisegundos (inyectado para probar el presupuesto de tiempo). */
  readonly ahoraMs?: () => number;
  /** Aviso (Sentry) de una semana omitida porque su conservada no está en R2: decisión de Cristian, una sola vez por semana. */
  readonly avisarSemanaOmitida?: (semana: SemanaOmitida) => Promise<unknown>;
}

/** `plan_truncado`: se hizo todo lo que traía la lectura, pero el plan tiene más filas: hay que volver a llamar. */
export type Detenida = 'tope' | 'presupuesto' | 'errores_seguidos' | 'plan_truncado' | null;

export interface Resumen {
  readonly modo: 'dry_run' | 'ejecucion';
  readonly plan: {
    readonly filas: number;
    /** La lectura trajo `maxFilasPlan` filas: puede haber más; se ven en la corrida siguiente. */
    readonly truncado: boolean;
    readonly semanas: number;
    readonly a_archivar: number;
  };
  /** dry_run: lo que se liberaría según la base (`bytes_actual` o `bytes_original`). Ejecución: lo archivado (tamaño en R2). */
  readonly bytes: number;
  /** dry_run: fotos del plan sin tamaño en la base (el backfill de bytes no las cubrió). */
  readonly fotos_sin_bytes: number;
  readonly archivadas: number;
  readonly omitidas: number;
  readonly errores: number;
  readonly reanudadas: number;
  /** Fotos de la lectura que esta corrida no resolvió (si `plan.truncado`, hay más todavía: ver `detenida`). */
  readonly quedan: number;
  readonly detenida: Detenida;
  /** Solo en dry_run: las primeras fotos que se archivarían. */
  readonly muestra?: ReadonlyArray<{
    imagen_id: number;
    piscina_id: number;
    semana: string;
    motivo: string;
    imagen_id_conservada: number | null;
  }>;
}

const MOTIVOS_SEMANA_CERRADA = new Set(['semana_ya_cerrada', 'conservada_en_semana_cerrada', 'tardia_con_hallazgo']);
const MUESTRA_DRY_RUN = 20;

interface GrupoSemana {
  readonly clave: string;
  readonly piscina_id: number;
  readonly semana: string;
  /** La semana ya estaba cerrada (solo se archivan fotos tardías). */
  readonly cerrada: boolean;
  readonly conservada: number | null;
  readonly criterio: 'hallazgo' | 'mas_reciente' | null;
  readonly fotos: FilaPlan[];
}

/** Agrupa las filas `archivar` del plan por piscina y semana, en el orden del plan. */
export function agruparPlan(filas: readonly FilaPlan[]): GrupoSemana[] {
  const grupos = new Map<string, GrupoSemana>();
  for (const f of filas) {
    if (f.accion !== 'archivar') continue;
    const clave = `${f.piscina_id}|${f.semana}`;
    let g = grupos.get(clave);
    if (!g) {
      g = {
        clave,
        piscina_id: f.piscina_id,
        semana: f.semana,
        cerrada: MOTIVOS_SEMANA_CERRADA.has(f.motivo),
        conservada: f.imagen_id_conservada,
        criterio: f.criterio,
        fotos: [],
      };
      grupos.set(clave, g);
    }
    g.fotos.push(f);
  }
  return [...grupos.values()];
}

function cortar<T>(lista: readonly T[], tamano: number): T[][] {
  const partes: T[][] = [];
  for (let i = 0; i < lista.length; i += tamano) partes.push(lista.slice(i, i + tamano));
  return partes;
}

async function leerFotosEnTandas(repo: RepoArchivo, ids: readonly number[]): Promise<Map<number, FotoInfo>> {
  const todas = new Map<number, FotoInfo>();
  for (const parte of cortar([...new Set(ids)], 200)) {
    for (const [id, foto] of await repo.leerFotos(parte)) todas.set(id, foto);
  }
  return todas;
}

function claveR2(foto: FotoInfo | undefined, origen: ConfigOrigen): string | null {
  if (!foto) return null;
  const objeto = resolverObjeto({ url: foto.url, clave: foto.clave }, origen);
  if (!objeto || objeto.origen !== 'r2') return null;
  // Lo que ya está en la papelera no se archiva otra vez.
  if (objeto.clave.startsWith(PREFIJO_PAPELERA)) return null;
  return objeto.clave;
}

function mensaje(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

type Papelera = { estado: 'lista'; bytes: number } | { estado: 'sin_objeto' };

/**
 * Deja una copia verificada del original en `_papelera/`. Se puede repetir: si la copia ya está con el mismo tamaño no la
 * rehace, y si el original ya no está pero la copia sí, la copia es la que cuenta.
 */
async function asegurarPapelera(r2: ArchivoR2, clave: string): Promise<Papelera> {
  const destino = clavePapelera(clave);
  const original = await r2.head(clave);
  const copia = await r2.head(destino);
  if (!original && !copia) return { estado: 'sin_objeto' };
  if (!original && copia) return { estado: 'lista', bytes: copia.bytes };
  if (original && copia && original.bytes === copia.bytes) return { estado: 'lista', bytes: copia.bytes };
  const copiado = await r2.copy(clave, destino);
  if (!copiado) throw new ArchivoR2Error('el original desapareció antes de copiarlo');
  const verificada = await r2.head(destino);
  if (!verificada || verificada.bytes !== original!.bytes) {
    throw new ArchivoR2Error(
      `la copia en la papelera no coincide (original ${original!.bytes} bytes, copia ${verificada ? verificada.bytes : 'ausente'})`,
    );
  }
  return { estado: 'lista', bytes: verificada.bytes };
}

export async function ejecutar(deps: Dependencias, opciones: Opciones): Promise<Resumen> {
  const ahoraMs = deps.ahoraMs ?? (() => Date.now());
  const inicio = ahoraMs();
  const { repo } = deps;

  const filas = await repo.leerPlan(opciones.maxFilasPlan);
  const grupos = agruparPlan(filas);
  const archivar = grupos.flatMap((g) => g.fotos);
  const infoPlan = {
    filas: filas.length,
    truncado: filas.length >= opciones.maxFilasPlan,
    semanas: grupos.length,
    a_archivar: archivar.length,
  };

  // ---------------------------------------------------------------- dry_run: solo cuenta
  if (opciones.dryRun) {
    const fotos = await leerFotosEnTandas(repo, archivar.map((f) => f.imagen_id));
    let bytes = 0;
    let sinBytes = 0;
    for (const f of archivar) {
      const info = fotos.get(f.imagen_id);
      const b = info?.bytes_actual ?? info?.bytes_original ?? null;
      if (b === null) sinBytes++;
      else bytes += b;
    }
    return {
      modo: 'dry_run',
      plan: infoPlan,
      bytes,
      fotos_sin_bytes: sinBytes,
      archivadas: 0,
      omitidas: 0,
      errores: 0,
      reanudadas: 0,
      quedan: archivar.length,
      detenida: null,
      muestra: archivar.slice(0, MUESTRA_DRY_RUN).map((f) => ({
        imagen_id: f.imagen_id,
        piscina_id: f.piscina_id,
        semana: f.semana,
        motivo: f.motivo,
        imagen_id_conservada: f.imagen_id_conservada,
      })),
    };
  }

  // ---------------------------------------------------------------- ejecución
  const r2 = deps.r2;
  if (!r2) throw new ArchivoR2Error('R2 configuration missing (token de archivado)');

  let archivadas = 0;
  let omitidas = 0;
  let errores = 0;
  let reanudadas = 0;
  let intentadas = 0;
  let tratadas = 0; // fotos del plan resueltas (archivadas, omitidas o ya hechas): el resto «queda»
  let bytesArchivados = 0;
  let erroresSeguidos = 0;
  let detenida: Detenida = null;

  const sinTiempo = () => ahoraMs() - inicio >= opciones.presupuestoMs;
  const registrarError = (): boolean => {
    errores++;
    erroresSeguidos++;
    if (erroresSeguidos >= opciones.maxErroresSeguidos) {
      detenida = 'errores_seguidos';
      return true;
    }
    return false;
  };

  const ids = archivar.flatMap((f) => (f.imagen_id_conservada === null ? [f.imagen_id] : [f.imagen_id, f.imagen_id_conservada]));
  const fotos = await leerFotosEnTandas(repo, ids);

  // 1. Retomar borrados que quedaron a medias (la foto ya está marcada `archivada`).
  for (const p of await repo.pendientesDeBorrado(opciones.maxReanudar)) {
    if (sinTiempo()) {
      detenida = 'presupuesto';
      break;
    }
    const foto = (await repo.leerFotos([p.imagen_id])).get(p.imagen_id);
    if (!foto || foto.estado_archivo !== 'archivada') {
      // No llegó a marcarse (o un admin la restauró): no se borra nada; la foto sigue su camino por el plan.
      await repo.actualizarRegistro(p.log_id, 'abandonada', { motivo: 'la foto no está archivada' });
      continue;
    }
    const clave = claveR2(foto, deps.origen);
    if (!clave) {
      await repo.actualizarRegistro(p.log_id, 'error', { motivo: 'origen_no_archivable' });
      omitidas++;
      continue;
    }
    try {
      const papelera = await asegurarPapelera(r2, clave);
      if (papelera.estado === 'sin_objeto') {
        await repo.actualizarRegistro(p.log_id, 'sin_objetos', { motivo: 'ni el original ni la copia existen' });
        errores++;
        continue;
      }
      await r2.delete(clave);
      await repo.actualizarRegistro(p.log_id, 'ok', { clave, papelera: clavePapelera(clave), bytes: papelera.bytes, reanudada: true });
      reanudadas++;
      erroresSeguidos = 0;
    } catch (error) {
      await repo.actualizarRegistro(p.log_id, 'borrado_pendiente', { error: mensaje(error) }).catch(() => {});
      if (registrarError()) break;
    }
  }

  // 2. Las semanas del plan.
  const verificadas = new Map<number, string | null>(); // imagen conservada -> motivo de falla (null = verificada)
  grupos: for (const g of grupos) {
    if (detenida) break;
    if (sinTiempo()) {
      detenida = 'presupuesto';
      break;
    }
    if (intentadas >= opciones.tope) {
      detenida = 'tope';
      break;
    }

    // 2a. La foto conservada tiene que existir en R2 antes de tocar nada de la semana.
    let falla: string | null;
    if (g.conservada === null) {
      falla = 'sin_foto_conservada';
    } else if (verificadas.has(g.conservada)) {
      falla = verificadas.get(g.conservada)!;
    } else {
      const claveConservada = claveR2(fotos.get(g.conservada), deps.origen);
      if (!claveConservada) {
        falla = 'conservada_no_es_de_r2';
      } else {
        try {
          falla = (await r2.head(claveConservada)) ? null : 'conservada_ausente_en_r2';
          erroresSeguidos = 0;
        } catch (error) {
          falla = `conservada_sin_verificar: ${mensaje(error)}`;
          await repo.registrar({
            imagen_id: g.conservada,
            accion: 'verificar_conservada',
            resultado: 'error',
            detalle: { piscina_id: g.piscina_id, semana: g.semana, motivo: falla, fotos_omitidas: g.fotos.length },
          });
          omitidas += g.fotos.length;
          tratadas += g.fotos.length;
          if (registrarError()) break grupos;
          continue;
        }
      }
      verificadas.set(g.conservada, falla);
    }
    if (falla !== null) {
      omitidas += g.fotos.length;
      tratadas += g.fotos.length;
      // La semana se salta entera (nada se borra ni se elige otra foto). Se registra y se avisa UNA sola vez: si ya hay un
      // registro de una corrida anterior, esta corrida no repite ni el registro ni el aviso.
      const imagenLog = g.conservada ?? g.fotos[0].imagen_id;
      if (!(await repo.registroPrevio(imagenLog, 'verificar_conservada', 'omitida'))) {
        const info: SemanaOmitida = {
          piscina_id: g.piscina_id,
          semana: g.semana,
          imagen_id_conservada: g.conservada,
          motivo: falla,
          fotos_omitidas: g.fotos.length,
        };
        await repo.registrar({
          imagen_id: imagenLog,
          accion: 'verificar_conservada',
          resultado: 'omitida',
          detalle: { piscina_id: g.piscina_id, semana: g.semana, motivo: falla, fotos_omitidas: g.fotos.length },
        });
        await deps.avisarSemanaOmitida?.(info)?.catch(() => {});
      }
      continue;
    }

    // 2b. Se cierra la semana (la foto que queda no cambia más) y se archivan las demás.
    if (!g.cerrada) {
      await repo.cerrarSemana({
        piscina_id: g.piscina_id,
        semana: g.semana,
        imagen_id_conservada: g.conservada!,
        criterio: g.criterio ?? 'mas_reciente',
      });
    }

    const mismaSemana = new Set(g.fotos.map((x) => x.imagen_id));
    for (const f of g.fotos) {
      if (sinTiempo()) {
        detenida = 'presupuesto';
        break grupos;
      }
      if (intentadas >= opciones.tope) {
        detenida = 'tope';
        break grupos;
      }
      const foto = fotos.get(f.imagen_id);
      const clave = claveR2(foto, deps.origen);
      if (!foto || foto.estado_archivo === 'archivada') {
        tratadas++; // ya hecha por otra corrida
        continue;
      }
      if (!clave) {
        omitidas++;
        tratadas++;
        await repo.registrar({
          imagen_id: f.imagen_id,
          accion: 'archivar',
          resultado: 'omitida',
          detalle: { motivo: 'origen_no_archivable', piscina_id: f.piscina_id, semana: f.semana },
        });
        continue;
      }
      // Nunca se borra un objeto que otra fila vigente todavía usa (reporte duplicado, fila v1 repetida: reporte_imagenes no
      // tiene unicidad sobre url ni clave). Las filas de esta misma semana que también se archivan no cuentan: son la misma foto.
      const usan = (await repo.filasConObjeto(clave)).filter((o) =>
        o.id !== f.imagen_id && o.estado_archivo !== 'archivada' && !mismaSemana.has(o.id) && claveR2(o, deps.origen) === clave
      );
      if (usan.length > 0) {
        omitidas++;
        tratadas++;
        await repo.registrar({
          imagen_id: f.imagen_id,
          accion: 'archivar',
          resultado: 'omitida',
          detalle: { motivo: 'objeto_compartido', clave, otras_filas: usan.map((o) => o.id), piscina_id: f.piscina_id, semana: f.semana },
        });
        continue;
      }
      intentadas++;
      let logId: number | null = null;
      let detalle: Record<string, unknown> = { clave };
      try {
        const papelera = await asegurarPapelera(r2, clave);
        if (papelera.estado === 'sin_objeto') {
          omitidas++;
          tratadas++;
          await repo.registrar({
            imagen_id: f.imagen_id,
            accion: 'archivar',
            resultado: 'omitida',
            detalle: { motivo: 'objeto_ausente', clave, piscina_id: f.piscina_id, semana: f.semana },
          });
          continue;
        }
        detalle = {
          clave,
          papelera: clavePapelera(clave),
          bytes: papelera.bytes,
          piscina_id: f.piscina_id,
          semana: f.semana,
          motivo: f.motivo,
          imagen_id_conservada: g.conservada,
        };
        // El registro con el borrado pendiente va ANTES de la marca: si el proceso cae entre la marca y el borrado, la corrida
        // siguiente sabe qué falta.
        logId = await repo.registrar({ imagen_id: f.imagen_id, accion: 'archivar', resultado: 'borrado_pendiente', detalle });
        const marcada = await repo.marcarArchivada(f.imagen_id);
        if (!marcada) {
          await repo.actualizarRegistro(logId, 'abandonada', { ...detalle, motivo: 'la foto cambió de estado; no se borró nada' });
          omitidas++;
          tratadas++;
          continue;
        }
        await r2.delete(clave);
        await repo.actualizarRegistro(logId, 'ok', detalle);
        archivadas++;
        tratadas++;
        bytesArchivados += papelera.bytes;
        erroresSeguidos = 0;
      } catch (error) {
        if (logId !== null) await repo.actualizarRegistro(logId, 'borrado_pendiente', { ...detalle, error: mensaje(error) }).catch(() => {});
        else {
          await repo
            .registrar({ imagen_id: f.imagen_id, accion: 'archivar', resultado: 'error', detalle: { ...detalle, error: mensaje(error) } })
            .catch(() => 0);
        }
        if (registrarError()) break grupos;
      }
    }
  }

  return {
    modo: 'ejecucion',
    plan: infoPlan,
    bytes: bytesArchivados,
    fotos_sin_bytes: 0,
    archivadas,
    omitidas,
    errores,
    reanudadas,
    quedan: archivar.length - tratadas,
    detenida: detenida ?? (infoPlan.truncado ? 'plan_truncado' : null),
  };
}
