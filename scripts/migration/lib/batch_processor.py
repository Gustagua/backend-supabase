"""
Procesamiento de datos en lotes con checkpoint
"""
import json
from pathlib import Path
from typing import List, Iterator, Dict, Any, Optional, Callable


class BatchProcessor:
    """
    Procesa datos en lotes con capacidad de resumir desde checkpoint
    """

    def __init__(self, batch_size: int = 500, checkpoint_dir: str = ".migration_checkpoints"):
        self.batch_size = batch_size
        self.checkpoint_dir = checkpoint_dir
        Path(checkpoint_dir).mkdir(exist_ok=True)

    def checkpoint_file(self, name: str) -> str:
        """Obtener ruta de archivo de checkpoint"""
        return f"{self.checkpoint_dir}/checkpoint_{name}.json"

    def save_checkpoint(self, name: str, state: Dict[str, Any]):
        """Guardar estado de checkpoint"""
        checkpoint_path = self.checkpoint_file(name)
        with open(checkpoint_path, "w") as f:
            json.dump(state, f, indent=2, default=str)

    def load_checkpoint(self, name: str) -> Optional[Dict[str, Any]]:
        """Cargar estado de checkpoint si existe"""
        checkpoint_path = self.checkpoint_file(name)
        if not Path(checkpoint_path).exists():
            return None

        with open(checkpoint_path, "r") as f:
            return json.load(f)

    def process_in_batches(
        self,
        items: List[Any],
        processor_func: Callable[[List[Any]], Any],
        name: str = "batch",
        start_offset: int = 0,
    ) -> List[Any]:
        """
        Procesar lista de items en lotes

        Args:
            items: Lista de items a procesar
            processor_func: Función que procesa un lote [items] -> resultado
            name: Nombre para checkpoint
            start_offset: Comenzar desde este offset

        Returns:
            Lista de resultados
        """
        results = []
        total_items = len(items)

        for i in range(start_offset, total_items, self.batch_size):
            batch = items[i : i + self.batch_size]
            batch_num = (i // self.batch_size) + 1
            total_batches = (total_items + self.batch_size - 1) // self.batch_size

            print(f"Procesando lote {batch_num}/{total_batches} ({len(batch)} items)")

            try:
                batch_result = processor_func(batch)
                results.extend(batch_result if isinstance(batch_result, list) else [batch_result])

                # Guardar checkpoint
                self.save_checkpoint(name, {
                    "processed": i + len(batch),
                    "total": total_items,
                    "batches_completed": batch_num
                })

            except Exception as e:
                print(f"✗ Error en lote {batch_num}: {e}")
                print(f"  Checkpoint guardado en {i + len(batch)}/{total_items}")
                print(f"  Puede resumir con --resume-from {name}")
                raise

        return results

    def batch_generator(
        self,
        items: List[Any],
        start_offset: int = 0,
    ) -> Iterator[tuple[List[Any], int, int]]:
        """
        Generador que yield batches con metadata
        Yield: (batch, batch_num, total_batches)
        """
        total_items = len(items)
        total_batches = (total_items + self.batch_size - 1) // self.batch_size

        for i in range(start_offset, total_items, self.batch_size):
            batch = items[i : i + self.batch_size]
            batch_num = (i // self.batch_size) + 1
            yield batch, batch_num, total_batches
