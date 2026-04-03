"""
Limpieza de datos creados por un usuario en Supabase desde una fecha dada.

Busca el user_id por email en auth.users, luego borra datos relacionados
en las tablas de piletería, notificaciones, etc.

Uso:
  python cleanup_user_data.py --email crisleonelo@gmail.com --since 2026-03-17 --dry-run
  python cleanup_user_data.py --email crisleonelo@gmail.com --since 2026-03-17 --apply
"""

import argparse
import sys
from datetime import datetime

sys.path.insert(0, str(__file__).rsplit("/", 1)[0])
sys.path.insert(0, str(__file__).rsplit("\\", 1)[0])

from lib.database import TargetDatabaseConnection
from lib.logger import MigrationLogger


def find_user_id(db: TargetDatabaseConnection, email: str, logger: MigrationLogger) -> str | None:
    """Buscar user_id por email en auth.users via admin API."""
    try:
        users_raw = db.client.auth.admin.list_users()
        users = users_raw if isinstance(users_raw, list) else getattr(users_raw, 'users', [])
        if not users:
            data = getattr(users_raw, 'data', None)
            if isinstance(data, dict):
                users = data.get('users', [])
            elif isinstance(data, list):
                users = data

        for user in users:
            u_email = user.get('email') if isinstance(user, dict) else getattr(user, 'email', None)
            u_id = user.get('id') if isinstance(user, dict) else getattr(user, 'id', None)
            if u_email and u_email.lower() == email.lower():
                logger.info(f"[OK] Usuario encontrado: {u_email} -> {u_id}")
                return u_id

        logger.error(f"[ERROR] No se encontró usuario con email: {email}")
        return None
    except Exception as e:
        logger.error(f"[ERROR] Error buscando usuario: {e}")
        return None


def cleanup_user_data(db: TargetDatabaseConnection, user_id: str, since: str,
                      apply: bool, logger: MigrationLogger):
    """Borrar datos del usuario desde la fecha indicada."""

    logger.info(f"Buscando datos del usuario {user_id} desde {since}...")

    # 1. Buscar reportes creados por este usuario desde la fecha
    reportes = db.execute_query(
        "pileteria", "reportes",
        select="id,piscina_id,piletero_id,estado,realizado_en,created_at",
        filters=[("piletero_id", "eq", user_id), ("created_at", "gte", since)]
    )
    logger.info(f"  Reportes encontrados: {len(reportes)}")
    for r in reportes[:5]:
        logger.info(f"    - ID={r['id']}, piscina={r['piscina_id']}, estado={r['estado']}, fecha={r.get('realizado_en', r.get('created_at'))}")
    if len(reportes) > 5:
        logger.info(f"    ... y {len(reportes) - 5} más")

    reporte_ids = [r["id"] for r in reportes]

    # 2. Buscar datos relacionados a esos reportes
    mediciones_count = 0
    items_count = 0
    imagenes_count = 0
    tareas_count = 0

    if reporte_ids:
        for rid in reporte_ids:
            med = db.execute_query("pileteria", "reporte_mediciones", select="reporte_id",
                                   filters=[("reporte_id", "eq", rid)])
            mediciones_count += len(med)

            items = db.execute_query("pileteria", "reporte_items", select="reporte_id",
                                     filters=[("reporte_id", "eq", rid)])
            items_count += len(items)

            imgs = db.execute_query("pileteria", "reporte_imagenes", select="reporte_id",
                                    filters=[("reporte_id", "eq", rid)])
            imagenes_count += len(imgs)

            try:
                tar = db.execute_query("pileteria", "reporte_tareas", select="reporte_id",
                                       filters=[("reporte_id", "eq", rid)])
                tareas_count += len(tar)
            except Exception:
                pass  # tabla puede no existir

    logger.info(f"  Mediciones relacionadas: {mediciones_count}")
    logger.info(f"  Items relacionados: {items_count}")
    logger.info(f"  Imágenes relacionadas: {imagenes_count}")
    logger.info(f"  Tareas relacionadas: {tareas_count}")

    # 3. Buscar ingresos
    ingresos = db.execute_query(
        "pileteria", "ingresos",
        select="id,piletero_id,created_at",
        filters=[("piletero_id", "eq", user_id), ("created_at", "gte", since)]
    )
    logger.info(f"  Ingresos encontrados: {len(ingresos)}")

    # 4. Buscar notificaciones
    notif_count = 0
    try:
        notifs = db.execute_query(
            "notifications", "notifications",
            select="id,recipient_id,created_at",
            filters=[("recipient_id", "eq", user_id), ("created_at", "gte", since)]
        )
        notif_count = len(notifs)
        logger.info(f"  Notificaciones encontradas: {notif_count}")
    except Exception:
        logger.info(f"  Notificaciones: tabla no accesible o vacía")

    # 5. Buscar preferencias de notificación
    prefs_count = 0
    try:
        prefs = db.execute_query(
            "notifications", "user_preferences",
            select="user_id",
            filters=[("user_id", "eq", user_id)]
        )
        prefs_count = len(prefs)
        logger.info(f"  Preferencias de notificación: {prefs_count}")
    except Exception:
        logger.info(f"  Preferencias: tabla no accesible o vacía")

    # Resumen
    total = len(reportes) + mediciones_count + items_count + imagenes_count + tareas_count + len(ingresos) + notif_count + prefs_count
    logger.info("")
    logger.info(f"=== TOTAL DE REGISTROS A ELIMINAR: {total} ===")

    if not apply:
        logger.warning("[DRY-RUN] No se eliminó nada. Usa --apply para ejecutar.")
        return

    # === APPLY ===
    logger.info("")
    logger.info("=== APLICANDO ELIMINACIÓN ===")

    # Borrar en orden inverso de dependencias
    for rid in reporte_ids:
        # Mediciones
        try:
            db.delete("pileteria", "reporte_mediciones", {"reporte_id": rid})
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando mediciones del reporte {rid}: {e}")

        # Items
        try:
            db.delete("pileteria", "reporte_items", {"reporte_id": rid})
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando items del reporte {rid}: {e}")

        # Imágenes
        try:
            db.delete("pileteria", "reporte_imagenes", {"reporte_id": rid})
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando imágenes del reporte {rid}: {e}")

        # Tareas
        try:
            db.delete("pileteria", "reporte_tareas", {"reporte_id": rid})
        except Exception as e:
            pass  # tabla puede no existir

    logger.info(f"  [OK] Datos relacionados a reportes eliminados")

    # Borrar reportes
    for rid in reporte_ids:
        try:
            db.delete("pileteria", "reportes", {"id": rid})
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando reporte {rid}: {e}")
    logger.info(f"  [OK] {len(reporte_ids)} reportes eliminados")

    # Borrar ingresos
    for ingreso in ingresos:
        try:
            db.delete("pileteria", "ingresos", {"id": ingreso["id"]})
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando ingreso {ingreso['id']}: {e}")
    logger.info(f"  [OK] {len(ingresos)} ingresos eliminados")

    # Borrar notificaciones
    if notif_count > 0:
        try:
            for n in notifs:
                # Borrar deliveries primero
                try:
                    db.delete("notifications", "notification_deliveries", {"notification_id": n["id"]})
                except Exception:
                    pass
                db.delete("notifications", "notifications", {"id": n["id"]})
            logger.info(f"  [OK] {notif_count} notificaciones eliminadas")
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando notificaciones: {e}")

    # Borrar preferencias
    if prefs_count > 0:
        try:
            db.delete("notifications", "user_preferences", {"user_id": user_id})
            logger.info(f"  [OK] Preferencias de notificación eliminadas")
        except Exception as e:
            logger.warning(f"  [WARN] Error borrando preferencias: {e}")

    logger.info("")
    logger.info("=== LIMPIEZA COMPLETADA ===")


def main():
    parser = argparse.ArgumentParser(description="Limpieza de datos de usuario en Supabase")
    parser.add_argument("--email", required=True, help="Email del usuario en auth.users")
    parser.add_argument("--since", required=True, help="Fecha desde la cual borrar (YYYY-MM-DD)")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--dry-run", action="store_true", help="Solo mostrar qué se borraría")
    group.add_argument("--apply", action="store_true", help="Aplicar la eliminación")
    args = parser.parse_args()

    # Validar fecha
    try:
        datetime.strptime(args.since, "%Y-%m-%d")
    except ValueError:
        print(f"[ERROR] Formato de fecha inválido: {args.since}. Usar YYYY-MM-DD")
        return 1

    logger = MigrationLogger()
    logger.info(f"=== LIMPIEZA DE DATOS DE USUARIO ===")
    logger.info(f"Email: {args.email}")
    logger.info(f"Desde: {args.since}")
    logger.info(f"Modo: {'APPLY' if args.apply else 'DRY-RUN'}")
    logger.info("")

    try:
        db = TargetDatabaseConnection()
        user_id = find_user_id(db, args.email, logger)
        if not user_id:
            return 1

        since_iso = f"{args.since}T00:00:00"
        cleanup_user_data(db, user_id, since_iso, args.apply, logger)
        return 0

    except Exception as e:
        logger.error(f"[ERROR] {e}")
        import traceback
        traceback.print_exc()
        return 1


if __name__ == "__main__":
    sys.exit(main())
