"""
Transformaciones de datos: viejo modelo → nuevo modelo
Aquí se implementan las reglas de conversión según las decisiones del usuario
"""
import uuid
import secrets
from datetime import datetime
from typing import Dict, Any, List, Tuple, Optional
from models.legacy import (
    LegacyHotel, LegacyPileta, LegacyPiletero, LegacyReporte,
    LegacyProducto, LegacyMarca, LegacyCategoria, LegacyImagen
)
from models.target import (
    TargetCuenta, TargetWorkerProfile, TargetPiscina, TargetReporte,
    TargetReporteMedicion, TargetReporteItem, TargetReporteImagen,
    TargetCategoria, TargetMarca, TargetItem, EstadoReporte,
    MigrationContext
)


# ============ MAPEO ESTADOS REPORTE ============

ESTADO_MAP = {
    0: EstadoReporte.REGULAR,      # borrador → regular
    1: EstadoReporte.BUENO,        # enviado → bueno
    2: EstadoReporte.REGULAR,      # observado → regular
    3: EstadoReporte.BUENO,        # aprobado → bueno
}

# Mapeo de mediciones (hardcoded según tabla medicion_tipos en BD nueva)
MEDICION_TIPO_IDS = {
    "sal": 1,
    "cloro_libre": 2,
    "ph": 3,
}

# ============ STOCK NORMALIZATION ============

SEED_ITEMS = {
    "sal": {"id": 1, "nombre": "Sal", "categoria_id": 1, "unidad_medida_id": 1},
    "cloro_tabletas": {"id": 2, "nombre": "Cloro Tabletas", "categoria_id": 1, "unidad_medida_id": 1},
    "cloro_liquido": {"id": 3, "nombre": "Cloro Líquido", "categoria_id": 1, "unidad_medida_id": 2},
    "ph_plus": {"id": 4, "nombre": "pH+", "categoria_id": 1, "unidad_medida_id": 1},
    "ph_minus": {"id": 5, "nombre": "pH-", "categoria_id": 1, "unidad_medida_id": 1},
    "alguicida": {"id": 6, "nombre": "Alguicida", "categoria_id": 1, "unidad_medida_id": 2},
    "clarificador": {"id": 7, "nombre": "Clarificador", "categoria_id": 1, "unidad_medida_id": 2},
    "antiespumante": {"id": 8, "nombre": "Antiespumante", "categoria_id": 1, "unidad_medida_id": 2},
    "sanitizer": {"id": 9, "nombre": "Sanitizer", "categoria_id": 1, "unidad_medida_id": 2},
}

PRODUCT_NAME_TO_SEED = {
    # Cloro
    "cloro": "cloro_tabletas",
    "cloro tabletas": "cloro_tabletas",
    "cloro líquido": "cloro_liquido",
    "hipoclorito": "cloro_liquido",
    # Sal
    "sal": "sal",
    "sal común": "sal",
    # pH
    "ph plus": "ph_plus",
    "ph+": "ph_plus",
    "ph más": "ph_plus",
    "aumentador ph": "ph_plus",
    "ph minus": "ph_minus",
    "ph-": "ph_minus",
    "ph menos": "ph_minus",
    "reductor ph": "ph_minus",
    # Alguicida
    "alguicida": "alguicida",
    "antialgas": "alguicida",
    # Clarificador
    "clarificador": "clarificador",
    "floculante": "clarificador",
    # Antiespumante
    "antiespumante": "antiespumante",
    "desspumante": "antiespumante",
    # Sanitizer
    "sanitizer": "sanitizer",
    "desinfectante": "sanitizer",
}


def transform_hotel_to_cuenta(hotel: LegacyHotel) -> TargetCuenta:
    """Transformar hotel viejo → cuenta nueva (1:1 individual)"""
    return TargetCuenta(
        id=str(uuid.uuid4()),
        tipo="individual",
        nombre=hotel.nombrehotel,
        razon_social=hotel.nombrehotel,
        cuit=None,
        servicios_contratados=["pileteria"],
        metadata={
            "legacy_id_hotel": hotel.idhotel,
            "ubicacion": hotel.ubicacionhotel,
            "mail": hotel.mailhotel,
            "migrado_en": datetime.now().isoformat()
        },
        activo=True,
        created_at=datetime.now()
    )


def transform_piletero_to_auth_and_profile(
    piletero: LegacyPiletero
) -> Tuple[str, TargetWorkerProfile, str]:
    """
    Transformar piletero viejo -> auth.user + worker.profile
    Retorna: (user_id, profile, password)
    """
    user_id = str(uuid.uuid4())

    # Usar contraseña real del piletero de BD vieja
    # Asegurar mínimo 6 caracteres (requisito Supabase Auth)
    raw_password = piletero.contrasenapiletero or ""
    if len(raw_password) < 6:
        # Padear con caracteres si es muy corta
        password = (raw_password + "123456")[:6] if raw_password else secrets.token_urlsafe(16)
    else:
        password = raw_password

    profile = TargetWorkerProfile(
        id=user_id,
        nombre=f"{piletero.nombrepiletero} {piletero.apellidopiletero}",
        email=piletero.mailpiletero or f"piletero_{piletero.idpiletero}@sistema.local",
        activo=True,
        metadata={
            "legacy_id_piletero": piletero.idpiletero,
            "telefono": piletero.telefonopiletero,
            "rol_legacy": "admin" if piletero.admin else "piletero",
            "hotel_principal": piletero.hotelprincipal,
            "migrado_en": datetime.now().isoformat()
        },
        created_at=datetime.now()
    )

    return user_id, profile, password


def transform_pileta_to_piscina(
    pileta: LegacyPileta,
    cuenta_id: str,
    context: MigrationContext
) -> TargetPiscina:
    """Transformar pileta vieja → piscina nueva"""

    # Mapear booleanos de viejo a propiedades (se asignarán después via relaciones)
    propiedades = []
    if pileta.cerradabool:
        propiedades.append("cerrada")
    if pileta.niniosbool:
        propiedades.append("infantil")
    if pileta.suitebool:
        propiedades.append("suite")
    if pileta.climatizadabool:
        propiedades.append("climatizada")
    if pileta.fuentebool:
        propiedades.append("fuente")
    if pileta.cloracionbool:
        propiedades.append("cloración_automática")

    piscina = TargetPiscina(
        cuenta_id=cuenta_id,
        nombre=pileta.nombrepileta,
        litros=pileta.litros,
        superficie_m2=pileta.superficie,
        activo=True,
        metadata={
            "legacy_id_pileta": pileta.idpileta,
            "propiedades": propiedades,
            "migrado_en": datetime.now().isoformat()
        },
        created_at=datetime.now()
    )

    return piscina


def transform_reporte_to_nuevo(
    reporte: LegacyReporte,
    context: MigrationContext
) -> Tuple[TargetReporte, List[TargetReporteMedicion]]:
    """
    Transformar reporte viejo → reporte nuevo + mediciones

    Retorna: (reporte, [mediciones])
    """

    piscina_id = context.pileta_to_piscina.get(reporte.idpileta)
    piletero_id = context.piletero_to_worker.get(reporte.idpiletero)
    revisor_id = context.piletero_to_worker.get(reporte.revisor) if reporte.revisor else None

    if not piscina_id or not piletero_id:
        raise ValueError(
            f"Falta mapeo para reporte {reporte.idreporte}: "
            f"piscina_id={piscina_id}, piletero_id={piletero_id}"
        )

    # Transformar estado
    estado = ESTADO_MAP.get(reporte.estado, EstadoReporte.REGULAR)

    nuevo_reporte = TargetReporte(
        piscina_id=piscina_id,
        piletero_id=piletero_id,
        estado=estado,
        realizado_en=reporte.fecha,
        revisor_id=revisor_id,
        observaciones=reporte.observaciones,
        client_local_id=f"legacy_{reporte.idreporte}",
        metadata={
            "legacy_id_reporte": reporte.idreporte,
            "legacy_id_piletero": reporte.idpiletero,
            "legacy_id_revisor": reporte.revisor,
            "porcentaje_produccion": reporte.porcentajeproduccion,
            "barre_fondo": reporte.barrefondobool,
            "fecha_revision": reporte.fecharevision.isoformat() if reporte.fecharevision else None,
            "migrado_en": datetime.now().isoformat()
        },
        created_at=datetime.now()
    )

    # Crear mediciones
    mediciones = []

    if reporte.salppm is not None:
        mediciones.append(TargetReporteMedicion(
            reporte_id=None,  # Se asigna después
            medicion_tipo_id=MEDICION_TIPO_IDS["sal"],
            valor_decimal=float(reporte.salppm),
            estado="ideal"
        ))

    if reporte.reactivocloro is not None:
        mediciones.append(TargetReporteMedicion(
            reporte_id=None,
            medicion_tipo_id=MEDICION_TIPO_IDS["cloro_libre"],
            valor_decimal=float(reporte.reactivocloro),
            estado="ideal"
        ))

    if reporte.reactivoph is not None:
        mediciones.append(TargetReporteMedicion(
            reporte_id=None,
            medicion_tipo_id=MEDICION_TIPO_IDS["ph"],
            valor_decimal=float(reporte.reactivoph),
            estado="ideal"
        ))

    return nuevo_reporte, mediciones


def fuzzy_match_product_to_seed(product_name: str) -> Optional[str]:
    """
    Buscar coincidencia fuzzy de nombre de producto a seed item
    Retorna: seed_key o None
    """
    product_lower = product_name.lower().strip()

    # Búsqueda exacta en mapping
    if product_lower in PRODUCT_NAME_TO_SEED:
        return PRODUCT_NAME_TO_SEED[product_lower]

    # Búsqueda parcial (contiene)
    for keyword, seed_key in PRODUCT_NAME_TO_SEED.items():
        if keyword in product_lower:
            return seed_key

    # No encontró mapeo
    return None


def transform_producto_to_item_mapping(
    productos: List[LegacyProducto],
    marcas: List[LegacyMarca],
    categorias: List[LegacyCategoria],
    normalize: bool = True
) -> Tuple[Dict[Tuple[int, int], int], List[Dict[str, Any]]]:
    """
    Transformar productos viejos en mapping (idproducto, idmarca) → item_id nuevo

    Si normalize=True: mapea a 9 seed items
    Si normalize=False: crea items 1:1

    Retorna: (mapping_dict, items_to_insert, warnings)
    """
    mapping = {}
    items_to_insert = []
    warnings = []

    if normalize:
        # Usar seed items existentes - mapear productos a ellos por nombre
        for producto in productos:
            for marca in marcas:
                seed_key = fuzzy_match_product_to_seed(producto.nombreproducto)

                if seed_key:
                    item_id = SEED_ITEMS[seed_key]["id"]
                    mapping[(producto.idproducto, marca.idmarca)] = item_id
                else:
                    # No found - usar defecto (sanitizer)
                    mapping[(producto.idproducto, marca.idmarca)] = SEED_ITEMS["sanitizer"]["id"]
                    warnings.append({
                        "type": "product_not_mapped",
                        "producto": producto.nombreproducto,
                        "marca": marca.nombremarca,
                        "fallback": "sanitizer"
                    })

    else:
        # Mapeo 1:1 - crear item para cada (producto, marca)
        item_id = 100  # Comenzar después de los 9 seed items
        for producto in productos:
            for marca in marcas:
                new_item = TargetItem(
                    id=item_id,
                    nombre=f"{producto.nombreproducto} ({marca.nombremarca})",
                    categoria_id=1,  # Todos → Químicos
                    marca_id=marca.idmarca,
                    unidad_medida_id=1  # Genérico
                )
                items_to_insert.append(new_item.model_dump())
                mapping[(producto.idproducto, marca.idmarca)] = item_id
                item_id += 1

    return mapping, items_to_insert, warnings


def transform_imagen(imagen: LegacyImagen) -> TargetReporteImagen:
    """Transformar imagen vieja → imagen nueva"""
    return TargetReporteImagen(
        reporte_id=None,  # Se asigna después
        url=imagen.url,
        created_at=imagen.fecha_creacion
    )
