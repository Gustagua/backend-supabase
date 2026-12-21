// AWS Signature V4 mínimo para el almacenamiento compatible con S3 (Cloudflare R2): dirección prefirmada (query string) y
// encabezado Authorization. Lo usa solo sign-upload v3; r2_signer.ts (v1/v2) no cambia.

const encoder = new TextEncoder();

function toHex(bytes: ArrayBuffer | Uint8Array): string {
  return Array.from(new Uint8Array(bytes))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

export async function sha256Hex(data: string): Promise<string> {
  return toHex(await crypto.subtle.digest('SHA-256', encoder.encode(data)));
}

async function hmac(key: Uint8Array, data: string): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    Uint8Array.from(key).buffer,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  return new Uint8Array(await crypto.subtle.sign('HMAC', cryptoKey, encoder.encode(data)));
}

async function signingKey(
  secret: string,
  dateStamp: string,
  region: string,
  service: string
): Promise<Uint8Array> {
  const kDate = await hmac(encoder.encode(`AWS4${secret}`), dateStamp);
  const kRegion = await hmac(kDate, region);
  const kService = await hmac(kRegion, service);
  return hmac(kService, 'aws4_request');
}

/** Codificación de la norma SigV4: todo menos A-Z a-z 0-9 - _ . ~ */
export function uriEncode(value: string): string {
  return encodeURIComponent(value).replace(
    /[!'()*]/g,
    (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`
  );
}

/** `/a/b c` → `/a/b%20c` (cada segmento codificado, las barras quedan). */
export function encodePath(path: string): string {
  return path.split('/').map(uriEncode).join('/');
}

export function formatAmzDate(now: Date): string {
  return now.toISOString().replace(/[:-]|\.\d{3}/g, '');
}

export interface Credentials {
  readonly accessKeyId: string;
  readonly secretAccessKey: string;
  readonly region: string;
  readonly service?: string;
}

export interface PresignInput extends Credentials {
  readonly method: string;
  readonly host: string;
  /** Ruta ya codificada (ver encodePath). */
  readonly path: string;
  readonly expiresSeconds: number;
  readonly now: Date;
  /** Encabezados que se firman además de `host` (nombres en minúscula). El cliente tiene que mandarlos tal cual. */
  readonly signedHeaders?: Readonly<Record<string, string>>;
}

/** Dirección prefirmada (SigV4 por query string, payload sin firmar). */
export async function presignUrl(input: PresignInput): Promise<string> {
  const service = input.service ?? 's3';
  const amzDate = formatAmzDate(input.now);
  const dateStamp = amzDate.slice(0, 8);
  const scope = `${dateStamp}/${input.region}/${service}/aws4_request`;

  const headers: Record<string, string> = { host: input.host };
  for (const [name, value] of Object.entries(input.signedHeaders ?? {})) {
    headers[name.toLowerCase()] = value.trim();
  }
  const names = Object.keys(headers).sort();
  const signedHeaders = names.join(';');
  const canonicalHeaders = names.map((n) => `${n}:${headers[n]}\n`).join('');

  const query: Record<string, string> = {
    'X-Amz-Algorithm': 'AWS4-HMAC-SHA256',
    'X-Amz-Credential': `${input.accessKeyId}/${scope}`,
    'X-Amz-Date': amzDate,
    'X-Amz-Expires': String(input.expiresSeconds),
    'X-Amz-SignedHeaders': signedHeaders,
  };
  const canonicalQuery = Object.keys(query)
    .sort()
    .map((k) => `${uriEncode(k)}=${uriEncode(query[k])}`)
    .join('&');

  const canonicalRequest = [
    input.method,
    input.path,
    canonicalQuery,
    canonicalHeaders,
    signedHeaders,
    'UNSIGNED-PAYLOAD',
  ].join('\n');
  const stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    scope,
    await sha256Hex(canonicalRequest),
  ].join('\n');
  const key = await signingKey(input.secretAccessKey, dateStamp, input.region, service);
  const signature = toHex(await hmac(key, stringToSign));

  return `https://${input.host}${input.path}?${canonicalQuery}&X-Amz-Signature=${signature}`;
}

export interface SignedRequestInput extends Credentials {
  readonly method: string;
  readonly host: string;
  readonly path: string;
  readonly now: Date;
  /**
   * Encabezados que se firman además de `host`, `x-amz-content-sha256` y `x-amz-date` (nombres en minúscula o no: se
   * normalizan), p. ej. `x-amz-copy-source` en un COPY. Salen en el resultado: quien llama los manda tal cual.
   */
  readonly extraHeaders?: Readonly<Record<string, string>>;
  /** SHA-256 hexadecimal del cuerpo. Sin cuerpo (HEAD, DELETE, COPY) es el de la cadena vacía. */
  readonly payloadHash?: string;
}

const EMPTY_SHA256 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

/**
 * Encabezados de un pedido firmado con Authorization, para lo que hace el servidor con el token de archivo: HEAD, DELETE
 * y COPY (el origen del COPY va en `extraHeaders['x-amz-copy-source']`, con la ruta ya codificada). Sin cuerpo salvo que
 * se pase `payloadHash`.
 */
export async function signedHeadersFor(input: SignedRequestInput): Promise<Record<string, string>> {
  const service = input.service ?? 's3';
  const amzDate = formatAmzDate(input.now);
  const dateStamp = amzDate.slice(0, 8);
  const scope = `${dateStamp}/${input.region}/${service}/aws4_request`;
  const payloadHash = input.payloadHash ?? EMPTY_SHA256;

  const headers: Record<string, string> = {
    host: input.host,
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
  };
  for (const [name, value] of Object.entries(input.extraHeaders ?? {})) {
    headers[name.toLowerCase()] = value.trim();
  }
  const names = Object.keys(headers).sort();
  const signedHeaders = names.join(';');
  const canonicalHeaders = names.map((n) => `${n}:${headers[n]}\n`).join('');

  const canonicalRequest = [
    input.method,
    input.path,
    '',
    canonicalHeaders,
    signedHeaders,
    payloadHash,
  ].join('\n');
  const stringToSign = [
    'AWS4-HMAC-SHA256',
    amzDate,
    scope,
    await sha256Hex(canonicalRequest),
  ].join('\n');
  const key = await signingKey(input.secretAccessKey, dateStamp, input.region, service);
  const signature = toHex(await hmac(key, stringToSign));
  // `host` lo pone el cliente HTTP solo; el resto sale para mandarlo tal cual.
  const salida: Record<string, string> = {
    Authorization: `AWS4-HMAC-SHA256 Credential=${input.accessKeyId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
  };
  for (const n of names) if (n !== 'host') salida[n] = headers[n];
  return salida;
}
