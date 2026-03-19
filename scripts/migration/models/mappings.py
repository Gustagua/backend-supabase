"""
Transformaciones de datos: viejo modelo → nuevo modelo
Aquí se implementan las reglas de conversión según las decisiones del usuario
"""
import uuid
import secrets
import re
import unicodedata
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

# ============ STOCK NORMALIZATION (SIMPLIFICADO) ============
# TEMPORAL: 7 items únicos (1 por tipo de producto).
# Hasta implementación del módulo de stock completo.
# Ver docs/STOCK_SIMPLIFICADO.md
# NOTA: IDs actualizados tras reset (secuencia no se reseteó, IDs son 10-16)

SEED_ITEMS = {
    "sal": {"id": 10, "nombre": "Sal", "categoria_id": 1, "unidad_medida_id": 1},
    "cloro": {"id": 11, "nombre": "Cloro", "categoria_id": 2, "unidad_medida_id": 1},
    "alguicida": {"id": 12, "nombre": "Alguicida", "categoria_id": 4, "unidad_medida_id": 2},
    "ph_plus": {"id": 13, "nombre": "pH +", "categoria_id": 3, "unidad_medida_id": 2},
    "ph_minus": {"id": 14, "nombre": "pH -", "categoria_id": 3, "unidad_medida_id": 2},
    "antiespumante": {"id": 15, "nombre": "Antiespumante", "categoria_id": 6, "unidad_medida_id": 2},
    "clarificador": {"id": 16, "nombre": "Clarificador", "categoria_id": 5, "unidad_medida_id": 2},
}

PRODUCT_NAME_TO_SEED = {
    # Cloro (todos mapean a un único "cloro")
    "cloro": "cloro",
    "cloro tabletas": "cloro",
    "cloro líquido": "cloro",
    "hipoclorito": "cloro",
    "tripleaccion": "cloro",
    "granulado": "cloro",
    "a 90": "cloro",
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
}


def _normalize_text(text: str) -> str:
    text = unicodedata.normalize("NFD", text or "")
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn")
    text = text.lower().strip()
    text = text.replace("+", " plus ")
    text = text.replace("-", " minus ")
    text = re.sub(r"[^a-z0-9\s]", " ", text)
    text = re.sub(r"\s+", " ", text).strip()
    return text


def _category_seed_key(product_name: str, category_name: str) -> Optional[str]:
    product_norm = _normalize_text(product_name)
    category_norm = _normalize_text(category_name)

    if category_norm == "sal":
        return "sal"

    if category_norm == "cloro":
        # Todos los productos de cloro mapean a un único "cloro"
        return "cloro"

    if category_norm == "ph":
        if any(word in product_norm for word in ["minus", "menos", "reductor", "baja", "dismin"]):
            return "ph_minus"
        if any(word in product_norm for word in ["plus", "mas", "aument", "sube", "increment"]):
            return "ph_plus"
        return "ph_plus"

    if category_norm == "alguicida":
        return "alguicida"

    if category_norm == "clarificador":
        return "clarificador"

    if category_norm == "antiespumante":
        return "antiespumante"

    return None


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
    Buscar coincidencia fuzzy de nombre de producto a seed item (simplificado a 7).
    Retorna: seed_key o None
    """
    if not product_name:
        return None

    original_lower = product_name.lower().strip()

    product_lower = _normalize_text(product_name)
    tokens = set(product_lower.split())

    # Reglas de prioridad para evitar que sufijos como "comun" rompan el mapeo.
    if any(word in product_lower for word in ["clarificador", "floculante"]):
        return "clarificador"

    if any(word in product_lower for word in ["alguicida", "antialgas", "antialga"]):
        return "alguicida"

    if any(word in product_lower for word in ["antiespumante", "desspumante"]):
        return "antiespumante"

    if "ph" in tokens or "ph" in product_lower:
        if any(word in product_lower for word in ["minus", "menos", "reductor", "baja", "dismin"]):
            return "ph_minus"
        if any(word in product_lower for word in ["plus", "mas", "aument", "sube", "increment"]):
            return "ph_plus"
        if "+" in original_lower:
            return "ph_plus"
        if "-" in original_lower:
            return "ph_minus"

    # Todos los productos de cloro mapean a "cloro"
    if any(word in product_lower for word in ["cloro", "hipoclorito", "tripleaccion", "granulado"]):
        return "cloro"

    if "sal" in tokens or "sal" in product_lower:
        return "sal"

    # Búsqueda exacta en mapping
    if product_lower in PRODUCT_NAME_TO_SEED:
        return PRODUCT_NAME_TO_SEED[product_lower]

    normalized_map = {
        _normalize_text(key): value
        for key, value in PRODUCT_NAME_TO_SEED.items()
    }
    if product_lower in normalized_map:
        return normalized_map[product_lower]

    # Búsqueda parcial (contiene)
    for keyword, seed_key in normalized_map.items():
        if keyword in product_lower:
            return seed_key

    # No encontró mapeo - retornar None (sin fallback a sanitizer)
    return None


def transform_producto_to_item_mapping(
    productos: List[LegacyProducto],
    marcas: List[LegacyMarca],
    categorias: List[LegacyCategoria],
    normalize: bool = True
) -> Tuple[Dict[Tuple[int, int], int], List[Dict[str, Any]]]:
    """
    Transformar productos viejos en mapping (idproducto, idmarca) → item_id nuevo

    Si normalize=True: mapea a 7 seed items simplificados
    Si normalize=False: crea items 1:1

    Retorna: (mapping_dict, items_to_insert, warnings)
    """
    mapping = {}
    items_to_insert = []
    warnings = []

    if normalize:
        category_name_by_id = {
            c.idcategoria: c.nombrecategoria
            for c in categorias
        }

        # Usar seed items existentes - mapear productos a ellos por nombre
        for producto in productos:
            category_name = category_name_by_id.get(producto.idcategoria, "")
            seed_key_by_category = _category_seed_key(producto.nombreproducto, category_name)

            for marca in marcas:
                seed_key = seed_key_by_category or fuzzy_match_product_to_seed(producto.nombreproducto)

                if seed_key:
                    item_id = SEED_ITEMS[seed_key]["id"]
                    mapping[(producto.idproducto, marca.idmarca)] = item_id
                else:
                    # No encontró mapeo - usar "cloro" como fallback genérico
                    mapping[(producto.idproducto, marca.idmarca)] = SEED_ITEMS["cloro"]["id"]
                    warnings.append({
                        "type": "product_not_mapped",
                        "producto": producto.nombreproducto,
                        "marca": marca.nombremarca,
                        "fallback": "cloro"
                    })

    else:
        # Mapeo 1:1 - crear item para cada (producto, marca)
        item_id = 100  # Comenzar después de los 7 seed items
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
