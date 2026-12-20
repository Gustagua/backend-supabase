// Puerto de almacenamiento de objetos para sign-upload v3. La implementación real es R2 (r2_objects.ts); los tests usan una falsa.

export interface PresignPutInput {
  readonly key: string;
  readonly bytes: number;
  readonly contentType: string;
}

export interface PresignedPut {
  readonly url: string;
  /** Encabezados que el teléfono tiene que mandar en el PUT, exactamente así. */
  readonly headers: Record<string, string>;
  readonly venceEn: Date;
}

export interface ObjectInfo {
  readonly bytes: number;
}

/** El almacenamiento no respondió o no está configurado: el teléfono tiene que reintentar. */
export class StorageUnavailableError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'StorageUnavailableError';
  }
}

export interface ObjectStorage {
  isAvailable(): boolean;
  /** Dirección prefirmada para un `PUT` de un solo objeto, con el tamaño y el tipo atados. */
  presignPut(input: PresignPutInput): Promise<PresignedPut>;
  /** Tamaño del objeto, o null si no existe. */
  head(key: string): Promise<ObjectInfo | null>;
  /** Borra el objeto; si no existe, no falla. */
  delete(key: string): Promise<void>;
}
