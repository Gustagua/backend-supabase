// Lógica de sign-read (backend-supabase#44, G-27), con las dependencias inyectadas para testearla sin Supabase ni R2.
// `index.ts` la conecta a Supabase y a R2.
//
// Contrato (decisión del orquestador, 20/12/2026, sobre ADR-009):
//   POST {id}  ->  200 {url, expires_at}
//   `id` es `pileteria.reporte_imagenes.id`; nunca una URL que mande el cliente.
//   La foto se lee CON el JWT de quien llama: si la RLS del reporte no se la deja ver, la respuesta es 403.
// Orden de los chequeos (falla cerrado): método -> JWT válido -> cuerpo -> foto visible por RLS -> objeto nuestro -> firma.
// Errores: {codigo, mensaje, reintentable}; el cliente clasifica por `codigo` y no por el texto.

import { conCors, corsHeaders } from '../_shared/cors.ts';
import { leerCuerpo, z } from '../_shared/validation.ts';
import { AlmacenamientoNoDisponibleError, type LinkFirmado } from './r2_lectura.ts';
import {
  type ConfigOrigen,
  type ObjetoFoto,
  propietarioDeClave,
  resolverObjeto,
} from './resolver.ts';

export interface FotoLeida {
  readonly id: number;
  readonly url: string | null;
  readonly clave: string | null;
  readonly estado_foto: string;
  /** Piletero del reporte (null si la RLS no deja ver el reporte desde acá). */
  readonly piletero_id: string | null;
}

export type LecturaFoto =
  | { readonly ok: true; readonly foto: FotoLeida | null }
  | { readonly ok: false; readonly denegado: boolean };

export interface SignReadDeps {
  /** Usuario del JWT, o null si el token no es válido. */
  getUser(authHeader: string): Promise<{ id: string } | null>;
  /**
   * Lee la foto con el JWT del que llama (la RLS decide). `foto: null` = no hay fila visible; `denegado` = privilegio
   * rechazado (42501). Cualquier otro fallo lanza.
   */
  leerFoto(authHeader: string, id: number): Promise<LecturaFoto>;
  readonly origen: ConfigOrigen;
  /** Firma la lectura del objeto. Lanza AlmacenamientoNoDisponibleError si no se puede. */
  firmar(objeto: ObjetoFoto): Promise<LinkFirmado>;
  /** Reporta un error inesperado (Sentry). */
  reportar?(error: unknown, req: Request): Promise<unknown>;
}

interface Falla {
  readonly status: number;
  readonly codigo: string;
  readonly mensaje: string;
  readonly reintentable: boolean;
}

const FALLAS = {
  sinSesion: {
    status: 401,
    codigo: 'sin_sesion',
    mensaje: 'Tu sesión venció o no es válida. Iniciá sesión de nuevo.',
    reintentable: false,
  },
  metodo: {
    status: 405,
    codigo: 'metodo_no_permitido',
    mensaje: 'Este pedido se hace con POST.',
    reintentable: false,
  },
  idInvalido: {
    status: 422,
    codigo: 'valor_fuera_de_rango',
    mensaje: 'Falta el id de la foto o no es un número entero positivo.',
    reintentable: false,
  },
  sinAcceso: {
    status: 403,
    codigo: 'sin_acceso',
    mensaje: 'No tenés acceso a esta foto. Si deberías verla, avisale a un administrador.',
    reintentable: false,
  },
  noEncontrada: {
    status: 404,
    codigo: 'no_encontrada',
    mensaje: 'Esta foto todavía no está disponible. Probá de nuevo cuando termine de subirse.',
    reintentable: false,
  },
  origen: {
    status: 422,
    codigo: 'origen_no_firmable',
    mensaje: 'Esta foto está guardada fuera de nuestro almacenamiento y no se puede abrir desde acá.',
    reintentable: false,
  },
  almacenamiento: {
    status: 503,
    codigo: 'almacenamiento_no_disponible',
    mensaje: 'No pudimos preparar la foto. Reintentá en unos minutos.',
    reintentable: true,
  },
  interno: {
    status: 500,
    codigo: 'error_interno',
    mensaje: 'Algo falló de nuestro lado. Reintentá en unos minutos.',
    reintentable: true,
  },
} satisfies Record<string, Falla>;

function respuesta(status: number, cuerpo: unknown): Response {
  return new Response(JSON.stringify(cuerpo), {
    status,
    headers: {
      ...corsHeaders,
      'Content-Type': 'application/json',
      // El link vence rápido: ningún intermediario lo guarda.
      'Cache-Control': 'no-store',
    },
  });
}

const falla = (f: Falla): Response =>
  respuesta(f.status, { codigo: f.codigo, mensaje: f.mensaje, reintentable: f.reintentable });

/** `id` entero positivo (número o texto de dígitos): bigint de la base, acotado a lo que JS representa sin pérdida. */
export function leerId(valor: unknown): number | null {
  if (typeof valor === 'number') {
    return Number.isSafeInteger(valor) && valor > 0 ? valor : null;
  }
  if (typeof valor === 'string' && /^[0-9]{1,15}$/.test(valor)) {
    const n = Number(valor);
    return n > 0 ? n : null;
  }
  return null;
}

/** Cuerpo del pedido: `{ id }` con el id de la foto (entero positivo, número o texto de dígitos). */
export const pedidoSchema = z.object({
  id: z
    .custom<number | string>((v) => leerId(v) !== null, { message: 'tiene que ser un entero positivo' })
    .transform((v) => leerId(v) as number),
});

export function crearHandler(deps: SignReadDeps): (req: Request) => Promise<Response> {
  return conCors(async (req) => {
    if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
    try {
      if (req.method !== 'POST') return falla(FALLAS.metodo);

      const authHeader = req.headers.get('Authorization');
      if (!authHeader || !/^Bearer\s+\S+/i.test(authHeader)) return falla(FALLAS.sinSesion);
      const user = await deps.getUser(authHeader);
      if (!user) return falla(FALLAS.sinSesion);

      // Cuerpo que no es JSON, que no es un objeto o sin `id` válido: mismo error del contrato (`id_invalido`).
      const pedido = await leerCuerpo(req, pedidoSchema);
      if (!pedido.ok) return falla(FALLAS.idInvalido);
      const id = pedido.value.id;

      const lectura = await deps.leerFoto(authHeader, id);
      // Sin fila visible = sin acceso: no se distingue «no existe» de «no es tuya» (no se puede recorrer ids).
      if (!lectura.ok || lectura.foto === null) return falla(FALLAS.sinAcceso);
      const foto = lectura.foto;

      if (foto.estado_foto !== 'vinculada') return falla(FALLAS.noEncontrada);
      const objeto = resolverObjeto(foto, deps.origen);
      if (objeto === null) return foto.url === null && foto.clave === null ? falla(FALLAS.noEncontrada) : falla(FALLAS.origen);

      // Una foto vieja se resuelve por su URL, y esa URL la pudo escribir el piletero: si apunta a la carpeta de otro
      // usuario, no se firma. (Las fotos con `clave` la arma el servidor y no pasan por acá.)
      if (foto.clave === null || foto.clave === '') {
        const dueno = propietarioDeClave(objeto.clave);
        if (dueno !== null && foto.piletero_id !== null && dueno !== foto.piletero_id.toLowerCase()) {
          return falla(FALLAS.sinAcceso);
        }
      }

      const link = await deps.firmar(objeto);
      return respuesta(200, { url: link.url, expires_at: link.venceEn.toISOString() });
    } catch (error) {
      if (error instanceof AlmacenamientoNoDisponibleError) return falla(FALLAS.almacenamiento);
      console.error('Error en sign-read:', error instanceof Error ? error.message : String(error));
      await deps.reportar?.(error, req);
      return falla(FALLAS.interno);
    }
  });
}
