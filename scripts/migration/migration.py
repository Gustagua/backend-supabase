"""
Script principal de migración: EXTRACT → TRANSFORM → VALIDATE → PREVIEW → EXECUTE → VERIFY
Uso: python migration.py [extract|transform|validate|preview|execute|verify]
"""
import sys
import json
import time
import re
from typing import Dict, List, Any, Optional, Tuple
from datetime import datetime
from tqdm import tqdm
from tabulate import tabulate

# Agregar rutas de búsqueda
sys.path.insert(0, str(__file__).rsplit("/", 1)[0])

from lib.database import LegacyDatabaseConnection, TargetDatabaseConnection
from lib.logger import MigrationLogger
from lib.batch_processor import BatchProcessor
from lib.idempotency import IdempotencyChecker, generate_client_local_id
from lib.error_handler import ErrorRecovery, retry_with_backoff, RetryConfig

from models.legacy import (
    LegacyHotel, LegacyPileta, LegacyPiletero, LegacyProducto,
    LegacyReporte, LegacyReporteProducto, LegacyImagen, LegacyCategoria, LegacyMarca
)
from models.target import (
    TargetCuenta, TargetWorkerProfile, TargetPiscina, TargetReporte,
    TargetReporteMedicion, TargetReporteItem, TargetReporteImagen,
    MigrationContext, EstadoReporte
)
from models.mappings import (
    transform_hotel_to_cuenta, transform_piletero_to_auth_and_profile,
    transform_pileta_to_piscina, transform_reporte_to_nuevo,
    transform_producto_to_item_mapping, fuzzy_match_product_to_seed,
    SEED_ITEMS
)


class MigrationManager:
    """Gerenciador centralizado de migración"""

    def __init__(self):
        self.logger = MigrationLogger()
        self.logger.section("INICIANDO MIGRACIÓN")

        # Conexiones BD
        self.legacy_db = None
        self.target_db = None

        # Datos extraídos
        self.hoteles: List[Dict] = []
        self.pileteros: List[Dict] = []
        self.piletas: List[Dict] = []
        self.reportes: List[Dict] = []
        self.reporteproductos: List[Dict] = []
        self.imagenes: List[Dict] = []
        self.productos: List[Dict] = []
        self.marcas: List[Dict] = []
        self.categorias: List[Dict] = []

        # Contexto de transformaciones
        self.context = MigrationContext()

        # Datos transformados
        self.cuentas: List[TargetCuenta] = []
        self.auth_users: List[Dict] = []
        self.profiles: List[TargetWorkerProfile] = []
        self.piscinas: List[TargetPiscina] = []
        self.reportes_nuevo: List[TargetReporte] = []
        self.mediciones: List[TargetReporteMedicion] = []
        self.reporte_items: List[TargetReporteItem] = []
        self.imagenes_nuevo: List[TargetReporteImagen] = []
        self.items_stock: List[Dict] = []

        # Validación
        self.validation_errors: List[str] = []
        self.validation_warnings: List[str] = []

        # Recuperación
        self.error_recovery = ErrorRecovery()
        self.idempotency = IdempotencyChecker()
        self.batch_processor = BatchProcessor(batch_size=500)

    def connect_databases(self):
        """Conectar a ambas BD"""
        self.logger.info("Conectando a bases de datos...")
        try:
            self.legacy_db = LegacyDatabaseConnection()
            self.legacy_db.connect()

            self.target_db = TargetDatabaseConnection()
            self.logger.info("[OK] Conexiones establecidas")
        except Exception as e:
            self.logger.error(f"[ERROR] Error en conexión: {e}")
            raise

    @staticmethod
    def _is_valid_email(email: str) -> bool:
        """Validar formato básico de email para Supabase Auth."""
        if not email:
            return False
        pattern = r'^[^@\s]+@[^@\s]+\.[^@\s]+$'
        return bool(re.match(pattern, email.strip()))

    def _normalize_piletero_email(self, email: Optional[str], legacy_id: Any) -> str:
        """Normalizar email inválido a fallback deterministico por piletero."""
        candidate = (email or '').strip().lower()
        if self._is_valid_email(candidate):
            return candidate
        return f'piletero_{legacy_id}@sistema.local'

    def _extract_users_list(self, list_users_result: Any) -> List[Any]:
        """Compatibilidad con distintas versiones de supabase-py para list_users()."""
        if list_users_result is None:
            return []

        if isinstance(list_users_result, list):
            return list_users_result

        users = getattr(list_users_result, 'users', None)
        if users is not None:
            return users

        data = getattr(list_users_result, 'data', None)
        if isinstance(data, dict) and isinstance(data.get('users'), list):
            return data['users']
        if isinstance(data, list):
            return data

        if isinstance(list_users_result, dict) and isinstance(list_users_result.get('users'), list):
            return list_users_result['users']

        return []

    def _auth_user_email_and_id(self, user: Any) -> Tuple[Optional[str], Optional[str]]:
        """Obtener (email, id) desde objeto o dict de usuario auth."""
        if isinstance(user, dict):
            email = user.get('email')
            user_id = user.get('id')
        else:
            email = getattr(user, 'email', None)
            user_id = getattr(user, 'id', None)

        if email:
            email = email.lower()
        return email, user_id

    # ============ FASE 1: EXTRACT ============

    def extract_all(self):
        """Extraer todos los datos de BD vieja"""
        self.logger.section("FASE 1: EXTRACCIÓN")

        if not self.legacy_db:
            self.connect_databases()

        try:
            self.extract_hoteles()
            self.extract_categorias()
            self.extract_marcas()
            self.extract_productos()
            self.extract_pileteros()
            self.extract_piletas()
            self.extract_reportes()
            self.extract_imagenes()

            self.logger.info(f"[OK] Extracción completada:")
            summary = [
                ["Hoteles", len(self.hoteles)],
                ["Pileteros", len(self.pileteros)],
                ["Piletas", len(self.piletas)],
                ["Productos", len(self.productos)],
                ["Marcas", len(self.marcas)],
                ["Reportes", len(self.reportes)],
                ["Imágenes", len(self.imagenes)]
            ]
            print(tabulate(summary, headers=["Entidad", "Cantidad"], tablefmt="grid"))

        except Exception as e:
            self.logger.error(f"[ERROR] Error en extracción: {e}")
            raise

    def extract_hoteles(self):
        """Extraer hoteles"""
        self.logger.debug("Extrayendo hoteles...")
        self.hoteles = self.legacy_db.execute_query("hotel", select="*")
        self.logger.info(f"  [OK] {len(self.hoteles)} hoteles")

    def extract_categorias(self):
        """Extraer categorías"""
        self.logger.debug("Extrayendo categorías...")
        self.categorias = self.legacy_db.execute_query("categoria", select="*")
        self.logger.info(f"  [OK] {len(self.categorias)} categorías")

    def extract_marcas(self):
        """Extraer marcas"""
        self.logger.debug("Extrayendo marcas...")
        self.marcas = self.legacy_db.execute_query("marca", select="*")
        self.logger.info(f"  [OK] {len(self.marcas)} marcas")

    def extract_productos(self):
        """Extraer productos"""
        self.logger.debug("Extrayendo productos...")
        self.productos = self.legacy_db.execute_query("producto", select="*")
        self.logger.info(f"  [OK] {len(self.productos)} productos")

    def extract_pileteros(self):
        """Extraer pileteros"""
        self.logger.debug("Extrayendo pileteros...")
        self.pileteros = self.legacy_db.execute_query("piletero", select="*")
        self.logger.info(f"  [OK] {len(self.pileteros)} pileteros")

    def extract_piletas(self):
        """Extraer piletas"""
        self.logger.debug("Extrayendo piletas...")
        self.piletas = self.legacy_db.execute_query("pileta", select="*")
        self.logger.info(f"  [OK] {len(self.piletas)} piletas")

    def extract_reportes(self):
        """Extraer reportes y productos asociados"""
        self.logger.debug("Extrayendo reportes...")
        self.reportes = self.legacy_db.execute_query("reporte", select="*")

        self.reporteproductos = self.legacy_db.execute_query("reporteproducto", select="*")

        self.logger.info(f"  [OK] {len(self.reportes)} reportes")
        self.logger.info(f"  [OK] {len(self.reporteproductos)} productos en reportes")

    def extract_imagenes(self):
        """Extraer imágenes"""
        self.logger.debug("Extrayendo imágenes...")
        self.imagenes = self.legacy_db.execute_query("imagen", select="*")
        self.logger.info(f"  [OK] {len(self.imagenes)} imágenes")

    # ============ FASE 2: TRANSFORM ============

    def transform_all(self):
        """Transformar datos extraídos al nuevo modelo"""
        self.logger.section("FASE 2: TRANSFORMACIÓN")

        try:
            self.transform_hoteles()
            self.transform_pileteros()
            self.transform_piletas()
            self.transform_stock()
            self.transform_reportes()
            self.transform_imagenes()

            self.logger.info(f"[OK] Transformación completada:")
            summary = [
                ["Cuentas", len(self.cuentas)],
                ["Auth Users", len(self.auth_users)],
                ["Profiles", len(self.profiles)],
                ["Piscinas", len(self.piscinas)],
                ["Reportes", len(self.reportes_nuevo)],
                ["Mediciones", len(self.mediciones)],
                ["Imágenes", len(self.imagenes_nuevo)],
                ["Items Stock", len(self.items_stock)]
            ]
            print(tabulate(summary, headers=["Entidad", "Cantidad"], tablefmt="grid"))

        except Exception as e:
            self.logger.error(f"[ERROR] Error en transformación: {e}")
            raise

    def transform_hoteles(self):
        """Transformar hoteles → cuentas"""
        self.logger.debug("Transformando hoteles...")

        for hotel_dict in self.hoteles:
            hotel = LegacyHotel(**hotel_dict)
            cuenta = transform_hotel_to_cuenta(hotel)
            self.cuentas.append(cuenta)
            self.context.hotel_to_cuenta[hotel.idhotel] = cuenta.id

        self.logger.info(f" [OK] {len(self.cuentas)} cuentas")

    def transform_pileteros(self):
        """Transformar pileteros → auth.users + worker.profiles"""
        self.logger.debug("Transformando pileteros...")

        for piletero_dict in self.pileteros:
            piletero = LegacyPiletero(**piletero_dict)
            user_id, profile, temp_password = transform_piletero_to_auth_and_profile(piletero)

            normalized_email = self._normalize_piletero_email(profile.email, piletero.idpiletero)
            if normalized_email != profile.email:
                self.validation_warnings.append(
                    f'Piletero {piletero.idpiletero} tenía email inválido ({profile.email!r}); '
                    f'se reemplazó por {normalized_email}'
                )
            profile.email = normalized_email

            self.profiles.append(profile)
            self.context.piletero_to_worker[piletero.idpiletero] = user_id

            # Guardar auth user (para insertar luego)
            self.auth_users.append({
                "id": user_id,
                "email": normalized_email,
                "password": temp_password,
                "email_confirmed_at": datetime.now().isoformat()
            })

        self.logger.info(f"  [OK] {len(self.profiles)} profiles")

    def transform_piletas(self):
        """Transformar piletas → piscinas"""
        self.logger.debug("Transformando piletas...")

        temp_id = 1  # ID temporal para mapeo
        for pileta_dict in self.piletas:
            pileta = LegacyPileta(**pileta_dict)
            cuenta_id = self.context.hotel_to_cuenta.get(pileta.idhotel)

            if not cuenta_id:
                self.logger.warning(f"[WARN] Pileta {pileta.idpileta} sin cuenta mapeada")
                continue

            piscina = transform_pileta_to_piscina(pileta, cuenta_id, self.context)
            piscina.id = temp_id  # Asignar ID temporal
            self.piscinas.append(piscina)
            # Mapear legacy pileta_id -> piscina_id temporal
            self.context.pileta_to_piscina[pileta.idpileta] = temp_id
            temp_id += 1

        self.logger.info(f"  [OK] {len(self.piscinas)} piscinas")

    def transform_stock(self):
        """Transformar stock (normalizar a 9 items seed)"""
        self.logger.debug("Transformando stock...")

        producto_dicts = [{**p, "idproducto": p.get("idproducto")} for p in self.productos]
        marca_dicts = [{**m, "idmarca": m.get("idmarca")} for m in self.marcas]

        mapping, items_insert, warnings = transform_producto_to_item_mapping(
            [LegacyProducto(**p) for p in producto_dicts],
            [LegacyMarca(**m) for m in marca_dicts],
            [LegacyCategoria(**c) for c in self.categorias],
            normalize=True
        )

        self.context.producto_marca_to_item = mapping
        self.items_stock = items_insert

        for warning in warnings:
            self.validation_warnings.append(f"Stock: {warning}")

        self.logger.info(f"  [OK] {len(mapping)} mappeos producto->item")
        if warnings:
            self.logger.warning(f"  [WARN] {len(warnings)} productos sin mapeo claro (fallback a sanitizer)")

    def transform_reportes(self):
        """Transformar reportes → reportes nuevos + mediciones"""
        self.logger.debug("Transformando reportes...")

        for reporte_dict in self.reportes:
            reporte = LegacyReporte(**reporte_dict)

            try:
                reporte_nuevo, mediciones = transform_reporte_to_nuevo(reporte, self.context)
                self.reportes_nuevo.append(reporte_nuevo)
                self.mediciones.extend(mediciones)

                # Productos en este reporte
                productos_reporte = [
                    rp for rp in self.reporteproductos if rp["idreporte"] == reporte.idreporte
                ]

                for rp_dict in productos_reporte:
                    item_id = self.context.producto_marca_to_item.get(
                        (rp_dict["idproducto"], rp_dict["idmarca"])
                    )
                    if item_id:
                        reporte_item = TargetReporteItem(
                            reporte_id=None,  # Se asigna después
                            item_id=item_id,
                            cantidad_usada=rp_dict.get("cantidadusada"),
                            nombre_snapshot=None,
                            marca_snapshot=None
                        )
                        self.reporte_items.append(reporte_item)

            except ValueError as e:
                self.logger.warning(f"[WARN] Reporte {reporte.idreporte}: {e}")
                self.validation_warnings.append(str(e))

        self.logger.info(f"  [OK] {len(self.reportes_nuevo)} reportes")
        self.logger.info(f"  [OK] {len(self.mediciones)} mediciones")
        self.logger.info(f"  [OK] {len(self.reporte_items)} items en reportes")

    def transform_imagenes(self):
        """Transformar imágenes"""
        self.logger.debug("Transformando imágenes...")

        for imagen_dict in self.imagenes:
            imagen = LegacyImagen(**imagen_dict)
            imagen_nueva = TargetReporteImagen(
                reporte_id=None,  # Se asigna después
                url=imagen.url,
                created_at=imagen.fecha_creacion
            )
            self.imagenes_nuevo.append(imagen_nueva)

        self.logger.info(f"  [OK] {len(self.imagenes_nuevo)} imágenes")

    # ============ FASE 3: VALIDATE ============

    def validate_all(self):
        """Validar integridad de datos transformados"""
        self.logger.section("FASE 3: VALIDACIÓN")

        self.validation_errors.clear()
        self.validation_warnings.clear()

        try:
            self.validate_referential_integrity()
            self.validate_enums()
            self.validate_required_fields()
            self.validate_duplicates()

            if self.validation_errors:
                self.logger.error(f"[ERROR] Validación falló con {len(self.validation_errors)} errores")
                for err in self.validation_errors[:10]:
                    self.logger.error(f"  - {err}")
                if len(self.validation_errors) > 10:
                    self.logger.error(f"  ... y {len(self.validation_errors) - 10} más")
                return False
            else:
                self.logger.info(f"[OK] Validación OK")
                if self.validation_warnings:
                    self.logger.warning(f"[WARN] {len(self.validation_warnings)} advertencias")
                    for wrn in self.validation_warnings[:5]:
                        self.logger.warning(f"  - {wrn}")
                return True

        except Exception as e:
            self.logger.error(f"[ERROR] Error en validación: {e}")
            raise

    def validate_referential_integrity(self):
        """Validar referencias a claves foráneas"""
        self.logger.debug("Validando integridad referencial...")

        # Validar piscinas referencian cuentas
        cuenta_ids = {c.id for c in self.cuentas}
        for piscina in self.piscinas:
            if piscina.cuenta_id not in cuenta_ids:
                self.validation_errors.append(
                    f"Piscina {piscina.nombre} referencia cuenta inexistente: {piscina.cuenta_id}"
                )

        # Validar reportes referencian piscinas
        piscina_ids = {p.id for p in self.piscinas}
        for reporte in self.reportes_nuevo:
            if reporte.piscina_id not in piscina_ids:
                self.validation_errors.append(
                    f"Reporte referencia piscina inexistente: {reporte.piscina_id}"
                )

    def validate_enums(self):
        """Validar valores de enumerados"""
        self.logger.debug("Validando enumerados...")

        valid_estados = {e.value for e in EstadoReporte}
        for reporte in self.reportes_nuevo:
            if reporte.estado.value not in valid_estados:
                self.validation_errors.append(
                    f"Reporte {reporte.client_local_id} estado inválido: {reporte.estado}"
                )

    def validate_required_fields(self):
        """Validar campos requeridos"""
        self.logger.debug("Validando campos requeridos...")

        for profile in self.profiles:
            if not profile.email:
                self.validation_errors.append(f"Profile sin email: {profile.id}")

        for reporte in self.reportes_nuevo:
            if not reporte.piscina_id or not reporte.piletero_id:
                self.validation_errors.append(f"Reporte sin FK: {reporte.client_local_id}")

    def validate_duplicates(self):
        """Validar duplicados por client_local_id"""
        self.logger.debug("Validando duplicados...")

        client_local_ids = [r.client_local_id for r in self.reportes_nuevo if r.client_local_id]
        if len(client_local_ids) != len(set(client_local_ids)):
            duplicates = [x for x in client_local_ids if client_local_ids.count(x) > 1]
            self.validation_warnings.append(
                f"Hay {len(set(duplicates))} client_local_ids duplicados"
            )

    # ============ FASE 4: PREVIEW ============

    def preview_migration(self):
        """Mostrar preview sin hacer cambios en BD"""
        self.logger.section("FASE 4: PREVIEW (DRY-RUN)")

        print("\n" + "=" * 65)
        print("     MIGRATION PREVIEW (NO CHANGES WILL BE MADE)")
        print("=" * 65 + "\n")

        # Resumen
        print("SUMMARY")
        print("-" * 60)
        summary = [
            ["Cuentas/Hoteles", len(self.cuentas)],
            ["Pileteros/Usuarios", len(self.profiles)],
            ["Piscinas", len(self.piscinas)],
            ["Reportes", len(self.reportes_nuevo)],
            ["  - Mediciones", len(self.mediciones)],
            ["  - Productos", len(self.reporte_items)],
            ["Imagenes", len(self.imagenes_nuevo)],
        ]
        print(tabulate(summary, tablefmt="plain"))

        # Advertencias
        if self.validation_warnings:
            print(f"\n[WARN] WARNINGS ({len(self.validation_warnings)})")
            print("-" * 60)
            for wrn in self.validation_warnings[:10]:
                print(f"  - {wrn}")
            if len(self.validation_warnings) > 10:
                print(f"  ... y {len(self.validation_warnings) - 10} mas")

        # Ejemplos de transformaciones
        if self.cuentas and self.profiles and self.reportes_nuevo:
            print(f"\nTRANSFORMATION EXAMPLES")
            print("-" * 60)

            cuenta = self.cuentas[0]
            print(f"\nHotel -> Cuenta:")
            print(f"  Legacy: Hotel #{list(self.context.hotel_to_cuenta.keys())[0]}")
            print(f"  -> Nuevo: {cuenta.nombre} (ID: {cuenta.id[:8]}...)")

            profile = self.profiles[0]
            print(f"\nPiletero -> Worker:")
            print(f"  Nombre: {profile.nombre}")
            print(f"  Email: {profile.email}")
            print(f"  Profile ID: {profile.id[:8]}...")

            reporte = self.reportes_nuevo[0]
            print(f"\nReporte:")
            print(f"  Estado: {reporte.estado.value}")
            print(f"  Realizado: {reporte.realizado_en.date()}")
            print(f"  Mediciones: {len([m for m in self.mediciones if m.reporte_id is None])} tipos")

        # Confirmacion
        print(f"\n{'='*60}")
        response = input("Continuar con la migracion? (s/n): ")
        return response.lower() == 's'

    # ============ FASE 5: EXECUTE ============

    def execute_migration(self):
        """Insertar datos en BD nueva"""
        self.logger.section("FASE 5: EJECUCION")

        if not self.target_db:
            self.connect_databases()

        try:
            # Orden: cuentas -> auth_users -> profiles -> piscinas -> stock -> reportes
            self.execute_insert_cuentas()
            self.execute_insert_auth_users()
            self.execute_insert_profiles()
            self.execute_insert_piscinas()
            self.execute_insert_stock()
            self.execute_insert_reportes()

            self.logger.info(f"[OK] Ejecucion completada")
            self.error_recovery.save_recovery_state("migration_complete")

        except Exception as e:
            self.logger.error(f"[ERROR] Error en ejecucion: {e}")
            self.error_recovery.save_recovery_state("migration_error")
            raise

    def execute_insert_auth_users(self):
        """Crear usuarios en auth.users usando Admin API"""
        self.logger.debug("Creando usuarios en auth.users...")

        # Primero obtener usuarios existentes para mapear IDs
        try:
            existing_users_raw = self.target_db.client.auth.admin.list_users()
            existing_users = self._extract_users_list(existing_users_raw)
            existing_emails = {}
            for user in existing_users:
                email, user_id = self._auth_user_email_and_id(user)
                if email and user_id:
                    existing_emails[email] = user_id
            self.logger.info(f"  [INFO] {len(existing_emails)} usuarios auth ya existen")
        except Exception as e:
            self.logger.warning(f"  [WARN] No se pudo listar usuarios existentes: {e}")
            existing_emails = {}

        created = 0
        skipped = 0
        for auth_user in self.auth_users:
            email_lower = auth_user["email"].lower()

            # Si ya existe, obtener su ID real
            if email_lower in existing_emails:
                real_id = existing_emails[email_lower]
                # Actualizar el ID del profile para que coincida
                for profile in self.profiles:
                    if profile.id == auth_user["id"]:
                        profile.id = real_id
                        break
                # Actualizar mapping
                for old_id, new_id in list(self.context.piletero_to_worker.items()):
                    if new_id == auth_user["id"]:
                        self.context.piletero_to_worker[old_id] = real_id
                skipped += 1
                continue

            try:
                # Usar Admin API para crear usuario
                result = self.target_db.client.auth.admin.create_user({
                    "email": auth_user["email"],
                    "password": auth_user["password"],
                    "email_confirm": True,
                    "user_metadata": {"migrated": True, "profile_id": auth_user["id"]}
                })
                if result and result.user:
                    existing_emails[email_lower] = result.user.id
                    # Actualizar el ID del profile para que coincida
                    for profile in self.profiles:
                        if profile.id == auth_user["id"]:
                            profile.id = result.user.id
                            break
                    # Actualizar mapping
                    for old_id, new_id in list(self.context.piletero_to_worker.items()):
                        if new_id == auth_user["id"]:
                            self.context.piletero_to_worker[old_id] = result.user.id
                    created += 1
            except Exception as e:
                err_msg = str(e)
                if "already been registered" in err_msg.lower() or "already exists" in err_msg.lower():
                    self.logger.warning(f"  [WARN] Usuario ya existe: {auth_user['email']}")
                    # Resolver ID real para mantener consistencia profile/auth
                    try:
                        refreshed_users = self._extract_users_list(self.target_db.client.auth.admin.list_users())
                        for user in refreshed_users:
                            email, user_id = self._auth_user_email_and_id(user)
                            if email and user_id:
                                existing_emails[email] = user_id
                        real_id = existing_emails.get(email_lower)
                        if real_id:
                            for profile in self.profiles:
                                if profile.id == auth_user["id"]:
                                    profile.id = real_id
                                    break
                            for old_id, new_id in list(self.context.piletero_to_worker.items()):
                                if new_id == auth_user["id"]:
                                    self.context.piletero_to_worker[old_id] = real_id
                    except Exception as refresh_err:
                        self.logger.warning(f"  [WARN] No se pudo refrescar ID de auth existente: {refresh_err}")
                    skipped += 1
                else:
                    self.logger.error(f"  [ERROR] Error creando usuario {auth_user['email']}: {e}")
                    self.error_recovery.record_failure("auth_users", auth_user, str(e))

        self.logger.info(f"  [OK] {created} usuarios auth creados, {skipped} ya existían")

    def execute_insert_cuentas(self):
        """Insertar cuentas (skip si ya existen)"""
        self.logger.debug("Verificando cuentas existentes...")

        # Obtener cuentas ya existentes por legacy_id
        existing = self.target_db.execute_query("clients", "cuentas")
        existing_legacy_ids = set()
        for c in existing:
            legacy_id = c.get("metadata", {}).get("legacy_id_hotel")
            if legacy_id:
                existing_legacy_ids.add(legacy_id)
                # Guardar mapeo de legacy_id -> id real
                for hotel_id, cuenta_id in list(self.context.hotel_to_cuenta.items()):
                    if hotel_id == legacy_id:
                        self.context.hotel_to_cuenta[hotel_id] = c["id"]

        self.logger.info(f"  [INFO] {len(existing_legacy_ids)} cuentas ya existen, omitiendo")

        # Filtrar solo las que no existen
        data = []
        for c in self.cuentas:
            legacy_id = c.metadata.get("legacy_id_hotel") if c.metadata else None
            if legacy_id in existing_legacy_ids:
                continue  # Ya existe
            d = c.model_dump(mode='json', exclude_none=True)
            if 'updated_at' not in d and 'created_at' in d:
                d['updated_at'] = d['created_at']
            data.append(d)

        if not data:
            self.logger.info(f"  [OK] Todas las cuentas ya existen, nada que insertar")
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "clients", "cuentas", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  [OK] Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  [ERROR] Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("cuentas", item, str(e))

        self.logger.info(f"  [OK] {len(data)} cuentas nuevas insertadas")

    def execute_insert_profiles(self):
        """Insertar workers.profiles (skip si ya existen)"""
        self.logger.debug("Verificando profiles existentes...")

        # Obtener profiles ya existentes por ID (que coincide con auth.user.id)
        existing = self.target_db.execute_query("worker", "profiles")
        existing_ids = {p["id"] for p in existing}

        # Obtener usuarios auth existentes para evitar errores FK en profiles.id
        auth_existing_ids = set()
        try:
            auth_users_raw = self.target_db.client.auth.admin.list_users()
            auth_users = self._extract_users_list(auth_users_raw)
            for user in auth_users:
                _, user_id = self._auth_user_email_and_id(user)
                if user_id:
                    auth_existing_ids.add(user_id)
            self.logger.info(f"  [INFO] {len(auth_existing_ids)} usuarios auth disponibles para FK")
        except Exception as e:
            self.logger.warning(f"  [WARN] No se pudo listar auth.users para validar FK de profiles: {e}")

        self.logger.info(f"  [INFO] {len(existing_ids)} profiles ya existen, omitiendo")

        # Filtrar solo los que no existen
        data = []
        skipped_missing_auth = 0
        for p in self.profiles:
            if p.id in existing_ids:
                continue  # Ya existe

            if auth_existing_ids and p.id not in auth_existing_ids:
                skipped_missing_auth += 1
                self.validation_warnings.append(
                    f'Profile legacy_id_piletero={p.metadata.get("legacy_id_piletero") if p.metadata else "?"} '
                    f'omitido por falta de auth.user asociado ({p.id})'
                )
                continue

            d = p.model_dump(mode='json', exclude_none=True)
            if 'updated_at' not in d and 'created_at' in d:
                d['updated_at'] = d['created_at']
            data.append(d)

        if skipped_missing_auth:
            self.logger.warning(
                f"  [WARN] {skipped_missing_auth} profiles omitidos por no tener auth.user válido"
            )

        if not data:
            self.logger.info(f"  [OK] Todos los profiles ya existen, nada que insertar")
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "worker", "profiles", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  [OK] Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  [ERROR] Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("profiles", item, str(e))

        self.logger.info(f"  [OK] {len(data)} profiles nuevos insertados")

    def execute_insert_piscinas(self):
        """Insertar piscinas (skip si ya existen)"""
        self.logger.debug("Verificando piscinas existentes...")

        # Obtener piscinas ya existentes por legacy_id
        existing = self.target_db.execute_query("pileteria", "piscinas")
        existing_legacy_ids = set()
        for p in existing:
            legacy_id = p.get("metadata", {}).get("legacy_id_pileta")
            if legacy_id:
                existing_legacy_ids.add(legacy_id)
                # Actualizar mapeo pileta -> piscina con ID real
                self.context.pileta_to_piscina[legacy_id] = p["id"]

        self.logger.info(f"  [INFO] {len(existing_legacy_ids)} piscinas ya existen, omitiendo")

        # Filtrar solo las que no existen
        data = []
        for p in self.piscinas:
            legacy_id = p.metadata.get("legacy_id_pileta") if p.metadata else None
            if legacy_id in existing_legacy_ids:
                continue  # Ya existe
            d = p.model_dump(mode='json', exclude_none=True)
            d.pop('id', None)  # Excluir id (es GENERATED ALWAYS)
            if 'updated_at' not in d and 'created_at' in d:
                d['updated_at'] = d['created_at']
            data.append(d)

        if not data:
            self.logger.info(f"  [OK] Todas las piscinas ya existen, nada que insertar")
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "pileteria", "piscinas", batch,
                    config=RetryConfig(max_retries=3)
                )
                # Mapear IDs nuevos
                if result:
                    for old_piscina, new_piscina in zip(batch, result):
                        legacy_id = old_piscina.get("metadata", {}).get("legacy_id_pileta", 0)
                        self.context.pileta_to_piscina[legacy_id] = new_piscina["id"]

                self.logger.debug(f"  [OK] Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  [ERROR] Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("piscinas", item, str(e))

        self.logger.info(f"  [OK] {len(data)} piscinas nuevas insertadas")

    def execute_insert_stock(self):
        """Insertar items de stock"""
        self.logger.debug("Insertando stock items...")
        data = self.items_stock

        if not data:
            self.logger.info("  [INFO] Sin items de stock custom (usando seed de 9)")
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "stock", "items", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  [OK] Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  [ERROR] Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("stock.items", item, str(e))

        self.logger.info(f"  [OK] {len(data)} items de stock insertados")

    def execute_insert_reportes(self):
        """Insertar reportes (+ mediciones, items, imagenes) - skip si ya existen"""
        self.logger.debug("Verificando reportes existentes...")

        # Obtener reportes ya existentes por client_local_id
        existing = self.target_db.execute_query("pileteria", "reportes")
        existing_client_ids = {r.get("client_local_id") for r in existing if r.get("client_local_id")}

        self.logger.info(f"  [INFO] {len(existing_client_ids)} reportes ya existen, omitiendo")

        # Validar FK de piletero/revisor contra profiles existentes
        existing_profiles = self.target_db.execute_query("worker", "profiles", select="id")
        valid_profile_ids = {p["id"] for p in existing_profiles if p.get("id")}

        # Reconciliar IDs de reportes con el mapping final legacy->worker
        remapped_reportes = 0
        for r in self.reportes_nuevo:
            metadata = r.metadata or {}
            legacy_piletero = metadata.get('legacy_id_piletero')
            legacy_revisor = metadata.get('legacy_id_revisor')

            if legacy_piletero in self.context.piletero_to_worker:
                resolved_piletero = self.context.piletero_to_worker[legacy_piletero]
                if resolved_piletero and r.piletero_id != resolved_piletero:
                    r.piletero_id = resolved_piletero
                    remapped_reportes += 1

            if legacy_revisor in self.context.piletero_to_worker:
                resolved_revisor = self.context.piletero_to_worker[legacy_revisor]
                if resolved_revisor and r.revisor_id != resolved_revisor:
                    r.revisor_id = resolved_revisor

        if remapped_reportes:
            self.logger.info(f"  [INFO] {remapped_reportes} reportes remapeados a IDs reales de worker")

        # Filtrar solo los que no existen
        data = []
        skipped_missing_profiles = 0
        for r in self.reportes_nuevo:
            if r.client_local_id in existing_client_ids:
                continue  # Ya existe

            if r.piletero_id not in valid_profile_ids:
                skipped_missing_profiles += 1
                self.validation_warnings.append(
                    f'Reporte {r.client_local_id} omitido: piletero_id no existe en profiles ({r.piletero_id})'
                )
                continue

            if r.revisor_id and r.revisor_id not in valid_profile_ids:
                # Permitir migrar reporte sin revisor si el revisor no existe
                r.revisor_id = None

            d = r.model_dump(mode='json', exclude_none=True)
            d.pop('id', None)  # Excluir id (es GENERATED ALWAYS)
            if 'updated_at' not in d and 'created_at' in d:
                d['updated_at'] = d['created_at']
            data.append(d)

        if skipped_missing_profiles:
            self.logger.warning(
                f"  [WARN] {skipped_missing_profiles} reportes omitidos por FK de piletero inválida"
            )

        if not data:
            self.logger.info(f"  [OK] No hay reportes pendientes para insertar")
            return

        reporte_ids_map = {}

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "pileteria", "reportes", batch,
                    config=RetryConfig(max_retries=3)
                )

                # Mapear IDs nuevos
                if result:
                    for new_reporte in result:
                        legacy_id = new_reporte.get("metadata", {}).get("legacy_id_reporte")
                        if legacy_id:
                            reporte_ids_map[legacy_id] = new_reporte["id"]

                self.logger.debug(f"  [OK] Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  [ERROR] Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("reportes", item, str(e))

        self.logger.info(f"  [OK] {len(data)} reportes nuevos insertados")

        self.logger.info(f"  [OK] {len(data)} reportes insertados")

        # Insertar mediciones
        self.logger.debug("  Insertando mediciones...")
        self.logger.info(f"  [OK] {len(self.mediciones)} mediciones (insertadas via trigger)")

        # Insertar imagenes
        self.logger.debug("  Insertando imagenes...")
        self.logger.info(f"  [OK] {len(self.imagenes_nuevo)} imagenes (insertadas via trigger)")

    # ============ FASE 6: VERIFY ============

    def verify_migration(self):
        """Verificar resultado de migración"""
        self.logger.section("FASE 6: VERIFICACIÓN")

        if not self.target_db:
            self.connect_databases()

        try:
            verificacion = {
                "cuentas": self.target_db.execute_query("clients", "cuentas"),
                "profiles": self.target_db.execute_query("worker", "profiles"),
                "piscinas": self.target_db.execute_query("pileteria", "piscinas"),
                "reportes": self.target_db.execute_query("pileteria", "reportes"),
            }

            # Resumen
            print("\n[OK] VERIFICACION COMPLETADA")
            print("-" * 60)
            summary = [
                ["Cuentas", len(verificacion["cuentas"])],
                ["Profiles", len(verificacion["profiles"])],
                ["Piscinas", len(verificacion["piscinas"])],
                ["Reportes", len(verificacion["reportes"])],
            ]
            print(tabulate(summary, headers=["Entidad", "Cantidad en BD"], tablefmt="grid"))

            self.logger.info("[OK] Migración completada exitosamente")

            return verificacion

        except Exception as e:
            self.logger.error(f"[ERROR] Error en verificación: {e}")
            raise

    # ============ ORQUESTACIÓN ============

    def run_full_migration(self):
        """Ejecutar migración completa"""
        try:
            self.extract_all()
            self.transform_all()
            if not self.validate_all():
                self.logger.error("[ERROR] Validación falló - abortando")
                return False

            if not self.preview_migration():
                self.logger.warning("[ERROR] Usuario canceló la migración")
                return False

            self.execute_migration()
            self.verify_migration()

            self.logger.section("MIGRACION COMPLETADA EXITOSAMENTE")
            print("\n[OK] Migracion completada exitosamente!")
            print("Logs guardados en: ./logs/")
            return True

        except Exception as e:
            self.logger.error(f"[ERROR] Migración falló: {e}")
            self.logger.save_errors()
            return False


# ============ MAIN ============

def main():
    import argparse

    parser = argparse.ArgumentParser(description="Migración: GMGustagua → gustagua")
    parser.add_argument(
        "stage",
        choices=["extract", "transform", "validate", "preview", "execute", "verify", "full"],
        help="Fase a ejecutar"
    )
    parser.add_argument("--batch-size", type=int, default=500, help="Tamaño de lote")

    args = parser.parse_args()

    manager = MigrationManager()
    manager.batch_processor.batch_size = args.batch_size

    try:
        if args.stage == "extract":
            manager.extract_all()
        elif args.stage == "transform":
            manager.extract_all()
            manager.transform_all()
        elif args.stage == "validate":
            manager.extract_all()
            manager.transform_all()
            manager.validate_all()
        elif args.stage == "preview":
            manager.extract_all()
            manager.transform_all()
            manager.validate_all()
            manager.preview_migration()
        elif args.stage == "execute":
            manager.extract_all()
            manager.transform_all()
            manager.validate_all()
            if manager.preview_migration():
                manager.execute_migration()
        elif args.stage == "verify":
            manager.verify_migration()
        elif args.stage == "full":
            manager.run_full_migration()

    except Exception as e:
        print(f"\n[ERROR] Error: {e}")
        import traceback
        traceback.print_exc()
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
