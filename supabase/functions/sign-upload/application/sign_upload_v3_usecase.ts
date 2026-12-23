// sign-upload versión 3 (SYNC-12): subir, confirmar, descartar y reemplazar una foto. Idempotente en cada paso.
// Contrato: docs-organizacion docs/contrato-sync.md §4; ADR-006 (sin tope de tamaño, tamaño declarado atado, sin respaldo
// en Supabase Storage) y ADR-009 (R2 detrás de Supabase).
import type { FotosRegistro } from '../domain/fotos_registro.ts';
import type { PedidoV3, RespuestaV3 } from '../domain/upload_v3.ts';
import { construirClave, ErrorV3 } from '../domain/upload_v3.ts';
import type { ObjectStorage } from '../providers/object_storage.ts';
import { StorageUnavailableError } from '../providers/object_storage.ts';
import { logWarn } from '../infra/logger.ts';

export interface SignUploadV3Deps {
  readonly userId: string;
  readonly registro: FotosRegistro;
  readonly storage: ObjectStorage;
  /** Base pública de las URL de las fotos (R2_PUBLIC_BASE), sin barra final. */
  readonly publicBase: string | null;
  /** Firmas nuevas por usuario y por hora. */
  readonly limitePorHora: number;
}

export async function handleSignUploadV3(
  pedido: PedidoV3,
  deps: SignUploadV3Deps
): Promise<RespuestaV3> {
  try {
    switch (pedido.accion) {
      case 'subir':
        return await subir(pedido, deps);
      case 'confirmar':
        return await confirmar(pedido.fotoId, deps);
      case 'descartar':
        return await descartar(pedido.fotoId, deps);
      case 'reemplazar':
        return await reemplazar(pedido, deps);
    }
  } catch (error) {
    if (error instanceof StorageUnavailableError) {
      throw new ErrorV3(
        'almacenamiento_no_disponible',
        'No pudimos hablar con el almacenamiento de fotos. Se reintenta solo.',
        { detalle: error.message }
      );
    }
    throw error;
  }
}

function exigirAlmacenamiento(deps: SignUploadV3Deps): string {
  if (!deps.storage.isAvailable() || !deps.publicBase) {
    throw new ErrorV3(
      'almacenamiento_no_disponible',
      'El almacenamiento de fotos no está disponible. Se reintenta solo.'
    );
  }
  return deps.publicBase;
}

async function borrarSinFallar(deps: SignUploadV3Deps, clave: string | null): Promise<void> {
  if (!clave) return;
  try {
    await deps.storage.delete(clave);
  } catch (error) {
    // Es limpieza de un objeto que se va a reemplazar: si falla, «confirmar» lo detecta por el tamaño y lo borra.
    logWarn('sign-upload v3 no pudo borrar un objeto reemplazado', {
      event: 'sign_upload_v3_delete_failed',
      key: clave,
      error: error instanceof Error ? error.message : String(error),
    });
  }
}

async function subir(
  pedido: Extract<PedidoV3, { accion: 'subir' }>,
  deps: SignUploadV3Deps
): Promise<RespuestaV3> {
  const publicBase = exigirAlmacenamiento(deps);
  const claveNueva = construirClave(deps.userId, pedido.reporteLocalId, pedido.fotoId, pedido.tipo);
  const firmar = () =>
    deps.registro.firmar({
      piletero: deps.userId,
      fotoId: pedido.fotoId,
      reporteLocalId: pedido.reporteLocalId,
      clave: claveNueva,
      url: `${publicBase}/${claveNueva}`,
      tipo: pedido.tipo,
      bytes: pedido.bytes,
      limitePorHora: deps.limitePorHora,
    });

  let r = await firmar();
  let motivo: 'faltante' | undefined;

  if (r.resultado === 'limite') {
    throw new ErrorV3('limite', 'Pediste demasiadas subidas seguidas. Se reintenta solo en un rato.', {
      retryAfterSeg: r.retryAfterSeg,
    });
  }
  if (r.resultado === 'conflicto') {
    throw new ErrorV3('dato_repetido', 'Esa foto ya pertenece a otro reporte.', {
      detalle: 'foto_id',
    });
  }
  if (r.resultado === 'descartada') {
    throw new ErrorV3('foto_descartada', 'Esa foto se descartó y ya no se sube.');
  }

  if (r.resultado === 'subida' || r.resultado === 'vinculada') {
    // «Ya subida» solo si el objeto sigue en el almacenamiento; si no, es `faltante` y se firma de nuevo.
    const objeto = await deps.storage.head(r.clave);
    if (objeto) return { estado: 'ya_subida' };
    await deps.registro.marcarFaltante(deps.userId, pedido.fotoId);
    motivo = 'faltante';
    r = await firmar();
    if (r.resultado !== 'firmada') {
      throw new ErrorV3('error_interno', 'No se pudo volver a firmar la foto.');
    }
  }

  if (r.resultado !== 'firmada') {
    throw new ErrorV3('error_interno', 'Respuesta inesperada del registro de subidas.');
  }

  if (r.reemplazo) {
    // Antes de confirmar, un pedido con otro tamaño o tipo reemplaza al declarado: el objeto anterior no sirve.
    await borrarSinFallar(deps, r.claveAnterior);
    if (!r.claveAnterior || r.claveAnterior === r.clave) await borrarSinFallar(deps, r.clave);
  }

  const firmada = await deps.storage.presignPut({
    key: r.clave,
    bytes: r.bytes,
    contentType: r.tipo,
  });
  return {
    estado: 'subir',
    url: firmada.url,
    encabezados: firmada.headers,
    vence_en: firmada.venceEn.toISOString(),
    ...(motivo ? { motivo } : {}),
  };
}

async function confirmar(fotoId: string, deps: SignUploadV3Deps): Promise<RespuestaV3> {
  exigirAlmacenamiento(deps);
  const foto = await deps.registro.obtener(deps.userId, fotoId);
  if (!foto) {
    throw new ErrorV3('no_encontrada', 'No encontramos esa foto: hay que subirla de nuevo.');
  }
  if (foto.estado === 'descartada') {
    throw new ErrorV3('foto_descartada', 'Esa foto se descartó y ya no se sube.');
  }
  if (!foto.clave || foto.bytes === null) {
    throw new ErrorV3('error_interno', 'El registro de la foto está incompleto.');
  }

  const yaConfirmada = foto.estado === 'subida' || foto.estado === 'vinculada';
  const objeto = await deps.storage.head(foto.clave);
  if (!objeto) {
    if (yaConfirmada) await deps.registro.marcarFaltante(deps.userId, fotoId);
    throw new ErrorV3('no_encontrada', 'La foto no llegó al almacenamiento: hay que subirla de nuevo.');
  }
  if (objeto.bytes !== foto.bytes) {
    // Pesa distinto de lo declarado: se borra y el teléfono vuelve a medir el archivo y lo declara de nuevo.
    await deps.storage.delete(foto.clave);
    if (yaConfirmada) await deps.registro.marcarFaltante(deps.userId, fotoId);
    throw new ErrorV3(
      'tamano_no_coincide',
      'La foto subida no pesa lo declarado. Volvé a medir el archivo y subila de nuevo.',
      { detalle: `declarado=${foto.bytes}, subido=${objeto.bytes}` }
    );
  }

  const r = await deps.registro.confirmar(deps.userId, fotoId);
  if (r.resultado === 'no_encontrada') {
    throw new ErrorV3('no_encontrada', 'No encontramos esa foto: hay que subirla de nuevo.');
  }
  if (r.resultado === 'descartada') {
    throw new ErrorV3('foto_descartada', 'Esa foto se descartó y ya no se sube.');
  }
  return { estado: r.resultado };
}

async function descartar(fotoId: string, deps: SignUploadV3Deps): Promise<RespuestaV3> {
  const r = await deps.registro.descartar(deps.userId, fotoId);
  // Una foto ya vinculada no se descarta (no se pierde un dato del piletero): el teléfono la da por hecha.
  if (r.resultado === 'vinculada') return { estado: 'vinculada' };
  await borrarObjeto(deps, r.clave);
  return { estado: 'descartada' };
}

/** Si el objeto existía se borra. Si el almacenamiento falla, se responde reintentar: el pedido es idempotente y repite el borrado. */
async function borrarObjeto(deps: SignUploadV3Deps, clave: string | null): Promise<void> {
  if (!clave) return;
  if (!deps.storage.isAvailable()) {
    throw new ErrorV3(
      'almacenamiento_no_disponible',
      'El almacenamiento de fotos no está disponible. Se reintenta solo.'
    );
  }
  await deps.storage.delete(clave);
}

async function reemplazar(
  pedido: Extract<PedidoV3, { accion: 'reemplazar' }>,
  deps: SignUploadV3Deps
): Promise<RespuestaV3> {
  const r = await deps.registro.reemplazar({
    piletero: deps.userId,
    fotoId: pedido.fotoId,
    fotoNuevaId: pedido.fotoNuevaId,
    reporteLocalId: pedido.reporteLocalId,
  });
  switch (r.resultado) {
    case 'sin_acceso':
      throw new ErrorV3('sin_acceso', 'Esa foto es de un reporte de otro usuario: no se puede reemplazar.');
    case 'conflicto':
      throw new ErrorV3('dato_repetido', 'Esa foto ya pertenece a otro reporte o ya se reemplazó por otra.', {
        detalle: 'foto_id',
      });
    case 'descartada':
      throw new ErrorV3('foto_descartada', 'Esa foto se descartó y ya no se reemplaza.');
    case 'vinculada':
      // Una foto ya vinculada no se reemplaza (no se pierde un dato del piletero): el teléfono la da por hecha.
      return { estado: 'vinculada' };
    case 'reemplazada':
      await borrarObjeto(deps, r.clave);
      return { estado: 'reemplazada' };
  }
}
