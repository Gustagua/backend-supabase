"""
Backfill de relaciones de reportes migrados.

Objetivo:
- Completar inserciones faltantes en:
  - pileteria.reporte_mediciones
  - pileteria.reporte_items
  - pileteria.reporte_imagenes
- Corregir reporte_items cargados como item comun/sanitizer.

Uso:
  python migration_reportes_backfill.py --dry-run
  python migration_reportes_backfill.py --apply
"""

import argparse
import sys
from dataclasses import dataclass
from typing import Any, Dict, List, Optional, Set, Tuple

sys.path.insert(0, str(__file__).rsplit('/', 1)[0])

from lib.batch_processor import BatchProcessor
from lib.database import LegacyDatabaseConnection, TargetDatabaseConnection
from lib.error_handler import RetryConfig, retry_with_backoff
from lib.logger import MigrationLogger
from models.legacy import (
    LegacyCategoria,
    LegacyImagen,
    LegacyMarca,
    LegacyProducto,
    LegacyReporte,
    LegacyReporteProducto,
)
from models.mappings import SEED_ITEMS, transform_producto_to_item_mapping


@dataclass
class BackfillStats:
    reportes_legacy_total: int = 0
    reportes_target_total: int = 0
    reportes_con_mapeo: int = 0
    reportes_sin_mapeo: int = 0

    mediciones_detectadas: int = 0
    mediciones_a_insertar: int = 0
    mediciones_existentes: int = 0

    items_detectados: int = 0
    items_a_insertar: int = 0
    items_existentes: int = 0
    items_sin_mapeo: int = 0

    items_comun_detectados: int = 0
    items_comun_remapeados: int = 0
    items_comun_inserts: int = 0
    items_comun_updates_qty: int = 0
    items_comun_deletes: int = 0
    items_comun_sin_match: int = 0

    imagenes_detectadas: int = 0
    imagenes_a_insertar: int = 0
    imagenes_existentes: int = 0


class ReportesBackfillManager:
    def __init__(self, batch_size: int = 500, apply_changes: bool = False):
        self.logger = MigrationLogger()
        self.batch_processor = BatchProcessor(batch_size=batch_size)
        self.apply_changes = apply_changes

        self.legacy_db: Optional[LegacyDatabaseConnection] = None
        self.target_db: Optional[TargetDatabaseConnection] = None

        self.stats = BackfillStats()

        self.reportes_legacy: List[LegacyReporte] = []
        self.reporte_productos_legacy: List[LegacyReporteProducto] = []
        self.imagenes_legacy: List[LegacyImagen] = []
        self.productos_legacy: List[LegacyProducto] = []
        self.marcas_legacy: List[LegacyMarca] = []
        self.categorias_legacy: List[LegacyCategoria] = []

        self.legacy_to_target_reporte: Dict[int, int] = {}
        self.producto_marca_to_item: Dict[Tuple[int, int], int] = {}
        self.medicion_tipo_por_codigo: Dict[str, int] = {}
        self.producto_nombre_por_id: Dict[int, str] = {}
        self.marca_nombre_por_id: Dict[int, str] = {}

        self.existing_mediciones: Set[Tuple[int, int]] = set()
        self.existing_items: Set[Tuple[int, int]] = set()
        self.existing_imagenes: Set[Tuple[int, str]] = set()

    @staticmethod
    def _extract_legacy_reporte_id(metadata: Any, client_local_id: Optional[str]) -> Optional[int]:
        if isinstance(metadata, dict):
            value = metadata.get('legacy_id_reporte')
            if isinstance(value, int):
                return value
            if isinstance(value, str) and value.isdigit():
                return int(value)

        if isinstance(client_local_id, str) and client_local_id.startswith('legacy_'):
            suffix = client_local_id.split('legacy_', 1)[1]
            if suffix.isdigit():
                return int(suffix)

        return None

    @staticmethod
    def _es_item_comun(nombre_item: str) -> bool:
        n = (nombre_item or '').strip().lower()
        return any(token in n for token in ['comun', 'común', 'sanitizer', 'generico', 'genérico'])

    def connect(self):
        self.logger.section('BACKFILL REPORTES: CONEXION')
        self.legacy_db = LegacyDatabaseConnection()
        self.target_db = TargetDatabaseConnection()
        self.logger.info('[OK] Conexiones inicializadas')

    def extract_legacy(self):
        self.logger.section('BACKFILL REPORTES: EXTRACT LEGACY')

        reportes = self.legacy_db.execute_query('reporte', select='*')
        reporte_productos = self.legacy_db.execute_query('reporteproducto', select='*')
        imagenes = self.legacy_db.execute_query('imagen', select='*')
        productos = self.legacy_db.execute_query('producto', select='*')
        marcas = self.legacy_db.execute_query('marca', select='*')
        categorias = self.legacy_db.execute_query('categoria', select='*')

        self.reportes_legacy = [LegacyReporte(**r) for r in reportes]
        self.reporte_productos_legacy = [LegacyReporteProducto(**r) for r in reporte_productos]
        self.imagenes_legacy = [LegacyImagen(**i) for i in imagenes]
        self.productos_legacy = [LegacyProducto(**p) for p in productos]
        self.marcas_legacy = [LegacyMarca(**m) for m in marcas]
        self.categorias_legacy = [LegacyCategoria(**c) for c in categorias]

        self.stats.reportes_legacy_total = len(self.reportes_legacy)

        self.producto_nombre_por_id = {p.idproducto: p.nombreproducto for p in self.productos_legacy}
        self.marca_nombre_por_id = {m.idmarca: m.nombremarca for m in self.marcas_legacy}

        self.logger.info(f'[OK] Reportes legacy: {len(self.reportes_legacy)}')
        self.logger.info(f'[OK] Reporte productos legacy: {len(self.reporte_productos_legacy)}')
        self.logger.info(f'[OK] Imagenes legacy: {len(self.imagenes_legacy)}')

    def load_target_context(self):
        self.logger.section('BACKFILL REPORTES: CONTEXTO TARGET')

        reportes_target = self.target_db.execute_query(
            'pileteria',
            'reportes',
            select='id,client_local_id,metadata',
        )
        self.stats.reportes_target_total = len(reportes_target)

        for r in reportes_target:
            legacy_id = self._extract_legacy_reporte_id(r.get('metadata'), r.get('client_local_id'))
            if legacy_id is not None:
                self.legacy_to_target_reporte[legacy_id] = r['id']

        self.stats.reportes_con_mapeo = len(self.legacy_to_target_reporte)
        self.stats.reportes_sin_mapeo = max(0, self.stats.reportes_legacy_total - self.stats.reportes_con_mapeo)

        tipos = self.target_db.execute_query(
            'pileteria',
            'medicion_tipos',
            select='id,codigo',
        )
        self.medicion_tipo_por_codigo = {t['codigo']: t['id'] for t in tipos}

        existing_mediciones = self.target_db.execute_query(
            'pileteria',
            'reporte_mediciones',
            select='reporte_id,medicion_tipo_id',
        )
        self.existing_mediciones = {
            (m['reporte_id'], m['medicion_tipo_id'])
            for m in existing_mediciones
            if m.get('reporte_id') is not None and m.get('medicion_tipo_id') is not None
        }

        existing_items = self.target_db.execute_query(
            'pileteria',
            'reporte_items',
            select='reporte_id,item_id',
        )
        self.existing_items = {
            (i['reporte_id'], i['item_id'])
            for i in existing_items
            if i.get('reporte_id') is not None and i.get('item_id') is not None
        }

        existing_imagenes = self.target_db.execute_query(
            'pileteria',
            'reporte_imagenes',
            select='reporte_id,url',
        )
        self.existing_imagenes = {
            (img['reporte_id'], img['url'])
            for img in existing_imagenes
            if img.get('reporte_id') is not None and img.get('url')
        }

        self.logger.info(f'[OK] Reportes target: {len(reportes_target)}')
        self.logger.info(f'[OK] Reportes con mapeo legacy->target: {len(self.legacy_to_target_reporte)}')
        self.logger.info(f'[OK] medicion_tipos disponibles: {len(self.medicion_tipo_por_codigo)}')
        self.logger.info(f'[OK] Mediciones existentes: {len(self.existing_mediciones)}')
        self.logger.info(f'[OK] Items existentes: {len(self.existing_items)}')
        self.logger.info(f'[OK] Imagenes existentes: {len(self.existing_imagenes)}')

    def build_producto_marca_mapping(self):
        self.logger.section('BACKFILL REPORTES: MAPEO PRODUCTOS')

        mapping, _, warnings = transform_producto_to_item_mapping(
            self.productos_legacy,
            self.marcas_legacy,
            self.categorias_legacy,
            normalize=True,
        )
        self.producto_marca_to_item = mapping

        self.logger.info(f'[OK] Mapeos producto+marca -> item: {len(mapping)}')
        if warnings:
            self.logger.warning(f'[WARN] Productos en fallback sanitizer: {len(warnings)}')

    def _build_mediciones_payload(self) -> List[Dict[str, Any]]:
        payload: List[Dict[str, Any]] = []

        tipo_ph = self.medicion_tipo_por_codigo.get('ph')
        tipo_cloro = self.medicion_tipo_por_codigo.get('cloro_libre')
        tipo_sal = self.medicion_tipo_por_codigo.get('sal_ppm')
        tipo_produccion = self.medicion_tipo_por_codigo.get('produccion_cloro')

        if not tipo_ph or not tipo_cloro or not tipo_sal:
            raise RuntimeError('No se encontraron medicion_tipos base (ph, cloro_libre, sal_ppm)')

        def add_decimal(reporte_id: int, tipo_id: int, value: Optional[float], created_at: str):
            if value is None:
                return
            self.stats.mediciones_detectadas += 1
            key = (reporte_id, tipo_id)
            if key in self.existing_mediciones:
                self.stats.mediciones_existentes += 1
                return

            payload.append(
                {
                    'reporte_id': reporte_id,
                    'medicion_tipo_id': tipo_id,
                    'valor_decimal': float(value),
                    'created_at': created_at,
                }
            )
            self.existing_mediciones.add(key)

        def add_entero(reporte_id: int, tipo_id: Optional[int], value: Optional[int], created_at: str):
            if tipo_id is None or value is None:
                return
            self.stats.mediciones_detectadas += 1
            key = (reporte_id, tipo_id)
            if key in self.existing_mediciones:
                self.stats.mediciones_existentes += 1
                return

            payload.append(
                {
                    'reporte_id': reporte_id,
                    'medicion_tipo_id': tipo_id,
                    'valor_entero': int(value),
                    'created_at': created_at,
                }
            )
            self.existing_mediciones.add(key)

        for r in self.reportes_legacy:
            target_reporte_id = self.legacy_to_target_reporte.get(r.idreporte)
            if target_reporte_id is None:
                continue

            created_at = r.fecha.isoformat()
            add_decimal(target_reporte_id, tipo_ph, r.reactivoph, created_at)
            add_decimal(target_reporte_id, tipo_cloro, r.reactivocloro, created_at)
            add_decimal(target_reporte_id, tipo_sal, r.salppm, created_at)
            add_entero(target_reporte_id, tipo_produccion, r.porcentajeproduccion, created_at)

        self.stats.mediciones_a_insertar = len(payload)
        return payload

    def _build_items_payload(self) -> List[Dict[str, Any]]:
        payload_by_key: Dict[Tuple[int, int], Dict[str, Any]] = {}

        for rp in self.reporte_productos_legacy:
            target_reporte_id = self.legacy_to_target_reporte.get(rp.idreporte)
            if target_reporte_id is None:
                continue

            item_id = self.producto_marca_to_item.get((rp.idproducto, rp.idmarca))
            if item_id is None:
                self.stats.items_sin_mapeo += 1
                continue

            self.stats.items_detectados += 1
            key = (target_reporte_id, item_id)
            if key in self.existing_items:
                self.stats.items_existentes += 1
                continue

            cantidad = float(rp.cantidadusada) if rp.cantidadusada is not None else 0.0
            if key not in payload_by_key:
                payload_by_key[key] = {
                    'reporte_id': target_reporte_id,
                    'item_id': item_id,
                    'cantidad_usada': cantidad,
                    'nombre_snapshot': self.producto_nombre_por_id.get(rp.idproducto),
                    'marca_snapshot': self.marca_nombre_por_id.get(rp.idmarca),
                }
            else:
                current = payload_by_key[key].get('cantidad_usada')
                payload_by_key[key]['cantidad_usada'] = float(current or 0.0) + cantidad

        payload = list(payload_by_key.values())
        self.stats.items_a_insertar = len(payload)
        return payload

    def _build_imagenes_payload(self) -> List[Dict[str, Any]]:
        payload: List[Dict[str, Any]] = []

        for img in self.imagenes_legacy:
            target_reporte_id = self.legacy_to_target_reporte.get(img.idreporte)
            if target_reporte_id is None:
                continue

            self.stats.imagenes_detectadas += 1
            key = (target_reporte_id, img.url)
            if key in self.existing_imagenes:
                self.stats.imagenes_existentes += 1
                continue

            payload.append(
                {
                    'reporte_id': target_reporte_id,
                    'url': img.url,
                    'created_at': img.fecha_creacion.isoformat(),
                }
            )
            self.existing_imagenes.add(key)

        self.stats.imagenes_a_insertar = len(payload)
        return payload

    def _insert_batches(self, schema: str, table: str, data: List[Dict[str, Any]]):
        if not data:
            self.logger.info(f'[OK] {schema}.{table}: sin inserts pendientes')
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            retry_with_backoff(
                self.target_db.insert,
                schema,
                table,
                batch,
                config=RetryConfig(max_retries=3),
            )
            self.logger.info(
                f'[OK] {schema}.{table}: lote {batch_num}/{total_batches} ({len(batch)} registros)'
            )

    def _upsert_batches(self, schema: str, table: str, data: List[Dict[str, Any]], on_conflict: str):
        if not data:
            self.logger.info(f'[OK] {schema}.{table}: sin upserts pendientes')
            return

        for batch, batch_num, total_batches in self.batch_processor.batch_generator(data):
            retry_with_backoff(
                self.target_db.upsert,
                schema,
                table,
                batch,
                on_conflict=on_conflict,
                ignore_duplicates=True,
                config=RetryConfig(max_retries=3),
            )
            self.logger.info(
                f'[OK] {schema}.{table}: upsert lote {batch_num}/{total_batches} ({len(batch)} registros)'
            )

    def _plan_remap_items_comun(self) -> Dict[str, List[Dict[str, Any]]]:
        items_stock = self.target_db.execute_query('stock', 'items', select='id,nombre')
        fallback_ids = {
            row['id']
            for row in items_stock
            if self._es_item_comun(row.get('nombre') or '')
        }
        # Nota: 'sanitizer' ya no existe en SEED_ITEMS (simplificado a 7 items)

        reporte_items = self.target_db.execute_query(
            'pileteria',
            'reporte_items',
            select='reporte_id,item_id,cantidad_usada',
        )

        existing_by_key: Dict[Tuple[int, int], Dict[str, Any]] = {
            (row['reporte_id'], row['item_id']): row for row in reporte_items
        }

        expected_qty_by_key: Dict[Tuple[int, int], float] = {}
        expected_item_ids_por_reporte: Dict[int, Set[int]] = {}

        for rp in self.reporte_productos_legacy:
            target_reporte_id = self.legacy_to_target_reporte.get(rp.idreporte)
            if target_reporte_id is None:
                continue

            expected_item_id = self.producto_marca_to_item.get((rp.idproducto, rp.idmarca))
            if expected_item_id is None:
                continue

            key = (target_reporte_id, expected_item_id)
            qty = float(rp.cantidadusada) if rp.cantidadusada is not None else 0.0
            expected_qty_by_key[key] = expected_qty_by_key.get(key, 0.0) + qty
            expected_item_ids_por_reporte.setdefault(target_reporte_id, set()).add(expected_item_id)

        inserts: List[Dict[str, Any]] = []
        updates_qty: List[Dict[str, Any]] = []
        deletes: List[Dict[str, Any]] = []

        for key, expected_qty in expected_qty_by_key.items():
            reporte_id, item_id = key
            row = existing_by_key.get(key)
            if row is None:
                inserts.append(
                    {
                        'reporte_id': reporte_id,
                        'item_id': item_id,
                        'cantidad_usada': expected_qty,
                    }
                )
                continue

            current_qty = row.get('cantidad_usada')
            current_qty_value = float(current_qty) if current_qty is not None else 0.0
            if abs(current_qty_value - expected_qty) > 1e-9:
                updates_qty.append(
                    {
                        'reporte_id': reporte_id,
                        'item_id': item_id,
                        'cantidad_usada': expected_qty,
                    }
                )

        for row in reporte_items:
            reporte_id = row['reporte_id']
            item_id = row['item_id']
            key = (reporte_id, item_id)

            if item_id in fallback_ids:
                self.stats.items_comun_detectados += 1

            expected_ids = expected_item_ids_por_reporte.get(reporte_id)
            if not expected_ids:
                continue

            if item_id in fallback_ids and key not in expected_qty_by_key:
                deletes.append({'reporte_id': reporte_id, 'item_id': item_id})

        self.stats.items_comun_inserts = len(inserts)
        self.stats.items_comun_updates_qty = len(updates_qty)
        self.stats.items_comun_deletes = len(deletes)
        self.stats.items_comun_remapeados = len(inserts) + len(deletes)
        self.stats.items_comun_sin_match = max(
            0,
            self.stats.items_comun_detectados - self.stats.items_comun_remapeados,
        )

        return {
            'insert': inserts,
            'update_qty': updates_qty,
            'delete': deletes,
        }

    def _apply_remap_items_comun(self, plan: Dict[str, List[Dict[str, Any]]]):
        inserts = plan.get('insert', [])
        updates_qty = plan.get('update_qty', [])
        deletes = plan.get('delete', [])

        if inserts:
            self._upsert_batches('pileteria', 'reporte_items', inserts, 'reporte_id,item_id')
            for row in inserts:
                self.existing_items.add((row['reporte_id'], row['item_id']))

        for row in updates_qty:
            self.target_db.update(
                'pileteria',
                'reporte_items',
                {'cantidad_usada': row['cantidad_usada']},
                {'reporte_id': row['reporte_id'], 'item_id': row['item_id']},
            )

        for row in deletes:
            self.target_db.delete(
                'pileteria',
                'reporte_items',
                {'reporte_id': row['reporte_id'], 'item_id': row['item_id']},
            )
            self.existing_items.discard((row['reporte_id'], row['item_id']))

    def run(self):
        self.connect()
        self.extract_legacy()
        self.load_target_context()
        self.build_producto_marca_mapping()

        self.logger.section('BACKFILL REPORTES: PLAN')
        mediciones_payload = self._build_mediciones_payload()
        items_payload = self._build_items_payload()
        imagenes_payload = self._build_imagenes_payload()
        remap_plan = self._plan_remap_items_comun()

        self.logger.info(f'Mediciones detectadas: {self.stats.mediciones_detectadas}')
        self.logger.info(f'Mediciones existentes: {self.stats.mediciones_existentes}')
        self.logger.info(f'Mediciones a insertar: {self.stats.mediciones_a_insertar}')

        self.logger.info(f'Items detectados: {self.stats.items_detectados}')
        self.logger.info(f'Items existentes: {self.stats.items_existentes}')
        self.logger.info(f'Items a insertar: {self.stats.items_a_insertar}')
        self.logger.info(f'Items sin mapeo: {self.stats.items_sin_mapeo}')

        self.logger.info(f"Items 'comun/sanitizer' detectados: {self.stats.items_comun_detectados}")
        self.logger.info(f"Items 'comun/sanitizer' inserts correctivos: {self.stats.items_comun_inserts}")
        self.logger.info(f"Items 'comun/sanitizer' updates de cantidad: {self.stats.items_comun_updates_qty}")
        self.logger.info(f"Items 'comun/sanitizer' deletes de fallback: {self.stats.items_comun_deletes}")
        self.logger.info(f"Items 'comun/sanitizer' sin match: {self.stats.items_comun_sin_match}")

        self.logger.info(f'Imagenes detectadas: {self.stats.imagenes_detectadas}')
        self.logger.info(f'Imagenes existentes: {self.stats.imagenes_existentes}')
        self.logger.info(f'Imagenes a insertar: {self.stats.imagenes_a_insertar}')

        if not self.apply_changes:
            self.logger.warning('[DRY-RUN] No se aplicaron cambios. Ejecuta con --apply para insertar.')
            return

        self.logger.section('BACKFILL REPORTES: EXECUTE')
        self._upsert_batches('pileteria', 'reporte_mediciones', mediciones_payload, 'reporte_id,medicion_tipo_id')
        self._upsert_batches('pileteria', 'reporte_items', items_payload, 'reporte_id,item_id')
        self._upsert_batches('pileteria', 'reporte_imagenes', imagenes_payload, 'reporte_id,url')

        if remap_plan.get('insert') or remap_plan.get('update_qty') or remap_plan.get('delete'):
            self._apply_remap_items_comun(remap_plan)
            self.logger.info(f"[OK] Remap items 'comun/sanitizer' aplicado: {self.stats.items_comun_remapeados}")

        self.logger.info('[OK] Backfill finalizado')


def main() -> int:
    parser = argparse.ArgumentParser(description='Backfill de relaciones de reportes migrados')
    parser.add_argument('--batch-size', type=int, default=500, help='Tamaño de lote para inserts')
    parser.add_argument(
        '--apply',
        action='store_true',
        help='Aplica inserts en BD target (sin este flag corre en dry-run)',
    )
    parser.add_argument(
        '--dry-run',
        action='store_true',
        help='Solo calcula faltantes (comportamiento por defecto)',
    )
    args = parser.parse_args()

    apply_changes = bool(args.apply and not args.dry_run)

    try:
        manager = ReportesBackfillManager(batch_size=args.batch_size, apply_changes=apply_changes)
        manager.run()
        return 0
    except Exception as e:
        print(f'[ERROR] Backfill fallo: {e}')
        import traceback

        traceback.print_exc()
        return 1


if __name__ == '__main__':
    sys.exit(main())
