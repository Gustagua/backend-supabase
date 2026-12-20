import { encodePath, presignUrl } from '../sign-upload/providers/sigv4.ts';

/** El almacenamiento no está configurado o no respondió: quien llama puede reintentar. */
export class AlmacenamientoNoDisponibleError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AlmacenamientoNoDisponibleError';
  }
}

export interface R2LecturaConfig {
  readonly accessKeyId?: string;
  readonly secretAccessKey?: string;
  readonly bucket?: string;
  readonly region: string;
  readonly host: string;
  /** Segundos de vida del link. */
  readonly ttlSeconds: number;
}

export interface LinkFirmado {
  readonly url: string;
  readonly venceEn: Date;
}

/** Link firmado (SigV4, `GET`) de un objeto de R2. No toca la red: solo calcula la firma. */
export class R2Lectura {
  constructor(
    private readonly config: R2LecturaConfig,
    private readonly now: () => Date = () => new Date(),
  ) {}

  async firmar(clave: string): Promise<LinkFirmado> {
    const c = this.config;
    if (!c.accessKeyId || !c.secretAccessKey || !c.bucket || !c.host) {
      throw new AlmacenamientoNoDisponibleError('R2 configuration missing');
    }
    const ahora = this.now();
    const url = await presignUrl({
      method: 'GET',
      host: c.host,
      path: encodePath(`/${c.bucket}/${clave}`),
      region: c.region,
      accessKeyId: c.accessKeyId,
      secretAccessKey: c.secretAccessKey,
      expiresSeconds: c.ttlSeconds,
      now: ahora,
    });
    return { url, venceEn: new Date(ahora.getTime() + c.ttlSeconds * 1000) };
  }
}

/** Vida del link: 5 minutos por defecto (`SIGN_READ_URL_TTL_SECONDS`), con tope de 1 hora. */
export function leerTtl(valor: string | undefined): number {
  const n = Number(valor || '300');
  return Number.isFinite(n) && n > 0 ? Math.min(Math.floor(n), 3600) : 300;
}

export function createR2LecturaFromEnv(): R2Lectura {
  const accountId = Deno.env.get('R2_ACCOUNT_ID');
  return new R2Lectura({
    accessKeyId: Deno.env.get('R2_ACCESS_KEY_ID'),
    secretAccessKey: Deno.env.get('R2_SECRET_ACCESS_KEY'),
    bucket: Deno.env.get('R2_BUCKET'),
    region: Deno.env.get('R2_REGION') || 'auto',
    host: Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`,
    ttlSeconds: leerTtl(Deno.env.get('SIGN_READ_URL_TTL_SECONDS')),
  });
}
