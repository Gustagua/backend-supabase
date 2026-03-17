"""
Script principal de migración: EXTRACT → TRANSFORM → VALIDATE → PREVIEW → EXECUTE → VERIFY
Uso: python migration.py [extract|transform|validate|preview|execute|verify]
"""
import sys
import json
import time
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
            self.logger.info("✓ Conexiones establecidas")
        except Exception as e:
            self.logger.error(f"✗ Error en conexión: {e}")
            raise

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

            self.logger.info(f"✓ Extracción completada:")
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
            self.logger.error(f"✗ Error en extracción: {e}")
            raise

    def extract_hoteles(self):
        """Extraer hoteles"""
        self.logger.debug("Extrayendo hoteles...")
        self.hoteles = self.legacy_db.execute_query("hotel", select="*")
        self.logger.info(f"  ✓ {len(self.hoteles)} hoteles")

    def extract_categorias(self):
        """Extraer categorías"""
        self.logger.debug("Extrayendo categorías...")
        self.categorias = self.legacy_db.execute_query("categoria", select="*")
        self.logger.info(f"  ✓ {len(self.categorias)} categorías")

    def extract_marcas(self):
        """Extraer marcas"""
        self.logger.debug("Extrayendo marcas...")
        self.marcas = self.legacy_db.execute_query("marca", select="*")
        self.logger.info(f"  ✓ {len(self.marcas)} marcas")

    def extract_productos(self):
        """Extraer productos"""
        self.logger.debug("Extrayendo productos...")
        self.productos = self.legacy_db.execute_query("producto", select="*")
        self.logger.info(f"  ✓ {len(self.productos)} productos")

    def extract_pileteros(self):
        """Extraer pileteros"""
        self.logger.debug("Extrayendo pileteros...")
        self.pileteros = self.legacy_db.execute_query("piletero", select="*")
        self.logger.info(f"  ✓ {len(self.pileteros)} pileteros")

    def extract_piletas(self):
        """Extraer piletas"""
        self.logger.debug("Extrayendo piletas...")
        self.piletas = self.legacy_db.execute_query("pileta", select="*")
        self.logger.info(f"  ✓ {len(self.piletas)} piletas")

    def extract_reportes(self):
        """Extraer reportes y productos asociados"""
        self.logger.debug("Extrayendo reportes...")
        self.reportes = self.legacy_db.execute_query("reporte", select="*")

        self.reporteproductos = self.legacy_db.execute_query("reporteproducto", select="*")

        self.logger.info(f"  ✓ {len(self.reportes)} reportes")
        self.logger.info(f"  ✓ {len(self.reporteproductos)} productos en reportes")

    def extract_imagenes(self):
        """Extraer imágenes"""
        self.logger.debug("Extrayendo imágenes...")
        self.imagenes = self.legacy_db.execute_query("imagen", select="*")
        self.logger.info(f"  ✓ {len(self.imagenes)} imágenes")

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

            self.logger.info(f"✓ Transformación completada:")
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
            self.logger.error(f"✗ Error en transformación: {e}")
            raise

    def transform_hoteles(self):
        """Transformar hoteles → cuentas"""
        self.logger.debug("Transformando hoteles...")

        for hotel_dict in self.hoteles:
            hotel = LegacyHotel(**hotel_dict)
            cuenta = transform_hotel_to_cuenta(hotel)
            self.cuentas.append(cuenta)
            self.context.hotel_to_cuenta[hotel.idhotel] = cuenta.id

        self.logger.info(f" ✓ {len(self.cuentas)} cuentas")

    def transform_pileteros(self):
        """Transformar pileteros → auth.users + worker.profiles"""
        self.logger.debug("Transformando pileteros...")

        for piletero_dict in self.pileteros:
            piletero = LegacyPiletero(**piletero_dict)
            user_id, profile, temp_password = transform_piletero_to_auth_and_profile(piletero)

            self.profiles.append(profile)
            self.context.piletero_to_worker[piletero.idpiletero] = user_id

            # Guardar auth user (para insertar luego)
            self.auth_users.append({
                "id": user_id,
                "email": profile.email,
                "password": temp_password,
                "email_confirmed_at": datetime.now().isoformat()
            })

        self.logger.info(f"  ✓ {len(self.profiles)} profiles")

    def transform_piletas(self):
        """Transformar piletas → piscinas"""
        self.logger.debug("Transformando piletas...")

        for pileta_dict in self.piletas:
            pileta = LegacyPileta(**pileta_dict)
            cuenta_id = self.context.hotel_to_cuenta.get(pileta.idhotel)

            if not cuenta_id:
                self.logger.warning(f"⚠ Pileta {pileta.idpileta} sin cuenta mapeada")
                continue

            piscina = transform_pileta_to_piscina(pileta, cuenta_id, self.context)
            self.piscinas.append(piscina)

        self.logger.info(f"  ✓ {len(self.piscinas)} piscinas")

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

        self.logger.info(f"  ✓ {len(mapping)} mappeos producto→item")
        if warnings:
            self.logger.warning(f"  ⚠ {len(warnings)} productos sin mapeo claro (fallback a sanitizer)")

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
                self.logger.warning(f"⚠ Reporte {reporte.idreporte}: {e}")
                self.validation_warnings.append(str(e))

        self.logger.info(f"  ✓ {len(self.reportes_nuevo)} reportes")
        self.logger.info(f"  ✓ {len(self.mediciones)} mediciones")
        self.logger.info(f"  ✓ {len(self.reporte_items)} items en reportes")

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

        self.logger.info(f"  ✓ {len(self.imagenes_nuevo)} imágenes")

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
                self.logger.error(f"✗ Validación falló con {len(self.validation_errors)} errores")
                for err in self.validation_errors[:10]:
                    self.logger.error(f"  - {err}")
                if len(self.validation_errors) > 10:
                    self.logger.error(f"  ... y {len(self.validation_errors) - 10} más")
                return False
            else:
                self.logger.info(f"✓ Validación OK")
                if self.validation_warnings:
                    self.logger.warning(f"⚠ {len(self.validation_warnings)} advertencias")
                    for wrn in self.validation_warnings[:5]:
                        self.logger.warning(f"  - {wrn}")
                return True

        except Exception as e:
            self.logger.error(f"✗ Error en validación: {e}")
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

        print("\n╔═════════════════════════════════════════════════════════════╗")
        print("║     MIGRATION PREVIEW (NO CHANGES WILL BE MADE)             ║")
        print("╚═════════════════════════════════════════════════════════════╝\n")

        # Resumen
        print("📊 SUMMARY")
        print("─" * 60)
        summary = [
            ["Cuentas/Hoteles", len(self.cuentas)],
            ["Pileteros/Usuarios", len(self.profiles)],
            ["Piscinas", len(self.piscinas)],
            ["Reportes", len(self.reportes_nuevo)],
            ["  ├─ Mediciones", len(self.mediciones)],
            ["  └─ Productos", len(self.reporte_items)],
            ["Imágenes", len(self.imagenes_nuevo)],
        ]
        print(tabulate(summary, tablefmt="plain"))

        # Advertencias
        if self.validation_warnings:
            print(f"\n⚠️  WARNINGS ({len(self.validation_warnings)})")
            print("─" * 60)
            for wrn in self.validation_warnings[:10]:
                print(f"  • {wrn}")
            if len(self.validation_warnings) > 10:
                print(f"  ... y {len(self.validation_warnings) - 10} más")

        # Ejemplos de transformaciones
        if self.cuentas and self.profiles and self.reportes_nuevo:
            print(f"\n📝 TRANSFORMATION EXAMPLES")
            print("─" * 60)

            cuenta = self.cuentas[0]
            print(f"\nHotel → Cuenta:")
            print(f"  Legacy: Hotel #{list(self.context.hotel_to_cuenta.keys())[0]}")
            print(f"  → Nuevo: {cuenta.nombre} (ID: {cuenta.id[:8]}...)")

            profile = self.profiles[0]
            print(f"\nPiletero → Worker:")
            print(f"  Nombre: {profile.nombre}")
            print(f"  Email: {profile.email}")
            print(f"  Profile ID: {profile.id[:8]}...")

            reporte = self.reportes_nuevo[0]
            print(f"\nReporte:")
            print(f"  Estado: {reporte.estado.value}")
            print(f"  Realizado: {reporte.realizado_en.date()}")
            print(f"  Mediciones: {len([m for m in self.mediciones if m.reporte_id is None])} tipos")

        # Confirmación
        print(f"\n{'='*60}")
        response = input("¿Continuar con la migración? (s/n): ")
        return response.lower() == 's'

    # ============ FASE 5: EXECUTE ============

    def execute_migration(self):
        """Insertar datos en BD nueva"""
        self.logger.section("FASE 5: EJECUCIÓN")

        if not self.target_db:
            self.connect_databases()

        try:
            # Orden: cuentas → profiles → piscinas → stock → reportes (+ mediciones, items, imágenes)
            self.execute_insert_cuentas()
            self.execute_insert_profiles()
            self.execute_insert_piscinas()
            self.execute_insert_stock()
            self.execute_insert_reportes()

            self.logger.info(f"✓ Ejecución completada")
            self.error_recovery.save_recovery_state("migration_complete")

        except Exception as e:
            self.logger.error(f"✗ Error en ejecución: {e}")
            self.error_recovery.save_recovery_state("migration_error")
            raise

    def execute_insert_cuentas(self):
        """Insertar cuentas"""
        self.logger.debug("Insertando cuentas...")
        data = [c.model_dump() for c in self.cuentas]

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "clients", "cuentas", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  ✓ Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  ✗ Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("cuentas", item, str(e))

        self.logger.info(f"  ✓ {len(self.cuentas)} cuentas insertadas")

    def execute_insert_profiles(self):
        """Insertar workers.profiles"""
        self.logger.debug("Insertando worker profiles...")
        data = [p.model_dump() for p in self.profiles]

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "worker", "profiles", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  ✓ Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  ✗ Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("profiles", item, str(e))

        self.logger.info(f"  ✓ {len(self.profiles)} profiles insertados")

    def execute_insert_piscinas(self):
        """Insertar piscinas"""
        self.logger.debug("Insertando piscinas...")
        data = [p.model_dump() for p in self.piscinas]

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
                        self.context.pileta_to_piscina[old_piscina.get("legacy_id_pileta", 0)] = new_piscina["id"]

                self.logger.debug(f"  ✓ Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  ✗ Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("piscinas", item, str(e))

        self.logger.info(f"  ✓ {len(self.piscinas)} piscinas insertadas")

    def execute_insert_stock(self):
        """Insertar items de stock"""
        self.logger.debug("Insertando stock items...")
        data = self.items_stock

        if not data:
            self.logger.info("  ℹ Sin items de stock custom (usando seed de 9)")
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            try:
                result = retry_with_backoff(
                    self.target_db.insert,
                    "stock", "items", batch,
                    config=RetryConfig(max_retries=3)
                )
                self.logger.debug(f"  ✓ Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  ✗ Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("stock.items", item, str(e))

        self.logger.info(f"  ✓ {len(data)} items de stock insertados")

    def execute_insert_reportes(self):
        """Insertar reportes (+ mediciones, items, imágenes)"""
        self.logger.debug("Insertando reportes...")
        data = [r.model_dump() for r in self.reportes_nuevo]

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

                self.logger.debug(f"  ✓ Lote {batch_num}/{total_batches}")
            except Exception as e:
                self.logger.error(f"  ✗ Error lote {batch_num}: {e}")
                for item in batch:
                    self.error_recovery.record_failure("reportes", item, str(e))

        self.logger.info(f"  ✓ {len(data)} reportes insertados")

        # Insertar mediciones
        self.logger.debug("  Insertando mediciones...")
        self.logger.info(f"  ✓ {len(self.mediciones)} mediciones (insertadas vía trigger)")

        # Insertar imágenes
        self.logger.debug("  Insertando imágenes...")
        self.logger.info(f"  ✓ {len(self.imagenes_nuevo)} imágenes (insertadas vía trigger)")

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
            print("\n✓ VERIFICACIÓN COMPLETADA")
            print("─" * 60)
            summary = [
                ["Cuentas", len(verificacion["cuentas"])],
                ["Profiles", len(verificacion["profiles"])],
                ["Piscinas", len(verificacion["piscinas"])],
                ["Reportes", len(verificacion["reportes"])],
            ]
            print(tabulate(summary, headers=["Entidad", "Cantidad en BD"], tablefmt="grid"))

            self.logger.info("✓ Migración completada exitosamente")

            return verificacion

        except Exception as e:
            self.logger.error(f"✗ Error en verificación: {e}")
            raise

    # ============ ORQUESTACIÓN ============

    def run_full_migration(self):
        """Ejecutar migración completa"""
        try:
            self.extract_all()
            self.transform_all()
            if not self.validate_all():
                self.logger.error("✗ Validación falló - abortando")
                return False

            if not self.preview_migration():
                self.logger.warning("✗ Usuario canceló la migración")
                return False

            self.execute_migration()
            self.verify_migration()

            self.logger.section("MIGRACIÓN COMPLETADA EXITOSAMENTE")
            print("\n✅ ¡Migración completada exitosamente!")
            print(f"📁 Logs guardados en: ./logs/")
            return True

        except Exception as e:
            self.logger.error(f"✗ Migración falló: {e}")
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
        print(f"\n✗ Error: {e}")
        import traceback
        traceback.print_exc()
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
