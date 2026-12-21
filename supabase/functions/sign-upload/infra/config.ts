import { createR2SignerFromEnv } from '../providers/r2_signer.ts';
import { createSupabaseStorageSignerFromEnv } from '../providers/supabase_storage_signer.ts';

export interface SignUploadRuntimeConfig {
  readonly maxFilesPerHour: number;
  readonly allowMultiAttemptResponse: boolean;
}

export function loadRuntimeConfig(): SignUploadRuntimeConfig {
  const maxFilesPerHour = Math.floor(Number(Deno.env.get('SIGN_UPLOAD_MAX_FILES_PER_HOUR') || '50'));
  const allowMultiAttemptResponse =
    (Deno.env.get('SIGN_UPLOAD_MULTI_ATTEMPT') || 'true').toLowerCase() !== 'false';

  return {
    maxFilesPerHour: Number.isFinite(maxFilesPerHour) && maxFilesPerHour > 0 ? maxFilesPerHour : 50,
    allowMultiAttemptResponse,
  };
}

export function createUploadSigners() {
  return {
    r2: createR2SignerFromEnv(),
    supabase: createSupabaseStorageSignerFromEnv(),
  };
}

export interface SignUploadV3Config {
  /** Firmas nuevas por usuario y por hora (decisión de Cristian, 21/12/2026: 100 por hora). */
  readonly maxFirmasPorHora: number;
  readonly publicBase: string | null;
}

export function loadV3Config(): SignUploadV3Config {
  const max = Number(Deno.env.get('SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA') || '100');
  const base = (Deno.env.get('R2_PUBLIC_BASE') || '').trim().replace(/\/+$/, '');
  return {
    maxFirmasPorHora: Number.isFinite(max) && max > 0 ? Math.floor(max) : 100,
    publicBase: base === '' ? null : base,
  };
}
