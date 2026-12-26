#!/usr/bin/env python3
"""Build the local Python dashboard data handoff from an Apple Music export.

The export is read locally and read-only. AUDIO PLAY_END rows with finite
positive integer Play Duration Milliseconds are streamed from the Play Activity
CSV, converted at Event Start Timestamp (UTC) plus the recorded UTC offset, and
grouped by local date, artist, and genre. Attribution uses the conservative
exact normalized title + album helper in analysis/library.py; unmatched and
ambiguous listening is retained with null attribution rather than guessed.

Only aggregate, non-personal counts are printed to stdout. The grouped JSON
handoff is written atomically to an ignored private path
(analysis/local/dashboard.json by default).
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import os
import sys
import tempfile
import zipfile
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any, Callable

from amstats.storage import private_io  # noqa: E402
from amstats import common  # noqa: E402
from amstats.eligibility import (  # noqa: E402
    AUDIO_PLAY_END,
    NON_AUDIO_PLAY_END,
    OTHER_EVENT,
    classify_play_activity_row,
)
from amstats.ingestion import library  # noqa: E402
from amstats.ingestion import music_metadata  # noqa: E402

SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/dashboard.json"

MAX_ABS_OFFSET_SECONDS = 14 * 3600
DAY_MS = 86_400_000
WEEK_MS = 604_800_000

REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Song Name",
    "Album Name",
)

DURATION_EXCLUSION_CATEGORIES = (
    "zero",
    "negative",
    "non_integer",
    "non_numeric",
    "non_finite",
    "blank",
)

LOCAL_TIME_EXCLUSION_REASONS = (
    "missing_timestamp",
    "invalid_timestamp",
    "missing_offset",
    "invalid_offset",
    "out_of_range_offset",
)

STRATA = ("aggregate_non_catalog_play_time", "stream", "other")
ARTIST_PROVENANCE = (
    "library_exact",
    "library_artist_consistent",
    "daily_tracks_utc_date_title",
    "music_library_snapshot",
    "catalog_metadata",
    "unresolved",
)
GENRE_PROVENANCE = (
    "library_exact",
    "library_artist_consistent",
    "daily_tracks_utc_date_title",
    "music_library_snapshot",
    "catalog_metadata",
    "unresolved",
)
RESIDUAL_REASONS = (
    "missing_title_or_album",
    "not_in_library",
    "ambiguous_artist_conflict",
    "ambiguous_missing_artist",
    "ambiguous_conflicting_metadata",
    "library_exact_missing_artist",
)
DAILY_FALLBACK_OUTCOMES = (
    "matched",
    "collision",
    "no_match",
    "unavailable",
    "missing_key",
)
_EXPLICIT_APPLE_RADIO_STATIONS = frozenset(
    {
        "Apple Music 1",
        "Apple Music Hits",
        "Apple Music Country",
        "Apple Music Club",
        "Apple Music Chill",
        "Apple Music Classical",
        "Apple Music Radio",
        "Apple Music TV",
        "Beats 1",
    }
)
METADATA_SOURCES = ("music_library", "catalog_metadata")
METADATA_OUTCOMES = (
    "matched",
    "no_new_fields",
    "collision",
    "no_match",
    "unavailable",
    "missing_key",
    "artist_conflict",
    "genre_conflict",
    "duration_conflict",
)


class DashboardError(Exception):
    """Expected, user-facing dashboard error without raw personal data."""


def report_path_for(output_path: str | os.PathLike[str]) -> Path:
    """Return the sibling aggregate report sidecar path for a dashboard output."""
    path = Path(output_path)
    return path.with_name(path.stem + "-report.json")


def locate_activity_dir(input_path: str | os.PathLike[str]) -> Path:
    """Locate an activity folder, tolerating a missing optional Daily Tracks CSV."""
    try:
        return library.locate_activity_dir(input_path)
    except FileNotFoundError:
        return common.locate_activity_dir(
            input_path,
            (library.TRACKS_ZIP, library.PLAY_ACTIVITY_CSV),
            error_cls=DashboardError,
            missing_message=(
                "Could not locate an Apple Music Activity folder containing the "
                "library tracks zip and play activity CSV"
            ),
        )


def split_artist_title(description: str | None) -> tuple[str, str] | None:
    """Conservatively split 'Artist - Title' only when the delimiter occurs once."""
    text = library.clean_display(description)
    if not text or text.count(" - ") != 1:
        return None
    artist_raw, title_raw = text.split(" - ", 1)
    artist = library.clean_display(artist_raw)
    title = library.clean_display(title_raw)
    if not artist or not title:
        return None
    return artist, title


def parse_daily_date(raw: str | None) -> str | None:
    """Parse Daily Tracks Date Played (YYYYMMDD or ISO YYYY-MM-DD) to ISO."""
    text = library.clean_display(raw)
    if not text:
        return None
    try:
        if len(text) == 8 and text.isdigit():
            parsed = dt.date(int(text[:4]), int(text[4:6]), int(text[6:8]))
        elif (
            len(text) == 10
            and text[4] == "-"
            and text[7] == "-"
            and text[:4].isdigit()
            and text[5:7].isdigit()
            and text[8:].isdigit()
        ):
            parsed = dt.date(int(text[:4]), int(text[5:7]), int(text[8:]))
        else:
            return None
    except ValueError:
        return None
    return parsed.isoformat()


def load_daily_tracks_index(
    csv_path: str | os.PathLike[str] | None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build a conservative (UTC date, normalized title) -> artist index.

    Track Description is parsed only when ' - ' occurs exactly once and both
    sides are non-empty. Keys whose rows disagree on normalized artist are
    retained as collisions and never resolved. A missing or unreadable file
    yields an unavailable empty index rather than an error.
    """
    stats: dict[str, Any] = {
        "available": False,
        "rowsScanned": 0,
        "parsedRows": 0,
        "skippedRows": 0,
        "uniqueKeys": 0,
        "collisionKeys": 0,
        "unsplitDescriptions": 0,
        "invalidDates": 0,
        "missingArtistOrTitle": 0,
    }

    def empty_index() -> tuple[dict[str, Any], dict[str, Any]]:
        return (
            {"available": False, "artists": {}, "collisions": set(), "stats": stats},
            stats,
        )

    if csv_path is None:
        stats["unavailableReason"] = "missing_file"
        return empty_index()
    path = Path(csv_path)
    if not path.is_file():
        stats["unavailableReason"] = "missing_file"
        return empty_index()

    artists_by_key: dict[tuple[str, str], dict[str, Counter[str]]] = defaultdict(
        lambda: defaultdict(Counter)
    )
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            fields = reader.fieldnames or []
            if "Track Description" not in fields or "Date Played" not in fields:
                stats["unavailableReason"] = "missing_columns"
                return empty_index()
            stats["available"] = True
            for row in reader:
                stats["rowsScanned"] += 1
                description = row.get("Track Description")
                if not library.clean_display(description):
                    stats["skippedRows"] += 1
                    stats["missingArtistOrTitle"] += 1
                    continue
                parts = split_artist_title(description)
                if parts is None:
                    stats["skippedRows"] += 1
                    stats["unsplitDescriptions"] += 1
                    continue
                artist_display, title_display = parts
                date_iso = parse_daily_date(row.get("Date Played"))
                if date_iso is None:
                    stats["skippedRows"] += 1
                    stats["invalidDates"] += 1
                    continue
                artist_key = library.normalize_text(artist_display)
                title_key = library.normalize_text(title_display)
                if not artist_key or not title_key:
                    stats["skippedRows"] += 1
                    stats["missingArtistOrTitle"] += 1
                    continue
                stats["parsedRows"] += 1
                artists_by_key[(date_iso, title_key)][artist_key][artist_display] += 1
    except (OSError, UnicodeError, csv.Error):
        stats["available"] = False
        stats["unavailableReason"] = "unreadable"
        return empty_index()

    artists: dict[tuple[str, str], str] = {}
    collisions: set[tuple[str, str]] = set()
    for key, artist_map in artists_by_key.items():
        if len(artist_map) == 1:
            displays = next(iter(artist_map.values()))
            artists[key] = sorted(
                displays.items(), key=lambda item: (-item[1], item[0])
            )[0][0]
        else:
            collisions.add(key)
    stats["uniqueKeys"] = len(artists)
    stats["collisionKeys"] = len(collisions)
    index = {
        "available": True,
        "artists": artists,
        "collisions": collisions,
        "stats": stats,
    }
    return index, stats


def lookup_daily_artist(
    daily_index: dict[str, Any] | None, utc_date: str | None, song_name: str | None
) -> tuple[str | None, str]:
    """Look up an unambiguous UTC-date + normalized-title Daily Tracks artist."""
    if daily_index is None or not daily_index.get("available"):
        return None, "unavailable"
    title_key = library.normalize_text(song_name)
    if not utc_date or not title_key:
        return None, "missing_key"
    key = (utc_date, title_key)
    artists = daily_index.get("artists", {})
    if key in artists:
        return artists[key], "matched"
    if key in daily_index.get("collisions", set()):
        return None, "collision"
    return None, "no_match"


def parse_utc_timestamp_date(timestamp_raw: str | None) -> str | None:
    """Return the ISO UTC date of an Event Start Timestamp, or None if invalid."""
    text = "" if timestamp_raw is None else str(timestamp_raw).strip()
    if not text:
        return None
    normalized = (
        text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
    )
    try:
        parsed = dt.datetime.fromisoformat(normalized)
    except (TypeError, ValueError):
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(dt.timezone.utc).date().isoformat()


def classify_item_stratum(item_type: str | None) -> str:
    """Separate non-catalog aggregates and STREAM from ordinary catalog rows."""
    value = library.clean_display(item_type)
    if value == "AGGREGATE_NON_CATALOG_PLAY_TIME":
        return "aggregate_non_catalog_play_time"
    if value == "STREAM":
        return "stream"
    return "other"


def _event_ms(counter: Counter[str], prefix: str) -> dict[str, int]:
    return {
        "events": int(counter.get(prefix + "_events", 0)),
        "ms": int(counter.get(prefix + "_ms", 0)),
    }


def summarize_date_stats(
    date_stats: dict[str, Counter[str]],
    start_date: str | None = None,
    end_date: str | None = None,
) -> dict[str, Any]:
    """Aggregate date-keyed provenance counters into an aggregate-only block."""
    totals: Counter[str] = Counter()
    for date_iso, counts in date_stats.items():
        if start_date is not None and date_iso < start_date:
            continue
        if end_date is not None and date_iso > end_date:
            continue
        totals.update(counts)

    result: dict[str, Any] = {
        "total": _event_ms(totals, "total"),
        "baseline": {
            "artistResolved": _event_ms(totals, "baseline_resolved"),
            "unknownArtist": _event_ms(totals, "baseline_unknown"),
        },
        "provenance": {
            "artist": {
                name: _event_ms(totals, f"prov_artist:{name}")
                for name in ARTIST_PROVENANCE
            },
            "genre": {
                name: _event_ms(totals, f"prov_genre:{name}")
                for name in GENRE_PROVENANCE
            },
        },
        "residual": {
            **_event_ms(totals, "residual"),
            "byReason": {
                reason: _event_ms(totals, f"residual:{reason}")
                for reason in RESIDUAL_REASONS
            },
        },
        "dailyTracksFallback": {
            outcome: _event_ms(totals, f"fallback:{outcome}")
            for outcome in DAILY_FALLBACK_OUTCOMES
        },
        "metadataFallback": {
            source: {
                outcome: _event_ms(totals, f"meta:{source}:{outcome}")
                for outcome in METADATA_OUTCOMES
            }
            for source in METADATA_SOURCES
        },
        "unknown": {
            "artist": _event_ms(totals, "unknown_artist"),
            "genre": _event_ms(totals, "unknown_genre"),
        },
        "strata": {},
    }
    for stratum in STRATA:
        result["strata"][stratum] = {
            "total": _event_ms(totals, f"stratum:{stratum}:total"),
            "provenance": {
                "artist": {
                    name: _event_ms(
                        totals, f"stratum:{stratum}:prov_artist:{name}"
                    )
                    for name in ARTIST_PROVENANCE
                }
            },
            "residual": {
                **_event_ms(totals, f"stratum:{stratum}:residual"),
                "byReason": {
                    reason: _event_ms(
                        totals, f"stratum:{stratum}:residual:{reason}"
                    )
                    for reason in RESIDUAL_REASONS
                },
            },
            "unknownArtist": _event_ms(
                totals, f"stratum:{stratum}:unknown_artist"
            ),
            "unknownGenre": _event_ms(totals, f"stratum:{stratum}:unknown_genre"),
        }
    baseline_unknown = result["baseline"]["unknownArtist"]
    residual = result["residual"]
    result["recoveredFromBaseline"] = {
        "events": baseline_unknown["events"] - residual["events"],
        "ms": baseline_unknown["ms"] - residual["ms"],
    }
    return result


def build_report_sidecar(report: dict[str, Any]) -> dict[str, Any]:
    """Build the aggregate-only provenance/reason sidecar for a dashboard run."""
    end_date = report.get("endDate")
    start_date = (
        (dt.date.fromisoformat(end_date) - dt.timedelta(days=29)).isoformat()
        if end_date
        else None
    )
    attribution = report.get("attributionStats", {})
    return {
        "schemaVersion": SCHEMA_VERSION,
        "mode": report.get("mode", "enrich"),
        "endDate": end_date,
        "last30DaysWindow": {"startDate": start_date, "endDate": end_date},
        "allTime": attribution.get("allTime", {}),
        "last30Days": attribution.get("last30Days", {}),
        "dailyTracksIndex": report.get("dailyTracks", {}),
        "metadataRecovery": report.get("metadataRecovery", {}),
    }


def _parse_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> tuple[dt.datetime | None, dt.datetime | None, str]:
    """Parse timestamp+offset once, returning (local_dt, utc_dt, status)."""
    timestamp_text = "" if timestamp_raw is None else str(timestamp_raw).strip()
    if not timestamp_text:
        return None, None, "missing_timestamp"

    offset_text = "" if offset_raw is None else str(offset_raw).strip()
    if not offset_text:
        return None, None, "missing_offset"
    offset = library.parse_utc_offset_seconds(offset_text)
    if offset is None:
        return None, None, "invalid_offset"
    if abs(offset) > MAX_ABS_OFFSET_SECONDS:
        return None, None, "out_of_range_offset"

    normalized_timestamp = (
        timestamp_text[:-1] + "+00:00"
        if timestamp_text.endswith(("Z", "z"))
        else timestamp_text
    )
    try:
        parsed = dt.datetime.fromisoformat(normalized_timestamp)
    except (TypeError, ValueError):
        return None, None, "invalid_timestamp"
    if parsed.tzinfo is None:
        return None, None, "invalid_timestamp"

    utc_dt = parsed.astimezone(dt.timezone.utc).replace(tzinfo=None)
    local_dt = utc_dt + dt.timedelta(seconds=offset)
    return local_dt, utc_dt, "ok"


def parse_local_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> tuple[dt.datetime | None, str]:
    """Convert Event Start Timestamp (UTC) with recorded offset to local time.

    Returns (naive_local_datetime_or_None, status). Status is "ok" or one of
    LOCAL_TIME_EXCLUSION_REASONS. Timestamps must include a UTC designator or
    explicit offset; offsets must be integral seconds within +/-14 hours.
    """
    local_dt, _utc_dt, status = _parse_event_start(timestamp_raw, offset_raw)
    return local_dt, status


def _display_or_none(index: dict[str, Any], display_map: str, key: str) -> str | None:
    if not key:
        return None
    display = library.clean_display(index[display_map].get(key))
    return display or None


def load_catalog_metadata(path: str | os.PathLike[str]) -> Any:
    """Lazily load the optional catalog_metadata module and its index object."""
    import importlib

    try:
        catalog_module = importlib.import_module("amstats.ingestion.catalog_metadata")
    except ImportError:
        raise DashboardError(
            "catalog_metadata module is not available for --catalog-metadata"
        ) from None
    try:
        metadata = catalog_module.load(Path(path))
    except Exception:
        raise DashboardError("Could not load catalog metadata") from None
    if not callable(getattr(metadata, "lookup", None)):
        raise DashboardError("Catalog metadata index does not provide lookup()")
    return metadata


def _catalog_lookup(
    catalog_metadata: Any, utc_date: str, title: str, album: str, artist: str | None
) -> tuple[str | None, str | None]:
    try:
        result = catalog_metadata.lookup(utc_date, title, album, artist)
    except Exception:
        raise DashboardError("Catalog metadata lookup failed") from None
    if not isinstance(result, tuple) or len(result) != 2:
        raise DashboardError("Catalog metadata lookup returned an invalid result")
    recovered_artist, recovered_genre = result
    for value in (recovered_artist, recovered_genre):
        if value is not None and not isinstance(value, str):
            raise DashboardError("Catalog metadata lookup returned an invalid result")
    return (
        library.clean_display(recovered_artist) or None,
        library.clean_display(recovered_genre) or None,
    )


def _apply_catalog_lookup(
    catalog_metadata: Any,
    utc_date: str | None,
    title: str,
    album: str,
    artist: str | None,
    genre: str | None,
) -> tuple[str | None, str | None, str]:
    """Fill only missing fields from catalog lookup, rejecting contradictions."""
    if (
        not utc_date
        or not library.normalize_text(title)
        or not library.normalize_text(album)
    ):
        return artist, genre, "missing_key"
    candidate_artist, candidate_genre = _catalog_lookup(
        catalog_metadata, utc_date, title, album, artist
    )
    if artist is not None:
        if candidate_artist is not None and (
            library.normalize_text(candidate_artist)
            != library.normalize_text(artist)
        ):
            return artist, genre, "artist_conflict"
    if genre is not None and candidate_genre is not None and (
        library.normalize_text(candidate_genre) != library.normalize_text(genre)
    ):
        return artist, genre, "genre_conflict"
    if candidate_artist is None and candidate_genre is None:
        return artist, genre, "no_match"
    filled = False
    if artist is None and candidate_artist is not None:
        artist = candidate_artist
        filled = True
    if genre is None and candidate_genre is not None:
        genre = candidate_genre
        filled = True
    return artist, genre, "matched" if filled else "no_new_fields"


_MISSING_PLAYLIST_IDS = frozenset({"", "0", "-1", "null", "none", "unknown", "n/a"})


def _clean_playlist_id(raw: str) -> str | None:
    value = library.canonical_id(raw) or raw.strip()
    return None if value.casefold() in _MISSING_PLAYLIST_IDS else value


def _load_playlist_titles(activity_dir: Path) -> dict[str, str]:
    """Map non-folder library playlist Container Identifiers to display titles."""
    path = activity_dir / library.PLAYLISTS_ZIP
    if not path.is_file():
        return {}
    try:
        payload = library.load_json_zip(path)
    except Exception:
        return {}
    if not isinstance(payload, list):
        return {}
    titles: dict[str, str] = {}
    for item in payload:
        if not isinstance(item, dict):
            continue
        if library.clean_display(item.get("Container Type")) == "Folder":
            continue
        pid = _clean_playlist_id(str(item.get("Container Identifier") or ""))
        title = library.clean_display(item.get("Title"))
        if pid and title:
            titles[pid] = title
    return titles


def _resolve_playlist_metadata(
    container_type: str,
    container_id_raw: str,
    itunes_playlist_id_raw: str,
    description_raw: str,
    name_raw: str,
    playlist_titles: dict[str, str] | None,
) -> tuple[str | None, str | None]:
    if container_type.strip().upper() != "PLAYLIST":
        return None, None
    container_id = _clean_playlist_id(container_id_raw)
    itunes_id = _clean_playlist_id(itunes_playlist_id_raw)
    titles = playlist_titles or {}
    if itunes_id and itunes_id in titles:
        return itunes_id, titles[itunes_id]
    if container_id and container_id in titles:
        return container_id, titles[container_id]
    fallback_title = (
        library.clean_display(description_raw)
        or library.clean_display(name_raw)
        or None
    )
    playlist_id = container_id or itunes_id
    if not playlist_id:
        return None, None
    return playlist_id, fallback_title


def stream_play_activity(
    csv_path: Path,
    index: dict[str, Any],
    daily_index: dict[str, Any] | None = None,
    enrich: bool = True,
    *,
    baseline: bool = False,
    music_library: music_metadata.MusicLibraryIndex | None = None,
    catalog_metadata: Any | None = None,
    days_grouped: dict[str, dict[tuple[Any, ...], int]] | None = None,
    event_callback: Callable[[dict[str, Any]], None] | None = None,
    playlist_titles: dict[str, str] | None = None,
    progress_callback: Callable[[int], None] | None = None,
) -> tuple[dict[tuple[str, str | None, str | None], int], dict[str, Any]]:
    """Stream the Play Activity CSV into grouped millisecond totals plus audits.

    Only rows with Media Type == AUDIO and Event Type == PLAY_END are selected.
    Every finite positive integer duration is eligible; zero, negative, blank,
    fractional, non-finite, and non-numeric durations are excluded and counted.
    Rows missing a usable local date are excluded and counted separately.
    Unmatched and ambiguous rows with a valid date remain in the rows with
    artist=None and genre=None.

    In enrich mode (default), ambiguous exact title+album keys whose candidates
    share one non-empty artist recover that artist while leaving conflicting
    genre null. Remaining artist-null rows may use an unambiguous Daily Tracks
    (UTC date, normalized title) artist fallback parsed with a single ' - '
    delimiter. In baseline mode only exact unique library matches are attributed.
    """
    if baseline:
        enrich = False

    grouped: dict[tuple[str, str | None, str | None], int] = defaultdict(int)
    dates: set[str] = set()
    date_stats: dict[str, Counter[str]] = defaultdict(Counter)

    def add_stat(counter: Counter[str], prefix: str, milliseconds: int) -> None:
        counter[prefix + "_events"] += 1
        counter[prefix + "_ms"] += milliseconds

    rows_scanned = 0
    audio_play_end_rows = 0
    non_audio_play_end_rows = 0
    other_rows = 0
    positive_duration_rows = 0
    positive_duration_ms = 0
    included_rows = 0
    included_ms = 0

    duration_categories: Counter[str] = Counter()
    negative_duration_ms = 0
    local_time_exclusions: Counter[str] = Counter()
    local_time_excluded_ms = 0

    over_24h_events = 0
    over_24h_ms = 0
    over_7d_events = 0
    over_7d_ms = 0
    media_compared_events = 0
    over_media_events = 0
    over_media_excess_ms = 0

    metadata_outcome_events: Counter[str] = Counter()
    metadata_outcome_ms: Counter[str] = Counter()
    metadata_recovered: dict[str, Counter[str]] = {
        source: Counter() for source in METADATA_SOURCES
    }

    match_events: Counter[str] = Counter()
    match_ms: Counter[str] = Counter()
    unmatched_reason_events: Counter[str] = Counter()
    unmatched_reason_ms: Counter[str] = Counter()
    unknown_artist_events = 0
    unknown_artist_ms = 0
    unknown_genre_events = 0
    unknown_genre_ms = 0

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration:
            raise DashboardError("Play Activity CSV is empty (no header row)") from None

        column_index = {name: idx for idx, name in enumerate(header)}
        missing_columns = [name for name in REQUIRED_COLUMNS if name not in column_index]
        if missing_columns:
            raise DashboardError(
                "Missing required CSV column(s): " + ", ".join(missing_columns)
            )

        def cell(row: list[str], name: str) -> str:
            idx = column_index.get(name)
            if idx is None or idx >= len(row):
                return ""
            return row[idx]

        for row_index, row in enumerate(reader):
            rows_scanned += 1
            if progress_callback is not None and rows_scanned % 2000 == 0:
                progress_callback(rows_scanned)
            classification = classify_play_activity_row(
                cell(row, "Event Type"), cell(row, "Media Type")
            )
            if classification == OTHER_EVENT:
                other_rows += 1
                continue
            if classification == NON_AUDIO_PLAY_END:
                non_audio_play_end_rows += 1
                continue
            assert classification == AUDIO_PLAY_END
            audio_play_end_rows += 1

            raw_duration = cell(row, "Play Duration Milliseconds")
            duration_ms, duration_category = library.parse_duration_ms(raw_duration)
            duration_categories[duration_category] += 1
            if duration_ms is None:
                if duration_category == "negative":
                    try:
                        negative_duration_ms += int(Decimal(str(raw_duration).strip()))
                    except (InvalidOperation, ValueError):
                        pass
                continue

            positive_duration_rows += 1
            positive_duration_ms += duration_ms

            if duration_ms > DAY_MS:
                over_24h_events += 1
                over_24h_ms += duration_ms
            if duration_ms > WEEK_MS:
                over_7d_events += 1
                over_7d_ms += duration_ms

            media_ms, _media_category = library.parse_duration_ms(
                cell(row, "Media Duration In Milliseconds")
            )
            if media_ms is not None:
                media_compared_events += 1
                if duration_ms > media_ms:
                    over_media_events += 1
                    over_media_excess_ms += duration_ms - media_ms

            song = library.clean_display(cell(row, "Song Name"))
            album = library.clean_display(cell(row, "Album Name"))
            timestamp_raw = cell(row, "Event Start Timestamp")
            offset_raw = cell(row, "UTC Offset In Seconds")
            local_dt, utc_dt, time_status = _parse_event_start(
                timestamp_raw, offset_raw
            )
            utc_date = utc_dt.date().isoformat() if utc_dt is not None else None

            status, reason, artist_key, genre_key = library.classify_match(
                song, album, index
            )
            match_events[status] += 1
            match_ms[status] += duration_ms
            if status == "unmatched":
                unmatched_reason_events[reason] += 1
                unmatched_reason_ms[reason] += duration_ms

            baseline_artist = (
                _display_or_none(index, "artist_display", artist_key)
                if status == "unique"
                else None
            )
            baseline_genre = (
                _display_or_none(index, "genre_display", genre_key)
                if status == "unique"
                else None
            )

            artist = baseline_artist
            genre = baseline_genre
            artist_prov = "library_exact" if artist is not None else None
            genre_prov = "library_exact" if genre is not None else None
            primary_reason = ""
            if status == "unique":
                if artist is None:
                    primary_reason = "library_exact_missing_artist"
            elif status == "ambiguous":
                if enrich:
                    candidates = index["by_key"].get(
                        (library.normalize_text(song), library.normalize_text(album)),
                        [],
                    )
                    artist_keys = {pair[0] for pair in candidates}
                    genre_keys = {pair[1] for pair in candidates}
                    if len(artist_keys) == 1:
                        only_artist = next(iter(artist_keys))
                        if only_artist:
                            artist = _display_or_none(
                                index, "artist_display", only_artist
                            )
                            if artist is not None:
                                artist_prov = "library_artist_consistent"
                                if len(genre_keys) == 1:
                                    only_genre = next(iter(genre_keys))
                                    if only_genre:
                                        genre = _display_or_none(
                                            index, "genre_display", only_genre
                                        )
                                        if genre is not None:
                                            genre_prov = "library_artist_consistent"
                        else:
                            primary_reason = "ambiguous_missing_artist"
                    else:
                        primary_reason = "ambiguous_artist_conflict"
                    if artist is None and not primary_reason:
                        primary_reason = "ambiguous_missing_artist"
                else:
                    primary_reason = "ambiguous_conflicting_metadata"
            else:
                primary_reason = reason

            daily_outcome: str | None = None
            if enrich and artist is None:
                recovered_artist, daily_outcome = lookup_daily_artist(
                    daily_index, utc_date, song
                )
                if recovered_artist is not None:
                    artist = recovered_artist
                    artist_prov = "daily_tracks_utc_date_title"

            metadata_outcomes: list[tuple[str, str]] = []
            metadata_filled: list[tuple[str, str]] = []
            if enrich and music_library is not None and (
                artist is None or genre is None
            ):
                resolved_artist, resolved_genre, outcome = (
                    music_library.resolve(
                        song,
                        album,
                        known_artist=artist,
                        known_genre=genre,
                        play_duration_ms=duration_ms,
                        media_duration_ms=media_ms,
                    )
                )
                if artist is None and resolved_artist is not None:
                    artist = resolved_artist
                    artist_prov = "music_library_snapshot"
                    metadata_filled.append(("music_library", "artist"))
                if genre is None and resolved_genre is not None:
                    genre = resolved_genre
                    genre_prov = "music_library_snapshot"
                    metadata_filled.append(("music_library", "genre"))
                metadata_outcomes.append(("music_library", outcome))

            if enrich and catalog_metadata is not None and (
                artist is None or genre is None
            ):
                if hasattr(catalog_metadata, "resolve_event"):
                    resolved_artist, resolved_genre, outcome = catalog_metadata.resolve_event(
                        utc_date, song, album, artist, genre, cell(row, "Item Type"),
                        duration_ms, media_ms,
                    )
                else:
                    resolved_artist, resolved_genre, outcome = _apply_catalog_lookup(
                        catalog_metadata, utc_date, song, album, artist, genre
                    )
                if artist is None and resolved_artist is not None:
                    artist = resolved_artist
                    artist_prov = "catalog_metadata"
                    metadata_filled.append(("catalog_metadata", "artist"))
                if genre is None and resolved_genre is not None:
                    genre = resolved_genre
                    genre_prov = "catalog_metadata"
                    metadata_filled.append(("catalog_metadata", "genre"))
                metadata_outcomes.append(("catalog_metadata", outcome))

            if artist is None:
                unknown_artist_events += 1
                unknown_artist_ms += duration_ms
            if genre is None:
                unknown_genre_events += 1
                unknown_genre_ms += duration_ms

            if local_dt is None:
                local_time_exclusions[time_status] += 1
                local_time_excluded_ms += duration_ms
                continue

            included_rows += 1
            included_ms += duration_ms
            date_iso = local_dt.date().isoformat()
            dates.add(date_iso)
            grouped[(date_iso, artist, genre)] += duration_ms
            if days_grouped is not None:
                day_key = (
                    song or None,
                    album or None,
                    artist,
                    genre,
                    primary_reason if artist is None else None,
                )
                day_bucket = days_grouped.setdefault(date_iso, {})
                day_bucket[day_key] = day_bucket.get(day_key, 0) + duration_ms

            stats = date_stats[date_iso]
            stratum = classify_item_stratum(cell(row, "Item Type"))
            add_stat(stats, "total", duration_ms)
            add_stat(stats, f"stratum:{stratum}:total", duration_ms)
            if baseline_artist is not None:
                add_stat(stats, "baseline_resolved", duration_ms)
            else:
                add_stat(stats, "baseline_unknown", duration_ms)
            final_artist_prov = artist_prov if artist is not None else "unresolved"
            add_stat(stats, f"prov_artist:{final_artist_prov}", duration_ms)
            add_stat(
                stats,
                f"stratum:{stratum}:prov_artist:{final_artist_prov}",
                duration_ms,
            )
            if genre is not None:
                final_genre_prov = genre_prov or "library_exact"
            else:
                final_genre_prov = "unresolved"
            if event_callback is not None:
                playlist_id, playlist_title = _resolve_playlist_metadata(
                    cell(row, "Container Type"),
                    cell(row, "Container ID"),
                    cell(row, "Container iTunes Playlist ID"),
                    cell(row, "Container Description"),
                    cell(row, "Container Name"),
                    playlist_titles,
                )
                event_callback(
                    {
                        "row": row_index,
                        "date": date_iso,
                        "local_hour": local_dt.hour,
                        "playlist_id": playlist_id,
                        "playlist_title": playlist_title,
                        "utc_date": utc_date,
                        "title": song,
                        "album": album,
                        "artist": artist,
                        "genre": genre,
                        "reason": primary_reason if artist is None else None,
                        "duration_ms": duration_ms,
                        "media_duration_ms": media_ms,
                        "item_type": library.clean_display(cell(row, "Item Type")) or None,
                        "item_type_stratum": stratum,
                        "artist_provenance": final_artist_prov,
                        "genre_provenance": final_genre_prov,
                    }
                )
            add_stat(stats, f"prov_genre:{final_genre_prov}", duration_ms)
            if artist is None:
                add_stat(stats, "unknown_artist", duration_ms)
                add_stat(stats, f"stratum:{stratum}:unknown_artist", duration_ms)
                add_stat(stats, "residual", duration_ms)
                add_stat(stats, f"residual:{primary_reason}", duration_ms)
                add_stat(stats, f"stratum:{stratum}:residual", duration_ms)
                add_stat(
                    stats, f"stratum:{stratum}:residual:{primary_reason}", duration_ms
                )
            if genre is None:
                add_stat(stats, "unknown_genre", duration_ms)
                add_stat(stats, f"stratum:{stratum}:unknown_genre", duration_ms)
            if daily_outcome is not None:
                add_stat(stats, f"fallback:{daily_outcome}", duration_ms)
            for source, outcome in metadata_outcomes:
                add_stat(stats, f"meta:{source}:{outcome}", duration_ms)
                key = f"{source}:{outcome}"
                metadata_outcome_events[key] += 1
                metadata_outcome_ms[key] += duration_ms
                counted_any = False
                for filled_source, field in metadata_filled:
                    if filled_source != source:
                        continue
                    metadata_recovered[source][field + "_events"] += 1
                    metadata_recovered[source][field + "_ms"] += duration_ms
                    if not counted_any:
                        metadata_recovered[source]["any_events"] += 1
                        metadata_recovered[source]["any_ms"] += duration_ms
                        counted_any = True

    excluded_duration_rows = sum(
        duration_categories.get(category, 0)
        for category in DURATION_EXCLUSION_CATEGORIES
    )
    excluded_local_time_rows = sum(local_time_exclusions.values())
    end_date = max(dates) if dates else None
    start_date_30d = (
        (dt.date.fromisoformat(end_date) - dt.timedelta(days=29)).isoformat()
        if end_date is not None
        else None
    )

    report: dict[str, Any] = {
        "mode": "enrich" if enrich else "baseline",
        "sourceFile": csv_path.name,
        "rowsScanned": rows_scanned,
        "audioPlayEndRows": audio_play_end_rows,
        "nonAudioPlayEndRows": non_audio_play_end_rows,
        "otherRows": other_rows,
        "positiveDurationRows": positive_duration_rows,
        "positiveDurationMs": positive_duration_ms,
        "includedRows": included_rows,
        "includedMs": included_ms,
        "groupedRows": len(grouped),
        "distinctDates": len(dates),
        "endDate": end_date,
        "excludedDurationRows": excluded_duration_rows,
        "excludedDurationByCategory": {
            category: duration_categories.get(category, 0)
            for category in DURATION_EXCLUSION_CATEGORIES
        },
        "excludedNegativeDurationMs": negative_duration_ms,
        "excludedLocalTimeRows": excluded_local_time_rows,
        "excludedLocalTimeMs": local_time_excluded_ms,
        "excludedLocalTimeByReason": {
            reason: local_time_exclusions.get(reason, 0)
            for reason in LOCAL_TIME_EXCLUSION_REASONS
        },
        "durationAnomalies": {
            "over24hEvents": over_24h_events,
            "over24hMs": over_24h_ms,
            "over7dEvents": over_7d_events,
            "over7dMs": over_7d_ms,
            "overMediaDurationEvents": over_media_events,
            "overMediaDurationExcessMs": over_media_excess_ms,
            "mediaDurationComparedEvents": media_compared_events,
        },
        "matchOutcomes": {
            status: {
                "events": match_events.get(status, 0),
                "ms": match_ms.get(status, 0),
            }
            for status in ("unique", "ambiguous", "unmatched")
        },
        "unmatchedReasons": {
            reason: {
                "events": unmatched_reason_events.get(reason, 0),
                "ms": unmatched_reason_ms.get(reason, 0),
            }
            for reason in ("missing_title_or_album", "not_in_library")
        },
        "unknownAttribution": {
            "unknownArtistEvents": unknown_artist_events,
            "unknownArtistMs": unknown_artist_ms,
            "unknownGenreEvents": unknown_genre_events,
            "unknownGenreMs": unknown_genre_ms,
        },
        "attributionStats": {
            "allTime": summarize_date_stats(date_stats),
            "last30Days": summarize_date_stats(
                date_stats, start_date=start_date_30d, end_date=end_date
            ),
        },
        "dailyTracks": dict(
            (daily_index or {}).get(
                "stats",
                {
                    "available": False,
                    "rowsScanned": 0,
                    "parsedRows": 0,
                    "skippedRows": 0,
                    "uniqueKeys": 0,
                    "collisionKeys": 0,
                    "unsplitDescriptions": 0,
                    "invalidDates": 0,
                    "missingArtistOrTitle": 0,
                },
            )
        ),
        "metadataRecovery": {
            "musicLibrary": {
                "provided": music_library is not None,
                "available": bool(
                    music_library is not None and music_library.available
                ),
                "index": (
                    dict(music_library.stats)
                    if music_library is not None
                    else music_metadata._empty_stats()
                ),
                "coverage": {
                    outcome: {
                        "events": metadata_outcome_events.get(
                            f"music_library:{outcome}", 0
                        ),
                        "ms": metadata_outcome_ms.get(
                            f"music_library:{outcome}", 0
                        ),
                    }
                    for outcome in METADATA_OUTCOMES
                },
                "recovered": {
                    field: {
                        "events": metadata_recovered["music_library"].get(
                            field + "_events", 0
                        ),
                        "ms": metadata_recovered["music_library"].get(
                            field + "_ms", 0
                        ),
                    }
                    for field in ("artist", "genre", "any")
                },
            },
            "catalogMetadata": {
                "provided": catalog_metadata is not None,
                "available": catalog_metadata is not None,
                "coverage": {
                    outcome: {
                        "events": metadata_outcome_events.get(
                            f"catalog_metadata:{outcome}", 0
                        ),
                        "ms": metadata_outcome_ms.get(
                            f"catalog_metadata:{outcome}", 0
                        ),
                    }
                    for outcome in METADATA_OUTCOMES
                },
                "recovered": {
                    field: {
                        "events": metadata_recovered["catalog_metadata"].get(
                            field + "_events", 0
                        ),
                        "ms": metadata_recovered["catalog_metadata"].get(
                            field + "_ms", 0
                        ),
                    }
                    for field in ("artist", "genre", "any")
                },
            },
        },
    }
    return grouped, report


def analyze_export(
    input_path: str | os.PathLike[str],
    enrich: bool = True,
    *,
    baseline: bool = False,
    music_library_path: str | os.PathLike[str] | None = None,
    music_duration_tolerance_ms: int = 0,
    catalog_metadata_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
    days_grouped: dict[str, dict[tuple[Any, ...], int]] | None = None,
    event_callback: Callable[[dict[str, Any]], None] | None = None,
    progress_callback: Callable[[int], None] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Read a local export and return (handoff_payload, aggregate_report)."""
    if baseline:
        enrich = False
    activity_dir = locate_activity_dir(input_path)
    tracks_path = activity_dir / library.TRACKS_ZIP
    if not tracks_path.is_file():
        raise DashboardError("Library Tracks zip is missing from the export")
    try:
        tracks = library.load_json_zip(tracks_path)
    except (OSError, ValueError, UnicodeError, zipfile.BadZipFile, RuntimeError) as exc:
        raise DashboardError("Library Tracks archive could not be parsed") from None
    if not isinstance(tracks, list):
        raise DashboardError("Library Tracks archive did not contain a JSON list")
    index = library.build_track_index(tracks)

    daily_index, _daily_stats = load_daily_tracks_index(
        activity_dir / library.DAILY_TRACKS_CSV
    )
    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    if not csv_path.is_file():
        raise DashboardError("Play Activity CSV is missing from the export")
    music_library = None
    if enrich and music_library_path is not None:
        try:
            music_library = music_metadata.load(
                music_library_path, duration_tolerance_ms=music_duration_tolerance_ms
            )
        except music_metadata.MusicMetadataError as exc:
            raise DashboardError(str(exc)) from None
    catalog_metadata = None
    if enrich and itunes_cache is not None:
        from amstats.ingestion.itunes_metadata import ITunesMetadata

        if catalog_metadata_path is not None:
            raise DashboardError("Select one catalog provider per run")
        if not Path(itunes_cache).is_file():
            raise DashboardError("Missing iTunes cache. Supply an existing cache or opt in with just itunes-fetch.")
        catalog_metadata = ITunesMetadata(activity_dir / library.DAILY_TRACKS_CSV, itunes_cache)
    if enrich and catalog_metadata_path is not None:
        catalog_metadata = load_catalog_metadata(catalog_metadata_path)
    playlist_titles = _load_playlist_titles(activity_dir)
    try:
        grouped, report = stream_play_activity(
            csv_path,
            index,
            daily_index=daily_index,
            enrich=enrich,
            music_library=music_library,
            catalog_metadata=catalog_metadata,
            days_grouped=days_grouped,
            event_callback=event_callback,
            playlist_titles=playlist_titles,
            progress_callback=progress_callback,
        )
    except DashboardError:
        raise
    except (OSError, UnicodeError, csv.Error, ValueError, TypeError, KeyError) as exc:
        raise DashboardError("Play Activity CSV could not be parsed") from None

    if enrich and itunes_cache is not None:
        report["metadataRecovery"]["catalogMetadata"]["provider"] = "itunes-lookup-us"
    if not grouped or report["endDate"] is None:
        raise DashboardError("No included AUDIO PLAY_END rows with a valid local date")

    rows = [
        {"date": date_iso, "artist": artist, "genre": genre, "milliseconds": ms}
        for (date_iso, artist, genre), ms in sorted(
            grouped.items(),
            key=lambda item: (
                item[0][0],
                item[0][1] is None,
                item[0][1] or "",
                item[0][2] is None,
                item[0][2] or "",
            ),
        )
    ]
    payload = {
        "schemaVersion": SCHEMA_VERSION,
        "endDate": report["endDate"],
        "rows": rows,
    }
    return payload, report


DAILY_TRACKS_DAY_STATS_FIELDS = (
    "Media type",
    "Date Played",
    "Track Identifier",
    "Track Description",
    "Play Count",
    "Skip Count",
)


def load_daily_tracks_day_counts(
    csv_path: str | os.PathLike[str] | None,
) -> tuple[dict[tuple[str, str, str], dict[str, int]], dict[str, Any]]:
    """Build conservative (ISO day, normalized title, normalized artist) counts.

    Normalization and identity rules are shared with the DuckDB snapshot:
    only AUDIO, non-radio Daily Tracks rows with a valid date, non-negative
    counters, and an unambiguous single ' - ' description are grouped in Polars
    batches by date and stable title/artist keys. Keys mapping to more than one
    Track Identifier stay ambiguous and are excluded. Missing or unreadable
    files degrade to an unavailable empty index plus aggregate coverage.
    """
    from amstats.storage import duckdb_snapshot

    records, stats, _coverage = duckdb_snapshot.load_daily_tracks_records(csv_path)
    return duckdb_snapshot.counts_by_key(records), stats


def parse_nonnegative_daily_counter(raw: Any) -> int | None:
    text = "" if raw is None else str(raw).strip()
    if not text:
        return None
    if text.isascii() and text.isdigit():
        try:
            return int(text)
        except (OverflowError, ValueError):
            return None
    return None


def build_days_payload(
    days_grouped: dict[str, dict[tuple[Any, ...], int]],
    day_play_counts: dict[tuple[str, str, str], dict[str, int]] | None = None,
    play_coverage: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Build the private per-day title-level detail payload.

    When Daily Tracks play/skip counts are supplied, rows whose exact
    (date, normalized title, normalized artist) match an unambiguous Daily
    Tracks identity gain additive optional ``plays``, ``skips`` and
    ``playSource`` fields. Rows without an exact match simply omit them; time
    totals and ordering keys are unchanged.
    """
    days: dict[str, list[dict[str, Any]]] = {}
    matched_day_rows = 0
    unmatched_day_rows = 0
    for date_iso in sorted(days_grouped):
        rows = []
        for key, ms in sorted(
            days_grouped[date_iso].items(),
            key=lambda item: tuple(
                (value is None, value or "") for value in item[0]
            ),
        ):
            title, album, artist, genre, reason = key
            row = {
                "title": title,
                "album": album,
                "artist": artist,
                "genre": genre,
                "reason": reason,
                "milliseconds": ms,
            }
            if day_play_counts is not None:
                title_key = library.normalize_text(title)
                artist_key = library.normalize_text(artist)
                match = None
                if title_key and artist_key:
                    match = day_play_counts.get((date_iso, title_key, artist_key))
                if match is not None:
                    row["plays"] = match["plays"]
                    row["skips"] = match["skips"]
                    row["playSource"] = "daily_tracks_exact"
                    matched_day_rows += 1
                else:
                    unmatched_day_rows += 1
            rows.append(row)
        days[date_iso] = rows
    payload: dict[str, Any] = {"schemaVersion": SCHEMA_VERSION, "days": days}
    if play_coverage is not None:
        coverage = dict(play_coverage)
        coverage["matchedDayRows"] = matched_day_rows
        coverage["unmatchedDayRows"] = unmatched_day_rows
        payload["playCoverage"] = coverage
    return payload


def write_json_atomic(path: str | os.PathLike[str], payload: dict[str, Any]) -> Path:
    """Write private UTF-8 JSON via a same-directory temp file + replace."""
    return write_json_outputs_atomic([(path, payload)])[0]


def write_json_outputs_atomic(
    outputs: list[tuple[str | os.PathLike[str], dict[str, Any]]],
) -> list[Path]:
    """Atomically write a set of private JSON outputs, all-or-nothing.

    Payloads are serialized and staged to unique owner-only same-directory
    temp files, flushed and fsynced via ``private_io``. Destinations are
    replaced only after all temps are ready.
    """
    encoded = [
        (path, json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        for path, payload in outputs
    ]
    return private_io.write_outputs_atomic(encoded)


def format_summary(
    report: dict[str, Any],
    output_path: str | os.PathLike[str] | None = None,
    report_path: str | os.PathLike[str] | None = None,
) -> str:
    """Render aggregate-only diagnostics; never include metadata or row values."""
    excluded_durations = report["excludedDurationByCategory"]
    excluded_times = report["excludedLocalTimeByReason"]
    anomalies = report["durationAnomalies"]
    outcomes = report["matchOutcomes"]
    reasons = report["unmatchedReasons"]
    unknown = report["unknownAttribution"]
    attribution_stats = report.get("attributionStats", {})
    mode = report.get("mode", "enrich")

    def outcome_text(name: str) -> str:
        item = outcomes[name]
        return f"{name}={item['events']} ({item['ms']} ms)"

    def reason_text(name: str) -> str:
        item = reasons[name]
        return f"{name}={item['events']} ({item['ms']} ms)"

    def provenance_text(window: dict[str, Any]) -> str:
        artist_prov = window.get("provenance", {}).get("artist", {})
        residual = window.get("residual", {})

        def part(name: str) -> str:
            item = artist_prov.get(name, {"events": 0, "ms": 0})
            return f"{name}={item['events']} ({item['ms']} ms)"

        return (
            f"{part('library_exact')}; "
            f"{part('library_artist_consistent')}; "
            f"{part('daily_tracks_utc_date_title')}; "
            f"{part('music_library_snapshot')}; "
            f"{part('catalog_metadata')}; "
            f"residual={residual.get('events', 0)} ({residual.get('ms', 0)} ms)"
        )

    lines = [
        f"Mode: {mode}",
        f"Source file: {report['sourceFile']}",
        f"Rows scanned: {report['rowsScanned']}",
        (
            "AUDIO PLAY_END rows: "
            f"{report['audioPlayEndRows']} "
            f"(positive duration={report['positiveDurationRows']}, "
            f"{report['positiveDurationMs']} ms)"
        ),
        (
            f"Non-AUDIO PLAY_END rows: {report['nonAudioPlayEndRows']}; "
            f"other event rows: {report['otherRows']}"
        ),
        (
            "Included handoff rows: "
            f"{report['includedRows']} ({report['includedMs']} ms); "
            f"grouped rows={report['groupedRows']}; "
            f"distinct dates={report['distinctDates']}; "
            f"endDate={report['endDate']}"
        ),
        (
            "Excluded duration rows: "
            f"{report['excludedDurationRows']} "
            f"(zero={excluded_durations['zero']}, "
            f"negative={excluded_durations['negative']}, "
            f"non_integer={excluded_durations['non_integer']}, "
            f"non_numeric={excluded_durations['non_numeric']}, "
            f"non_finite={excluded_durations['non_finite']}, "
            f"blank={excluded_durations['blank']}; "
            f"negative_ms={report['excludedNegativeDurationMs']})"
        ),
        (
            "Excluded local-time rows: "
            f"{report['excludedLocalTimeRows']} ({report['excludedLocalTimeMs']} ms) "
            f"(missing_timestamp={excluded_times['missing_timestamp']}, "
            f"invalid_timestamp={excluded_times['invalid_timestamp']}, "
            f"missing_offset={excluded_times['missing_offset']}, "
            f"invalid_offset={excluded_times['invalid_offset']}, "
            f"out_of_range_offset={excluded_times['out_of_range_offset']})"
        ),
        (
            "Duration anomalies (included, uncapped): "
            f"over_24h={anomalies['over24hEvents']} ({anomalies['over24hMs']} ms); "
            f"over_7d={anomalies['over7dEvents']} ({anomalies['over7dMs']} ms); "
            f"over_media_duration={anomalies['overMediaDurationEvents']} "
            f"(excess {anomalies['overMediaDurationExcessMs']} ms; "
            f"compared={anomalies['mediaDurationComparedEvents']})"
        ),
        (
            "Match outcomes (positive-duration rows): "
            f"{outcome_text('unique')}; {outcome_text('ambiguous')}; "
            f"{outcome_text('unmatched')}"
        ),
        (
            "Unmatched reasons: "
            f"{reason_text('missing_title_or_album')}; "
            f"{reason_text('not_in_library')}"
        ),
        (
            "Unknown attribution retained: "
            f"unknown_artist={unknown['unknownArtistEvents']} "
            f"({unknown['unknownArtistMs']} ms); "
            f"unknown_genre={unknown['unknownGenreEvents']} "
            f"({unknown['unknownGenreMs']} ms)"
        ),
        (
            "Attribution provenance (included rows, all time): "
            + provenance_text(attribution_stats.get("allTime", {}))
        ),
        (
            "Attribution provenance (included rows, last 30 days): "
            + provenance_text(attribution_stats.get("last30Days", {}))
        ),
    ]
    if output_path is not None:
        lines.append(f"Wrote {output_path}")
    if report_path is not None:
        lines.append(f"Wrote {report_path}")
    return "\n".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Build the local grouped dashboard JSON handoff from an Apple Music "
            "Activity export (read-only, standard library, no network)."
        )
    )
    parser.add_argument(
        "--input",
        default=DEFAULT_INPUT,
        help=(
            "Extracted export root or Apple Music Activity folder "
            "(default: temp; searched recursively)."
        ),
    )
    parser.add_argument(
        "--output",
        default=DEFAULT_OUTPUT,
        help=(
            "Private output JSON path, written atomically "
            "(default: analysis/local/dashboard.json)."
        ),
    )
    parser.add_argument(
        "--report",
        default=None,
        help=(
            "Private aggregate provenance/reason sidecar JSON path, written "
            "atomically (default: <output>-report.json next to --output)."
        ),
    )
    parser.add_argument(
        "--days-output",
        default=None,
        metavar="PATH",
        help=(
            "Optional private per-day title-level detail JSON path, written "
            "atomically (for example analysis/local/days.json)."
        ),
    )
    parser.add_argument(
        "--duckdb-output",
        default=None,
        metavar="PATH",
        help=(
            "Optional private versioned DuckDB snapshot path (for example "
            "analysis/local/listening.duckdb), built from normalized events "
            "and Daily Tracks counts."
        ),
    )
    parser.add_argument(
        "--baseline",
        action="store_true",
        help=(
            "Disable artist recovery and use the exact library baseline only "
            "(default: enrich with conservative recovery)."
        ),
    )
    parser.add_argument(
        "--music-library",
        default=None,
        metavar="PATH",
        help=(
            "Optional local music-library snapshot v1 JSON used after Daily "
            "Tracks recovery to fill missing artist/genre fields."
        ),
    )
    parser.add_argument(
        "--music-duration-tolerance-ms", type=int, default=0,
        help="Allow 0–1000 ms difference in full media duration for local Music matches (default 0).",
    )
    parser.add_argument(
        "--catalog-metadata",
        default=None,
        metavar="PATH",
        help=(
            "Optional catalog metadata file loaded lazily via "
            "catalog_metadata.load(path) after local recovery."
        ),
    )
    parser.add_argument("--itunes-cache", metavar="PATH",
                        help="Fill gaps offline using an existing US iTunes Lookup cache")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    builder = None
    try:
        from amstats.storage import export_cache, duckdb_snapshot

        destination = Path(args.output)
        report_destination = Path(
            args.report if args.report is not None else report_path_for(args.output)
        )
        days_destination = (
            Path(args.days_output) if args.days_output is not None else None
        )
        duckdb_destination = (
            Path(args.duckdb_output) if args.duckdb_output is not None else None
        )
        cache_version = 2
        cache_names = ["dashboard", "report", "days", "duckdb", "stdout"]
        key = None
        try:
            activity_dir = locate_activity_dir(args.input)
            inputs: list[tuple[str, Any]] = [
                ("play_activity", activity_dir / library.PLAY_ACTIVITY_CSV),
                ("tracks", activity_dir / library.TRACKS_ZIP),
                ("playlists", activity_dir / library.PLAYLISTS_ZIP),
                ("daily_tracks", activity_dir / library.DAILY_TRACKS_CSV),
            ]
            if args.music_library is not None:
                inputs.append(("music_library", args.music_library))
            if args.catalog_metadata is not None:
                inputs.append(("catalog_metadata", args.catalog_metadata))
            if args.itunes_cache is not None:
                inputs.append(("itunes_cache", args.itunes_cache))
            modules = [sys.modules[__name__], library, music_metadata, duckdb_snapshot]
            for optional_name in ("catalog_metadata", "itunes_metadata"):
                optional_module = sys.modules.get(optional_name)
                if optional_module is not None:
                    modules.append(optional_module)
            key = export_cache.compute_key(
                "dashboard",
                cache_version,
                inputs=inputs,
                options=vars(args),
                modules=modules,
            )
            file_destinations = (
                {"duckdb": duckdb_destination}
                if duckdb_destination is not None
                else {}
            )
            cached = export_cache.restore_cached_files(
                "dashboard",
                cache_version,
                key,
                cache_names,
                file_destinations,
            )
            if cached is not None:
                export_cache.write_atomic_bytes(destination, cached["dashboard"])
                export_cache.write_atomic_bytes(
                    report_destination, cached["report"]
                )
                if days_destination is not None:
                    export_cache.write_atomic_bytes(
                        days_destination, cached["days"]
                    )
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        days_grouped: dict[str, dict[tuple[Any, ...], int]] | None = None
        if args.days_output is not None:
            days_grouped = {}
        event_callback = None
        if duckdb_destination is not None:
            builder = duckdb_snapshot.SnapshotDatabase(duckdb_destination)
            event_callback = builder.add_event
        payload, report = analyze_export(
            args.input,
            enrich=not args.baseline,
            music_library_path=args.music_library,
            music_duration_tolerance_ms=args.music_duration_tolerance_ms,
            catalog_metadata_path=args.catalog_metadata,
            itunes_cache=args.itunes_cache,
            days_grouped=days_grouped,
            event_callback=event_callback,
        )
        report_output = (
            args.report if args.report is not None else report_path_for(args.output)
        )
        outputs: list[tuple[str | os.PathLike[str], dict[str, Any]]] = [
            (args.output, payload),
            (report_output, build_report_sidecar(report)),
        ]
        if args.days_output is not None or builder is not None:
            activity_dir = locate_activity_dir(args.input)
            day_records, day_stats, day_coverage = (
                duckdb_snapshot.load_daily_tracks_records(
                    activity_dir / library.DAILY_TRACKS_CSV
                )
            )
            if builder is not None:
                builder.add_daily_tracks(day_records, day_stats, day_coverage)
            if args.days_output is not None:
                outputs.append(
                    (
                        args.days_output,
                        build_days_payload(
                            days_grouped or {},
                            day_play_counts=duckdb_snapshot.counts_by_key(day_records),
                            play_coverage=day_stats,
                        ),
                    )
                )
        if builder is not None:
            builder.close()
        destination, report_destination, *extra_destinations = write_json_outputs_atomic(
            outputs
        )
        days_destination = extra_destinations[0] if extra_destinations else None
        if builder is not None:
            builder.publish()
            builder = None
        summary = format_summary(report, destination, report_destination)
        if days_destination is not None:
            summary += f"\nWrote {days_destination}"
        if duckdb_destination is not None:
            summary += f"\nWrote {duckdb_destination}"
        stdout_text = summary + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            cached_payload = {
                "dashboard": Path(destination).read_bytes(),
                "report": Path(report_destination).read_bytes(),
                "days": (
                    Path(days_destination).read_bytes()
                    if days_destination is not None
                    else b""
                ),
                "stdout": stdout_text.encode("utf-8"),
            }
            source_paths: dict[str, str | os.PathLike[str]] = {}
            if duckdb_destination is not None:
                source_paths["duckdb"] = duckdb_destination
            else:
                cached_payload["duckdb"] = b""
            export_cache.store_cached(
                "dashboard",
                cache_version,
                key,
                cached_payload,
                source_paths=source_paths,
            )
        return 0
    except DashboardError as exc:
        if builder is not None:
            builder.abort()
        print(f"Dashboard build failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:  # Avoid echoing raw values or paths from unexpected errors.
        if builder is not None:
            builder.abort()
        print(f"Dashboard build failed: {type(exc).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
