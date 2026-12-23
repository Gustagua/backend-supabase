// Dobles de prueba de sign-upload v3: almacenamiento y registro de subidas en memoria. El registro replica la lógica de las
// funciones SQL `pileteria.fotos_*` (la lógica real de la base la prueba pgTAP: supabase/tests/9a_fotos_subidas.sql).
import type {
  FirmarInput,
  FotoRegistrada,
  FotosRegistro,
  ReemplazarInput,
  ResultadoFirmar,
  ResultadoReemplazar,
} from '../domain/fotos_registro.ts';
import type {
  ObjectInfo,
  ObjectStorage,
  PresignedPut,
  PresignPutInput,
} from '../providers/object_storage.ts';
import { StorageUnavailableError } from '../providers/object_storage.ts';

export class FakeStorage implements ObjectStorage {
  /** clave → tamaño del objeto que hay en el «bucket». */
  readonly objetos = new Map<string, number>();
  readonly borrados: string[] = [];
  readonly firmas: PresignPutInput[] = [];
  disponible = true;
  caido = false;

  isAvailable(): boolean {
    return this.disponible;
  }

  presignPut(input: PresignPutInput): Promise<PresignedPut> {
    if (this.caido) return Promise.reject(new StorageUnavailableError('caido'));
    this.firmas.push(input);
    return Promise.resolve({
      url: `https://r2.test/bucket/${input.key}?firma=${this.firmas.length}`,
      headers: { 'Content-Type': input.contentType, 'Content-Length': String(input.bytes) },
      venceEn: new Date('2026-12-20T12:15:00.000Z'),
    });
  }

  head(key: string): Promise<ObjectInfo | null> {
    if (this.caido) return Promise.reject(new StorageUnavailableError('caido'));
    const bytes = this.objetos.get(key);
    return Promise.resolve(bytes === undefined ? null : { bytes });
  }

  delete(key: string): Promise<void> {
    if (this.caido) return Promise.reject(new StorageUnavailableError('caido'));
    this.borrados.push(key);
    this.objetos.delete(key);
    return Promise.resolve();
  }

  /** Simula el PUT del teléfono. */
  subirObjeto(key: string, bytes: number): void {
    this.objetos.set(key, bytes);
  }
}

interface Fila {
  estado: FotoRegistrada['estado'];
  reporteLocalId: string | null;
  clave: string | null;
  url: string | null;
  tipo: string | null;
  bytes: number | null;
  creada: number;
  reemplazadaPor?: string;
}

export class FakeRegistro implements FotosRegistro {
  readonly filas = new Map<string, Fila>();
  /** Fotos que el reporte declaró (estado en reporte_imagenes). */
  readonly enReporte = new Map<string, 'pendiente' | 'vinculada' | 'descartada'>();
  reloj = 1_000_000;
  ventanaMs = 3_600_000;

  /** Versión corta de `fotos_reemplazar`; las reglas completas las prueba pgTAP. */
  reemplazar(input: ReemplazarInput): Promise<ResultadoReemplazar> {
    const k = this.k(input.piletero, input.fotoId);
    const f = this.filas.get(k);
    const no = (resultado: ResultadoReemplazar['resultado']) =>
      Promise.resolve({ resultado, clave: null });
    if (f?.reporteLocalId && f.reporteLocalId !== input.reporteLocalId) return no('conflicto');
    if (f?.reemplazadaPor) {
      if (f.reemplazadaPor !== input.fotoNuevaId) return no('conflicto');
    } else if (f?.estado === 'vinculada') {
      return no('vinculada');
    } else if (f?.estado === 'descartada') {
      return no('descartada');
    } else {
      this.filas.set(k, {
        ...(f ?? { clave: null, url: null, tipo: null, bytes: null, creada: this.reloj }),
        estado: 'descartada',
        reporteLocalId: input.reporteLocalId,
        reemplazadaPor: input.fotoNuevaId,
      });
      if (this.enReporte.delete(input.fotoId)) {
        const nueva = this.filas.get(this.k(input.piletero, input.fotoNuevaId));
        const vinculada = nueva?.estado === 'subida' || nueva?.estado === 'vinculada';
        if (nueva && vinculada) nueva.estado = 'vinculada';
        this.enReporte.set(input.fotoNuevaId, vinculada ? 'vinculada' : 'pendiente');
      }
    }
    return Promise.resolve({ resultado: 'reemplazada' as const, clave: f?.clave ?? null });
  }

  private k(piletero: string, fotoId: string): string {
    return `${piletero}/${fotoId}`;
  }

  firmar(input: FirmarInput): Promise<ResultadoFirmar> {
    const k = this.k(input.piletero, input.fotoId);
    const f = this.filas.get(k);
    if (f) {
      if (f.estado === 'descartada') return Promise.resolve({ resultado: 'descartada' });
      if (f.reporteLocalId !== input.reporteLocalId) return Promise.resolve({ resultado: 'conflicto' });
      if (f.estado === 'subida' || f.estado === 'vinculada') {
        return Promise.resolve({
          resultado: f.estado,
          clave: f.clave!,
          tipo: f.tipo!,
          bytes: f.bytes!,
        });
      }
      const reemplazo = f.bytes !== input.bytes || f.tipo !== input.tipo;
      const anterior = f.clave !== input.clave ? f.clave : null;
      Object.assign(f, {
        estado: 'firmada',
        clave: input.clave,
        url: input.url,
        tipo: input.tipo,
        bytes: input.bytes,
      });
      return Promise.resolve({
        resultado: 'firmada',
        clave: input.clave,
        tipo: input.tipo,
        bytes: input.bytes,
        reemplazo,
        claveAnterior: anterior,
      });
    }
    const recientes = [...this.filas.entries()].filter(
      ([clave, x]) => clave.startsWith(`${input.piletero}/`) && x.creada > this.reloj - this.ventanaMs
    );
    if (recientes.length >= input.limitePorHora) {
      const masVieja = Math.min(...recientes.map(([, x]) => x.creada));
      return Promise.resolve({
        resultado: 'limite',
        retryAfterSeg: Math.max(1, Math.ceil((masVieja + this.ventanaMs - this.reloj) / 1000)),
      });
    }
    this.filas.set(k, {
      estado: 'firmada',
      reporteLocalId: input.reporteLocalId,
      clave: input.clave,
      url: input.url,
      tipo: input.tipo,
      bytes: input.bytes,
      creada: this.reloj,
    });
    return Promise.resolve({
      resultado: 'firmada',
      clave: input.clave,
      tipo: input.tipo,
      bytes: input.bytes,
      reemplazo: false,
      claveAnterior: null,
    });
  }

  obtener(piletero: string, fotoId: string): Promise<FotoRegistrada | null> {
    const f = this.filas.get(this.k(piletero, fotoId));
    return Promise.resolve(f ? { ...f } : null);
  }

  confirmar(piletero: string, fotoId: string) {
    const f = this.filas.get(this.k(piletero, fotoId));
    if (!f) return Promise.resolve({ resultado: 'no_encontrada' as const });
    if (f.estado === 'descartada') return Promise.resolve({ resultado: 'descartada' as const });
    if (f.estado !== 'vinculada') f.estado = 'subida';
    if (this.enReporte.get(fotoId) === 'pendiente') {
      this.enReporte.set(fotoId, 'vinculada');
      f.estado = 'vinculada';
    }
    return Promise.resolve({ resultado: f.estado as 'subida' | 'vinculada' });
  }

  descartar(piletero: string, fotoId: string) {
    const k = this.k(piletero, fotoId);
    const f = this.filas.get(k);
    if (f?.estado === 'vinculada') {
      return Promise.resolve({ resultado: 'vinculada' as const, clave: null });
    }
    if (!f) {
      this.filas.set(k, {
        estado: 'descartada',
        reporteLocalId: null,
        clave: null,
        url: null,
        tipo: null,
        bytes: null,
        creada: this.reloj,
      });
    } else {
      f.estado = 'descartada';
    }
    if (this.enReporte.get(fotoId) === 'pendiente') this.enReporte.set(fotoId, 'descartada');
    return Promise.resolve({ resultado: 'descartada' as const, clave: f?.clave ?? null });
  }

  marcarFaltante(piletero: string, fotoId: string): Promise<void> {
    const f = this.filas.get(this.k(piletero, fotoId));
    if (f && (f.estado === 'subida' || f.estado === 'vinculada')) {
      f.estado = 'firmada';
      if (this.enReporte.get(fotoId) === 'vinculada') this.enReporte.set(fotoId, 'pendiente');
    }
    return Promise.resolve();
  }
}
