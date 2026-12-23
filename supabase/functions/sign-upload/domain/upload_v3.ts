// sign-upload versión 3 (SYNC-12): tipos, errores con código estable y reglas puras (validación y clave del objeto).
// Contrato: docs-organizacion docs/contrato-sync.md §4. Es la única versión de sign-upload (las 1 y 2 se retiraron, #43).
// La validación del cuerpo es un esquema zod (G-30); los errores siguen siendo los del contrato (`valor_fuera_de_rango`, 422).
import { z } from '../../_shared/validation.ts';

export type AccionV3 = 'subir' | 'confirmar' | 'descartar' | 'reemplazar';

export type CodigoErrorV3 =
  | 'sin_sesion'
  | 'sin_acceso'
  | 'cuenta_desactivada'
  | 'valor_fuera_de_rango'
  | 'tipo_no_permitido'
  | 'limite'
  | 'tamano_no_coincide'
  | 'no_encontrada'
  | 'dato_repetido'
  | 'foto_descartada'
  | 'almacenamiento_no_disponible'
  | 'error_interno';

/** Estado HTTP y si el teléfono debe reintentar, por código. La clase la decide el código, nunca el texto. */
export const ERRORES_V3: Record<
  CodigoErrorV3,
  { readonly status: number; readonly reintentable: boolean }
> = {
  sin_sesion: { status: 401, reintentable: false },
  sin_acceso: { status: 403, reintentable: false },
  // La cuenta se desactivó (#103): no sube, ni confirma, ni descarta.
  cuenta_desactivada: { status: 403, reintentable: false },
  valor_fuera_de_rango: { status: 422, reintentable: false },
  tipo_no_permitido: { status: 415, reintentable: false },
  limite: { status: 429, reintentable: true },
  // Reintentar una sola vez: el teléfono vuelve a medir el archivo y lo declara de nuevo.
  tamano_no_coincide: { status: 409, reintentable: true },
  // El objeto no está: se vuelve a pedir «subir».
  no_encontrada: { status: 404, reintentable: true },
  dato_repetido: { status: 409, reintentable: false },
  foto_descartada: { status: 409, reintentable: false },
  almacenamiento_no_disponible: { status: 503, reintentable: true },
  error_interno: { status: 500, reintentable: true },
};

export class ErrorV3 extends Error {
  readonly status: number;
  readonly reintentable: boolean;

  constructor(
    readonly codigo: CodigoErrorV3,
    mensaje: string,
    readonly options: { detalle?: string; retryAfterSeg?: number } = {}
  ) {
    super(mensaje);
    this.name = 'ErrorV3';
    this.status = ERRORES_V3[codigo].status;
    this.reintentable = ERRORES_V3[codigo].reintentable;
  }
}

export interface PedidoSubir {
  readonly accion: 'subir';
  readonly fotoId: string;
  readonly reporteLocalId: string;
  readonly bytes: number;
  readonly tipo: string;
}

export interface PedidoConfirmar {
  readonly accion: 'confirmar';
  readonly fotoId: string;
}

export interface PedidoDescartar {
  readonly accion: 'descartar';
  readonly fotoId: string;
}

/** La foto `fotoNuevaId` ocupa el lugar de `fotoId` en el reporte `reporteLocalId`. */
export interface PedidoReemplazar {
  readonly accion: 'reemplazar';
  readonly fotoId: string;
  readonly fotoNuevaId: string;
  readonly reporteLocalId: string;
}

export type PedidoV3 = PedidoSubir | PedidoConfirmar | PedidoDescartar | PedidoReemplazar;

export type RespuestaV3 =
  | {
      readonly estado: 'subir';
      readonly url: string;
      readonly encabezados: Record<string, string>;
      readonly vence_en: string;
      /** Presente solo cuando el servidor dio la foto por subida y su objeto ya no estaba (estado `faltante` del contrato). */
      readonly motivo?: 'faltante';
    }
  | { readonly estado: 'ya_subida' }
  | { readonly estado: 'subida' | 'vinculada' | 'descartada' | 'reemplazada' };

/** Tipos de imagen permitidos (R2-03 / #21: jpeg, png, webp, heic, heif) y la extensión de cada uno en la clave. */
export const TIPOS_PERMITIDOS: Readonly<Record<string, string>> = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/webp': 'webp',
  'image/heic': 'heic',
  'image/heif': 'heif',
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** `reporte_local_id` entra en la clave del objeto: patrón estricto (sin `/`, `.` ni espacios). */
const REPORTE_LOCAL_ID_RE = /^[A-Za-z0-9_-]{1,100}$/;

function fueraDeRango(detalle: string, mensaje: string): ErrorV3 {
  return new ErrorV3('valor_fuera_de_rango', mensaje, { detalle });
}

const MENSAJES_CAMPO: Record<string, string> = {
  foto_id: 'foto_id tiene que ser un UUID.',
  foto_id_nueva: 'foto_id_nueva tiene que ser un UUID distinto de foto_id.',
  reporte_local_id: 'reporte_local_id solo admite letras, números, guion y guion bajo (hasta 100).',
  bytes: 'bytes tiene que ser un entero mayor que cero.',
  tipo: 'Falta el tipo de archivo.',
};

// Un campo por clave y en el orden en que se informa el primer error: foto_id, reporte_local_id, bytes, tipo.
const fotoIdSchema = z.string().regex(UUID_RE);
const confirmarSchema = z.object({ foto_id: fotoIdSchema });
const reemplazarSchema = z.object({
  foto_id: fotoIdSchema,
  foto_id_nueva: fotoIdSchema,
  reporte_local_id: z.string().regex(REPORTE_LOCAL_ID_RE),
});
const subirSchema = z.object({
  foto_id: fotoIdSchema,
  reporte_local_id: z.string().regex(REPORTE_LOCAL_ID_RE),
  bytes: z.number().int().positive().safe(),
  tipo: z.string().trim().min(1),
});

/** Valida con el esquema y convierte el primer problema en el error del contrato, con el texto del campo. */
function validarCampos<S extends z.ZodTypeAny>(schema: S, cuerpo: Record<string, unknown>): z.output<S> {
  const r = schema.safeParse(cuerpo);
  if (r.success) return r.data;
  const campo = String(r.error.issues[0]?.path[0] ?? 'cuerpo');
  throw fueraDeRango(campo, MENSAJES_CAMPO[campo] ?? 'El pedido no es válido.');
}

/** Valida el cuerpo de un pedido v3. Lanza ErrorV3 con el código del contrato; nunca deja pasar un valor sin validar. */
export function parsearPedidoV3(cuerpo: Record<string, unknown>): PedidoV3 {
  const accion = cuerpo.accion;
  if (accion === 'confirmar' || accion === 'descartar') {
    return { accion, fotoId: validarCampos(confirmarSchema, cuerpo).foto_id.toLowerCase() };
  }
  if (accion === 'reemplazar') {
    const r = validarCampos(reemplazarSchema, cuerpo);
    const fotoId = r.foto_id.toLowerCase();
    const fotoNuevaId = r.foto_id_nueva.toLowerCase();
    if (fotoId === fotoNuevaId) {
      throw fueraDeRango('foto_id_nueva', MENSAJES_CAMPO.foto_id_nueva);
    }
    return { accion, fotoId, fotoNuevaId, reporteLocalId: r.reporte_local_id };
  }
  if (accion !== 'subir') {
    throw fueraDeRango('accion', 'accion tiene que ser subir, confirmar, descartar o reemplazar.');
  }

  const datos = validarCampos(subirSchema, cuerpo);
  const tipo = datos.tipo.toLowerCase();
  if (!Object.hasOwn(TIPOS_PERMITIDOS, tipo)) {
    throw new ErrorV3(
      'tipo_no_permitido',
      'Solo se pueden subir imágenes JPEG, PNG, WebP, HEIC o HEIF.',
      { detalle: tipo }
    );
  }

  return {
    accion: 'subir',
    fotoId: datos.foto_id.toLowerCase(),
    reporteLocalId: datos.reporte_local_id,
    bytes: datos.bytes,
    tipo,
  };
}

/** Clave determinística del objeto, armada por el servidor: el usuario sale del token, nunca del pedido. */
export function construirClave(
  userId: string,
  reporteLocalId: string,
  fotoId: string,
  tipo: string
): string {
  const ext = Object.hasOwn(TIPOS_PERMITIDOS, tipo) ? TIPOS_PERMITIDOS[tipo] : undefined;
  if (!ext) {
    throw new ErrorV3('tipo_no_permitido', 'Tipo de archivo no permitido.', { detalle: tipo });
  }
  return `reportes/${userId}/${reporteLocalId}/${fotoId}.${ext}`;
}
