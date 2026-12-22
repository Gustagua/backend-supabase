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
