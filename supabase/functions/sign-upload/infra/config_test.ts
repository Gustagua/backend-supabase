import assert from 'node:assert/strict';
import { loadV3Config } from './config.ts';

const VAR = 'SIGN_UPLOAD_V3_MAX_FIRMAS_POR_HORA';

function conVariable(valor: string | undefined, fn: () => void): void {
  const antes = Deno.env.get(VAR);
  try {
    if (valor === undefined) Deno.env.delete(VAR);
    else Deno.env.set(VAR, valor);
    fn();
  } finally {
    if (antes === undefined) Deno.env.delete(VAR);
    else Deno.env.set(VAR, antes);
  }
}

Deno.test('el tope de firmas por hora por defecto es 100 (decisión de Cristian, 21/12/2026)', () => {
  conVariable(undefined, () => assert.equal(loadV3Config().maxFirmasPorHora, 100));
});

Deno.test('el tope se puede cambiar por variable de entorno', () => {
  conVariable('250', () => assert.equal(loadV3Config().maxFirmasPorHora, 250));
});

Deno.test('un valor inválido vuelve al tope por defecto', () => {
  conVariable('abc', () => assert.equal(loadV3Config().maxFirmasPorHora, 100));
  conVariable('0', () => assert.equal(loadV3Config().maxFirmasPorHora, 100));
  conVariable('-5', () => assert.equal(loadV3Config().maxFirmasPorHora, 100));
});
