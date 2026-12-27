"""Versioned private DuckDB snapshot built from normalized export inputs.

The database is an additive, optional sibling of ``dashboard.json``.  Listening
durations come from the same normalized Play Activity stream as the dashboard
handoff (local date/hour, final reconciled attribution, stable keys), while
Daily Tracks play/skip counts are normalized with the dashboard rules,
vectorized and grouped with Polars expressions before insertion.  Plays are
never derived from duration events.

The file is written to a unique owner-only temporary path, its connection is
closed and the bytes are fsynced before it is atomically renamed into place.
With ``defer_close=True`` the caller may stage other report tables on the
same open connection before a single final checkpoint/fsync/rename.

Home rollups
------------
Snapshots advertise the additive metadata capability
``home_rollup_version = "1"`` and precompute small tables from the exact same
base tables before checkpoint/close.  Existing base tables and their rows are
unchanged.  Coverage dates are the metadata coverage spans
(``activity_start_date``/``activity_end_date`` and, when
``daily_tracks_available = "1"``, ``daily_tracks_start_date``/
``daily_tracks_through_date``); invalid or empty bounds mean no coverage for
that source.

* ``home_daily(local_date VARCHAR PRIMARY KEY, duration_ms BIGINT,
  plays BIGINT)`` — one row for every calendar day in the union of both
  coverage spans.  ``duration_ms`` is ``SUM(activity_duration.duration_ms)``,
  or 0 for a covered day with no events, or NULL when activity does not cover
  the day.  ``plays`` is ``SUM(daily_song_plays.plays)``, or 0 for a covered
  day with no rows, or NULL when Daily Tracks does not cover the day.
* ``home_hourly(local_date VARCHAR, local_hour TINYINT, duration_ms BIGINT,
  PRIMARY KEY (local_date, local_hour))`` — grouped activity duration per
  date/hour.  Missing date/hour cells are zero when inside activity coverage.
* ``home_summary(period_key VARCHAR PRIMARY KEY, duration_ms BIGINT,
  plays BIGINT, distinct_artists BIGINT, distinct_songs BIGINT)`` — one row
  for ``"all"`` and every ``"YYYY"``/``"YYYY-MM"`` that intersects activity or
  Daily Tracks coverage, including covered-zero periods with no rows.
  Activity metrics use Home's live SQL: ``SUM(duration_ms)``,
  ``COUNT(DISTINCT artist_key)`` (NULL artist keys excluded), and
  ``COUNT(DISTINCT COALESCE(artist_key, '') || chr(31) || song_key)`` for
  non-NULL song keys.  ``plays`` is ``SUM(daily_song_plays.plays)``.  A
  metric covered with no rows is 0; a source without coverage is NULL.
* ``home_top_songs(period_key VARCHAR, rank INTEGER, artist_key VARCHAR,
  artist_name VARCHAR, song_key VARCHAR NOT NULL, song_title VARCHAR,
  plays BIGINT, skips BIGINT, duration_ms BIGINT, PRIMARY KEY (period_key,
  rank))`` — up to 100 ranked songs per ``"all"``, ``"YYYY"``, or
  ``"YYYY-MM"`` period present in activity or Daily Tracks rows.  Song
  identity is ``(COALESCE(artist_key, ''), song_key)``; activity rows require
  ``song_key IS NOT NULL``.  Both source populations are unioned for a
  covered period: when both sources cover the period missing counterpart
  metrics are 0; when one source has no coverage its metrics are NULL.  A
  non-NULL Daily Tracks ``MAX(artist_name)``/``MAX(song_title)`` overrides
  activity's, otherwise activity's is used.  Ordering followed by
  ``ListeningDatabase.orderedSongRanks`` is ``plays DESC NULLS LAST,
  duration_ms DESC NULLS LAST, COALESCE(song_title, song_key, '') ASC,
  COALESCE(artist_name, '') ASC``, with deterministic
  ``(artist_group, song_key)`` tie-breakers after Swift's keys.  ``rank`` is
  1-based.
* ``home_top_artists(period_key VARCHAR, rank INTEGER, artist_key VARCHAR NOT
  NULL, artist_name VARCHAR, duration_ms BIGINT, plays BIGINT, skips BIGINT,
  PRIMARY KEY (period_key, rank))`` — up to 100 ranked artists per period
  from activity and Daily Tracks rows with ``artist_key IS NOT NULL``,
  following the same coverage zero/NULL and name precedence rules.  Ordering
  followed by ``ListeningDatabase.orderedArtistRanks`` is ``duration_ms DESC
  NULLS LAST, plays DESC NULLS LAST, COALESCE(artist_name, artist_key, '')
  ASC``, then ``artist_key ASC``.  ``rank`` is 1-based.

Period coverage matches Swift's inclusive range intersection: a ``YYYY-MM``
period intersects a span when its key is between the span's start/end month
keys, and a ``YYYY`` period intersects when its year is between the span's
start/end years.  Top-song/artist tables contain no rows for uncovered periods
or periods with no rows (equivalent to Home's empty list).
"""

from __future__ import annotations

import csv
import datetime as dt
import os
import uuid
from itertools import chain
from pathlib import Path
from typing import Any, Iterable, Mapping

from amstats.ingestion import library
from amstats.storage import duckdb_bulk, private_io
import duckdb
import polars as pl

SNAPSHOT_FILENAME = "listening.duckdb"
SCHEMA_VERSION = 1
# Additive capability within v1. Older snapshots lack genre attribution entirely,
# which differs from a new snapshot whose genre values are all unknown.
ACTIVITY_GENRE_VERSION = 1
HOME_ROLLUP_VERSION = 1
HOME_TOP_LIMIT = 100
POLARS_BATCH_SIZE = 20_000
EVENT_BATCH_SIZE = 20_000
INSERT_CHUNK_SIZE = 500
_DAILY_REQUIRED_COLUMNS = ("Track Description", "Date Played")
_DAILY_USED_COLUMNS = (
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Count",
    "Skip Count",
    "Track Description",
)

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


_sql_literal = duckdb_bulk.sql_literal


def _insert_rows(
    connection: Any,
    table: str,
    rows: Iterable[tuple[Any, ...]],
    *,
    chunk_size: int | None = None,
    transactional: bool = True,
) -> None:
    """Insert row batches in one atomic transaction.

    Delegates the tiny-batch literal fallback and the larger columnar Arrow
    insertion to ``duckdb_bulk.insert_rows`` while keeping snapshot writes
    atomic and peeking the first row so an empty stream emits no transaction
    statements. ``transactional=False`` joins the caller's open transaction.
    """
    if chunk_size is None:
        chunk_size = INSERT_CHUNK_SIZE
    iterator = iter(rows)
    try:
        first = next(iterator)
    except StopIteration:
        return
    if not transactional:
        duckdb_bulk.insert_rows(
            connection,
            table,
            chain((first,), iterator),
            chunk_size=chunk_size,
        )
        return
    started = False
    try:
        connection.execute("BEGIN")
        started = True
        duckdb_bulk.insert_rows(
            connection,
            table,
            chain((first,), iterator),
            chunk_size=chunk_size,
        )
        connection.execute("COMMIT")
    except BaseException:
        if started:
            try:
                connection.execute("ROLLBACK")
            except Exception:
                pass
        raise


class _DailyFallback(Exception):
    """Signal that the stdlib csv parser must handle this unusual file."""


def _daily_unavailable(
    reason: str,
) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    stats: dict[str, Any] = {
        "available": False,
        "rowsScanned": 0,
        "includedRows": 0,
        "matchedKeys": 0,
        "ambiguousKeys": 0,
        "invalidRows": 0,
        "unavailableReason": reason,
    }
    coverage: dict[str, Any] = {
        "available": False,
        "startDate": None,
        "through": None,
        "unavailableReason": reason,
    }
    return [], stats, coverage


def _clean_text_expr(value: pl.Expr) -> pl.Expr:
    """Vectorized equivalent of ``library.clean_display`` for one string column."""
    return (
        value.fill_null("")
        .str.replace_all(r"[\s\u001c-\u001f]+", " ")
        .str.strip_chars()
    )


def _day_text_expr(column: str) -> pl.Expr:
    text = _clean_text_expr(pl.col(column))
    parsed = (
        pl.when(text.str.contains(r"\A[0-9]{8}\z"))
        .then(text.str.strptime(pl.Date, "%Y%m%d", strict=False))
        .when(text.str.contains(r"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"))
        .then(text.str.strptime(pl.Date, "%Y-%m-%d", strict=False))
        .otherwise(None)
    )
    return parsed.dt.strftime("%Y-%m-%d")


def _counter_expr(column: str) -> pl.Expr:
    text = _clean_text_expr(pl.col(column))
    return (
        pl.when(text.str.contains(r"\A[0-9]+\z"))
        .then(text.cast(pl.Int64, strict=False))
        .otherwise(None)
    )


def _count_blank_lines(path: Path) -> int:
    """Count empty physical data lines skipped by ``csv.DictReader``.

    Polars emits an all-empty row for a blank physical line while stdlib csv
    ignores it.  Counting blank lines lets the vectorized path keep exact
    ``rowsScanned`` parity while filtering them out before validation.
    """
    blank = 0
    with path.open("rb") as handle:
        first = True
        for line in handle:
            if first:
                first = False
                continue
            if not line.strip(b"\r\n"):
                blank += 1
    return blank


def load_daily_tracks_records(
    csv_path: str | os.PathLike[str] | None,
    *,
    batch_size: int = POLARS_BATCH_SIZE,
    daily_tracks_df: Any | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    """Normalize Daily Tracks rows and group them with Polars by stable keys.

    Returns ``(records, stats, coverage)``.  Reading, whitespace cleanup,
    date/counter validation, splitting, grouping and ambiguity exclusion are
    vectorized with Polars expressions.  Malformed or unusual CSV shapes fall
    back to the stdlib ``csv.DictReader`` parser for exact failsafe parity.
    An already-loaded Polars ``daily_tracks_df`` skips re-reading the CSV.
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

    def unavailable(
        reason: str,
    ) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
        return _daily_unavailable(reason)

    if not csv_path and daily_tracks_df is None:
        return unavailable("missing_file")
    path = Path(csv_path) if csv_path else Path("")
    if daily_tracks_df is None and not path.is_file():
        return unavailable("missing_file")
    if daily_tracks_df is not None:
        frame_columns = [str(name) for name in getattr(daily_tracks_df, "columns", ())]
        if not frame_columns:
            return unavailable("empty_file")
        if any(name not in frame_columns for name in _DAILY_REQUIRED_COLUMNS):
            return unavailable("missing_columns")
        if len(set(frame_columns)) != len(frame_columns):
            if csv_path and path.is_file():
                return _load_daily_tracks_records_python(csv_path, batch_size=batch_size)
            return unavailable("missing_columns")
        fieldnames = frame_columns
    else:
        try:
            with path.open("r", encoding="utf-8-sig", newline="") as handle:
                fieldnames = next(csv.reader(handle), [])
        except (UnicodeError, OSError, csv.Error):
            return unavailable("unreadable")
        if not fieldnames:
            return unavailable("empty_file")
        if any(name not in fieldnames for name in _DAILY_REQUIRED_COLUMNS):
            return unavailable("missing_columns")
        # Duplicate headers are interpreted last-value-wins by csv.DictReader;
        # let the failsafe parser handle that rare shape exactly.
        if len(set(fieldnames)) != len(fieldnames):
            return _load_daily_tracks_records_python(csv_path, batch_size=batch_size)

    try:
        return _load_daily_tracks_records_polars(
            path,
            fieldnames,
            stats,
            coverage,
            dashboard_report,
            daily_tracks_df=daily_tracks_df,
        )
    except (
        _DailyFallback,
        pl.exceptions.PolarsError,
        UnicodeError,
        OSError,
        csv.Error,
        OverflowError,
        ValueError,
    ):
        if csv_path and path.is_file():
            return _load_daily_tracks_records_python(csv_path, batch_size=batch_size)
        return unavailable("unreadable")


def _load_daily_tracks_records_polars(
    path: Path,
    fieldnames: list[str],
    stats: dict[str, Any],
    coverage: dict[str, Any],
    dashboard_report: Any,
    *,
    daily_tracks_df: Any | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    present = [name for name in _DAILY_USED_COLUMNS if name in fieldnames]
    if daily_tracks_df is not None:
        frame = daily_tracks_df.select(present)
    else:
        frame = pl.read_csv(
            path,
            columns=present,
            schema_overrides={name: pl.String for name in present},
            encoding="utf8",
            empty_string_is_null=False,
            truncate_ragged_lines=True,
        )
    for missing in _DAILY_USED_COLUMNS:
        if missing not in frame.columns:
            frame = frame.with_columns(pl.lit("").alias(missing))

    field_limit = csv.field_size_limit()
    for column in present:
        longest = frame.select(pl.col(column).str.len_chars().max()).item()
        if longest is not None and longest > field_limit:
            raise _DailyFallback("field larger than csv limit")

    blank_lines = _count_blank_lines(path) if str(path) not in ("", ".") else 0
    stats["rowsScanned"] = frame.height - blank_lines

    media = _clean_text_expr(pl.col("Media type")).str.to_uppercase()
    description = _clean_text_expr(pl.col("Track Description"))
    radio = list(dashboard_report._EXPLICIT_APPLE_RADIO_STATIONS)
    allowed = frame.filter(
        (media == "AUDIO") & ~description.is_in(radio)
    )
    evaluated = allowed.with_columns(
        _day_text_expr("Date Played").alias("_day"),
        _counter_expr("Play Count").alias("_plays"),
        _counter_expr("Skip Count").alias("_skips"),
        description.alias("_description"),
        _clean_text_expr(pl.col("Track Identifier")).alias("_track_id"),
    ).with_columns(
        pl.col("_description")
        .str.count_matches(" - ", literal=True)
        .alias("_sep_count"),
        pl.col("_description").str.find(" - ", literal=True).alias("_sep_pos"),
    ).with_columns(
        _clean_text_expr(
            pl.col("_description").str.slice(0, pl.col("_sep_pos"))
        ).alias("_artist"),
        _clean_text_expr(
            pl.col("_description").str.slice(pl.col("_sep_pos") + 3)
        ).alias("_title"),
    )
    prevalid = evaluated.filter(
        pl.col("_day").is_not_null()
        & pl.col("_plays").is_not_null()
        & pl.col("_skips").is_not_null()
        & (pl.col("_sep_count") == 1)
        & (pl.col("_artist") != "")
        & (pl.col("_title") != "")
        & (pl.col("_track_id") != "")
    )
    def _unique_normalize(column: str) -> dict[str, str]:
        values = prevalid.get_column(column).unique().to_list()
        return {
            ("" if value is None else str(value)): library.normalize_text(value)
            for value in values
        }

    title_map = _unique_normalize("_title")
    artist_map = _unique_normalize("_artist")
    keyed = prevalid.with_columns(
        pl.col("_title")
        .replace_strict(title_map, default="", return_dtype=pl.String)
        .alias("_title_key"),
        pl.col("_artist")
        .replace_strict(artist_map, default="", return_dtype=pl.String)
        .alias("_artist_key"),
    )
    valid = keyed.filter((pl.col("_title_key") != "") & (pl.col("_artist_key") != ""))

    stats["available"] = True
    stats["includedRows"] = int(valid.height)
    stats["invalidRows"] = int(allowed.height - valid.height)

    first_day: str | None = None
    through: str | None = None
    if valid.height:
        first_day, through = valid.select(
            pl.col("_day").min().alias("first"),
            pl.col("_day").max().alias("last"),
        ).row(0)
    if valid.height:
        grouped = valid.group_by(["_day", "_title_key", "_artist_key"]).agg(
            pl.col("_track_id").n_unique().alias("track_count"),
            pl.col("_plays").sum().alias("plays"),
            pl.col("_skips").sum().alias("skips"),
            pl.col("_title").max().alias("title"),
            pl.col("_artist").max().alias("artist"),
        )
        total_keys = grouped.height
        matched = (
            grouped.filter(pl.col("track_count") == 1)
            .drop("track_count")
            .sort(["_day", "_title_key", "_artist_key"])
        )
        stats["matchedKeys"] = int(matched.height)
        stats["ambiguousKeys"] = int(total_keys - matched.height)
        records = [
            {
                "local_date": row["_day"],
                "artist_key": row["_artist_key"],
                "artist_name": row["artist"],
                "song_key": row["_title_key"],
                "song_title": row["title"],
                "plays": int(row["plays"]),
                "skips": int(row["skips"]),
                "source": "daily_tracks_exact",
            }
            for row in matched.iter_rows(named=True)
        ]
    else:
        stats["matchedKeys"] = 0
        stats["ambiguousKeys"] = 0
        records = []
    if through is not None:
        stats["through"] = through
    coverage["available"] = True
    coverage["startDate"] = first_day
    coverage["through"] = through
    return records, stats, coverage


def _load_daily_tracks_records_python(
    csv_path: str | os.PathLike[str] | None,
    *,
    batch_size: int = POLARS_BATCH_SIZE,
) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    """Exact stdlib-csv failsafe for malformed or unusual Daily Tracks files.

    Returns ``(records, stats, coverage)``.  This stdlib ``csv.DictReader``
    failsafe is used for malformed/duplicate headers, oversized fields, and
    other unusual CSV shapes so behavior matches the legacy parser exactly.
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

    def unavailable(
        reason: str,
    ) -> tuple[list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
        stats["available"] = False
        stats["unavailableReason"] = reason
        coverage["available"] = False
        coverage["unavailableReason"] = reason
        return [], stats, coverage

    if not csv_path:
        return unavailable("missing_file")
    path = Path(csv_path)
    if not path.is_file():
        return unavailable("missing_file")
    try:
        handle = path.open("r", encoding="utf-8-sig", newline="")
    except OSError:
        return unavailable("unreadable")

    batch: list[tuple[str, str, str, str, str, str, int, int]] = []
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
        if not batch:
            return
        frame = pl.DataFrame(batch, schema=schema, orient="row")
        partials.append(
            frame.group_by(["day", "title_key", "artist_key", "track_id"]).agg(
                pl.col("plays").sum(),
                pl.col("skips").sum(),
                pl.col("title").max(),
                pl.col("artist").max(),
            )
        )
        batch.clear()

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
                    (
                        day,
                        title_key,
                        artist_key,
                        track_id,
                        title,
                        artist,
                        int(plays),
                        int(skips),
                    )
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
            for row in matched.iter_rows(named=True)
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


def _coverage_span(start: Any, end: Any) -> tuple[dt.date, dt.date] | None:
    """Validate one inclusive ISO coverage span as Swift does in metadata."""
    if not isinstance(start, str) or not isinstance(end, str) or not start or not end:
        return None
    try:
        first = dt.date.fromisoformat(start)
        last = dt.date.fromisoformat(end)
    except ValueError:
        return None
    if first > last:
        return None
    return first, last


def _period_coverage_sql(
    period_expr: str,
    span: tuple[dt.date, dt.date] | None,
    *,
    granularity: str,
) -> str:
    if span is None:
        return "FALSE"
    first, last = span
    if granularity == "year":
        lower = f"{first.year:04d}"
        upper = f"{last.year:04d}"
    elif granularity == "month":
        lower = f"{first:%Y-%m}"
        upper = f"{last:%Y-%m}"
    else:  # pragma: no cover - internal misuse guard
        raise ValueError("unsupported home rollup granularity")
    return (
        f"({period_expr} >= {_sql_literal(lower)} "
        f"AND {period_expr} <= {_sql_literal(upper)})"
    )


def _home_period_rows(
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> list[tuple[str, bool, bool]]:
    """Period definitions for summary: all, covered years, covered months."""

    def covered(
        span: tuple[dt.date, dt.date] | None,
        key: str,
        granularity: str,
    ) -> bool:
        if span is None:
            return False
        first, last = span
        if granularity == "year":
            return f"{first.year:04d}" <= key <= f"{last.year:04d}"
        return f"{first:%Y-%m}" <= key <= f"{last:%Y-%m}"

    months: set[str] = set()
    years: set[str] = set()
    for span in (activity_span, daily_span):
        if span is None:
            continue
        first, last = span
        for year in range(first.year, last.year + 1):
            years.add(f"{year:04d}")
        year, month = first.year, first.month
        while (year, month) <= (last.year, last.month):
            months.add(f"{year:04d}-{month:02d}")
            month += 1
            if month == 13:
                year += 1
                month = 1
    rows: list[tuple[str, bool, bool]] = [
        ("all", activity_span is not None, daily_span is not None)
    ]
    for key in sorted(months):
        rows.append(
            (
                key,
                covered(activity_span, key, "month"),
                covered(daily_span, key, "month"),
            )
        )
    for key in sorted(years):
        rows.append(
            (
                key,
                covered(activity_span, key, "year"),
                covered(daily_span, key, "year"),
            )
        )
    return rows


def _home_daily_sql(
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> str:
    date_branches: list[str] = []
    for span in (activity_span, daily_span):
        if span is None:
            continue
        first, last = span
        date_branches.append(
            "SELECT strftime(gs, '%Y-%m-%d') AS local_date "
            "FROM generate_series("
            f"TIMESTAMP {_sql_literal(first.isoformat())}, "
            f"TIMESTAMP {_sql_literal(last.isoformat())}, "
            "INTERVAL 1 DAY) AS t(gs)"
        )
    dates_query = " UNION ".join(date_branches)

    def date_covered(span: tuple[dt.date, dt.date] | None) -> str:
        if span is None:
            return "FALSE"
        first, last = span
        return (
            f"(d.local_date >= {_sql_literal(first.isoformat())} "
            f"AND d.local_date <= {_sql_literal(last.isoformat())})"
        )

    return (
        "INSERT INTO home_daily (local_date, duration_ms, plays)\n"
        f"WITH dates AS ({dates_query}),\n"
        "activity_agg AS (\n"
        "  SELECT local_date, CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM activity_duration GROUP BY local_date\n"
        "),\n"
        "daily_agg AS (\n"
        "  SELECT local_date, CAST(SUM(plays) AS BIGINT) AS plays\n"
        "  FROM daily_song_plays GROUP BY local_date\n"
        ")\n"
        "SELECT d.local_date,\n"
        f"  CASE WHEN {date_covered(activity_span)} "
        "THEN COALESCE(a.duration_ms, 0) ELSE NULL END AS duration_ms,\n"
        f"  CASE WHEN {date_covered(daily_span)} "
        "THEN COALESCE(p.plays, 0) ELSE NULL END AS plays\n"
        "FROM dates d\n"
        "LEFT JOIN activity_agg a ON a.local_date = d.local_date\n"
        "LEFT JOIN daily_agg p ON p.local_date = d.local_date\n"
        "ORDER BY d.local_date"
    )


def _home_summary_sql(periods: list[tuple[str, bool, bool]]) -> str:
    values = ",".join(
        f"({_sql_literal(key)}, {'TRUE' if activity else 'FALSE'}, "
        f"{'TRUE' if daily else 'FALSE'})"
        for key, activity, daily in periods
    )
    return (
        "INSERT INTO home_summary "
        "(period_key, duration_ms, plays, distinct_artists, distinct_songs)\n"
        f"WITH periods(period_key, activity_covered, daily_covered) AS (VALUES {values}),\n"
        "act_agg AS (\n"
        "  SELECT COALESCE(month_key, year_key, all_key) AS period_key,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms,\n"
        "    CAST(COUNT(DISTINCT artist_key) AS BIGINT) AS distinct_artists,\n"
        "    CAST(COUNT(DISTINCT CASE WHEN song_key IS NOT NULL\n"
        "      THEN COALESCE(artist_key, '') || chr(31) || song_key END) AS BIGINT) "
        "AS distinct_songs\n"
        "  FROM (\n"
        "    SELECT duration_ms, artist_key, song_key,\n"
        "      substr(local_date, 1, 7) AS month_key,\n"
        "      substr(local_date, 1, 4) AS year_key,\n"
        "      'all' AS all_key\n"
        "    FROM activity_duration\n"
        "  ) source\n"
        "  GROUP BY GROUPING SETS ((all_key), (year_key), (month_key))\n"
        "),\n"
        "day_agg AS (\n"
        "  SELECT COALESCE(month_key, year_key, all_key) AS period_key,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays\n"
        "  FROM (\n"
        "    SELECT plays,\n"
        "      substr(local_date, 1, 7) AS month_key,\n"
        "      substr(local_date, 1, 4) AS year_key,\n"
        "      'all' AS all_key\n"
        "    FROM daily_song_plays\n"
        "  ) source\n"
        "  GROUP BY GROUPING SETS ((all_key), (year_key), (month_key))\n"
        ")\n"
        "SELECT p.period_key,\n"
        "  CASE WHEN p.activity_covered THEN COALESCE(a.duration_ms, 0) END "
        "AS duration_ms,\n"
        "  CASE WHEN p.daily_covered THEN COALESCE(d.plays, 0) END AS plays,\n"
        "  CASE WHEN p.activity_covered THEN COALESCE(a.distinct_artists, 0) END "
        "AS distinct_artists,\n"
        "  CASE WHEN p.activity_covered THEN COALESCE(a.distinct_songs, 0) END "
        "AS distinct_songs\n"
        "FROM periods p\n"
        "LEFT JOIN act_agg a ON a.period_key = p.period_key\n"
        "LEFT JOIN day_agg d ON d.period_key = p.period_key\n"
        "ORDER BY p.period_key"
    )


def _home_top_song_branch_sql(
    activity_cte: str,
    daily_cte: str,
    *,
    activity_coverage: str,
    daily_coverage: str,
) -> str:
    return (
        "SELECT period_key,\n"
        "  CAST(CASE WHEN act_cov THEN\n"
        "    COALESCE(CASE WHEN a_key IS NOT NULL THEN a_duration_ms END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS duration_ms,\n"
        "  CAST(CASE WHEN day_cov THEN\n"
        "    COALESCE(CASE WHEN d_key IS NOT NULL THEN d_plays END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS plays,\n"
        "  CAST(CASE WHEN day_cov THEN\n"
        "    COALESCE(CASE WHEN d_key IS NOT NULL THEN d_skips END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS skips,\n"
        "  CASE WHEN act_cov AND a_key IS NOT NULL\n"
        "    THEN a_artist_key ELSE d_artist_key END AS artist_key,\n"
        "  COALESCE(\n"
        "    CASE WHEN day_cov AND d_key IS NOT NULL THEN d_artist_name END,\n"
        "    CASE WHEN act_cov AND a_key IS NOT NULL THEN a_artist_name END\n"
        "  ) AS artist_name,\n"
        "  CASE WHEN act_cov AND a_key IS NOT NULL\n"
        "    THEN a_song_key ELSE d_song_key END AS song_key,\n"
        "  COALESCE(\n"
        "    CASE WHEN day_cov AND d_key IS NOT NULL THEN d_song_title END,\n"
        "    CASE WHEN act_cov AND a_key IS NOT NULL THEN a_song_title END\n"
        "  ) AS song_title,\n"
        "  CASE WHEN act_cov AND a_key IS NOT NULL\n"
        "    THEN a_artist_group ELSE d_artist_group END AS artist_group\n"
        "FROM (\n"
        "  SELECT\n"
        "    COALESCE(a.period_key, d.period_key) AS period_key,\n"
        f"    {activity_coverage} AS act_cov,\n"
        f"    {daily_coverage} AS day_cov,\n"
        "    a.period_key AS a_key, d.period_key AS d_key,\n"
        "    a.artist_group AS a_artist_group,\n"
        "    a.artist_key AS a_artist_key,\n"
        "    a.artist_name AS a_artist_name,\n"
        "    a.song_key AS a_song_key,\n"
        "    a.song_title AS a_song_title,\n"
        "    a.duration_ms AS a_duration_ms,\n"
        "    d.artist_group AS d_artist_group,\n"
        "    d.artist_key AS d_artist_key,\n"
        "    d.artist_name AS d_artist_name,\n"
        "    d.song_key AS d_song_key,\n"
        "    d.song_title AS d_song_title,\n"
        "    d.plays AS d_plays,\n"
        "    d.skips AS d_skips\n"
        f"  FROM {activity_cte} a\n"
        f"  FULL OUTER JOIN {daily_cte} d\n"
        "    ON a.period_key = d.period_key\n"
        "   AND a.artist_group = d.artist_group\n"
        "   AND a.song_key = d.song_key\n"
        ") merged\n"
        "WHERE (act_cov AND a_key IS NOT NULL)\n"
        "   OR (day_cov AND d_key IS NOT NULL)"
    )


def _home_top_artist_branch_sql(
    activity_cte: str,
    daily_cte: str,
    *,
    activity_coverage: str,
    daily_coverage: str,
) -> str:
    return (
        "SELECT period_key,\n"
        "  CASE WHEN act_cov AND a_key IS NOT NULL\n"
        "    THEN a_artist_key ELSE d_artist_key END AS artist_key,\n"
        "  COALESCE(\n"
        "    CASE WHEN day_cov AND d_key IS NOT NULL THEN d_artist_name END,\n"
        "    CASE WHEN act_cov AND a_key IS NOT NULL THEN a_artist_name END\n"
        "  ) AS artist_name,\n"
        "  CAST(CASE WHEN act_cov THEN\n"
        "    COALESCE(CASE WHEN a_key IS NOT NULL THEN a_duration_ms END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS duration_ms,\n"
        "  CAST(CASE WHEN day_cov THEN\n"
        "    COALESCE(CASE WHEN d_key IS NOT NULL THEN d_plays END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS plays,\n"
        "  CAST(CASE WHEN day_cov THEN\n"
        "    COALESCE(CASE WHEN d_key IS NOT NULL THEN d_skips END, 0)\n"
        "    ELSE NULL END AS BIGINT) AS skips\n"
        "FROM (\n"
        "  SELECT\n"
        "    COALESCE(a.period_key, d.period_key) AS period_key,\n"
        f"    {activity_coverage} AS act_cov,\n"
        f"    {daily_coverage} AS day_cov,\n"
        "    a.period_key AS a_key, d.period_key AS d_key,\n"
        "    a.artist_key AS a_artist_key,\n"
        "    a.artist_name AS a_artist_name,\n"
        "    a.duration_ms AS a_duration_ms,\n"
        "    d.artist_key AS d_artist_key,\n"
        "    d.artist_name AS d_artist_name,\n"
        "    d.plays AS d_plays,\n"
        "    d.skips AS d_skips\n"
        f"  FROM {activity_cte} a\n"
        f"  FULL OUTER JOIN {daily_cte} d\n"
        "    ON a.period_key = d.period_key\n"
        "   AND a.artist_key = d.artist_key\n"
        ") merged\n"
        "WHERE (act_cov AND a_key IS NOT NULL)\n"
        "   OR (day_cov AND d_key IS NOT NULL)"
    )


def _home_top_songs_sql(
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> str:
    month_period = "COALESCE(a.period_key, d.period_key)"
    branches = " UNION ALL ".join(
        (
            _home_top_song_branch_sql(
                "act_months",
                "day_months",
                activity_coverage=_period_coverage_sql(
                    month_period, activity_span, granularity="month"
                ),
                daily_coverage=_period_coverage_sql(
                    month_period, daily_span, granularity="month"
                ),
            ),
            _home_top_song_branch_sql(
                "act_years",
                "day_years",
                activity_coverage=_period_coverage_sql(
                    month_period, activity_span, granularity="year"
                ),
                daily_coverage=_period_coverage_sql(
                    month_period, daily_span, granularity="year"
                ),
            ),
            _home_top_song_branch_sql(
                "act_all",
                "day_all",
                activity_coverage="TRUE" if activity_span is not None else "FALSE",
                daily_coverage="TRUE" if daily_span is not None else "FALSE",
            ),
        )
    )
    return (
        "INSERT INTO home_top_songs "
        "(period_key, rank, artist_key, artist_name, song_key, song_title, "
        "plays, skips, duration_ms)\n"
        "WITH\n"
        "act_months AS MATERIALIZED (\n"
        "  SELECT substr(local_date, 1, 7) AS period_key,\n"
        "    COALESCE(artist_key, '') AS artist_group,\n"
        "    song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM activity_duration\n"
        "  WHERE song_key IS NOT NULL\n"
        "  GROUP BY 1, 2, 3\n"
        "),\n"
        "day_months AS MATERIALIZED (\n"
        "  SELECT substr(local_date, 1, 7) AS period_key,\n"
        "    COALESCE(artist_key, '') AS artist_group,\n"
        "    song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM daily_song_plays\n"
        "  GROUP BY 1, 2, 3\n"
        "),\n"
        "act_years AS MATERIALIZED (\n"
        "  SELECT substr(period_key, 1, 4) AS period_key, artist_group, song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM act_months GROUP BY 1, 2, 3\n"
        "),\n"
        "day_years AS MATERIALIZED (\n"
        "  SELECT substr(period_key, 1, 4) AS period_key, artist_group, song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM day_months GROUP BY 1, 2, 3\n"
        "),\n"
        "act_all AS MATERIALIZED (\n"
        "  SELECT 'all' AS period_key, artist_group, song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM act_months GROUP BY 2, 3\n"
        "),\n"
        "day_all AS MATERIALIZED (\n"
        "  SELECT 'all' AS period_key, artist_group, song_key,\n"
        "    MAX(artist_key) AS artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    MAX(song_title) AS song_title,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM day_months GROUP BY 2, 3\n"
        "),\n"
        f"all_rows AS ({branches}),\n"
        "ranked AS (\n"
        "  SELECT period_key,\n"
        "    CAST(ROW_NUMBER() OVER (\n"
        "      PARTITION BY period_key\n"
        "      ORDER BY plays DESC NULLS LAST,\n"
        "        duration_ms DESC NULLS LAST,\n"
        "        COALESCE(song_title, song_key, '') ASC,\n"
        "        COALESCE(artist_name, '') ASC,\n"
        "        artist_group ASC,\n"
        "        song_key ASC\n"
        "    ) AS INTEGER) AS rank,\n"
        "    artist_key, artist_name, song_key, song_title,\n"
        "    plays, skips, duration_ms\n"
        "  FROM all_rows\n"
        ")\n"
        "SELECT period_key, rank, artist_key, artist_name, song_key, song_title, "
        "plays, skips, duration_ms\n"
        "FROM ranked\n"
        f"WHERE rank <= {int(HOME_TOP_LIMIT)}\n"
        "ORDER BY period_key, rank"
    )


def _home_top_artists_sql(
    activity_span: tuple[dt.date, dt.date] | None,
    daily_span: tuple[dt.date, dt.date] | None,
) -> str:
    period_expr = "COALESCE(a.period_key, d.period_key)"
    branches = " UNION ALL ".join(
        (
            _home_top_artist_branch_sql(
                "act_months",
                "day_months",
                activity_coverage=_period_coverage_sql(
                    period_expr, activity_span, granularity="month"
                ),
                daily_coverage=_period_coverage_sql(
                    period_expr, daily_span, granularity="month"
                ),
            ),
            _home_top_artist_branch_sql(
                "act_years",
                "day_years",
                activity_coverage=_period_coverage_sql(
                    period_expr, activity_span, granularity="year"
                ),
                daily_coverage=_period_coverage_sql(
                    period_expr, daily_span, granularity="year"
                ),
            ),
            _home_top_artist_branch_sql(
                "act_all",
                "day_all",
                activity_coverage="TRUE" if activity_span is not None else "FALSE",
                daily_coverage="TRUE" if daily_span is not None else "FALSE",
            ),
        )
    )
    return (
        "INSERT INTO home_top_artists "
        "(period_key, rank, artist_key, artist_name, duration_ms, plays, skips)\n"
        "WITH\n"
        "act_months AS MATERIALIZED (\n"
        "  SELECT substr(local_date, 1, 7) AS period_key,\n"
        "    artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM activity_duration\n"
        "  WHERE artist_key IS NOT NULL\n"
        "  GROUP BY 1, 2\n"
        "),\n"
        "day_months AS MATERIALIZED (\n"
        "  SELECT substr(local_date, 1, 7) AS period_key,\n"
        "    artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM daily_song_plays\n"
        "  WHERE artist_key IS NOT NULL\n"
        "  GROUP BY 1, 2\n"
        "),\n"
        "act_years AS MATERIALIZED (\n"
        "  SELECT substr(period_key, 1, 4) AS period_key, artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM act_months GROUP BY 1, 2\n"
        "),\n"
        "day_years AS MATERIALIZED (\n"
        "  SELECT substr(period_key, 1, 4) AS period_key, artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM day_months GROUP BY 1, 2\n"
        "),\n"
        "act_all AS MATERIALIZED (\n"
        "  SELECT 'all' AS period_key, artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(duration_ms) AS BIGINT) AS duration_ms\n"
        "  FROM act_months GROUP BY 2\n"
        "),\n"
        "day_all AS MATERIALIZED (\n"
        "  SELECT 'all' AS period_key, artist_key,\n"
        "    MAX(artist_name) AS artist_name,\n"
        "    CAST(SUM(plays) AS BIGINT) AS plays,\n"
        "    CAST(SUM(skips) AS BIGINT) AS skips\n"
        "  FROM day_months GROUP BY 2\n"
        "),\n"
        f"all_rows AS ({branches}),\n"
        "ranked AS (\n"
        "  SELECT period_key,\n"
        "    CAST(ROW_NUMBER() OVER (\n"
        "      PARTITION BY period_key\n"
        "      ORDER BY duration_ms DESC NULLS LAST,\n"
        "        plays DESC NULLS LAST,\n"
        "        COALESCE(artist_name, artist_key, '') ASC,\n"
        "        artist_key ASC\n"
        "    ) AS INTEGER) AS rank,\n"
        "    artist_key, artist_name, duration_ms, plays, skips\n"
        "  FROM all_rows\n"
        ")\n"
        "SELECT period_key, rank, artist_key, artist_name, duration_ms, plays, skips\n"
        "FROM ranked\n"
        f"WHERE rank <= {int(HOME_TOP_LIMIT)}\n"
        "ORDER BY period_key, rank"
    )


class SnapshotDatabase:
    """Build one private DuckDB snapshot; close before atomic publication.

    Passing ``defer_close=True`` lets a caller stage additional report tables
    on the same open connection (``builder.connection``) after
    ``finish_writes()`` or the first ``close()``, before a single final
    ``CHECKPOINT``/``fsync``/atomic rename via ``finalize()`` (or a second
    ``close()``).  This avoids closing, reopening and double-checkpointing
    ``listening.duckdb`` during the unified import pipeline.
    """

    def __init__(
        self,
        destination: str | os.PathLike[str],
        defer_close: bool = False,
        single_transaction: bool = False,
    ) -> None:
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
            "duration_ms BIGINT NOT NULL, genre VARCHAR, playlist_id VARCHAR, playlist_title VARCHAR, album_title VARCHAR)"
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
        self._connection.execute(
            "CREATE TABLE day_detail ("
            "local_date VARCHAR NOT NULL, "
            "position BIGINT NOT NULL, "
            "title VARCHAR, "
            "album VARCHAR, "
            "artist VARCHAR, "
            "genre VARCHAR, "
            "reason VARCHAR, "
            "milliseconds BIGINT NOT NULL, "
            "plays BIGINT, "
            "skips BIGINT, "
            "play_source VARCHAR, "
            "PRIMARY KEY (local_date, position))"
        )
        self._connection.execute(
            "CREATE TABLE day_play_coverage ("
            "available BOOLEAN, "
            "through VARCHAR, "
            "matched_day_rows BIGINT, "
            "unmatched_day_rows BIGINT, "
            "ambiguous_keys BIGINT, "
            "unavailable_reason VARCHAR)"
        )
        self._connection.execute(
            "CREATE TABLE home_daily ("
            "local_date VARCHAR PRIMARY KEY, "
            "duration_ms BIGINT, "
            "plays BIGINT)"
        )
        self._connection.execute(
            "CREATE TABLE home_hourly ("
            "local_date VARCHAR NOT NULL, "
            "local_hour TINYINT NOT NULL, "
            "duration_ms BIGINT NOT NULL, "
            "PRIMARY KEY (local_date, local_hour))"
        )
        self._connection.execute(
            "CREATE TABLE home_summary ("
            "period_key VARCHAR PRIMARY KEY, "
            "duration_ms BIGINT, "
            "plays BIGINT, "
            "distinct_artists BIGINT, "
            "distinct_songs BIGINT)"
        )
        self._connection.execute(
            "CREATE TABLE home_top_songs ("
            "period_key VARCHAR NOT NULL, "
            "rank INTEGER NOT NULL, "
            "artist_key VARCHAR, "
            "artist_name VARCHAR, "
            "song_key VARCHAR NOT NULL, "
            "song_title VARCHAR, "
            "plays BIGINT, "
            "skips BIGINT, "
            "duration_ms BIGINT, "
            "PRIMARY KEY (period_key, rank))"
        )
        self._connection.execute(
            "CREATE TABLE home_top_artists ("
            "period_key VARCHAR NOT NULL, "
            "rank INTEGER NOT NULL, "
            "artist_key VARCHAR NOT NULL, "
            "artist_name VARCHAR, "
            "duration_ms BIGINT, "
            "plays BIGINT, "
            "skips BIGINT, "
            "PRIMARY KEY (period_key, rank))"
        )
        self._single_transaction = bool(single_transaction)
        if self._single_transaction:
            self._connection.execute("BEGIN")
        self._event_batch: list[tuple[Any, ...]] = []
        self._pending_normalized: list[tuple[Any, ...]] = []
        self._daily_stats: dict[str, Any] | None = None
        self._daily_coverage: dict[str, Any] | None = None
        self._activity_start: str | None = None
        self._activity_end: str | None = None
        self._activity_total_ms = 0
        self._activity_events = 0
        self._date_cache: dict[str, str] = {}
        self._defer_close = bool(defer_close)
        self._writes_finished = False
        self._metadata_written = False
        self._close_deferred = False
        self._sealed = False
        self._closed = False
        self._published = False

    @property
    def connection(self) -> Any:
        """Return the open DuckDB connection for same-connection staging."""
        if self._closed or self._connection is None:
            raise RuntimeError("Snapshot database connection is not available")
        return self._connection

    @property
    def normalized_buffer(self) -> list[tuple[Any, ...]]:
        """Mutable raw-event buffer shared with the in-process reconciler."""
        return self._pending_normalized

    def _canonical_date(self, date_iso: Any) -> str:
        if not isinstance(date_iso, str) or len(date_iso) != 10:
            raise ValueError("Normalized event is missing a local ISO date")
        cached = self._date_cache.get(date_iso)
        if cached is not None:
            return cached
        try:
            parsed_day = dt.date.fromisoformat(date_iso)
        except ValueError as exc:
            raise ValueError("Normalized event has an invalid local date") from exc
        canonical = parsed_day.isoformat()
        self._date_cache[date_iso] = canonical
        return canonical

    def add_normalized_event(
        self,
        date_iso: Any,
        hour: Any,
        playlist_id: Any,
        playlist_title: Any,
        title: Any,
        artist: Any,
        genre: Any,
        duration_ms: Any,
        album_title: Any = None,
    ) -> None:
        """Buffer a positional event from the in-process reconciler."""
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        if self._writes_finished:
            raise RuntimeError("Snapshot database writes are already finalized")
        pending = self._pending_normalized
        pending.append(
            (
                date_iso,
                hour,
                title,
                artist,
                genre,
                duration_ms,
                playlist_id,
                playlist_title,
                album_title,
            )
        )
        if len(pending) >= EVENT_BATCH_SIZE:
            self._flush_events()

    def add_event(self, event: dict[str, Any]) -> None:
        """Buffer one normalized Play Activity event with final attribution."""
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        if self._writes_finished:
            raise RuntimeError("Snapshot database writes are already finalized")
        date_iso = self._canonical_date(event.get("date"))
        hour = event.get("local_hour")
        if isinstance(hour, bool) or not isinstance(hour, int) or not 0 <= hour <= 23:
            raise ValueError("Normalized event is missing a local hour")
        duration_ms = event.get("duration_ms")
        if isinstance(duration_ms, bool) or not isinstance(duration_ms, int) or duration_ms <= 0:
            raise ValueError("Normalized event must have positive integer duration")
        artist_name = _optional_display(event.get("artist"))
        song_title = _optional_display(event.get("title"))
        album_raw = event.get("album")
        if album_raw is None:
            album_raw = event.get("album_title")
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
                event.get("playlist_id"),
                _optional_display(event.get("playlist_title")),
                _optional_display(album_raw),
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
        if self._writes_finished:
            raise RuntimeError("Snapshot database writes are already finalized")
        if self._daily_stats is not None:
            raise RuntimeError("Daily Tracks records were already added")
        assert self._connection is not None
        daily_stats = dict(stats or {})
        daily_coverage = dict(coverage or {})
        rows = (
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
        )
        _insert_rows(
            self._connection,
            "daily_song_plays",
            rows,
            transactional=not self._single_transaction,
        )
        self._daily_stats = daily_stats
        self._daily_coverage = daily_coverage

    def add_day_detail(self, payload: Mapping[str, Any]) -> None:
        """Write reconciled per-day detail rows and optional play coverage.

        ``payload`` has the same shape as the private ``days.json`` document:
        ``days`` maps ISO dates to ordered row mappings and ``playCoverage`` is
        absent or a coverage mapping. Missing plays/skips/playSource stay NULL
        and are never inferred from durations.
        """
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        if self._writes_finished:
            raise RuntimeError("Snapshot database writes are already finalized")
        connection = self.connection
        days = payload.get("days") or {}
        rows: list[tuple[Any, ...]] = []
        for date_iso in sorted(days):
            for position, row in enumerate(days[date_iso] or ()):
                rows.append(
                    (
                        str(date_iso),
                        position,
                        row.get("title"),
                        row.get("album"),
                        row.get("artist"),
                        row.get("genre"),
                        row.get("reason"),
                        int(row["milliseconds"]),
                        row.get("plays"),
                        row.get("skips"),
                        row.get("playSource"),
                    )
                )
        if rows:
            _insert_rows(
                connection,
                "day_detail",
                rows,
                transactional=not self._single_transaction,
            )
        coverage = payload.get("playCoverage")
        if coverage is not None:
            available = coverage.get("available")
            coverage_row = (
                None if available is None else bool(available),
                coverage.get("through"),
                coverage.get("matchedDayRows"),
                coverage.get("unmatchedDayRows"),
                coverage.get("ambiguousKeys"),
                coverage.get("unavailableReason"),
            )
            _insert_rows(
                connection,
                "day_play_coverage",
                [coverage_row],
                transactional=not self._single_transaction,
            )

    def _flush_pending_normalized(self) -> None:
        pending = self._pending_normalized
        if not pending:
            return
        self._pending_normalized = []
        connection = self._connection
        assert connection is not None
        date_cache = self._date_cache
        normalized_pending = [
            tuple(row) if len(row) == 9 else (*row, None)
            for row in pending
        ]
        (
            raw_dates,
            hours,
            raw_titles,
            raw_artists,
            raw_genres,
            durations,
            raw_playlist_ids,
            raw_playlist_titles,
            raw_album_titles,
        ) = (list(col) for col in zip(*normalized_pending))
        # Normalize unique dates once; validate each distinct date value.
        date_map: dict[Any, str] = {}
        for raw_date in set(raw_dates):
            canonical = date_cache.get(raw_date)
            if canonical is None:
                if not isinstance(raw_date, str) or len(raw_date) != 10:
                    raise ValueError("Normalized event is missing a local ISO date")
                try:
                    parsed_day = dt.date.fromisoformat(raw_date)
                except ValueError as exc:
                    raise ValueError(
                        "Normalized event has an invalid local date"
                    ) from exc
                canonical = parsed_day.isoformat()
                date_cache[raw_date] = canonical
            date_map[raw_date] = canonical
        if all(raw == canonical for raw, canonical in zip(raw_dates, raw_dates)):
            dates = raw_dates
            for raw in date_map:
                if raw != date_map[raw]:
                    dates = [date_map[raw] for raw in raw_dates]
                    break
        else:
            dates = [date_map[raw] for raw in raw_dates]
        if not all(type(hour) is int and 0 <= hour <= 23 for hour in hours):
            raise ValueError("Normalized event is missing a local hour")
        if not all(type(value) is int and value > 0 for value in durations):
            raise ValueError(
                "Normalized event must have positive integer duration"
            )
        titles = [
            value if isinstance(value, str) and value else None
            for value in raw_titles
        ]
        artists = [
            value if isinstance(value, str) and value else None
            for value in raw_artists
        ]
        genres = [
            value if isinstance(value, str) and value else None
            for value in raw_genres
        ]
        playlist_ids = [
            value if isinstance(value, str) else None
            for value in raw_playlist_ids
        ]
        playlist_titles = [
            value if isinstance(value, str) and value else None
            for value in raw_playlist_titles
        ]
        album_titles = [
            _optional_display(value) for value in raw_album_titles
        ]
        title_map = {
            value: (library.normalize_text(value) or None)
            for value in set(titles)
            if value is not None
        }
        artist_map = {
            value: (library.normalize_text(value) or None)
            for value in set(artists)
            if value is not None
        }
        frame = pl.DataFrame(
            {
                "local_date": pl.Series(dates, dtype=pl.String),
                "local_hour": pl.Series(hours, dtype=pl.Int64),
                "artist_key": pl.Series(
                    [artist_map.get(value) for value in artists],
                    dtype=pl.String,
                ),
                "artist_name": pl.Series(artists, dtype=pl.String),
                "song_key": pl.Series(
                    [title_map.get(value) for value in titles],
                    dtype=pl.String,
                ),
                "song_title": pl.Series(titles, dtype=pl.String),
                "duration_ms": pl.Series(durations, dtype=pl.Int64),
                "genre": pl.Series(genres, dtype=pl.String),
                "playlist_id": pl.Series(playlist_ids, dtype=pl.String),
                "playlist_title": pl.Series(playlist_titles, dtype=pl.String),
                "album_title": pl.Series(album_titles, dtype=pl.String),
            }
        )
        if self._single_transaction:
            duckdb_bulk.insert_polars(connection, "activity_duration", frame)
        else:
            started = False
            try:
                connection.execute("BEGIN")
                started = True
                duckdb_bulk.insert_polars(connection, "activity_duration", frame)
                connection.execute("COMMIT")
            except BaseException:
                if started:
                    try:
                        connection.execute("ROLLBACK")
                    except Exception:
                        pass
                raise
        self._activity_events += len(dates)
        self._activity_total_ms += sum(durations)
        first_date = min(dates)
        last_date = max(dates)
        if self._activity_start is None or first_date < self._activity_start:
            self._activity_start = first_date
        if self._activity_end is None or last_date > self._activity_end:
            self._activity_end = last_date

    def _flush_events(self) -> None:
        if self._pending_normalized:
            self._flush_pending_normalized()
        if not self._event_batch:
            return
        assert self._connection is not None
        _insert_rows(
            self._connection,
            "activity_duration",
            self._event_batch,
            transactional=not self._single_transaction,
        )
        self._event_batch.clear()

    def _write_metadata(self) -> None:
        if self._metadata_written:
            return
        connection = self.connection
        stats = self._daily_stats or {}
        coverage = self._daily_coverage or {}
        available = bool(stats.get("available")) and bool(coverage.get("available", False))
        start_date = coverage.get("startDate")
        through = coverage.get("through") or stats.get("through")
        metadata = {
            "schema_version": str(SCHEMA_VERSION),
            "activity_playlist_version": "1",
            "activity_genre_version": str(ACTIVITY_GENRE_VERSION),
            "home_rollup_version": str(HOME_ROLLUP_VERSION),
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
            connection,
            "metadata",
            metadata.items(),
            transactional=not self._single_transaction,
        )
        self._metadata_written = True

    def _coverage_spans(
        self,
    ) -> tuple[tuple[dt.date, dt.date] | None, tuple[dt.date, dt.date] | None]:
        """Return validated activity and Daily Tracks coverage spans."""
        activity_span = _coverage_span(self._activity_start, self._activity_end)
        stats = self._daily_stats or {}
        coverage = self._daily_coverage or {}
        available = bool(stats.get("available")) and bool(
            coverage.get("available", False)
        )
        daily_span: tuple[dt.date, dt.date] | None = None
        if available:
            daily_span = _coverage_span(
                coverage.get("startDate"),
                coverage.get("through") or stats.get("through"),
            )
        return activity_span, daily_span

    def _build_home_rollups(self) -> None:
        connection = self.connection
        activity_span, daily_span = self._coverage_spans()
        periods = _home_period_rows(activity_span, daily_span)
        if activity_span is not None or daily_span is not None:
            connection.execute(_home_daily_sql(activity_span, daily_span))
        connection.execute(
            "INSERT INTO home_hourly (local_date, local_hour, duration_ms)\n"
            "SELECT local_date, CAST(local_hour AS TINYINT),\n"
            "  CAST(SUM(duration_ms) AS BIGINT)\n"
            "FROM activity_duration\n"
            "GROUP BY local_date, local_hour\n"
            "ORDER BY local_date, local_hour"
        )
        connection.execute(_home_summary_sql(periods))
        connection.execute(_home_top_songs_sql(activity_span, daily_span))
        connection.execute(_home_top_artists_sql(activity_span, daily_span))

    def _finalize_writes(self) -> None:
        self._flush_events()
        self._write_metadata()
        self._build_home_rollups()
        self._writes_finished = True

    def finish_writes(self) -> Any:
        """Flush base tables and metadata, leaving the connection open.

        Returns the live DuckDB connection so staged report writers can share
        the same connection before a single checkpoint and atomic rename.
        """
        if self._closed:
            raise RuntimeError("Snapshot database is already closed")
        if self._writes_finished:
            return self.connection
        try:
            self._finalize_writes()
        except BaseException:
            self.abort()
            raise
        return self.connection

    def _seal(self) -> None:
        if self._sealed or self._closed:
            return
        try:
            if not self._writes_finished:
                self._finalize_writes()
            connection = self.connection
            if self._single_transaction:
                connection.execute("COMMIT")
            connection.execute("CHECKPOINT")
            connection.close()
            self._connection = None
            self._closed = True
            self._sealed = True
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

    def flush(self) -> Any:
        """Alias for ``finish_writes()`` returning the live connection."""
        return self.finish_writes()

    def seal(self) -> None:
        """Checkpoint, close and fsync the snapshot after optional staging."""
        self._seal()

    def finalize(self) -> None:
        """Alias for ``seal()`` after same-connection staged writes."""
        self._seal()

    def checkpoint_and_close(self) -> None:
        """Alias for ``seal()`` used by staged connection handoff callers."""
        self._seal()

    def close(self) -> None:
        """Finish writes and close the DuckDB connection before publication.

        With ``defer_close=True`` the first call finalizes base writes but
        leaves the connection open for same-connection staged writers; a
        subsequent ``finalize()``, ``close()`` or explicit ``finish_writes()``
        followed by ``close()`` performs the single checkpoint/seal.
        """
        if self._closed:
            return
        if self._defer_close and not self._close_deferred and not self._writes_finished:
            try:
                self._finalize_writes()
            except BaseException:
                self.abort()
                raise
            self._close_deferred = True
            return
        self._seal()

    def publish(self) -> Path:
        """Atomically rename the closed, fsynced snapshot into place."""
        if not self._sealed or self._published:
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
        self._sealed = False
        if not self._published:
            for path in (
                self.temp_path,
                self.temp_path.with_name(self.temp_path.name + ".wal"),
            ):
                try:
                    path.unlink()
                except OSError:
                    pass
