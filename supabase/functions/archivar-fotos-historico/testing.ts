// Fakes en memoria para los tests del archivado: un R2 que verifica la regla de oro y una base con el ciclo de archivo.
import type {
  EntradaRegistro,
  FilaPlan,
  FotoInfo,
  PendienteBorrado,
  RepoArchivo,
  SemanaCerrada,
} from './archivador.ts';
import type { ArchivoR2, ObjetoR2 } from './r2_archivo.ts';
import { PREFIJO_PAPELERA } from './r2_archivo.ts';

export class R2Falso implements ArchivoR2 {
  readonly objetos = new Map<string, number>();
  /** Cada vez que se borró un original sin una copia en la papelera del mismo tamaño (tiene que quedar vacío). */
  readonly violaciones: string[] = [];
  readonly llamadas: string[] = [];
  fallaEn: { operacion: 'head' | 'copy' | 'delete'; clave?: string; veces?: number } | null = null;
  /** La copia queda con otro tamaño (disco lleno, copia cortada). */
  copiaCorta = false;

  constructor(objetos: Record<string, number> = {}) {
    for (const [k, v] of Object.entries(objetos)) this.objetos.set(k, v);
  }

  private fallar(operacion: 'head' | 'copy' | 'delete', clave: string) {
    const f = this.fallaEn;
    if (f && f.operacion === operacion && (f.clave === undefined || f.clave === clave)) {
      if (f.veces !== undefined) {
        if (f.veces <= 0) return;
        f.veces--;
      }
      throw new Error(`R2 ${operacion} caído (${clave})`);
    }
  }

  head(clave: string): Promise<ObjetoR2 | null> {
    this.llamadas.push(`head ${clave}`);
    this.fallar('head', clave);
    const b = this.objetos.get(clave);
    return Promise.resolve(b === undefined ? null : { bytes: b });
  }

  copy(origen: string, destino: string): Promise<boolean> {
    this.llamadas.push(`copy ${origen} -> ${destino}`);
    this.fallar('copy', origen);
    const b = this.objetos.get(origen);
    if (b === undefined) return Promise.resolve(false);
    this.objetos.set(destino, this.copiaCorta ? Math.max(1, b - 1) : b);
    return Promise.resolve(true);
  }

  delete(clave: string): Promise<void> {
    this.llamadas.push(`delete ${clave}`);
    this.fallar('delete', clave);
    const original = this.objetos.get(clave);
    if (original !== undefined && !clave.startsWith(PREFIJO_PAPELERA)) {
      const copia = this.objetos.get(`${PREFIJO_PAPELERA}${clave}`);
      if (copia !== original) this.violaciones.push(`se borró ${clave} (${original} bytes) con la papelera en ${copia ?? 'ausente'}`);
    }
    this.objetos.delete(clave);
    return Promise.resolve();
  }

  borrados(): string[] {
    return this.llamadas.filter((l) => l.startsWith('delete ')).map((l) => l.slice(7));
  }
}

export interface FotoFalsa {
  id: number;
  clave: string | null;
  url?: string | null;
  estado_archivo?: string;
  bytes?: number | null;
}

export class RepoFalso implements RepoArchivo {
  readonly fotos = new Map<number, FotoInfo>();
  readonly semanas: SemanaCerrada[] = [];
  readonly log: Array<{ id: number; imagen_id: number; accion: string; resultado: string; detalle?: Record<string, unknown> }> = [];
  plan: FilaPlan[] = [];
  /** Marca que devuelve `marcarArchivada` (false = la foto cambió de estado). */
  marcaPosible = true;
  cierres = 0;

  constructor(fotos: FotoFalsa[]) {
    for (const f of fotos) {
      this.fotos.set(f.id, {
        id: f.id,
        clave: f.clave,
        url: f.url === undefined ? null : f.url,
        estado_archivo: f.estado_archivo ?? 'activa',
        bytes_original: f.bytes ?? null,
        bytes_actual: f.bytes ?? null,
      });
    }
  }

  /**
   * Como `pileteria.historico_fotos_a_archivar`: solo las filas archivar, sin lo ya archivado y sin lo que una corrida anterior omitió
   * (registro `omitida` de la foto o de su semana), con tope.
   */
  leerPlan(maxFilas: number): Promise<FilaPlan[]> {
    const omitidaFoto = (id: number) => this.log.some((l) => l.imagen_id === id && l.accion === 'archivar' && l.resultado === 'omitida');
    const omitidaSemana = (f: FilaPlan) =>
      this.log.some((l) =>
        l.accion === 'verificar_conservada' && l.resultado === 'omitida' && l.detalle?.piscina_id === f.piscina_id &&
        l.detalle?.semana === f.semana
      );
    return Promise.resolve(
      this.plan
        .filter((f) =>
          f.accion === 'archivar' && this.fotos.get(f.imagen_id)?.estado_archivo !== 'archivada' && !omitidaFoto(f.imagen_id) &&
          !omitidaSemana(f)
        )
        .slice(0, maxFilas),
    );
  }

  /** Candidatas: las filas cuya clave o url contiene la clave. */
  filasConObjeto(clave: string): Promise<FotoInfo[]> {
    return Promise.resolve([...this.fotos.values()].filter((f) => f.clave === clave || (f.url ?? '').includes(clave)));
  }

  leerFotos(ids: readonly number[]): Promise<Map<number, FotoInfo>> {
    const r = new Map<number, FotoInfo>();
    for (const id of ids) {
      const f = this.fotos.get(id);
      if (f) r.set(id, f);
    }
    return Promise.resolve(r);
  }

  cerrarSemana(s: SemanaCerrada): Promise<void> {
    this.cierres++;
    if (!this.semanas.some((x) => x.piscina_id === s.piscina_id && x.semana === s.semana)) this.semanas.push(s);
    return Promise.resolve();
  }

  marcarArchivada(imagenId: number): Promise<boolean> {
    const f = this.fotos.get(imagenId);
    if (!this.marcaPosible || !f || !['activa', 'recomprimida'].includes(f.estado_archivo)) return Promise.resolve(false);
    this.fotos.set(imagenId, { ...f, estado_archivo: 'archivada' });
    return Promise.resolve(true);
  }

  registrar(e: EntradaRegistro): Promise<number> {
    const id = this.log.length + 1;
    this.log.push({ ...e, id });
    return Promise.resolve(id);
  }

  actualizarRegistro(id: number, resultado: string, detalle: Record<string, unknown>): Promise<void> {
    const fila = this.log.find((l) => l.id === id)!;
    fila.resultado = resultado;
    fila.detalle = detalle;
    return Promise.resolve();
  }

  registroPrevio(imagenId: number, accion: string, resultado: string): Promise<boolean> {
    return Promise.resolve(this.log.some((l) => l.imagen_id === imagenId && l.accion === accion && l.resultado === resultado));
  }

  pendientesDeBorrado(limite: number): Promise<PendienteBorrado[]> {
    return Promise.resolve(
      this.log
        .filter((l) => l.accion === 'archivar' && l.resultado === 'borrado_pendiente')
        .slice(0, limite)
        .map((l) => ({ log_id: l.id, imagen_id: l.imagen_id })),
    );
  }
}

export const ORIGEN = {
  r2PublicBase: 'https://cdn.gustagua.test',
  supabaseUrl: 'http://sb.test',
  storageBucket: 'reportes',
};

/** Fila del plan con valores por defecto. */
export function fila(p: Partial<FilaPlan> & Pick<FilaPlan, 'imagen_id' | 'accion'>): FilaPlan {
  return {
    reporte_id: p.imagen_id * 10,
    piscina_id: 1,
    semana: '2026-06-01',
    motivo: p.accion === 'archivar' ? 'otra_foto_conservada_en_la_semana' : 'mas_reciente_de_la_semana',
    imagen_id_conservada: 1,
    criterio: 'mas_reciente',
    ...p,
  };
}
