"""
Modelos Pydantic para la estructura VIEJA (GMGustagua)
Estos representan las tablas en la BD vieja con exactitud.
"""
from datetime import datetime
from typing import Optional
from pydantic import BaseModel, Field


class LegacyHotel(BaseModel):
    """Tabla: hotel"""
    idhotel: int
    nombrehotel: str
    mailhotel: Optional[str] = None
    ubicacionhotel: Optional[str] = None
    imagenhotel: Optional[bytes] = None

    class Config:
        from_attributes = True


class LegacyPileta(BaseModel):
    """Tabla: pileta"""
    idpileta: int
    idhotel: int  # FK a hotel
    nombrepileta: str
    imagenpileta: Optional[bytes] = None
    litros: Optional[int] = None
    superficie: Optional[int] = None
    cerradabool: bool
    niniosbool: bool
    suitebool: bool
    cloracionbool: bool
    fuentebool: bool
    climatizadabool: bool

    class Config:
        from_attributes = True


class LegacyPiletero(BaseModel):
    """Tabla: piletero"""
    idpiletero: int
    hotelprincipal: Optional[int] = None  # FK a hotel
    nombrepiletero: str
    apellidopiletero: str
    telefonopiletero: str
    mailpiletero: str
    contrasenapiletero: str  # Contraseña vieja (plaintext)
    retrato: Optional[bytes] = None
    rol: int = 0
    admin: bool = False
    idusuario: Optional[str] = None  # UUID si ya tiene cuenta en Supabase
    activo: bool = False

    class Config:
        from_attributes = True


class LegacyProducto(BaseModel):
    """Tabla: producto"""
    idproducto: int
    idcategoria: int  # FK a categoria
    nombreproducto: str
    unidaddemedida: int

    class Config:
        from_attributes = True


class LegacyMarca(BaseModel):
    """Tabla: marca"""
    idmarca: int
    nombremarca: str

    class Config:
        from_attributes = True


class LegacyCategoria(BaseModel):
    """Tabla: categoria"""
    idcategoria: int
    nombrecategoria: str

    class Config:
        from_attributes = True


class LegacyReporte(BaseModel):
    """Tabla: reporte"""
    idreporte: int
    idpiletero: int  # FK a piletero
    idpileta: int  # FK a pileta
    reactivoph: Optional[float] = None
    reactivocloro: Optional[float] = None
    salppm: Optional[float] = None
    barrefondobool: Optional[bool] = None
    estado: int  # 0=borrador, 1=enviado, 2=observado, 3=aprobado
    observaciones: Optional[str] = None
    fecha: datetime
    revisor: Optional[int] = None  # FK a piletero
    guardabool: bool
    porcentajeproduccion: Optional[int] = None
    fecharevision: Optional[datetime] = None
    iddispositivo: Optional[str] = None

    class Config:
        from_attributes = True


class LegacyReporteProducto(BaseModel):
    """Tabla: reporteproducto (JOIN)"""
    idreporte: int
    idproducto: int
    idmarca: int
    cantidadusada: Optional[float] = None
    timestamp: Optional[datetime] = None

    class Config:
        from_attributes = True


class LegacyImagen(BaseModel):
    """Tabla: imagen"""
    id: int
    idreporte: int  # FK a reporte
    url: str
    fecha_creacion: datetime
    iddispositivo: Optional[str] = None

    class Config:
        from_attributes = True


class LegacyIngreso(BaseModel):
    """Tabla: ingreso (entrada/salida piletero)"""
    created_at: datetime
    idpiletero: int
    horarioingreso: Optional[datetime] = None
    horariosalida: Optional[datetime] = None
    idhotel: Optional[int] = None

    class Config:
        from_attributes = True
