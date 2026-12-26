"""Versioned private DuckDB snapshot built from normalized export inputs.

The database is an additive, optional sibling of ``dashboard.json``.  Listening
durations come from the same normalized Play Activity stream as the dashboard
handoff (local date/hour, final reconciled attribution, stable keys), while
Daily Tracks play/skip counts are normalized with the dashboard rules and
grouped in Polars batches before insertion.  Plays are never derived from
duration events.

The file is written to a unique owner-only temporary path, its connection is
closed and the bytes are fsynced before it is atomically renamed into place.
"""

from __future__ import annotations

import csv
import datetime as dt
import os
import uuid
from pathlib import Path
from typing import Any, Iterable

from amstats.ingestion import library
from amstats.storage import private_io
import duckdb
import polars as pl

SNAPSHOT_FILENAME = "listening.duckdb"
SCHEMA_VERSION = 1
# Additive capability within v1. Older snapshots lack genre attribution entirely,
# which differs from a new snapshot whose genre values are all unknown.
ACTIVITY_GENRE_VERSION = 1
POLARS_BATCH_SIZE = 20_000
EVENT_BATCH_SIZE = 20_000
INSERT_CHUNK_SIZE = 500

EVENT_COLUMNS = (
    "local_date",
    "local_hour",
    "artist_key",
    "artist_name",
    "song_key",
    "song_title",
    "duration_ms",
)

DAILY_COLUMNS = (
    "local_date",
    "artist_key",
    "artist_name",
    "song_key",
    "song_title",
    "plays",
    "skips",
    "source",
)


def _optional_display(value: Any) -> str | None:
    if value is None:
        return None
    text = library.clean_display(value)
    return text or None


def _normalized_key(value: str | None) -> str | None:
    if value is None:
        return None
    key = library.normalize_text(value)
    return key or None


def _sql_literal(value: Any) -> str:
    """Render one bound value as a safe DuckDB SQL literal."""
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, int):
        return str(value)
    escaped = str(value).replace("'", "''")
    if "\x00" in escaped:
        parts = escaped.split("\x00")
        return "(" + " || chr(0) || ".join(f"'{part}'" for part in parts) + ")"
    return "'" + escaped + "'"


def _insert_rows(
    connection: Any,
    table: str,
    rows: list[tuple[Any, ...]],
    *,
    chunk_size: int | None = None,
) -> None:
    """Insert bounded row chunks set-wise in one atomic transaction.

    DuckDB's Python ``executemany`` binds every value row by row; large
    event/daily batches made that the dominant import cost.  Rendering bounded
    ``VALUES`` chunks keeps statement size and memory constant while avoiding
    per-row transactions and parameter binding overhead.
    """
    if not rows:
        return
    if chunk_size is None:
        chunk_size = INSERT_CHUNK_SIZE
    connection.execute("BEGIN")
    try:
        for start in range(0, len(rows), chunk_size):
            chunk = rows[start : start + chunk_size]
            values = ",".join(
                "(" + ",".join(_sql_literal(value) for value in row) + ")"
                for row in chunk
            )
            connection.execute(f"INSERT INTO {table} VALUES {values}")
        connection.execute("COMMIT")
    except BaseException:
        try:
            connection.execute("ROLLBACK")
        except Exception:
            pass
        raise


def load_daily_tracks_records(
    csv_path: str | os.PathLike[str] | None,
    *,
    batch_size: int = POLARS_BATCH_SIZE,
) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    """Normalize Daily Tracks rows and group them with Polars by stable keys.

    Returns ``(records, stats, coverage)``.  Parsing, filtering, date
    normalization, counter validation, and the conservative ambiguous-key
    exclusion match ``dashboard.load_daily_tracks_day_counts``.  Polars batches
    only normalized rows; no whole-file raw copy is materialized.
    """
    from amstats.reports import dashboard as dashboard_report

    stats: dict[str, Any] = {
        "available": False,
        "rowsScanned": 0,
        "includedRows": 0,
        "matchedKeys": 0,
        "ambiguousKeys": 0,
        "invalidRows": 0,
    }
    coverage: dict[str, Any] = {
        "available": False,
        "startDate": None,
        "through": None,
        "unavailableReason": None,
    }

    def unavailable(reason: str, *, status: str = "unavailable") -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
        stats["available"] = False
        stats["unavailableReason"] = reason
        coverage["available"] = False
        coverage["unavailableReason"] = reason
        if status == "missing":
            return [], stats, coverage
        return [], {**stats, "available": False}, coverage

    if not csv_path:
        return unavailable("missing_file")
    path = Path(csv_path)
    if not path.is_file():
        return unavailable("missing_file")
    try:
        handle = path.open("r", encoding="utf-8-sig", newline="")
    except OSError:
        return unavailable("unreadable")

    batch: list[dict[str, Any]] = []
    partials: list[Any] = []
    schema = {
        "day": pl.String,
        "title_key": pl.String,
        "artist_key": pl.String,
        "track_id": pl.String,
        "title": pl.String,
        "artist": pl.String,
        "plays": pl.Int64,
        "skips": pl.Int64,
    }
    first_day: str | None = None
    through: str | None = None
    max_batch = max(1, int(batch_size))

    def flush_batch() -> None:
        nonlocal batch
        if not batch:
            return
        frame = pl.DataFrame(batch, schema=schema)
        partials.append(
            frame.group_by(["day", "title_key", "artist_key", "track_id"]).agg(
                pl.col("plays").sum(),
                pl.col("skips").sum(),
                pl.col("title").max(),
                pl.col("artist").max(),
            )
        )
        batch = []

    try:
        with handle:
            reader = csv.DictReader(handle)
            fieldnames = reader.fieldnames or []
            if not fieldnames:
                return unavailable("empty_file")
            if "Track Description" not in fieldnames or "Date Played" not in fieldnames:
                return unavailable("missing_columns")
            stats["available"] = True
            for raw in reader:
                stats["rowsScanned"] += 1
                if library.clean_display(raw.get("Media type")).upper() != "AUDIO":
                    continue
                description = library.clean_display(raw.get("Track Description"))
                if description in dashboard_report._EXPLICIT_APPLE_RADIO_STATIONS:
                    continue
                day = dashboard_report.parse_daily_date(raw.get("Date Played"))
                plays = dashboard_report.parse_nonnegative_daily_counter(raw.get("Play Count"))
                skips = dashboard_report.parse_nonnegative_daily_counter(raw.get("Skip Count"))
                if day is None or plays is None or skips is None:
                    stats["invalidRows"] += 1
                    continue
                parsed = dashboard_report.split_artist_title(description)
                track_id = library.clean_display(raw.get("Track Identifier"))
                if parsed is None or not track_id:
                    stats["invalidRows"] += 1
                    continue
                artist, title = parsed
                title_key = library.normalize_text(title)
                artist_key = library.normalize_text(artist)
                if not title_key or not artist_key:
                    stats["invalidRows"] += 1
                    continue
                batch.append(
                    {
                        "day": day,
                        "title_key": title_key,
                        "artist_key": artist_key,
                        "track_id": track_id,
                        "title": title,
                        "artist": artist,
                        "plays": int(plays),
                        "skips": int(skips),
                    }
                )
                stats["includedRows"] += 1
                if first_day is None or day < first_day:
                    first_day = day
                if through is None or day > through:
                    through = day
                if len(batch) >= max_batch:
                    flush_batch()
    except (UnicodeError, OSError, csv.Error):
        return unavailable("unreadable")

    flush_batch()
    if not partials:
        stats["matchedKeys"] = 0
        stats["ambiguousKeys"] = 0
        records: list[dict[str, Any]] = []
    else:
        combined = pl.concat(partials, how="vertical")
        grouped = combined.group_by(["day", "title_key", "artist_key"]).agg(
            pl.col("track_id").n_unique().alias("track_count"),
            pl.col("plays").sum().alias("plays"),
            pl.col("skips").sum().alias("skips"),
            pl.col("title").max().alias("title"),
            pl.col("artist").max().alias("artist"),
        )
        total_keys = grouped.height
        matched = (
            grouped.filter(pl.col("track_count") == 1)
            .drop("track_count")
            .sort(["day", "title_key", "artist_key"])
        )
        stats["matchedKeys"] = int(matched.height)
        stats["ambiguousKeys"] = int(total_keys - matched.height)
        records = [
            {
                "local_date": row["day"],
                "artist_key": row["artist_key"],
                "artist_name": row["artist"],
                "song_key": row["title_key"],
                "song_title": row["title"],
                "plays": int(row["plays"]),
                "skips": int(row["skips"]),
                "source": "daily_tracks_exact",
            }
            for row in matched.to_dicts()
        ]
    if through is not None:
        stats["through"] = through
    coverage["available"] = True
    coverage["startDate"] = first_day
    coverage["through"] = through
    return records, stats, coverage


def counts_by_key(records: Iterable[dict[str, Any]]) -> dict[tuple[str, str, str], dict[str, int]]:
    """Shape Polars-grouped records into the legacy days payload count map."""
    return {
        (record["local_date"], record["song_key"], record["artist_key"]): {
            "plays": int(record["plays"]),
            "skips": int(record["skips"]),
        }
        for record in records
    }


class SnapshotDatabase:
    """Build one private DuckDB snapshot; close before atomic publication."""

    def __init__(self, destination: str | os.PathLike[str]) -> None:
        self.destination = Path(destination)
        private_io.ensure_private_parent(self.destination)
        self.temp_path = self.destination.parent / (
            f".{self.destination.name}.{uuid.uuid4().hex}.tmp"
        )
        self._connection = duckdb.connect(str(self.temp_path))
        try:
            os.chmod(self.temp_path, private_io.PRIVATE_FILE_MODE)
        except OSError:
            pass
        self._connection.execute(
            "CREATE TABLE metadata (key VARCHAR PRIMARY KEY, value VARCHAR NOT NULL)"
        )
        self._connection.execute(
            "CREATE TABLE activity_duration ("
            "local_date VARCHAR NOT NULL, "
            "local_hour TINYINT NOT NULL, "
            "artist_key VARCHAR, "
            "artist_name VARCHAR, "
            "song_key VARCHAR, "
            "song_title VARCHAR, "
            "duration_ms BIGINT NOT NULL, genre VARCHAR)"
        )
        self._connection.execute(
            "CREATE TABLE daily_song_plays ("
            "local_date VARCHAR NOT NULL, "
            "artist_key VARCHAR NOT NULL, "
            "artist_name VARCHAR NOT NULL, "
            "song_key VARCHAR NOT NULL, "
            "song_title VARCHAR NOT NULL, "
            "plays BIGINT NOT NULL, "
            "skips BIGINT NOT NULL, "
            "source VARCHAR NOT NULL)"
        )
        self._event_batch: list[tuple[Any, ...]] = []
        self._daily_records: list[tuple[Any, ...]] = []
        self._daily_stats: dict[str, Any] | None = None
        self._daily_coverage: dict[str, Any] | None = None
        self._activity_start: str | None = None
        self._activity_end: str | None = None
        self._activity_total_ms = 0
        self._activity_events = 0
        self._closed = False
        self._published = False

    def add_event(self, event: dict[str, Any]) -> None:
        """Buffer one normalized Play Activity event with final attribution."""
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        date_iso = event.get("date")
        if not isinstance(date_iso, str) or len(date_iso) != 10:
            raise ValueError("Normalized event is missing a local ISO date")
        try:
            parsed_day = dt.date.fromisoformat(date_iso)
        except ValueError as exc:
            raise ValueError("Normalized event has an invalid local date") from exc
        date_iso = parsed_day.isoformat()
        hour = event.get("local_hour")
        if isinstance(hour, bool) or not isinstance(hour, int) or not 0 <= hour <= 23:
            raise ValueError("Normalized event is missing a local hour")
        duration_ms = event.get("duration_ms")
        if isinstance(duration_ms, bool) or not isinstance(duration_ms, int) or duration_ms <= 0:
            raise ValueError("Normalized event must have positive integer duration")
        artist_name = _optional_display(event.get("artist"))
        song_title = _optional_display(event.get("title"))
        self._event_batch.append(
            (
                date_iso,
                hour,
                _normalized_key(artist_name),
                artist_name,
                _normalized_key(song_title),
                song_title,
                duration_ms,
                _optional_display(event.get("genre")),
            )
        )
        self._activity_events += 1
        self._activity_total_ms += duration_ms
        if self._activity_start is None or date_iso < self._activity_start:
            self._activity_start = date_iso
        if self._activity_end is None or date_iso > self._activity_end:
            self._activity_end = date_iso
        if len(self._event_batch) >= EVENT_BATCH_SIZE:
            self._flush_events()

    def add_daily_tracks(
        self,
        records: Iterable[dict[str, Any]],
        stats: dict[str, Any] | None = None,
        coverage: dict[str, Any] | None = None,
    ) -> None:
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        if self._daily_records or self._daily_stats is not None:
            raise RuntimeError("Daily Tracks records were already added")
        self._daily_records = [
            (
                record["local_date"],
                record["artist_key"],
                record["artist_name"],
                record["song_key"],
                record["song_title"],
                int(record["plays"]),
                int(record["skips"]),
                record.get("source", "daily_tracks_exact"),
            )
            for record in records
        ]
        self._daily_stats = dict(stats or {})
        self._daily_coverage = dict(coverage or {})

    def _flush_events(self) -> None:
        if not self._event_batch:
            return
        assert self._connection is not None
        _insert_rows(self._connection, "activity_duration", self._event_batch)
        self._event_batch.clear()

    def _flush_daily(self) -> None:
        if not self._daily_records:
            return
        assert self._connection is not None
        _insert_rows(self._connection, "daily_song_plays", self._daily_records)
        self._daily_records.clear()

    def close(self) -> None:
        """Finish writes and close the DuckDB connection before publication."""
        if self._closed:
            return
        try:
            self._flush_events()
            self._flush_daily()
            assert self._connection is not None
            stats = self._daily_stats or {}
            coverage = self._daily_coverage or {}
            available = bool(stats.get("available")) and bool(coverage.get("available", False))
            start_date = coverage.get("startDate")
            through = coverage.get("through") or stats.get("through")
            metadata = {
                "schema_version": str(SCHEMA_VERSION),
                "activity_genre_version": str(ACTIVITY_GENRE_VERSION),
                "activity_start_date": self._activity_start or "",
                "activity_end_date": self._activity_end or "",
                "activity_event_count": str(self._activity_events),
                "activity_total_ms": str(self._activity_total_ms),
                "daily_tracks_available": "1" if available else "0",
                "daily_tracks_start_date": str(start_date) if available and start_date else "",
                "daily_tracks_through_date": str(through) if available and through else "",
            }
            if not available:
                reason = stats.get("unavailableReason") or coverage.get("unavailableReason")
                if reason:
                    metadata["daily_tracks_unavailable_reason"] = str(reason)
            _insert_rows(
                self._connection, "metadata", list(metadata.items())
            )
            self._connection.execute("CHECKPOINT")
            self._connection.close()
            self._connection = None
            self._closed = True
        except BaseException:
            self.abort()
            raise
        try:
            os.chmod(self.temp_path, private_io.PRIVATE_FILE_MODE)
        except OSError:
            pass
        descriptor = os.open(self.temp_path, os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)

    def publish(self) -> Path:
        """Atomically rename the closed, fsynced snapshot into place."""
        if not self._closed or self._published:
            raise RuntimeError("Snapshot database must be closed before publication")
        try:
            os.replace(self.temp_path, self.destination)
            try:
                os.chmod(self.destination, private_io.PRIVATE_FILE_MODE)
            except OSError:
                pass
            descriptor = os.open(str(self.destination.parent), os.O_RDONLY)
            try:
                os.fsync(descriptor)
            finally:
                os.close(descriptor)
        except BaseException:
            self.abort()
            raise
        self._published = True
        return self.destination

    def abort(self) -> None:
        """Close/remove an unpublished temporary database."""
        connection = self._connection
        self._connection = None
        if connection is not None:
            try:
                connection.close()
            except Exception:
                pass
        self._closed = True
        if not self._published:
            for path in (
                self.temp_path,
                Path(str(self.temp_path) + ".wal"),
                self.temp_path.with_suffix(self.temp_path.suffix + ".wal"),
            ):
                try:
                    path.unlink()
                except OSError:
                    pass
