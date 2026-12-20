import type {
  ObjectInfo,
  ObjectStorage,
  PresignedPut,
  PresignPutInput,
} from './object_storage.ts';
import { StorageUnavailableError } from './object_storage.ts';
import { encodePath, presignUrl, signedHeadersFor } from './sigv4.ts';

export interface R2ObjectsConfig {
  readonly accountId?: string;
  readonly accessKeyId?: string;
  readonly secretAccessKey?: string;
  readonly bucket?: string;
  readonly region: string;
  readonly host: string;
  /** Segundos de vida de la dirección prefirmada. */
  readonly urlTtlSeconds: number;
  /** Firma el tamaño exacto (`Content-Length`). Se apaga solo si la prueba manual en el bucket real dice que R2 no lo respeta. */
  readonly firmarTamano: boolean;
  /** Pide «solo si no existe» (`If-None-Match: *`) en el PUT. Se apaga solo si la prueba manual dice que no funciona. */
  readonly soloSiNoExiste: boolean;
  readonly fetchTimeoutMs: number;
}

export class R2Objects implements ObjectStorage {
  constructor(
    private readonly config: R2ObjectsConfig,
    private readonly now: () => Date = () => new Date(),
    private readonly fetchFn: typeof fetch = fetch
  ) {}

  isAvailable(): boolean {
    const c = this.config;
    return Boolean(c.accessKeyId && c.secretAccessKey && c.bucket && c.host);
  }

  private path(key: string): string {
    return encodePath(`/${this.config.bucket}/${key}`);
  }

  private requireAvailable(): void {
    if (!this.isAvailable()) {
      throw new StorageUnavailableError('R2 configuration missing');
    }
  }

  async presignPut(input: PresignPutInput): Promise<PresignedPut> {
    this.requireAvailable();
    const c = this.config;
    const ahora = this.now();

    // Lo que se firma es lo que el teléfono tiene que mandar: tipo siempre; tamaño y «solo si no existe» según la config.
    const headers: Record<string, string> = { 'Content-Type': input.contentType };
    const firmados: Record<string, string> = { 'content-type': input.contentType };
    if (c.firmarTamano) {
      headers['Content-Length'] = String(input.bytes);
      firmados['content-length'] = String(input.bytes);
    }
    if (c.soloSiNoExiste) {
      headers['If-None-Match'] = '*';
      firmados['if-none-match'] = '*';
    }

    const url = await presignUrl({
      method: 'PUT',
      host: c.host,
      path: this.path(input.key),
      region: c.region,
      accessKeyId: c.accessKeyId!,
      secretAccessKey: c.secretAccessKey!,
      expiresSeconds: c.urlTtlSeconds,
      now: ahora,
      signedHeaders: firmados,
    });
    return { url, headers, venceEn: new Date(ahora.getTime() + c.urlTtlSeconds * 1000) };
  }

  private async request(method: 'HEAD' | 'DELETE', key: string): Promise<Response> {
    this.requireAvailable();
    const c = this.config;
    const path = this.path(key);
    const headers = await signedHeadersFor({
      method,
      host: c.host,
      path,
      region: c.region,
      accessKeyId: c.accessKeyId!,
      secretAccessKey: c.secretAccessKey!,
      now: this.now(),
    });
    try {
      return await this.fetchFn(`https://${c.host}${path}`, {
        method,
        headers,
        signal: AbortSignal.timeout(c.fetchTimeoutMs),
      });
    } catch (error) {
      throw new StorageUnavailableError(
        `R2 ${method} failed: ${error instanceof Error ? error.message : String(error)}`
      );
    }
  }

  async head(key: string): Promise<ObjectInfo | null> {
    const res = await this.request('HEAD', key);
    if (res.status === 404) return null;
    if (!res.ok) throw new StorageUnavailableError(`R2 HEAD responded ${res.status}`);
    const bytes = Number(res.headers.get('content-length'));
    if (!Number.isFinite(bytes)) throw new StorageUnavailableError('R2 HEAD without content-length');
    return { bytes };
  }

  async delete(key: string): Promise<void> {
    const res = await this.request('DELETE', key);
    // S3 responde 204 también si el objeto no existía.
    if (!res.ok && res.status !== 404) {
      throw new StorageUnavailableError(`R2 DELETE responded ${res.status}`);
    }
  }
}

function leerBool(valor: string | undefined, porDefecto: boolean): boolean {
  if (valor === undefined || valor.trim() === '') return porDefecto;
  return valor.trim().toLowerCase() !== 'false';
}

export function createR2ObjectsFromEnv(): R2Objects {
  const accountId = Deno.env.get('R2_ACCOUNT_ID');
  const ttl = Number(Deno.env.get('SIGN_UPLOAD_V3_URL_TTL_SECONDS') || '900');
  return new R2Objects({
    accountId,
    accessKeyId: Deno.env.get('R2_ACCESS_KEY_ID'),
    secretAccessKey: Deno.env.get('R2_SECRET_ACCESS_KEY'),
    bucket: Deno.env.get('R2_BUCKET'),
    region: Deno.env.get('R2_REGION') || 'auto',
    host: Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`,
    urlTtlSeconds: Number.isFinite(ttl) && ttl > 0 ? Math.min(ttl, 3600) : 900,
    firmarTamano: leerBool(Deno.env.get('SIGN_UPLOAD_V3_FIRMAR_TAMANO'), true),
    soloSiNoExiste: leerBool(Deno.env.get('SIGN_UPLOAD_V3_SOLO_SI_NO_EXISTE'), true),
    fetchTimeoutMs: 10_000,
  });
}
