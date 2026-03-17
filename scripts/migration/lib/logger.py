"""
Logging estructurado para la migración
"""
import logging
import json
import os
from datetime import datetime
from pathlib import Path


def setup_logger(name: str, log_dir: str = "logs") -> logging.Logger:
    """Configurar logger con archivo y console"""

    # Crear directorio de logs
    Path(log_dir).mkdir(exist_ok=True)

    # Timestamp para nombre de archivo
    timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    log_file = f"{log_dir}/migration_{timestamp}.log"

    logger = logging.getLogger(name)
    logger.setLevel(logging.DEBUG)

    # Formato
    formatter = logging.Formatter(
        '%(asctime)s - %(name)s - %(levelname)s - %(message)s',
        datefmt='%Y-%m-%d %H:%M:%S'
    )

    # Handler: archivo
    file_handler = logging.FileHandler(log_file)
    file_handler.setLevel(logging.DEBUG)
    file_handler.setFormatter(formatter)
    logger.addHandler(file_handler)

    # Handler: console
    console_handler = logging.StreamHandler()
    console_handler.setLevel(logging.INFO)
    console_handler.setFormatter(formatter)
    logger.addHandler(console_handler)

    return logger


class MigrationLogger:
    """Logger centralizado para migración"""

    def __init__(self, log_dir: str = "logs"):
        self.log_dir = log_dir
        Path(log_dir).mkdir(exist_ok=True)

        self.timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        self.logger = setup_logger("migration", log_dir)

        self.errors_file = f"{log_dir}/errors_{self.timestamp}.json"
        self.validation_file = f"{log_dir}/validation_{self.timestamp}.json"
        self.errors = []
        self.validation_results = {}

    def info(self, msg: str):
        self.logger.info(msg)

    def warning(self, msg: str):
        self.logger.warning(msg)

    def error(self, msg: str, error_detail: dict = None):
        self.logger.error(msg)
        if error_detail:
            self.errors.append({
                "timestamp": datetime.now().isoformat(),
                "message": msg,
                "detail": error_detail
            })

    def debug(self, msg: str):
        self.logger.debug(msg)

    def section(self, title: str):
        """Marcar inicio de sección"""
        separator = "=" * 60
        self.logger.info(f"\n{separator}")
        self.logger.info(f"  {title}")
        self.logger.info(f"{separator}\n")

    def save_errors(self):
        """Guardar errores a JSON"""
        with open(self.errors_file, "w") as f:
            json.dump(self.errors, f, indent=2, default=str)
        self.logger.info(f"Errores guardados en: {self.errors_file}")

    def save_validation(self):
        """Guardar resultados de validación"""
        with open(self.validation_file, "w") as f:
            json.dump(self.validation_results, f, indent=2, default=str)
        self.logger.info(f"Validación guardada en: {self.validation_file}")
