"""
Modelos Pydantic para la estructura NUEVA (gustagua)
Estos representan las tablas en Supabase con exactitud.
"""
from datetime import datetime
from typing import Optional, List, Dict, Any
from pydantic import BaseModel, Field
from enum import Enum


class TipoCuenta(str, Enum):
    INDIVIDUAL = "individual"
    EMPRESA = "empresa"
    INTERNO = "interno"


class EstadoReporte(str, Enum):
    MUY_MALO = "muy_malo"
    MALO = "malo"
    REGULAR = "regular"
    BUENO = "bueno"
    EXCELENTE = "excelente"


class TipoFrecuencia(str, Enum):
    DIARIA = "diaria"
    SEMANAL = "semanal"
    BISEMANAL = "bisemanal"
    MENSUAL = "mensual"


# ============ CLIENTS SCHEMA ============

class TargetCuenta(BaseModel):
    """clients.cuentas - Cuenta de cliente"""
    id: Optional[str] = None  # UUID (generado por BD)
    tipo: TipoCuenta
    nombre: str
    razon_social: Optional[str] = None
    cuit: Optional[str] = None
    servicios_contratados: List[str] = ["pileteria"]
    metadata: Dict[str, Any] = Field(default_factory=dict)
    activo: bool = True
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True


# ============ WORKER SCHEMA ============

class TargetWorkerProfile(BaseModel):
    """worker.profiles - Perfil de trabajador"""
    id: Optional[str] = None  # UUID (FK a auth.users)
    nombre: str
    email: str
    activo: bool = True
    metadata: Dict[str, Any] = Field(default_factory=dict)
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True


# ============ PILETERIA SCHEMA ============

class TargetPiscina(BaseModel):
    """pileteria.piscinas - Piscina"""
    id: Optional[int] = None
    cuenta_id: str  # FK a clients.cuentas
    nombre: str
    litros: Optional[int] = None
    superficie_m2: Optional[int] = None
    activo: bool = True
    metadata: Dict[str, Any] = Field(default_factory=dict)
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class TargetPropiedad(BaseModel):
    """pileteria.propiedades - Característica (cerrada, infantil, etc)"""
    id: Optional[int] = None
    nombre: str
    icono: Optional[str] = None
    descripcion: Optional[str] = None

    class Config:
        from_attributes = True


class TargetPropiedadPiscina(BaseModel):
    """pileteria.propiedades_piscina - Relación piscina-característica"""
    piscina_id: int
    propiedad_id: int

    class Config:
        from_attributes = True


class TargetReporte(BaseModel):
    """pileteria.reportes - Reporte de visita"""
    id: Optional[int] = None
    piscina_id: int
    piletero_id: str  # UUID (FK a worker.profiles)
    estado: EstadoReporte = EstadoReporte.REGULAR
    realizado_en: datetime
    revisor_id: Optional[str] = None
    observaciones: Optional[str] = None
    client_local_id: Optional[str] = None  # Para idempotencia
    metadata: Dict[str, Any] = Field(default_factory=dict)
    created_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class TargetReporteMedicion(BaseModel):
    """pileteria.reporte_mediciones - Medición en reporte"""
    id: Optional[int] = None
    reporte_id: Optional[int] = None  # Se asigna después de insertar reporte
    medicion_tipo_id: int
    valor_decimal: float
    estado: Optional[str] = "ideal"

    class Config:
        from_attributes = True


class TargetReporteItem(BaseModel):
    """pileteria.reporte_items - Producto usado en reporte"""
    id: Optional[int] = None
    reporte_id: Optional[int] = None  # Se asigna después de insertar reporte
    item_id: int
    cantidad_usada: Optional[float] = None
    nombre_snapshot: Optional[str] = None
    marca_snapshot: Optional[str] = None

    class Config:
        from_attributes = True


class TargetReporteImagen(BaseModel):
    """pileteria.reporte_imagenes - Imagen de reporte"""
    id: Optional[int] = None
    reporte_id: Optional[int] = None  # Se asigna después de insertar reporte
    url: str
    created_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class TargetIngreso(BaseModel):
    """pileteria.ingresos - Entrada/salida de piletero"""
    id: Optional[int] = None
    piletero_id: str  # UUID (FK a worker.profiles)
    piscina_id: int
    timestamp_entrada: datetime
    timestamp_salida: Optional[datetime] = None
    lat_entrada: Optional[float] = None
    lon_entrada: Optional[float] = None
    lat_salida: Optional[float] = None
    lon_salida: Optional[float] = None

    class Config:
        from_attributes = True


# ============ STOCK SCHEMA ============

class TargetCategoria(BaseModel):
    """stock.categorias - Categoría de producto"""
    id: Optional[int] = None
    nombre: str
    descripcion: Optional[str] = None
    orden: int = 0

    class Config:
        from_attributes = True


class TargetMarca(BaseModel):
    """stock.marcas - Marca de producto"""
    id: Optional[int] = None
    nombre: str
    url_logo: Optional[str] = None

    class Config:
        from_attributes = True


class TargetItem(BaseModel):
    """stock.items - Producto (item)"""
    id: Optional[int] = None
    nombre: str
    categoria_id: int
    marca_id: Optional[int] = None
    unidad_medida_id: int
    precio_unitario: Optional[float] = None
    metadata: Dict[str, Any] = Field(default_factory=dict)

    class Config:
        from_attributes = True


# ============ HELPER MODELS ============

class MigrationContext(BaseModel):
    """Contexto de migración con mappeos de IDs"""
    hotel_to_cuenta: Dict[int, str] = Field(default_factory=dict)  # idhotel -> cuenta_id
    piletero_to_worker: Dict[int, str] = Field(default_factory=dict)  # idpiletero -> worker_id
    pileta_to_piscina: Dict[int, int] = Field(default_factory=dict)  # idpileta -> piscina_id
    producto_marca_to_item: Dict[tuple, int] = Field(default_factory=dict)  # (idproducto, idmarca) -> item_id
    reporte_to_reporte: Dict[int, int] = Field(default_factory=dict)  # idreporte_viejo -> idreporte_nuevo
