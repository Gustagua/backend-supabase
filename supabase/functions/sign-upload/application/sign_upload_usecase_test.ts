import { buildSignUploadResponse } from './sign_upload_usecase.ts';
import type { UploadAttemptDescriptor } from '../domain/upload_types.ts';
import { SigningError } from '../providers/upload_provider.ts';

function assertEquals<T>(actual: T, expected: T): void {
  if (actual !== expected) {
    throw new Error(`assertEquals failed: actual=${actual} expected=${expected}`);
  }
}

async function assertRejects(cb: () => Promise<unknown>): Promise<void> {
  let rejected = false;
  try {
    await cb();
  } catch (_) {
    rejected = true;
  }

  if (!rejected) {
    throw new Error('assertRejects failed: promise did not reject');
  }
}

class FakeSigner {
  constructor(
    readonly provider: 'r2' | 'supabase',
    private readonly options: {
      available?: boolean;
      shouldFail?: boolean;
      statusCode?: string;
    } = {}
  ) {}

  isAvailable(): boolean {
    return this.options.available ?? true;
  }

  async sign(_input: {
    userId: string;
    reportId: string;
    fileName: string;
    contentType: string;
  }): Promise<UploadAttemptDescriptor> {
    if (this.options.shouldFail) {
      throw new SigningError(
        `failed-${this.provider}`,
        this.options.statusCode ?? 'SIGN_FAIL',
        true
      );
    }

    return {
      provider: this.provider,
      upload: {
        method: 'PUT',
        url: `https://upload-${this.provider}.example.com`,
        headers: {
          'Content-Type': 'image/png',
        },
      },
      publicUrl: `https://public-${this.provider}.example.com/image.png`,
      meta: {
        objectKey: 'test/image.png',
        bucket: `${this.provider}-bucket`,
      },
    };
  }
}

Deno.test('sign_upload_usecase: usa r2 y ofrece fallback en v2', async () => {
  const response = await buildSignUploadResponse({
    request: {
      files: ['img_1.png'],
      reportId: 'report-1',
      contentType: 'image/png',
      responseVersion: 2,
    },
    userId: 'user-1',
    primarySigner: new FakeSigner('r2'),
    fallbackSigner: new FakeSigner('supabase'),
    allowMultiAttemptResponse: true,
    startedAt: Date.now(),
  });

  assertEquals('providerSelected' in response ? response.providerSelected : null, 'r2');
  assertEquals('fallbackUsed' in response ? response.fallbackUsed : null, false);
  assertEquals(response.uploads.length, 1);
  if (!('providerSelected' in response)) {
    throw new Error('Expected v2 response');
  }
  assertEquals(response.uploads[0].attempts.length, 2);
  assertEquals(response.uploads[0].attempts[0].provider, 'r2');
  assertEquals(response.uploads[0].attempts[1].provider, 'supabase');
});

Deno.test('sign_upload_usecase: fallback a supabase si falla r2', async () => {
  const response = await buildSignUploadResponse({
    request: {
      files: ['img_1.png'],
      reportId: 'report-1',
      contentType: 'image/png',
      responseVersion: 2,
    },
    userId: 'user-1',
    primarySigner: new FakeSigner('r2', { shouldFail: true, statusCode: 'R2_CONFIG_MISSING' }),
    fallbackSigner: new FakeSigner('supabase'),
    allowMultiAttemptResponse: true,
    startedAt: Date.now(),
  });

  assertEquals('providerSelected' in response ? response.providerSelected : null, 'supabase');
  assertEquals('fallbackUsed' in response ? response.fallbackUsed : null, true);
  if (!('providerSelected' in response)) {
    throw new Error('Expected v2 response');
  }
  assertEquals(response.uploads[0].provider, 'supabase');
  assertEquals(response.uploads[0].attempts.length, 1);
});

Deno.test('sign_upload_usecase: retorna contrato v1 compatible', async () => {
  const response = await buildSignUploadResponse({
    request: {
      files: ['img_1.png'],
      reportId: 'report-1',
      contentType: 'image/png',
      responseVersion: 1,
    },
    userId: 'user-1',
    primarySigner: new FakeSigner('r2'),
    fallbackSigner: new FakeSigner('supabase'),
    allowMultiAttemptResponse: true,
    startedAt: Date.now(),
  });

  assertEquals('providerSelected' in response, false);
  assertEquals(response.uploads.length, 1);
  assertEquals('uploadUrl' in response.uploads[0], true);
  assertEquals('headers' in response.uploads[0], true);
});

Deno.test('sign_upload_usecase: falla si ambos providers fallan', async () => {
  await assertRejects(async () => {
    await buildSignUploadResponse({
      request: {
        files: ['img_1.png'],
        reportId: 'report-1',
        contentType: 'image/png',
        responseVersion: 2,
      },
      userId: 'user-1',
      primarySigner: new FakeSigner('r2', { shouldFail: true }),
      fallbackSigner: new FakeSigner('supabase', { shouldFail: true }),
      allowMultiAttemptResponse: true,
      startedAt: Date.now(),
    });
  });
});
