"""
Conexiones y utilidades de base de datos
"""
import os
from typing import Optional, List, Dict, Any
from supabase import create_client
from dotenv import load_dotenv

load_dotenv()


class LegacyDatabaseConnection:
    """Conexión a BD vieja (Supabase - GMGustagua)"""

    def __init__(self):
        self.url = os.getenv("GM_SUPABASE_URL")
        self.key = os.getenv("GM_SUPABASE_KEY")

        if not self.url or not self.key:
            raise ValueError(
                "GM_SUPABASE_URL y GM_SUPABASE_KEY requeridos en .env\n"
                "Ejemplo:\n"
                "  GM_SUPABASE_URL=https://bvieueuhkpkaxgvbunjl.supabase.co\n"
                "  GM_SUPABASE_KEY=your_key_here"
            )

        self.client = None
        self.connect()

    def connect(self):
        """Conectar a Supabase (BD vieja - GMGustagua)"""
        try:
            self.client = create_client(self.url, self.key)
            print(f"[OK] Conectado a Supabase (BD vieja GMGustagua): {self.url}")
            return self.client
        except Exception as e:
            print(f"[ERROR] Error conectando a BD vieja Supabase: {e}")
            raise

    def close(self):
        """Cerrar conexión"""
        pass  # Supabase client no requiere close explícito

    def execute_query(self, table: str, select: str = "*", filters: List[tuple] = None) -> List[Dict]:
        """
        Ejecutar SELECT en Supabase

        Args:
            table: Nombre de tabla (ej: 'hotel', 'piletero')
            select: Columnas a seleccionar
            filters: Lista de (field, op, value) ej: [('idhotel', 'eq', 5)]

        Returns:
            Lista de dicts
        """
        query = self.client.table(table).select(select)

        if filters:
            for field, op, value in filters:
                if op == "eq":
                    query = query.eq(field, value)
                elif op == "gt":
                    query = query.gt(field, value)
                elif op == "gte":
                    query = query.gte(field, value)
                elif op == "lt":
                    query = query.lt(field, value)
                elif op == "in":
                    query = query.in_(field, value)

        response = query.execute()
        return response.data if response else []

    def execute_query_dict(self, table: str, select: str = "*", filters: List[tuple] = None) -> List[Dict]:
        """
        Alias para execute_query (mantiene compatibilidad)
        """
        return self.execute_query(table, select, filters)


class TargetDatabaseConnection:
    """Conexión a BD nueva (Supabase - gustagua)"""

    def __init__(self):
        self.url = os.getenv("GUSTAGUA_SUPABASE_URL")
        self.key = os.getenv("GUSTAGUA_SUPABASE_KEY")

        if not self.url or not self.key:
            raise ValueError(
                "GUSTAGUA_SUPABASE_URL y GUSTAGUA_SUPABASE_KEY requeridos en .env\n"
                "Ejemplo:\n"
                "  GUSTAGUA_SUPABASE_URL=https://your-gustagua-project.supabase.co\n"
                "  GUSTAGUA_SUPABASE_KEY=your_key_here"
            )

        self.client = None
        self.connect()

    def connect(self):
        """Conectar a Supabase (BD nueva - gustagua)"""
        try:
            self.client = create_client(self.url, self.key)
            print(f"[OK] Conectado a Supabase (BD nueva gustagua): {self.url}")
            return self.client
        except Exception as e:
            print(f"[ERROR] Error conectando a Supabase (BD nueva): {e}")
            raise

    def execute_query(self, schema: str, table: str, select: str = "*", filters=None):
        """Ejecutar SELECT en Supabase"""
        query = self.client.schema(schema).table(table).select(select)

        if filters:
            for field, op, value in filters:
                if op == "eq":
                    query = query.eq(field, value)
                elif op == "neq":
                    query = query.neq(field, value)
                elif op == "gt":
                    query = query.gt(field, value)
                elif op == "gte":
                    query = query.gte(field, value)
                elif op == "lt":
                    query = query.lt(field, value)
                elif op == "lte":
                    query = query.lte(field, value)
                elif op == "in":
                    query = query.in_(field, value)

        response = query.execute()
        return response.data if response else []

    def insert(self, schema: str, table: str, data: list):
        """Insertar registros"""
        response = self.client.schema(schema).table(table).insert(data).execute()
        return response.data if response else []

    def upsert(
        self,
        schema: str,
        table: str,
        data: list,
        on_conflict: Optional[str] = None,
        ignore_duplicates: bool = True,
    ):
        """Upsert de registros con clave de conflicto opcional"""
        response = self.client.schema(schema).table(table).upsert(
            data,
            on_conflict=on_conflict,
            ignore_duplicates=ignore_duplicates,
        ).execute()
        return response.data if response else []

    def update(self, schema: str, table: str, data: dict, filters: dict):
        """Actualizar registros"""
        query = self.client.schema(schema).table(table).update(data)

        for field, value in filters.items():
            query = query.eq(field, value)

        response = query.execute()
        return response.data if response else []

    def delete(self, schema: str, table: str, filters: dict):
        """Eliminar registros"""
        query = self.client.schema(schema).table(table).delete()

        for field, value in filters.items():
            query = query.eq(field, value)

        response = query.execute()
        return response.data if response else []
