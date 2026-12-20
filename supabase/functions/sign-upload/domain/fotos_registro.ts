// Puerto del registro de subidas (pileteria.fotos_subidas). La implementación real llama a las funciones fotos_* de la base
// con la service_role (infra/fotos_registro.ts); los tests usan una falsa en memoria.

export type EstadoRegistro =
  | 'firmada'
  | 'subida'
  | 'vinculada'
  | 'descartada'
  | 'huerfana'
  | 'borrada';

export interface FotoRegistrada {
  readonly estado: EstadoRegistro;
  readonly clave: string | null;
  readonly url: string | null;
  readonly tipo: string | null;
  readonly bytes: number | null;
  readonly reporteLocalId: string | null;
}

export interface FirmarInput {
  readonly piletero: string;
  readonly fotoId: string;
  readonly reporteLocalId: string;
  readonly clave: string;
  readonly url: string;
  readonly tipo: string;
  readonly bytes: number;
  readonly limitePorHora: number;
}

export type ResultadoFirmar =
  | {
      readonly resultado: 'firmada';
      readonly clave: string;
      readonly tipo: string;
      readonly bytes: number;
      /** Cambió el tamaño o el tipo declarado antes de confirmar: el objeto que hubiera hay que borrarlo. */
      readonly reemplazo: boolean;
      readonly claveAnterior: string | null;
    }
  | {
      readonly resultado: 'subida' | 'vinculada';
      readonly clave: string;
      readonly tipo: string;
      readonly bytes: number;
    }
  | { readonly resultado: 'descartada' }
  | { readonly resultado: 'conflicto' }
  | { readonly resultado: 'limite'; readonly retryAfterSeg: number };

export interface FotosRegistro {
  firmar(input: FirmarInput): Promise<ResultadoFirmar>;
  obtener(piletero: string, fotoId: string): Promise<FotoRegistrada | null>;
  confirmar(
    piletero: string,
    fotoId: string
  ): Promise<{ resultado: 'subida' | 'vinculada' | 'descartada' | 'no_encontrada' }>;
  descartar(
    piletero: string,
    fotoId: string
  ): Promise<{ resultado: 'descartada' | 'vinculada'; clave: string | null }>;
  marcarFaltante(piletero: string, fotoId: string): Promise<void>;
}
