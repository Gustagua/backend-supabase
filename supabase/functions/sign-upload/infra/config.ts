import { createR2SignerFromEnv } from '../providers/r2_signer.ts';
import { createSupabaseStorageSignerFromEnv } from '../providers/supabase_storage_signer.ts';

export interface SignUploadRuntimeConfig {
  readonly maxFilesPerHour: number;
  readonly allowMultiAttemptResponse: boolean;
}

export function loadRuntimeConfig(): SignUploadRuntimeConfig {
  const maxFilesPerHour = Number(Deno.env.get('SIGN_UPLOAD_MAX_FILES_PER_HOUR') || '50');
  const allowMultiAttemptResponse =
    (Deno.env.get('SIGN_UPLOAD_MULTI_ATTEMPT') || 'true').toLowerCase() !== 'false';

  return {
    maxFilesPerHour: Number.isFinite(maxFilesPerHour) ? maxFilesPerHour : 50,
    allowMultiAttemptResponse,
  };
}

export function createUploadSigners() {
  return {
    r2: createR2SignerFromEnv(),
    supabase: createSupabaseStorageSignerFromEnv(),
  };
}
