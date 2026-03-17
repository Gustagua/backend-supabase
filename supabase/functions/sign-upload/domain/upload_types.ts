export type UploadProvider = 'r2' | 'supabase';

export interface UploadRequest {
  readonly files: string[];
  readonly reportId: string;
  readonly contentType: string;
  readonly responseVersion: 1 | 2;
}

export interface UploadActionDescriptor {
  readonly method: 'PUT' | 'POST';
  readonly url: string;
  readonly headers: Record<string, string>;
}

export interface UploadAttemptDescriptor {
  readonly provider: UploadProvider;
  readonly upload: UploadActionDescriptor;
  readonly publicUrl: string;
  readonly meta: Record<string, string>;
}

export interface SignedUploadResult {
  readonly fileName: string;
  readonly strategy: 'single' | 'multi';
  readonly provider: UploadProvider;
  readonly upload: UploadActionDescriptor;
  readonly publicUrl: string;
  readonly meta: Record<string, string>;
  readonly attempts: UploadAttemptDescriptor[];
}

export interface SignUploadResponseV2 {
  readonly uploads: SignedUploadResult[];
  readonly providerSelected: UploadProvider;
  readonly fallbackUsed: boolean;
  readonly fallbackAvailable: boolean;
  readonly duration_ms: number;
}

export interface SignUploadResponseV1 {
  readonly uploads: Array<{
    readonly fileName: string;
    readonly uploadUrl: string;
    readonly publicUrl: string;
    readonly headers: Record<string, string>;
  }>;
  readonly duration_ms: number;
}

export interface AuthenticatedUser {
  readonly id: string;
  readonly jwt: string;
}
