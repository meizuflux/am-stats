"""Enrich an unpublished private generation before its manifest is hashed."""

from pathlib import Path
from typing import Any, Callable, Iterable, Mapping

import duckdb


def validate_snapshot(connection: Any) -> None:
    """Refuse to enrich an unsupported snapshot schema on an open connection."""
    version = connection.execute(
        "SELECT value FROM metadata WHERE key = 'schema_version'"
    ).fetchone()
    if version != ("1",):
        raise ValueError("Unsupported snapshot schema")


def insert_report_on_connection(
    connection: Any,
    report: Mapping[str, Any],
    writer: Callable[[Any, Mapping[str, Any]], None],
) -> None:
    """Write one report on an already-open, caller-owned snapshot connection."""
    validate_snapshot(connection)
    writer(connection, report)


def insert_reports(
    connection: Any,
    items: Iterable[
        tuple[Mapping[str, Any], Callable[[Any, Mapping[str, Any]], None]]
    ],
) -> None:
    """Stage multiple reports in one caller-owned transaction on ``connection``."""
    connection.begin()
    try:
        for report, writer in items:
            insert_report_on_connection(connection, report, writer)
        connection.commit()
    except Exception:
        connection.rollback()
        raise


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
            validate_snapshot(connection)
            writer(connection, report)
            connection.commit()
        except Exception:
            connection.rollback()
            raise
