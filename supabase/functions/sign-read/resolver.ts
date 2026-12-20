// Qué objeto del almacenamiento es una foto de reporte (backend-supabase#44, G-27).
//
// Módulo puro (sin red ni Deno): dado lo que guarda `pileteria.reporte_imagenes` (`clave` y/o `url`) devuelve el objeto
// que sign-read puede firmar, o null si no es uno de los nuestros. Es la barrera contra firmar lo que no corresponde:
// la fila la deja ver la RLS, pero su `url` no es de fiar (la política INSERT solo valida el host), así que NUNCA se
// firma una URL tal cual: se saca la clave y se la busca en NUESTRO bucket.

export type ObjetoFoto =
  | { readonly origen: 'r2'; readonly clave: string }
  | { readonly origen: 'storage'; readonly bucket: string; readonly clave: string };

export interface ConfigOrigen {
  /** Base pública de R2 (`R2_PUBLIC_BASE`): las URLs viejas de R2 empiezan así. */
  readonly r2PublicBase: string | null;
  /** `SUPABASE_URL`: las URLs viejas del Storage propio empiezan así. */
  readonly supabaseUrl: string | null;
  /** Único bucket del Storage propio que se firma (`reportes`). Ningún otro, aunque la URL lo nombre. */
  readonly storageBucket: string;
}

export interface FotoGuardada {
  readonly url: string | null;
  readonly clave: string | null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Una clave es usable si no se sale de su carpeta: sin segmentos vacíos, `.` ni `..`, ni caracteres de control. */
export function claveValida(clave: string): boolean {
  if (clave === '' || clave.length > 1024 || clave.startsWith('/')) return false;
  // deno-lint-ignore no-control-regex
  if (/[\u0000-\u001f\u007f\\]/.test(clave)) return false;
  return clave.split('/').every((s) => s !== '' && s !== '.' && s !== '..');
}

function sinQueryNiFragmento(url: string): string {
  const corte = url.search(/[?#]/);
  return corte === -1 ? url : url.slice(0, corte);
}

function decodificar(ruta: string): string | null {
  try {
    return decodeURIComponent(ruta);
  } catch {
    return null;
  }
}

function sinBarraFinal(valor: string): string {
  return valor.trim().replace(/\/+$/, '');
}

export function resolverObjeto(foto: FotoGuardada, cfg: ConfigOrigen): ObjetoFoto | null {
  // La clave la arma el servidor al vincular la foto (sign-upload v3): es de R2 y se firma tal cual.
  if (foto.clave !== null && foto.clave !== '') {
    return claveValida(foto.clave) ? { origen: 'r2', clave: foto.clave } : null;
  }
  if (foto.url === null || foto.url.trim() === '') return null;
  const url = sinQueryNiFragmento(foto.url.trim());

  if (cfg.r2PublicBase) {
    const base = `${sinBarraFinal(cfg.r2PublicBase)}/`;
    if (url.toLowerCase().startsWith(base.toLowerCase())) {
      const clave = decodificar(url.slice(base.length));
      return clave !== null && claveValida(clave) ? { origen: 'r2', clave } : null;
    }
  }

  if (cfg.supabaseUrl) {
    const base = `${sinBarraFinal(cfg.supabaseUrl)}/storage/v1/object/`;
    if (url.toLowerCase().startsWith(base.toLowerCase())) {
      // <public|authenticated|sign>/<bucket>/<clave>
      const partes = url.slice(base.length).split('/');
      if (partes.length < 3 || !['public', 'authenticated', 'sign'].includes(partes[0])) return null;
      const bucket = decodificar(partes[1]);
      const clave = decodificar(partes.slice(2).join('/'));
      if (bucket !== cfg.storageBucket || clave === null || !claveValida(clave)) return null;
      return { origen: 'storage', bucket, clave };
    }
  }
  return null;
}

/**
 * Dueño que declara la clave en su carpeta: `<uuid>/…` (subida vieja) o `reportes/<uuid>/…` (v3). null si no sigue
 * ninguno de los dos formatos (fotos migradas del sistema anterior).
 */
export function propietarioDeClave(clave: string): string | null {
  const [a, b] = clave.split('/');
  if (UUID.test(a)) return a.toLowerCase();
  if (a === 'reportes' && b !== undefined && UUID.test(b)) return b.toLowerCase();
  return null;
}
