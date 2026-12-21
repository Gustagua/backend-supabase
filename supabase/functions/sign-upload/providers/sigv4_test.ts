import assert from 'node:assert/strict';
import { encodePath, presignUrl, signedHeadersFor, uriEncode } from './sigv4.ts';

Deno.test('presignUrl reproduce el ejemplo oficial de AWS (GET prefirmado de la documentación de SigV4)', async () => {
  const url = await presignUrl({
    method: 'GET',
    host: 'examplebucket.s3.amazonaws.com',
    path: '/test.txt',
    region: 'us-east-1',
    accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
    secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
    expiresSeconds: 86400,
    now: new Date('2013-05-24T00:00:00Z'),
  });
  assert.equal(
    url,
    'https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256' +
      '&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request' +
      '&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host' +
      '&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404'
  );
});

Deno.test('signedHeadersFor: estructura del Authorization, estable y dependiente del reloj', async () => {
  const base = {
    method: 'HEAD',
    host: 'examplebucket.s3.amazonaws.com',
    path: '/test.txt',
    region: 'us-east-1',
    accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
    secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
  };
  const a = await signedHeadersFor({ ...base, now: new Date('2013-05-24T00:00:00Z') });
  const b = await signedHeadersFor({ ...base, now: new Date('2013-05-24T00:00:00Z') });
  const c = await signedHeadersFor({ ...base, now: new Date('2013-05-24T00:00:01Z') });
  assert.deepEqual(a, b);
  assert.notEqual(a.Authorization, c.Authorization);
  assert.match(
    a.Authorization,
    /^AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE\/20130524\/us-east-1\/s3\/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=[0-9a-f]{64}$/
  );
  assert.equal(a['x-amz-date'], '20130524T000000Z');
});

Deno.test('uriEncode y encodePath', () => {
  assert.equal(uriEncode("a b/c!'()*~"), 'a%20b%2Fc%21%27%28%29%2A~');
  assert.equal(encodePath('/bucket/reportes/u 1/x.jpg'), '/bucket/reportes/u%201/x.jpg');
});

Deno.test('signedHeadersFor con encabezados extra y cuerpo: reproduce el ejemplo oficial de AWS (PUT Object con x-amz-storage-class)', async () => {
  const h = await signedHeadersFor({
    method: 'PUT',
    host: 'examplebucket.s3.amazonaws.com',
    path: '/test%24file.text',
    region: 'us-east-1',
    accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
    secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
    now: new Date('2013-05-24T00:00:00Z'),
    payloadHash: '44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072',
    extraHeaders: { Date: 'Fri, 24 May 2013 00:00:00 GMT', 'x-amz-storage-class': 'REDUCED_REDUNDANCY' },
  });
  assert.equal(
    h.Authorization,
    'AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,' +
      ' SignedHeaders=date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class,' +
      ' Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd'
  );
  assert.equal(h['x-amz-storage-class'], 'REDUCED_REDUNDANCY');
  assert.equal(h.host, undefined, 'host lo pone el cliente HTTP');
});

Deno.test('signedHeadersFor firma x-amz-copy-source (COPY) y lo devuelve para mandarlo tal cual', async () => {
  const base = {
    method: 'PUT',
    host: 'examplebucket.s3.amazonaws.com',
    path: '/examplebucket/_papelera/a.jpg',
    region: 'auto',
    accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
    secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
    now: new Date('2013-05-24T00:00:00Z'),
  };
  const sin = await signedHeadersFor(base);
  const con = await signedHeadersFor({ ...base, extraHeaders: { 'x-amz-copy-source': '/examplebucket/a.jpg' } });
  assert.match(con.Authorization, /SignedHeaders=host;x-amz-content-sha256;x-amz-copy-source;x-amz-date,/);
  assert.equal(con['x-amz-copy-source'], '/examplebucket/a.jpg');
  assert.notEqual(con.Authorization, sin.Authorization);
  // Otro origen => otra firma: el origen está atado a la firma.
  const otro = await signedHeadersFor({ ...base, extraHeaders: { 'x-amz-copy-source': '/examplebucket/b.jpg' } });
  assert.notEqual(con.Authorization, otro.Authorization);
});
