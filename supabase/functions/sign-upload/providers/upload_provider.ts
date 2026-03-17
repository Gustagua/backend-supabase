import type { UploadAttemptDescriptor, UploadProvider } from '../domain/upload_types.ts';

export class SigningError extends Error {
  constructor(
    message: string,
    readonly code: string,
    readonly retryable: boolean
  ) {
    super(message);
    this.name = 'SigningError';
  }
}

export interface SignerInput {
  readonly userId: string;
  readonly reportId: string;
  readonly fileName: string;
  readonly contentType: string;
}

export interface UploadSigner {
  readonly provider: UploadProvider;
  isAvailable(): boolean;
  sign(input: SignerInput): Promise<UploadAttemptDescriptor>;
}
