"""Enrich an unpublished private generation before its manifest is hashed."""

from pathlib import Path
from typing import Any, Callable, Mapping

import duckdb


def insert_report(
    database: Path,
    report: Mapping[str, Any],
    writer: Callable[[Any, Mapping[str, Any]], None],
) -> None:
    # Never create an empty database or edit a published snapshot in place.
    if (not database.is_file() or database.is_symlink()
            or (database.parent / "manifest.json").exists()):
        raise ValueError("Expected an unpublished snapshot")
    with duckdb.connect(str(database)) as connection:
        connection.begin()
        try:
            version = connection.execute(
                "SELECT value FROM metadata WHERE key = 'schema_version'"
            ).fetchone()
            if version != ("1",):
                raise ValueError("Unsupported snapshot schema")
            writer(connection, report)
            connection.commit()
        except Exception:
            connection.rollback()
            raise
