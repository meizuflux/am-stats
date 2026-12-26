"""Typed DuckDB tables for historical Replay summaries and rankings.

``write_replay(connection, report)`` accepts an open DuckDB connection and the
decoded mapping produced by ``amstats.reports.replay``.  It replaces only the
seven ``replay_``-prefixed tables below.  The caller owns the connection and
transaction; this module performs no file IO and does not import ``duckdb``.
"""

from __future__ import annotations

from datetime import date
from typing import Any, Mapping

from amstats.storage.duckdb_bulk import insert_rows

PERIODS_TABLE = "replay_periods"
ARTISTS_TABLE = "replay_artist_rankings"
SONGS_TABLE = "replay_song_rankings"
ALBUMS_TABLE = "replay_album_rankings"
GENRES_TABLE = "replay_genre_rankings"
METADATA_TABLE = "replay_metadata"
DAILY_TABLE = "replay_daily"

_METADATA_DDL = """
    CREATE OR REPLACE TABLE replay_metadata (
        schema_version INTEGER NOT NULL,
        through DATE
    )"""

_DAILY_DDL = """
    CREATE OR REPLACE TABLE replay_daily (
        period_key VARCHAR NOT NULL,
        position INTEGER NOT NULL,
        date DATE NOT NULL,
        milliseconds BIGINT NOT NULL,
        plays BIGINT NOT NULL,
        PRIMARY KEY (period_key, position)
    )"""

_PERIOD_DDL = """
    CREATE OR REPLACE TABLE replay_periods (
        period_key VARCHAR NOT NULL PRIMARY KEY,
        first_day DATE NOT NULL,
        last_day DATE NOT NULL,
        partial BOOLEAN NOT NULL,
        milliseconds BIGINT NOT NULL,
        plays BIGINT NOT NULL,
        skips BIGINT NOT NULL,
        active_days INTEGER NOT NULL,
        artist_count INTEGER NOT NULL,
        song_count INTEGER NOT NULL,
        streak_days INTEGER NOT NULL,
        streak_start DATE,
        streak_end DATE,
        genre_milliseconds BIGINT NOT NULL
    )"""


def _ranking_ddl(table: str, *, album: bool = False) -> str:
    plays = "BIGINT" if album else "BIGINT NOT NULL"
    extra = (
        ",\n        album_context_milliseconds BIGINT"
        ",\n        unknown_context_milliseconds BIGINT"
        if album
        else ""
    )
    return f"""
    CREATE OR REPLACE TABLE {table} (
        period_key VARCHAR NOT NULL,
        position INTEGER NOT NULL,
        item_id VARCHAR,
        name VARCHAR NOT NULL,
        milliseconds BIGINT NOT NULL,
        plays {plays}{extra},
        PRIMARY KEY (period_key, position)
    )"""


_DDL = (
    _METADATA_DDL,
    _PERIOD_DDL,
    _DAILY_DDL,
    _ranking_ddl(ARTISTS_TABLE),
    _ranking_ddl(SONGS_TABLE),
    _ranking_ddl(ALBUMS_TABLE, album=True),
    _ranking_ddl(GENRES_TABLE),
)

_METADATA_INSERT = "INSERT INTO replay_metadata VALUES (?, ?)"
_PERIOD_INSERT = "INSERT INTO replay_periods VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
_DAILY_INSERT = "INSERT INTO replay_daily VALUES (?, ?, ?, ?, ?)"
_ARTIST_INSERT = "INSERT INTO replay_artist_rankings VALUES (?, ?, ?, ?, ?, ?)"
_SONG_INSERT = "INSERT INTO replay_song_rankings VALUES (?, ?, ?, ?, ?, ?)"
_ALBUM_INSERT = "INSERT INTO replay_album_rankings VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
_GENRE_INSERT = "INSERT INTO replay_genre_rankings VALUES (?, ?, ?, ?, ?, ?)"


def _date_or_none(value: Any) -> date | None:
    return None if value is None else date.fromisoformat(value)


def _int_or_none(value: Any) -> int | None:
    return None if value is None else int(value)


def _item_id(item: Mapping[str, Any]) -> str | None:
    value = item.get("id")
    return None if value is None or value == "" else str(value)


def _extract(
    report: Mapping[str, Any],
) -> list[list[tuple[Any, ...]]]:
    metadata = [(
        int(report["schemaVersion"]),
        _date_or_none(report.get("through")),
    )]
    periods: list[tuple[Any, ...]] = []
    daily: list[tuple[Any, ...]] = []
    artists: list[tuple[Any, ...]] = []
    songs: list[tuple[Any, ...]] = []
    albums: list[tuple[Any, ...]] = []
    genres: list[tuple[Any, ...]] = []
    for period in report["periods"]:
        key = period["key"]
        periods.append((
            key,
            _date_or_none(period["firstDay"]),
            _date_or_none(period["lastDay"]),
            bool(period["partial"]),
            int(period["milliseconds"]),
            int(period["plays"]),
            int(period["skips"]),
            int(period["activeDays"]),
            int(period["artistCount"]),
            int(period["songCount"]),
            int(period["streakDays"]),
            _date_or_none(period.get("streakStart")),
            _date_or_none(period.get("streakEnd")),
            int(period["genreMilliseconds"]),
        ))
        for position, day in enumerate(period["daily"], 1):
            daily.append((
                key,
                position,
                _date_or_none(day["date"]),
                int(day["milliseconds"]),
                int(day["plays"]),
            ))
        for field, target in (
            ("artists", artists),
            ("songs", songs),
            ("genres", genres),
        ):
            for position, item in enumerate(period[field], 1):
                target.append((
                    key,
                    position,
                    _item_id(item),
                    item["name"],
                    int(item["milliseconds"]),
                    int(item["plays"]),
                ))
        for position, item in enumerate(period["albums"], 1):
            albums.append((
                key,
                position,
                _item_id(item),
                item["name"],
                int(item["milliseconds"]),
                _int_or_none(item["plays"]),
                _int_or_none(item["albumContextMilliseconds"]),
                _int_or_none(item["unknownContextMilliseconds"]),
            ))
    return [metadata, periods, daily, artists, songs, albums, genres]


def write_replay(connection: Any, report: Mapping[str, Any]) -> None:
    """Replace the Replay tables on ``connection`` from a replay report mapping."""
    metadata, periods, daily, artists, songs, albums, genres = _extract(report)
    for statement in _DDL:
        connection.execute(statement)
    for table, rows in (
        (METADATA_TABLE, metadata),
        (PERIODS_TABLE, periods),
        (DAILY_TABLE, daily),
        (ARTISTS_TABLE, artists),
        (SONGS_TABLE, songs),
        (ALBUMS_TABLE, albums),
        (GENRES_TABLE, genres),
    ):
        if rows:
            insert_rows(connection, table, rows)
