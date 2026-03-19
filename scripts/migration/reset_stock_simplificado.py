"""
Reset de stock.items a 7 productos simplificados.

Uso:
  python reset_stock_simplificado.py --dry-run
  python reset_stock_simplificado.py --apply
"""

import argparse
import sys
sys.path.insert(0, str(__file__).rsplit('/', 1)[0])

from lib.database import TargetDatabaseConnection
from lib.logger import MigrationLogger


ITEMS_SIMPLIFICADOS = [
    # Sin 'id' - Supabase lo genera automáticamente
    # El orden de inserción determina los IDs (1-7 si la tabla está vacía y secuencia reseteada)
    {"categoria_id": 1, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 1, "nombre": "Sal", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 2, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 1, "nombre": "Cloro", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 4, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 2, "nombre": "Alguicida", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 3, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 2, "nombre": "pH +", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 3, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 2, "nombre": "pH -", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 6, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 2, "nombre": "Antiespumante", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
    {"categoria_id": 5, "marca_id": 1, "marca": "Sin Marca", "unidad_medida_id": 2, "nombre": "Clarificador", "tipo": "producto", "activo": True, "metadata": {"simplificado": True}, "vendible": True, "stockeable": True},
]


def main():
    parser = argparse.ArgumentParser(description="Reset stock.items a 7 productos simplificados")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--dry-run", action="store_true", help="Mostrar cambios sin aplicar")
    group.add_argument("--apply", action="store_true", help="Aplicar cambios")
    args = parser.parse_args()

    logger = MigrationLogger()

    try:
        db = TargetDatabaseConnection()

        # 1. Ver estado actual
        current_items = db.execute_query("stock", "items", select="id,nombre")
        current_reporte_items = db.execute_query("pileteria", "reporte_items", select="reporte_id,item_id")

        logger.info(f"Items actuales en stock.items: {len(current_items)}")
        for item in current_items:
            logger.info(f"  - {item['id']}: {item['nombre']}")

        logger.info(f"Registros en pileteria.reporte_items: {len(current_reporte_items)}")

        if args.dry_run:
            logger.info("")
            logger.info("=== DRY-RUN: Cambios planificados ===")
            logger.info(f"1. DELETE FROM pileteria.reporte_items ({len(current_reporte_items)} registros)")
            logger.info(f"2. DELETE FROM stock.items ({len(current_items)} registros)")
            logger.info(f"3. INSERT INTO stock.items (7 productos simplificados):")
            for item in ITEMS_SIMPLIFICADOS:
                logger.info(f"   - {item['id']}: {item['nombre']}")
            logger.warning("[DRY-RUN] No se aplicaron cambios. Usa --apply para ejecutar.")
            return

        # === APPLY ===
        logger.info("")
        logger.info("=== APLICANDO CAMBIOS ===")

        # 1. Borrar reporte_items (FK a stock.items)
        # La tabla tiene PK compuesta (reporte_id, item_id)
        if current_reporte_items:
            logger.info(f"Borrando {len(current_reporte_items)} registros de pileteria.reporte_items...")
            for item in current_reporte_items:
                db.delete("pileteria", "reporte_items", {
                    "reporte_id": item["reporte_id"],
                    "item_id": item["item_id"]
                })
            logger.info("[OK] pileteria.reporte_items vaciado")

        # 2. Borrar items actuales
        if current_items:
            logger.info(f"Borrando {len(current_items)} registros de stock.items...")
            for item in current_items:
                db.delete("stock", "items", {"id": item["id"]})
            logger.info("[OK] stock.items vaciado")

        # 3. Insertar 7 items simplificados
        logger.info("Insertando 7 items simplificados...")
        db.insert("stock", "items", ITEMS_SIMPLIFICADOS)
        logger.info("[OK] 7 items simplificados insertados")

        # Verificar
        new_items = db.execute_query("stock", "items", select="id,nombre")
        logger.info(f"Verificación: {len(new_items)} items en stock.items")
        for item in new_items:
            logger.info(f"  - {item['id']}: {item['nombre']}")

        logger.info("")
        logger.info("=== RESET COMPLETADO ===")
        logger.info("Ahora ejecuta: python migration_reportes_backfill.py --apply")

    except Exception as e:
        logger.error(f"Error: {e}")
        raise


if __name__ == "__main__":
    main()
