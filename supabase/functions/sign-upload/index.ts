// supabase/functions/sign-upload/index.ts
// Edge Function para generar URLs firmadas de Cloudflare R2.
// Autoriza la subida verificando que el usuario esté autenticado.

import { serve } from 'https://deno.land/std@0.177.0/http/server.ts';
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.55.0';

// ═══════════════════════════════════════════════════════════════════════════
// Funciones de firma AWS S3 (SigV4)
// ═══════════════════════════════════════════════════════════════════════════

async function sha256Hex(data: string): Promise<string> {
  const encoder = new TextEncoder();
  const dataBuffer = encoder.encode(data);
  const hashBuffer = await crypto.subtle.digest('SHA-256', dataBuffer);
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function hmacSha256(key: Uint8Array, data: string): Promise<Uint8Array> {
  const encoder = new TextEncoder();
  const dataBuffer = encoder.encode(data);
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    key,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const signature = await crypto.subtle.sign('HMAC', cryptoKey, dataBuffer);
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
  const kSigning = await hmacSha256(kService, 'aws4_request');
  return kSigning;
}

// ═══════════════════════════════════════════════════════════════════════════
// Handler principal
// ═══════════════════════════════════════════════════════════════════════════

serve(async (req) => {
  const t0 = Date.now();

  // CORS preflight
  if (req.method === 'OPTIONS') {
    return new Response(null, {
      headers: {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'POST, OPTIONS',
        'Access-Control-Allow-Headers': 'Authorization, Content-Type',
      },
    });
  }

  try {
    // ─────────────────────────────────────────────────────────────────────────
    // 1. Autenticación
    // ─────────────────────────────────────────────────────────────────────────
    const authHeader = req.headers.get('Authorization');
    if (!authHeader) {
      return jsonError('Missing auth', 401);
    }

    const jwt = authHeader.replace('Bearer ', '');
    const supabaseUrl = Deno.env.get('SUPABASE_URL');
    const supabaseAnon = Deno.env.get('SUPABASE_ANON_KEY');

    if (!supabaseUrl || !supabaseAnon) {
      return jsonError('Missing supabase env', 500);
    }

    const userClient = createClient(supabaseUrl, supabaseAnon, {
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });

    const {
      data: { user },
      error: userErr,
    } = await userClient.auth.getUser(jwt);

    if (userErr || !user) {
      return jsonError('Auth fail', 401);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 2. Parsear request
    // ─────────────────────────────────────────────────────────────────────────
    const body = await req.json().catch(() => ({}));

    // Soportar formato: { files: ['file1.jpg', 'file2.jpg'] } o { filename: 'file.jpg' }
    const files: string[] = body.files || (body.filename ? [body.filename] : []);
    if (!files || files.length === 0) {
      return jsonError('Missing filename or files', 400);
    }

    const contentType = body.content_type || 'image/jpeg';
    const reportId = body.report_id || body.reportId || 'unknown';

    // ─────────────────────────────────────────────────────────────────────────
    // 3. Rate limit (50 imágenes por hora por usuario)
    // ─────────────────────────────────────────────────────────────────────────
    const since = new Date(Date.now() - 1000 * 60 * 60).toISOString();
    try {
      const { count, error: countErr } = await userClient
        .from('pileteria.reporte_imagenes')
        .select('id', { count: 'exact', head: true })
        .gte('created_at', since);

      if (!countErr && (count ?? 0) >= 50) {
        return jsonError('Rate limit exceeded', 429);
      }
    } catch (rateLimitError) {
      console.log('Rate limit check failed, proceeding:', rateLimitError);
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 4. Configuración R2
    // ─────────────────────────────────────────────────────────────────────────
    const accountId = Deno.env.get('R2_ACCOUNT_ID');
    const accessKey = Deno.env.get('R2_ACCESS_KEY_ID');
    const secretKey = Deno.env.get('R2_SECRET_ACCESS_KEY');
    const bucket = Deno.env.get('R2_BUCKET');
    const publicBase = Deno.env.get('R2_PUBLIC_BASE');
    const region = Deno.env.get('R2_REGION') || 'auto';

    if (!accountId || !accessKey || !secretKey || !bucket || !publicBase) {
      console.error('R2 config missing:', {
        accountId: !accountId,
        accessKey: !accessKey,
        secretKey: !secretKey,
        bucket: !bucket,
        publicBase: !publicBase,
      });
      return jsonError('R2 configuration missing', 500);
    }

    // Host de R2 (permite custom host para evitar bloqueos TLS regionales)
    const host =
      Deno.env.get('R2_S3_HOST') || `${accountId}.r2.cloudflarestorage.com`;
    const service = 's3';

    // ─────────────────────────────────────────────────────────────────────────
    // 5. Generar URLs firmadas para cada archivo
    // ─────────────────────────────────────────────────────────────────────────
    const uploads: Array<{
      fileName: string;
      uploadUrl: string;
      publicUrl: string;
      headers: Record<string, string>;
    }> = [];

    for (const filename of files) {
      const now = new Date();
      const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, '');
      const dateStamp = amzDate.substring(0, 8);

      // Object key: userId/reportId/timestamp_filename
      const timestamp = Date.now();
      const safeName = filename.replace(/[^a-zA-Z0-9._-]/g, '_');
      const objectKey = `${user.id}/${reportId}/${timestamp}_${safeName}`;

      // Firma S3 SigV4
      const method = 'PUT';
      const canonicalUri = `/${bucket}/${objectKey}`;
      const canonicalQuery = '';
      const signedHeaders = 'content-type;host;x-amz-content-sha256;x-amz-date';
      const payloadHash = 'UNSIGNED-PAYLOAD';

      const canonicalHeaders = [
        `content-type:${contentType}`,
        `host:${host}`,
        `x-amz-content-sha256:${payloadHash}`,
        `x-amz-date:${amzDate}`,
        '',
      ].join('\n');

      const canonicalRequest = [
        method,
        canonicalUri,
        canonicalQuery,
        canonicalHeaders,
        signedHeaders,
        payloadHash,
      ].join('\n');

      const algorithm = 'AWS4-HMAC-SHA256';
      const credentialScope = `${dateStamp}/${region}/${service}/aws4_request`;
      const canonicalRequestHash = await sha256Hex(canonicalRequest);

      const stringToSign = [
        algorithm,
        amzDate,
        credentialScope,
        canonicalRequestHash,
      ].join('\n');

      const signingKey = await getSignatureKey(
        secretKey,
        dateStamp,
        region,
        service
      );
      const signature = await hmacSha256Hex(signingKey, stringToSign);

      const authorizationHeader = `${algorithm} Credential=${accessKey}/${credentialScope}, SignedHeaders=${signedHeaders}, Signature=${signature}`;

      const uploadUrl = `https://${host}${canonicalUri}`;
      const publicUrl = `${publicBase}/${objectKey}`;

      uploads.push({
        fileName: filename,
        uploadUrl,
        publicUrl,
        headers: {
          Authorization: authorizationHeader,
          'x-amz-date': amzDate,
          'x-amz-content-sha256': payloadHash,
          'Content-Type': contentType,
        },
      });
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 6. Respuesta
    // ─────────────────────────────────────────────────────────────────────────
    return new Response(
      JSON.stringify({
        uploads,
        duration_ms: Date.now() - t0,
      }),
      {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          'Access-Control-Allow-Origin': '*',
        },
      }
    );
  } catch (e) {
    console.error('sign-upload error:', e);
    return new Response(
      JSON.stringify({
        error: String(e),
        stack: (e as Error)?.stack,
      }),
      {
        status: 500,
        headers: { 'Content-Type': 'application/json' },
      }
    );
  }
});

// Helper para respuestas de error
function jsonError(message: string, status: number): Response {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}
