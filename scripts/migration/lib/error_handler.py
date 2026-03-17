"""
Manejo de errores y recuperación de fallos
"""
import time
import json
from datetime import datetime
from typing import Optional, Callable, Any, Dict
from pathlib import Path


class MigrationError(Exception):
    """Excepción base para errores de migración"""
    pass


class RetryConfig:
    """Configuración de reintentos"""

    def __init__(self, max_retries: int = 5, base_delay: float = 1.0, max_delay: float = 60.0):
        self.max_retries = max_retries
        self.base_delay = base_delay
        self.max_delay = max_delay

    def calculate_delay(self, attempt: int) -> float:
        """Calcular delay con backoff exponencial"""
        delay = min(self.base_delay * (2 ** attempt), self.max_delay)
        return delay


def retry_with_backoff(
    func: Callable,
    *args,
    config: Optional[RetryConfig] = None,
    on_retry: Optional[Callable[[int, Exception], None]] = None,
    **kwargs
) -> Any:
    """
    Ejecutar función con reintentos y backoff exponencial

    Args:
        func: Función a ejecutar
        config: Configuración de reintentos
        on_retry: Callback cuando hay reintento (attempt, exception)

    Returns:
        Resultado de func
    """
    if config is None:
        config = RetryConfig()

    last_exception = None
    for attempt in range(config.max_retries):
        try:
            return func(*args, **kwargs)
        except Exception as e:
            last_exception = e
            if attempt < config.max_retries - 1:
                delay = config.calculate_delay(attempt)
                if on_retry:
                    on_retry(attempt + 1, e)
                print(f"  Reintentando en {delay}s... (intento {attempt + 1}/{config.max_retries})")
                time.sleep(delay)

    raise MigrationError(f"Falló después de {config.max_retries} intentos: {last_exception}")


class ErrorRecovery:
    """Gestión de errores y recuperación para migración"""

    def __init__(self, recovery_dir: str = ".migration_recovery"):
        self.recovery_dir = recovery_dir
        Path(recovery_dir).mkdir(exist_ok=True)
        self.failed_records = []
        self.inserted_ids = {}

    def record_failure(self, table: str, record: Dict[str, Any], error: str):
        """Registrar fallo para poder recuperar después"""
        self.failed_records.append({
            "table": table,
            "record": record,
            "error": error,
            "timestamp": datetime.now().isoformat()
        })

    def record_inserted_id(self, schema: str, table: str, record_id: Any):
        """Registrar IDs insertados exitosamente"""
        key = f"{schema}.{table}"
        if key not in self.inserted_ids:
            self.inserted_ids[key] = []
        self.inserted_ids[key].append(record_id)

    def save_recovery_state(self, name: str):
        """Guardar estado de recuperación"""
        state = {
            "timestamp": datetime.now().isoformat(),
            "failed_records": self.failed_records,
            "inserted_ids": self.inserted_ids
        }

        file_path = f"{self.recovery_dir}/recovery_{name}.json"
        with open(file_path, "w") as f:
            json.dump(state, f, indent=2, default=str)

        return file_path

    def load_recovery_state(self, name: str) -> Optional[Dict]:
        """Cargar estado de recuperación"""
        file_path = f"{self.recovery_dir}/recovery_{name}.json"
        if not Path(file_path).exists():
            return None

        with open(file_path, "r") as f:
            return json.load(f)

    def get_failed_records(self, table: str) -> list:
        """Obtener registros que fallaron para tabla específica"""
        return [r for r in self.failed_records if r["table"] == table]

    def get_inserted_ids(self, schema: str, table: str) -> list:
        """Obtener IDs insertados para tabla específica"""
        key = f"{schema}.{table}"
        return self.inserted_ids.get(key, [])
