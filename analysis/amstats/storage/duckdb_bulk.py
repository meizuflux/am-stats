"""Columnar DuckDB bulk insert helper shared by snapshot and staged writers.

DuckDB's Python ``executemany`` binds values row by row and becomes the
dominant cost for large staged tables.  Small metadata tables keep the
lightweight literal ``VALUES`` path; batches of ``ARROW_THRESHOLD`` or more
rows are materialized as a Polars frame and handed to DuckDB as an Arrow C
stream (via ``from_arrow`` + ``insert_into``).  That path is zero-copy from
Polars into DuckDB and does not require the optional ``pyarrow`` package.
"""

from __future__ import annotations

import math
from itertools import islice
from typing import Any, Iterable, Sequence

DEFAULT_CHUNK_SIZE = 500
# Tiny metadata tables (often one row) are faster with one literal statement;
# anything at or above this row count goes through the columnar Arrow path.
ARROW_THRESHOLD = 64
# Bound streaming/generator memory while keeping each Arrow batch large
# enough to amortize planning overhead.
ARROW_BATCH_SIZE = 20_000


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


def insert_polars(
    connection: Any,
    table: str,
    frame: pl.DataFrame,
) -> int:
    """Append a Polars frame to ``table`` through DuckDB's Arrow C stream.

    ``frame.__arrow_c_stream__()`` exposes the DataFrame without a pyarrow
    dependency, and ``connection.from_arrow(...)`` consumes it without
    copying rows through SQL text or Python tuples.  Non-finite float values
    keep the ``sql_literal`` behavior of becoming SQL NULL.
    """
    import polars as pl

    if not isinstance(frame, pl.DataFrame):
        raise TypeError("insert_polars expects a Polars DataFrame")
    float_columns = [
        name
        for name, dtype in frame.schema.items()
        if dtype in (pl.Float32, pl.Float64)
    ]
    if float_columns:
        frame = frame.with_columns(
            [
                pl.when(pl.col(name).is_finite())
                .then(pl.col(name))
                .otherwise(None)
                .alias(name)
                for name in float_columns
            ]
        )
    stream = frame.__arrow_c_stream__()
    connection.from_arrow(stream).insert_into(table)
    return frame.height


def _insert_values(
    connection: Any,
    table: str,
    chunk: list[tuple[Any, ...]],
) -> None:
    values = ",".join(
        "(" + ",".join(sql_literal(value) for value in row) + ")" for row in chunk
    )
    connection.execute(f"INSERT INTO {table} VALUES {values}")


def _insert_arrow_rows(
    connection: Any,
    table: str,
    chunk: list[tuple[Any, ...]],
) -> int:
    import polars as pl

    try:
        columns = {
            f"column_{index}": list(values)
            for index, values in enumerate(zip(*chunk))
        }
        frame = pl.DataFrame(columns)
    except Exception:
        frame = pl.DataFrame(chunk, orient="row", infer_schema_length=None)
    return insert_polars(connection, table, frame)


def insert_rows(
    connection: Any,
    table: str,
    rows: Iterable[tuple[Any, ...]],
    *,
    chunk_size: int = DEFAULT_CHUNK_SIZE,
    batch_size: int = ARROW_BATCH_SIZE,
    threshold: int = ARROW_THRESHOLD,
) -> int:
    """Insert ``rows`` into ``table``; return the number of rows written.

    The caller owns any transaction.  Tiny batches (below ``threshold``) use
    bounded multi-row ``VALUES`` chunks to keep metadata inserts minimal.
    Larger batches are converted to Polars frames in bounded ``batch_size``
    pieces and inserted through the Arrow C stream, preserving positional
    column order and non-finite float -> NULL semantics.
    """
    if chunk_size <= 0:
        raise ValueError("chunk_size must be positive")
    if batch_size <= 0:
        raise ValueError("batch_size must be positive")
    if threshold < 0:
        raise ValueError("threshold must be non-negative")
    iterator = iter(rows)
    first = list(islice(iterator, max(1, batch_size, threshold)))
    if not first:
        return 0
    total = 0
    if len(first) < threshold:
        for offset in range(0, len(first), chunk_size):
            chunk = first[offset:offset + chunk_size]
            _insert_values(connection, table, chunk)
            total += len(chunk)
        return total
    total += _insert_arrow_rows(connection, table, first)
    while True:
        chunk = list(islice(iterator, max(1, batch_size)))
        if not chunk:
            break
        total += _insert_arrow_rows(connection, table, chunk)
    return total


def insert_columns(
    connection: Any,
    table: str,
    columns: Sequence[str],
    rows: Iterable[tuple[Any, ...]],
) -> int:
    """``insert_rows`` for a subset of columns; the others are NULL, not their default."""
    names = [col[0] for col in connection.execute(f"SELECT * FROM {table} LIMIT 0").description]
    unknown = set(columns) - set(names)
    if unknown:
        raise ValueError(f"Unknown {table} columns: {sorted(unknown)}")
    slots = [columns.index(name) if name in columns else None for name in names]
    return insert_rows(
        connection,
        table,
        (tuple(None if slot is None else row[slot] for slot in slots) for row in rows),
    )


__all__ = [
    "ARROW_BATCH_SIZE",
    "ARROW_THRESHOLD",
    "DEFAULT_CHUNK_SIZE",
    "insert_columns",
    "insert_polars",
    "insert_rows",
    "sql_literal",
]
