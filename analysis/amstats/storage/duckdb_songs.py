"""Typed DuckDB tables for the private Songs archive (``songs.json`` v1).

``write_songs(connection, report)`` accepts an open DuckDB connection and the
decoded mapping produced by ``amstats.metrics.song_explorer.build_songs``.  It
replaces only the three ``songs_``-prefixed tables below; the caller owns the
connection and transaction, and this module performs no file IO and does not
import ``duckdb``.

Tables:

* ``songs_metadata``: one row with the report schema version and nullable
  ``through`` date (NULL when Songs history is unavailable).
* ``songs_catalog``: canonical Track Identifier IDs in report order with the
  exact display title and nullable artist.  NULL artist means the description
  could not be split into artist/title; it is distinct from an empty string.
* ``songs_monthly``: sparse per-song month counters in report order.  A month
  without a row is absent coverage, distinct from a reported zero counter.
  Per-song totals and normalized search keys are omitted because they are
  reconstructible from these rows.  Join ``songs_catalog.id =
  songs_monthly.song_id``.  Existing ``activity_duration`` and
  ``daily_song_plays`` rows carry no Track Identifier, so no exact join to
  them exists.
"""

from __future__ import annotations

from datetime import date
from typing import Any, Mapping

from amstats.storage.duckdb_bulk import insert_rows

_METADATA_DDL = """
    CREATE OR REPLACE TABLE songs_metadata (
        id INTEGER NOT NULL PRIMARY KEY,
        schema_version INTEGER NOT NULL,
        through DATE
    )"""

_CATALOG_DDL = """
    CREATE OR REPLACE TABLE songs_catalog (
        id VARCHAR NOT NULL PRIMARY KEY,
        position INTEGER NOT NULL,
        title VARCHAR NOT NULL,
        artist VARCHAR
    )"""

_MONTHLY_DDL = """
    CREATE OR REPLACE TABLE songs_monthly (
        song_id VARCHAR NOT NULL,
        position INTEGER NOT NULL,
        month VARCHAR NOT NULL,
        plays BIGINT NOT NULL,
        skips BIGINT NOT NULL,
        milliseconds BIGINT NOT NULL,
        PRIMARY KEY (song_id, month)
    )"""

_DDL = (_METADATA_DDL, _CATALOG_DDL, _MONTHLY_DDL)

_METADATA_INSERT = "INSERT INTO songs_metadata VALUES (?, ?, ?)"
_CATALOG_INSERT = "INSERT INTO songs_catalog VALUES (?, ?, ?, ?)"
_MONTHLY_INSERT = "INSERT INTO songs_monthly VALUES (?, ?, ?, ?, ?, ?)"


def _date_or_none(value: Any) -> date | None:
    return None if value is None else date.fromisoformat(value)


def _extract(
    report: Mapping[str, Any],
) -> tuple[list[tuple[Any, ...]], list[tuple[Any, ...]], list[tuple[Any, ...]]]:
    metadata = [(
        1,
        int(report["schemaVersion"]),
        _date_or_none(report.get("through")),
    )]
    catalog: list[tuple[Any, ...]] = []
    monthly: list[tuple[Any, ...]] = []
    for song_position, song in enumerate(report["songs"]):
        song_id = str(song["id"])
        artist = song.get("artist")
        catalog.append((
            song_id,
            song_position,
            str(song["title"]),
            None if artist is None else str(artist),
        ))
        for month_position, month in enumerate(song.get("months") or ()):
            monthly.append((
                song_id,
                month_position,
                str(month["month"]),
                int(month["plays"]),
                int(month["skips"]),
                int(month["milliseconds"]),
            ))
    return metadata, catalog, monthly


def write_songs(connection: Any, report: Mapping[str, Any]) -> None:
    """Replace the Songs tables on ``connection`` from a ``songs.json`` mapping."""
    metadata, catalog, monthly = _extract(report)
    for statement in _DDL:
        connection.execute(statement)
    for table, rows in (
        ("songs_metadata", metadata),
        ("songs_catalog", catalog),
        ("songs_monthly", monthly),
    ):
        if rows:
            insert_rows(connection, table, rows)
