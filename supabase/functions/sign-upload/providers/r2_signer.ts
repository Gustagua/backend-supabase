import type { UploadAttemptDescriptor } from '../domain/upload_types.ts';
import type { SignerInput, UploadSigner } from './upload_provider.ts';
import { SigningError } from './upload_provider.ts';

interface R2SignerConfig {
  readonly accountId?: string;
  readonly accessKeyId?: string;
  readonly secretAccessKey?: string;
  readonly bucket?: string;
  readonly publicBase?: string;
  readonly region: string;
  readonly host: string;
}

async function sha256Hex(data: string): Promise<string> {
  const encoder = new TextEncoder();
  const hashBuffer = await crypto.subtle.digest('SHA-256', encoder.encode(data));
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function hmacSha256(key: Uint8Array, data: string): Promise<Uint8Array> {
  const encoder = new TextEncoder();
  const normalizedKey = Uint8Array.from(key);
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    normalizedKey.buffer,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const signature = await crypto.subtle.sign('HMAC', cryptoKey, encoder.encode(data));
  return new Uint8Array(signature);
}

async function hmacSha256Hex(key: Uint8Array, data: string): Promise<string> {
  const signature = await hmacSha256(key, data);
  return Array.from(signature)
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function getSignatureKey(
  key: string,
  dateStamp: string,
  regionName: string,
  serviceName: string
): Promise<Uint8Array> {
  const encoder = new TextEncoder();
  const kDate = await hmacSha256(encoder.encode(`AWS4${key}`), dateStamp);
  const kRegion = await hmacSha256(kDate, regionName);
  const kService = await hmacSha256(kRegion, serviceName);
  return hmacSha256(kService, 'aws4_request');
}

function sanitizeName(fileName: string): string {
  return fileName.replace(/[^a-zA-Z0-9._-]/g, '_');
}

function buildObjectKey(input: SignerInput): string {
  const timestamp = Date.now();
  const safeName = sanitizeName(input.fileName);
  return `${input.userId}/${input.reportId}/${timestamp}_${safeName}`;
}

export class R2Signer implements UploadSigner {
  readonly provider = 'r2' as const;

  constructor(private readonly config: R2SignerConfig) {}

  isAvailable(): boolean {
    return Boolean(
      this.config.accountId &&
        this.config.accessKeyId &&
        this.config.secretAccessKey &&
        this.config.bucket &&
        this.config.publicBase
    );
  }

  async sign(input: SignerInput): Promise<UploadAttemptDescriptor> {
    if (!this.isAvailable()) {
      throw new SigningError('R2 configuration missing', 'R2_CONFIG_MISSING', false);
    }

    const objectKey = buildObjectKey(input);
    const now = new Date();
    const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, '');
    const dateStamp = amzDate.substring(0, 8);

    const method = 'PUT';
    const canonicalUri = `/${this.config.bucket}/${objectKey}`;
    const signedHeaders = 'content-type;host;x-amz-content-sha256;x-amz-date';
    const payloadHash = 'UNSIGNED-PAYLOAD';

    const canonicalHeaders = [
      `content-type:${input.contentType}`,
      `host:${this.config.host}`,
      `x-amz-content-sha256:${payloadHash}`,
      `x-amz-date:${amzDate}`,
      '',
    ].join('\n');

    const canonicalRequest = [
      method,
      canonicalUri,
      '',
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    const algorithm = 'AWS4-HMAC-SHA256';
    const service = 's3';
    const credentialScope = `${dateStamp}/${this.config.region}/${service}/aws4_request`;
    const canonicalRequestHash = await sha256Hex(canonicalRequest);

    const stringToSign = [algorithm, amzDate, credentialScope, canonicalRequestHash].join(
      '\n'
    );

    let signature = '';
    try {
      const signingKey = await getSignatureKey(
        this.config.secretAccessKey!,
        dateStamp,
        this.config.region,
        service
      );
      signature = await hmacSha256Hex(signingKey, stringToSign);
    } catch (error) {
      throw new SigningError(
        `R2 signing failed: ${error instanceof Error ? error.message : String(error)}`,
        'R2_SIGNING_FAILED',
        true
      );
    }

    const authorizationHeader = `${algorithm} Credential=${this.config.accessKeyId}/${credentialScope}, SignedHeaders=${signedHeaders}, Signature=${signature}`;

    return {
      provider: this.provider,
      upload: {
        method: 'PUT',
        url: `https://${this.config.host}${canonicalUri}`,
        headers: {
          Authorization: authorizationHeader,
          'x-amz-date': amzDate,
          'x-amz-content-sha256': payloadHash,
          'Content-Type': input.contentType,
        },
      },
      publicUrl: `${this.config.publicBase}/${objectKey}`,
      meta: {
        objectKey,
        bucket: this.config.bucket!,
      },
    };
  }
}

export function createR2SignerFromEnv(): R2Signer {
  const accountId = Deno.env.get('R2_ACCOUNT_ID');
  const host = Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`;

  return new R2Signer({
    accountId,
    accessKeyId: Deno.env.get('R2_ACCESS_KEY_ID'),
    secretAccessKey: Deno.env.get('R2_SECRET_ACCESS_KEY'),
    bucket: Deno.env.get('R2_BUCKET'),
    publicBase: Deno.env.get('R2_PUBLIC_BASE'),
    region: Deno.env.get('R2_REGION') || 'auto',
    host,
  });
}
