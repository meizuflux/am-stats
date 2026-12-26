"""Set-wise DuckDB bulk insert helper shared by staged report writers.

DuckDB's Python ``executemany`` binds values row by row and becomes the
dominant cost for large staged tables.  This helper renders bounded ``VALUES``
chunks as safe SQL literals and issues them inside the caller-owned
transaction.  No file IO or top-level ``duckdb`` import occurs here.
"""

from __future__ import annotations

import math
from itertools import batched
from typing import Any, Iterable

DEFAULT_CHUNK_SIZE = 500


def sql_literal(value: Any) -> str:
    """Render one bound value as a safe DuckDB SQL literal."""
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        if not math.isfinite(value):
            return "NULL"
        return repr(value)
    text = str(value)
    if "\x00" in text:
        return (
            "("
            + " || chr(0) || ".join(
                "'" + part.replace("'", "''") + "'" for part in text.split("\x00")
            )
            + ")"
        )
    return "'" + text.replace("'", "''") + "'"


def insert_rows(
    connection: Any,
    table: str,
    rows: Iterable[tuple[Any, ...]],
    *,
    chunk_size: int = DEFAULT_CHUNK_SIZE,
) -> int:
    """Insert ``rows`` into ``table`` set-wise; return the number of rows written.

    The caller owns the transaction.  Each chunk is one multi-row VALUES
    statement, preserving the table's declared column order.
    """
    if chunk_size <= 0:
        raise ValueError("chunk_size must be positive")
    total = 0
    for chunk in batched(rows, chunk_size):
        if not chunk:
            continue
        values = ",".join(
            "(" + ",".join(sql_literal(value) for value in row) + ")" for row in chunk
        )
        connection.execute(f"INSERT INTO {table} VALUES {values}")
        total += len(chunk)
    return total


__all__ = ["DEFAULT_CHUNK_SIZE", "insert_rows", "sql_literal"]
