"""
Utilidades para idempotencia y detección de duplicados
"""
import hashlib
import json
from typing import Dict, Any, Optional


def generate_client_local_id(source: str, legacy_id: int) -> str:
    """
    Generar client_local_id para reporte (permite idempotencia)
    Formato: legacy_{legacy_id}
    """
    return f"legacy_{legacy_id}"


def generate_hash(data: Dict[str, Any]) -> str:
    """
    Generar hash SHA256 para detección de duplicados
    Serializa dict de forma ordenada para consistencia
    """
    json_str = json.dumps(data, sort_keys=True, default=str)
    return hashlib.sha256(json_str.encode()).hexdigest()


class IdempotencyChecker:
    """Verificar si registro ya existe (por client_local_id o hash)"""

    def __init__(self):
        self.seen_ids = set()
        self.seen_hashes = {}

    def check_client_local_id(self, table: str, client_local_id: str) -> bool:
        """
        Verificar si ya existe este client_local_id
        Útil para reportes y evitar duplicados en re-ejecuciones
        """
        key = f"{table}:{client_local_id}"
        if key in self.seen_ids:
            return True
        self.seen_ids.add(key)
        return False

    def check_hash(self, table: str, data: Dict[str, Any], hash_str: Optional[str] = None) -> bool:
        """
        Verificar si ya existe este hash
        Útil para items, categorías, etc.
        """
        if not hash_str:
            hash_str = generate_hash(data)

        key = f"{table}:{hash_str}"
        if key in self.seen_hashes:
            return True
        self.seen_hashes[key] = data
        return False

    def reset(self):
        """Resetear estado"""
        self.seen_ids.clear()
        self.seen_hashes.clear()
