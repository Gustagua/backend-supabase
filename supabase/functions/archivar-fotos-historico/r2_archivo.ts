// Operaciones de R2 del archivado del histórico (backend-supabase#27): HEAD, COPY y DELETE firmados con SigV4 (Authorization).
//
// Usa un token de R2 PROPIO del archivado (`R2_ARCHIVO_ACCESS_KEY_ID` / `R2_ARCHIVO_SECRET_ACCESS_KEY`), distinto del de subida
// (`R2_ACCESS_KEY_ID`) y del de lectura. Nunca cae al de subida: sin las variables propias, el archivado no está disponible.
// Los permisos mínimos del token están en docs/archivado-historico.md.

import { encodePath, signedHeadersFor } from '../sign-upload/providers/sigv4.ts';

/** Prefijo de la papelera: lo que se elimina del histórico se copia acá y R2 lo vacía solo (regla de lifecycle). */
export const PREFIJO_PAPELERA = '_papelera/';

export function clavePapelera(clave: string): string {
  return `${PREFIJO_PAPELERA}${clave}`;
}

/** R2 no está configurado, no respondió o respondió algo inesperado: la tanda se puede reintentar. */
export class ArchivoR2Error extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ArchivoR2Error';
  }
}

export interface ObjetoR2 {
  readonly bytes: number;
}

/** Lo que el caso de uso necesita de R2. Los tests usan una falsa en memoria. */
export interface ArchivoR2 {
  /** Tamaño del objeto, o null si no existe. */
  head(clave: string): Promise<ObjetoR2 | null>;
  /** Copia `origen` en `destino` dentro del bucket. false si el origen no existe. */
  copy(origen: string, destino: string): Promise<boolean>;
  /** Borra el objeto; si no existe, no falla. */
  delete(clave: string): Promise<void>;
}

export interface R2ArchivoConfig {
  readonly accessKeyId?: string;
  readonly secretAccessKey?: string;
  readonly bucket?: string;
  readonly region: string;
  readonly host: string;
  readonly fetchTimeoutMs: number;
}

export class R2Archivo implements ArchivoR2 {
  constructor(
    private readonly config: R2ArchivoConfig,
    private readonly now: () => Date = () => new Date(),
    private readonly fetchFn: typeof fetch = fetch,
  ) {}

  isAvailable(): boolean {
    const c = this.config;
    return Boolean(c.accessKeyId && c.secretAccessKey && c.bucket && c.host);
  }

  private path(clave: string): string {
    return encodePath(`/${this.config.bucket}/${clave}`);
  }

  private async pedir(
    method: 'HEAD' | 'PUT' | 'DELETE',
    clave: string,
    extraHeaders?: Record<string, string>,
  ): Promise<Response> {
    const c = this.config;
    if (!this.isAvailable()) throw new ArchivoR2Error('R2 configuration missing (token de archivado)');
    const path = this.path(clave);
    const headers = await signedHeadersFor({
      method,
      host: c.host,
      path,
      region: c.region,
      accessKeyId: c.accessKeyId!,
      secretAccessKey: c.secretAccessKey!,
      now: this.now(),
      extraHeaders,
    });
    try {
      return await this.fetchFn(`https://${c.host}${path}`, {
        method,
        headers,
        signal: AbortSignal.timeout(c.fetchTimeoutMs),
      });
    } catch (error) {
      throw new ArchivoR2Error(`R2 ${method} failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  async head(clave: string): Promise<ObjetoR2 | null> {
    const res = await this.pedir('HEAD', clave);
    if (res.status === 404) return null;
    if (!res.ok) throw new ArchivoR2Error(`R2 HEAD responded ${res.status}`);
    const bytes = Number(res.headers.get('content-length'));
    if (!Number.isFinite(bytes)) throw new ArchivoR2Error('R2 HEAD without content-length');
    return { bytes };
  }

  async copy(origen: string, destino: string): Promise<boolean> {
    const res = await this.pedir('PUT', destino, { 'x-amz-copy-source': this.path(origen) });
    // Se vacía el cuerpo para liberar la conexión; el resultado real lo confirma el HEAD de la copia.
    const cuerpo = await res.text().catch(() => '');
    if (res.status === 404) return false;
    if (!res.ok) throw new ArchivoR2Error(`R2 COPY responded ${res.status}`);
    // S3 puede contestar 200 con un <Error> en el cuerpo.
    if (/<Error>/i.test(cuerpo)) throw new ArchivoR2Error('R2 COPY responded 200 with an error body');
    return true;
  }

  async delete(clave: string): Promise<void> {
    const res = await this.pedir('DELETE', clave);
    await res.body?.cancel();
    // S3 responde 204 también si el objeto no existía.
    if (!res.ok && res.status !== 404) throw new ArchivoR2Error(`R2 DELETE responded ${res.status}`);
  }
}

export function createR2ArchivoFromEnv(): R2Archivo {
  const accountId = Deno.env.get('R2_ACCOUNT_ID');
  return new R2Archivo({
    accessKeyId: Deno.env.get('R2_ARCHIVO_ACCESS_KEY_ID'),
    secretAccessKey: Deno.env.get('R2_ARCHIVO_SECRET_ACCESS_KEY'),
    bucket: Deno.env.get('R2_BUCKET'),
    region: Deno.env.get('R2_REGION') || 'auto',
    host: Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`,
    fetchTimeoutMs: 15_000,
  });
}
