import type {
  SignUploadResponseV1,
  SignUploadResponseV2,
  SignedUploadResult,
  UploadAttemptDescriptor,
  UploadRequest,
} from '../domain/upload_types.ts';
import type { UploadSigner } from '../providers/upload_provider.ts';
import { SigningError } from '../providers/upload_provider.ts';
import { logWarn } from '../infra/logger.ts';

interface BuildSignUploadResponseInput {
  readonly request: UploadRequest;
  readonly userId: string;
  readonly primarySigner: UploadSigner;
  readonly fallbackSigner: UploadSigner;
  readonly allowMultiAttemptResponse: boolean;
  readonly startedAt: number;
}

interface SignFileResult {
  readonly result: SignedUploadResult;
  readonly fallbackUsed: boolean;
}

function canFallback(error: unknown): boolean {
  if (error instanceof SigningError) {
    return error.retryable || error.code.includes('CONFIG');
  }
  return true;
}

async function buildAttempts(
  request: UploadRequest,
  fileName: string,
  userId: string,
  primarySigner: UploadSigner,
  fallbackSigner: UploadSigner,
  allowMultiAttemptResponse: boolean
): Promise<SignFileResult> {
  const primaryAttempt = await primarySigner.sign({
    userId,
    reportId: request.reportId,
    fileName,
    contentType: request.contentType,
  });

  const attempts: UploadAttemptDescriptor[] = [primaryAttempt];

  if (allowMultiAttemptResponse && fallbackSigner.isAvailable()) {
    try {
      const fallbackAttempt = await fallbackSigner.sign({
        userId,
        reportId: request.reportId,
        fileName,
        contentType: request.contentType,
      });

      if (fallbackAttempt.provider !== primaryAttempt.provider) {
        attempts.push(fallbackAttempt);
      }
    } catch (error) {
      logWarn('Fallback signer pre-generation failed', {
        event: 'sign_upload_fallback_attempt_generation_failed',
        provider: fallbackSigner.provider,
        file_name: fileName,
        error: error instanceof Error ? error.message : String(error),
      });
    }
  }

  return {
    result: {
      fileName,
      strategy: attempts.length > 1 ? 'multi' : 'single',
      provider: primaryAttempt.provider,
      upload: primaryAttempt.upload,
      publicUrl: primaryAttempt.publicUrl,
      meta: primaryAttempt.meta,
      attempts,
    },
    fallbackUsed: false,
  };
}

export async function buildSignUploadResponse(
  input: BuildSignUploadResponseInput
): Promise<SignUploadResponseV1 | SignUploadResponseV2> {
  const uploads: SignedUploadResult[] = [];
  let fallbackUsed = false;

  for (const fileName of input.request.files) {
    try {
      const signed = await buildAttempts(
        input.request,
        fileName,
        input.userId,
        input.primarySigner,
        input.fallbackSigner,
        input.allowMultiAttemptResponse
      );
      uploads.push(signed.result);
      fallbackUsed = fallbackUsed || signed.fallbackUsed;
      continue;
    } catch (primaryError) {
      if (!input.fallbackSigner.isAvailable() || !canFallback(primaryError)) {
        throw primaryError;
      }

      const fallbackAttempt = await input.fallbackSigner.sign({
        userId: input.userId,
        reportId: input.request.reportId,
        fileName,
        contentType: input.request.contentType,
      });

      uploads.push({
        fileName,
        strategy: 'single',
        provider: fallbackAttempt.provider,
        upload: fallbackAttempt.upload,
        publicUrl: fallbackAttempt.publicUrl,
        meta: fallbackAttempt.meta,
        attempts: [fallbackAttempt],
      });

      fallbackUsed = true;
      logWarn('Fallback signer selected', {
        event: 'sign_upload_fallback_selected',
        file_name: fileName,
        fallback_provider: fallbackAttempt.provider,
        fallback_reason:
          primaryError instanceof Error ? primaryError.message : String(primaryError),
      });
    }
  }

  const durationMs = Date.now() - input.startedAt;
  const providerSelected = fallbackUsed
    ? input.fallbackSigner.provider
    : input.primarySigner.provider;

  if (input.request.responseVersion === 1) {
    return {
      uploads: uploads.map((upload) => ({
        fileName: upload.fileName,
        uploadUrl: upload.upload.url,
        publicUrl: upload.publicUrl,
        headers: upload.upload.headers,
      })),
      duration_ms: durationMs,
    };
  }

  return {
    uploads,
    providerSelected,
    fallbackUsed,
    fallbackAvailable: input.fallbackSigner.isAvailable(),
    duration_ms: durationMs,
  };
}
