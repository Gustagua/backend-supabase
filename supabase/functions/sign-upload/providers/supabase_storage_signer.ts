import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.55.0';

import type { UploadAttemptDescriptor } from '../domain/upload_types.ts';
import type { SignerInput, UploadSigner } from './upload_provider.ts';
import { SigningError } from './upload_provider.ts';

interface SupabaseStorageSignerConfig {
  readonly supabaseUrl?: string;
  readonly serviceRoleKey?: string;
  readonly bucket: string;
  readonly publicBase?: string;
}

function sanitizeName(fileName: string): string {
  return fileName.replace(/[^a-zA-Z0-9._-]/g, '_');
}

function buildObjectKey(input: SignerInput): string {
  const timestamp = Date.now();
  const safeName = sanitizeName(input.fileName);
  return `${input.userId}/${input.reportId}/${timestamp}_${safeName}`;
}

function buildPublicUrl(config: SupabaseStorageSignerConfig, objectKey: string): string {
  if (config.publicBase && config.publicBase.trim().length > 0) {
    return `${config.publicBase.replace(/\/$/, '')}/${objectKey}`;
  }

  return `${config.supabaseUrl}/storage/v1/object/public/${config.bucket}/${objectKey}`;
}

export class SupabaseStorageSigner implements UploadSigner {
  readonly provider = 'supabase' as const;

  constructor(private readonly config: SupabaseStorageSignerConfig) {}

  isAvailable(): boolean {
    return Boolean(this.config.supabaseUrl && this.config.serviceRoleKey && this.config.bucket);
  }

  async sign(input: SignerInput): Promise<UploadAttemptDescriptor> {
    if (!this.isAvailable()) {
      throw new SigningError(
        'Supabase storage fallback configuration missing',
        'SUPABASE_FALLBACK_CONFIG_MISSING',
        false
      );
    }

    const objectKey = buildObjectKey(input);
    const supabase = createClient(this.config.supabaseUrl!, this.config.serviceRoleKey!);

    const { data, error } = await supabase.storage
      .from(this.config.bucket)
      .createSignedUploadUrl(objectKey);

    if (error || !data?.signedUrl) {
      throw new SigningError(
        `Supabase signed upload failed: ${error?.message ?? 'missing signedUrl'}`,
        'SUPABASE_SIGNING_FAILED',
        true
      );
    }

    const uploadUrl = data.signedUrl.startsWith('http')
      ? data.signedUrl
      : `${this.config.supabaseUrl}${data.signedUrl}`;

    return {
      provider: this.provider,
      upload: {
        method: 'PUT',
        url: uploadUrl,
        headers: {
          'Content-Type': input.contentType,
        },
      },
      publicUrl: buildPublicUrl(this.config, objectKey),
      meta: {
        objectKey,
        bucket: this.config.bucket,
      },
    };
  }
}

export function createSupabaseStorageSignerFromEnv(): SupabaseStorageSigner {
  return new SupabaseStorageSigner({
    supabaseUrl: Deno.env.get('SUPABASE_URL'),
    serviceRoleKey: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY'),
    bucket: Deno.env.get('SUPABASE_STORAGE_BUCKET') || 'reportes',
    publicBase: Deno.env.get('SUPABASE_PUBLIC_BASE'),
  });
}
