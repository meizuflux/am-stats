#!/usr/bin/env python3
"""Descriptive baseline analysis of an Apple Music Play Activity export.

The script streams the CSV, records audit aggregates, and writes private outputs
to an ignored location (analysis/local/history.json and history.md by default).
It intentionally never prints personal records, identifiers, or track/album names
to stdout; aggregate summary figures only are printed to the console.

Run from the repository root:
    uv run --project analysis python -m amstats.metrics.history
    uv run --project analysis python -m amstats.metrics.history --input temp --output-prefix analysis/local/history
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parents[2]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats import common
from amstats.storage import private_io
import re
import statistics
import sys
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any, Iterable
from dataclasses import dataclass, field

CSV_NAME = "Apple Music Play Activity.csv"
DEFAULT_INPUT = "temp"
DEFAULT_TOP_N = 20
SCHEMA_VERSION = 1

MAX_ABS_OFFSET_SECONDS = 14 * 3600
DAY_MS = 86_400_000
WEEK_MS = 7 * DAY_MS
HOUR_MS = 3_600_000

WEEKDAYS = (
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
)

DURATION_BUCKET_ORDER = (
    "positive_integer",
    "zero",
    "negative",
    "missing",
    "non_integer",
    "non_finite",
    "non_numeric",
)

REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Event ID",
    "Song Name",
    "Album Name",
    "Media Duration In Milliseconds",
)

CRITICAL_FIELDS = REQUIRED_COLUMNS

SEGMENT_ORDER = (
    "completion",
    "skips",
    "manual_selection",
    "pause_or_suspend",
    "scrub",
    "other",
)

SEGMENT_DEFINITIONS = {
    "completion": ["NATURAL_END_OF_TRACK"],
    "skips": ["TRACK_SKIPPED_FORWARDS", "TRACK_SKIPPED_BACKWARDS"],
    "manual_selection": ["MANUALLY_SELECTED_PLAYBACK_OF_A_DIFF_ITEM"],
    "pause_or_suspend": ["PLAYBACK_MANUALLY_PAUSED", "PLAYBACK_SUSPENDED"],
    "scrub": ["SCRUB_BEGIN"],
    "other": [
        "OTHER",
        "NOT_APPLICABLE",
        "EXITED_APPLICATION",
        "FAILED_TO_LOAD",
    ],
}

REASON_TO_SEGMENT = {
    reason: segment
    for segment, reasons in SEGMENT_DEFINITIONS.items()
    for reason in reasons
}


class HistoryError(Exception):
    """Expected, user-facing analysis error without raw row content."""


def find_activity_csv(input_path: str | os.PathLike[str]) -> Path:
    """Resolve an explicit CSV file or locate CSV_NAME recursively under a directory."""
    path = Path(input_path)
    if not path.exists():
        raise HistoryError(f"Input path does not exist: {path}")
    if path.is_file():
        return path
    if not path.is_dir():
        raise HistoryError(f"Input path is neither a file nor a directory: {path}")

    matches: list[Path] = []
    for root, dirs, files in os.walk(path):
        dirs.sort()
        for name in sorted(files):
            if name.casefold() == CSV_NAME.casefold():
                matches.append(Path(root) / name)

    if not matches:
        raise HistoryError(
            f"Could not locate '{CSV_NAME}' recursively under {path}"
        )
    if len(matches) > 1:
        raise HistoryError(
            f"Found {len(matches)} copies of '{CSV_NAME}' under {path}; "
            "pass a single CSV file or a narrower directory"
        )
    return matches[0]


def classify_duration_ms(raw: str | None) -> tuple[str, int | None]:
    """Classify a Play/Media Duration Milliseconds cell.

    Returns (bucket, integer value). Value is populated for integer-valued
    inputs, including negative and zero values; it is None for blanks,
    non-numeric, non-finite, and fractional values.
    """
    text = (raw or "").strip()
    if not text:
        return "missing", None
    if text.isascii():
        if text.isdigit():
            value = int(text)
            if value == 0:
                return "zero", value
            return "positive_integer", value
        if len(text) > 1 and text[0] in "+-" and text[1:].isdigit():
            value = int(text)
            if value < 0:
                return "negative", value
            if value == 0:
                return "zero", value
            return "positive_integer", value
    try:
        dec = Decimal(text)
    except (InvalidOperation, ValueError):
        return "non_numeric", None
    if not dec.is_finite():
        return "non_finite", None
    if dec != dec.to_integral_value():
        return "non_integer", None
    try:
        value = int(dec)
    except (OverflowError, ValueError):
        return "non_numeric", None
    if value < 0:
        return "negative", value
    if value == 0:
        return "zero", value
    return "positive_integer", value


def parse_utc_timestamp(raw: str | None) -> tuple[str, datetime | None]:
    """Parse Event Start Timestamp as naive UTC; return (status, datetime)."""
    text = (raw or "").strip()
    if not text:
        return "missing", None
    try:
        iso_text = text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
        parsed = datetime.fromisoformat(iso_text)
    except (TypeError, ValueError):
        return "invalid", None
    if parsed.tzinfo is None:
        return "invalid", None
    utc_dt = parsed.astimezone(timezone.utc).replace(tzinfo=None)
    return "ok", utc_dt


def classify_offset(raw: str | None) -> tuple[str, int | None]:
    """Classify UTC Offset In Seconds.

    Valid offsets are integer seconds in [-14h, +14h]. Missing, non-integer,
    and out-of-range offsets are audited separately and excluded from local
    time conversions.
    """
    text = (raw or "").strip()
    if not text:
        return "missing", None
    digits = text[1:] if text[0] in "+-" else text
    if not (digits.isascii() and digits.isdigit()):
        return "invalid", None
    seconds = int(text)
    if abs(seconds) > MAX_ABS_OFFSET_SECONDS:
        return "out_of_range", seconds
    return "valid", seconds


def to_local_datetime(utc_dt: datetime, offset_seconds: int) -> datetime:
    """Convert naive UTC datetime to naive local datetime using signed offset."""
    return utc_dt + timedelta(seconds=offset_seconds)


def _format_datetime(dt: datetime | None, utc_suffix: bool = False) -> str | None:
    if dt is None:
        return None
    base = dt.strftime("%Y-%m-%dT%H:%M:%S")
    if dt.microsecond:
        base += "." + f"{dt.microsecond:06d}".rstrip("0")
    if utc_suffix:
        base += "Z"
    return base


def _nearest_rank(sorted_values: list[int], permille: int) -> int | None:
    if not sorted_values:
        return None
    rank = max(1, (permille * len(sorted_values) + 999) // 1000)
    return sorted_values[min(rank, len(sorted_values)) - 1]


def summarize_values(values: Iterable[int]) -> dict[str, Any]:
    vals = sorted(values)
    count = len(vals)
    if not count:
        return {
            "count": 0,
            "sum_ms": 0,
            "min_ms": None,
            "median_ms": None,
            "p90_ms": None,
            "p99_ms": None,
            "p999_ms": None,
            "max_ms": None,
            "mean_ms": None,
            "quantile_method": "statistics.median for median; nearest-rank for p90/p99/p999",
        }
    total = sum(vals)
    try:
        median = statistics.median(vals)
        if isinstance(median, float):
            median = round(median, 3)
    except OverflowError:
        # Extremely large integers cannot be converted to float for the even
        # count midpoint; keep an integer median instead of crashing.
        middle = count // 2
        if count % 2:
            median = vals[middle]
        else:
            median = (vals[middle - 1] + vals[middle]) // 2
    try:
        mean_ms: int | float = round(total / count, 3)
    except OverflowError:
        mean_ms = total // count
    return {
        "count": count,
        "sum_ms": total,
        "min_ms": vals[0],
        "median_ms": median,
        "p90_ms": _nearest_rank(vals, 900),
        "p99_ms": _nearest_rank(vals, 990),
        "p999_ms": _nearest_rank(vals, 999),
        "max_ms": vals[-1],
        "mean_ms": mean_ms,
        "quantile_method": "statistics.median for median; nearest-rank for p90/p99/p999",
    }


def _new_bucket() -> dict[str, Any]:
    return {"rows": 0, "sum_ms": 0, "dates": set()}


def _add_to_bucket(
    bucket: dict[str, Any], duration_ms: int, local_date: str
) -> None:
    bucket["rows"] += 1
    bucket["sum_ms"] += duration_ms
    bucket["dates"].add(local_date)


def _finalize_bucket(
    bucket: dict[str, Any], total_ms: int
) -> dict[str, Any]:
    return {
        "rows": bucket["rows"],
        "sum_ms": bucket["sum_ms"],
        "hours": round(bucket["sum_ms"] / HOUR_MS, 6),
        "pct_of_total_ms": common.pct_ratio(bucket["sum_ms"], total_ms),
        "active_days": len(bucket["dates"]),
    }


def _context_label(raw: str | None) -> str:
    value = (raw or "").strip()
    return value if value else "(empty)"


def _new_context_stat() -> dict[str, Any]:
    return {
        "all_rows": 0,
        "buckets": Counter(),
        "qualifying_rows": 0,
        "sum_ms": 0,
        "durations": [],
        "dates": set(),
    }


def _finalize_context_store(
    store: dict[str, dict[str, Any]], total_qualifying_ms: int
) -> dict[str, Any]:
    ordered = sorted(
        store.items(),
        key=lambda item: (-item[1]["sum_ms"], -item[1]["all_rows"], item[0]),
    )
    output: dict[str, Any] = {}
    for key, stat in ordered:
        summary = summarize_values(stat["durations"])
        output[key] = {
            "audio_play_end_rows": stat["all_rows"],
            "qualifying_rows": stat["qualifying_rows"],
            "excluded_non_positive_or_invalid_rows": stat["all_rows"]
            - stat["qualifying_rows"],
            "duration_buckets": {
                bucket: stat["buckets"].get(bucket, 0)
                for bucket in DURATION_BUCKET_ORDER
            },
            "sum_ms": stat["sum_ms"],
            "hours": round(stat["sum_ms"] / HOUR_MS, 6),
            "pct_of_total_qualifying_ms": common.pct_ratio(stat["sum_ms"], total_qualifying_ms),
            "mean_ms": (
                round(stat["sum_ms"] / stat["qualifying_rows"], 3)
                if stat["qualifying_rows"]
                else None
            ),
            "median_ms": summary["median_ms"],
            "active_days": len(stat["dates"]),
        }
    return output


def _peak_local_hour(store: dict[str, Any]) -> dict[str, Any] | None:
    candidates = [
        (key, info)
        for key, info in store.items()
        if info["rows"] > 0 and info["sum_ms"] > 0
    ]
    if not candidates:
        return None
    key, info = sorted(
        candidates, key=lambda item: (-item[1]["sum_ms"], item[0])
    )[0]
    return {
        "hour": key,
        "sum_ms": info["sum_ms"],
        "rows": info["rows"],
        "pct_of_total_ms": info["pct_of_total_ms"],
    }


def _sorted_counts(counter: Counter[str]) -> dict[str, int]:
    return {
        key: count
        for key, count in sorted(counter.items(), key=lambda kv: (-kv[1], kv[0]))
    }


@dataclass
class _CsvColumns:
    header: list[str]
    ncols: int
    col_index: dict[str, int]
    i_event: int
    i_media: int
    i_start: int
    i_offset: int
    i_duration: int
    i_reason: int
    i_event_id: int
    i_song: int
    i_album: int
    i_media_duration: int
    i_item: int | None
    i_container: int | None
    i_container_origin: int | None


def _parse_columns(header: list[str]) -> _CsvColumns:
    ncols = len(header)
    col_index = {name: idx for idx, name in enumerate(header)}
    missing_required = [name for name in REQUIRED_COLUMNS if name not in col_index]
    if missing_required:
        raise HistoryError(
            "Missing required CSV column(s): " + ", ".join(missing_required)
        )
    return _CsvColumns(
        header=header,
        ncols=ncols,
        col_index=col_index,
        i_event=col_index["Event Type"],
        i_media=col_index["Media Type"],
        i_start=col_index["Event Start Timestamp"],
        i_offset=col_index["UTC Offset In Seconds"],
        i_duration=col_index["Play Duration Milliseconds"],
        i_reason=col_index["End Reason Type"],
        i_event_id=col_index["Event ID"],
        i_song=col_index["Song Name"],
        i_album=col_index["Album Name"],
        i_media_duration=col_index["Media Duration In Milliseconds"],
        i_item=col_index.get("Item Type"),
        i_container=col_index.get("Container Type"),
        i_container_origin=col_index.get("Container Origin Type"),
    )


def _new_duration_stat() -> dict[str, Any]:
    return {
        "rows": 0,
        "positive_integer": 0,
        "zero": 0,
        "negative": 0,
        "missing": 0,
        "non_integer": 0,
        "non_finite": 0,
        "non_numeric": 0,
        "positive_sum_ms": 0,
    }


def _new_duration_stat_store() -> dict[str, dict[str, Any]]:
    return defaultdict(_new_duration_stat)


def _new_fixed_buckets(keys: Iterable[str]) -> dict[str, dict[str, Any]]:
    return {key: _new_bucket() for key in keys}


def _new_month_buckets() -> dict[str, dict[str, Any]]:
    return _new_fixed_buckets(f"{month:02d}" for month in range(1, 13))


def _new_weekday_buckets() -> dict[str, dict[str, Any]]:
    return _new_fixed_buckets(WEEKDAYS)


def _new_hour_buckets() -> dict[str, dict[str, Any]]:
    return _new_fixed_buckets(f"{hour:02d}" for hour in range(24))


@dataclass
class _HistoryAccumulator:
    rows_scanned: int = 0
    malformed_rows: int = 0
    missing_counts: list[int] = field(default_factory=list)
    missing_cell_total: int = 0

    event_type_counts: Counter[str] = field(default_factory=Counter)
    media_type_counts: Counter[str] = field(default_factory=Counter)
    event_media_counts: Counter[str] = field(default_factory=Counter)
    end_reason_type_counts: Counter[str] = field(default_factory=Counter)
    end_reason_by_event_media: Counter[str] = field(default_factory=Counter)
    item_type_counts: Counter[str] = field(default_factory=Counter)
    container_type_counts: Counter[str] = field(default_factory=Counter)

    missing_timestamp_rows: int = 0
    invalid_timestamp_rows: int = 0
    valid_timestamp_rows: int = 0
    utc_min: datetime | None = None
    utc_max: datetime | None = None
    local_all_min: datetime | None = None
    local_all_max: datetime | None = None
    local_all_valid_rows: int = 0

    missing_offset_rows: int = 0
    invalid_offset_rows: int = 0
    out_of_range_offset_rows: int = 0
    offset_distribution: Counter[str] = field(default_factory=Counter)
    offset_qualifying_distribution: Counter[str] = field(default_factory=Counter)

    by_utc_year: dict[str, dict[str, Any]] = field(default_factory=dict)

    seen_event_ids: set[str] = field(default_factory=set)
    missing_event_id_rows: int = 0
    duplicate_event_id_counts: dict[str, int] = field(default_factory=dict)
    seen_row_hashes: set[bytes] = field(default_factory=set)
    exact_duplicate_extra_rows: int = 0

    all_duration_by_event_media: dict[str, dict[str, Any]] = field(
        default_factory=_new_duration_stat_store
    )

    audio_play_end_total_rows: int = 0
    non_audio_play_end_rows: int = 0
    ap_buckets: Counter[str] = field(default_factory=Counter)
    ap_negative_sum_ms: int = 0
    ap_negative_min_ms: int | None = None

    reason_stats: dict[str, dict[str, Any]] = field(default_factory=dict)
    container_context_stats: dict[str, dict[str, Any]] = field(default_factory=dict)
    container_origin_stats: dict[str, dict[str, Any]] = field(default_factory=dict)
    qualifying_rows: int = 0
    qualifying_sum_ms: int = 0
    audio_positive_values: list[int] = field(default_factory=list)

    local_valid_qualifying_rows: int = 0
    local_valid_qualifying_ms: int = 0
    local_valid_gt24_rows: int = 0
    local_valid_gt24_sum_ms: int = 0
    local_excluded_rows: int = 0
    local_excluded_ms: int = 0
    local_excluded_by_reason: dict[str, dict[str, int]] = field(
        default_factory=lambda: {
            "missing_or_invalid_timestamp": {"rows": 0, "sum_ms": 0},
            "missing_or_invalid_offset": {"rows": 0, "sum_ms": 0},
        }
    )
    local_date_differs_rows: int = 0
    local_year_differs_rows: int = 0
    local_qual_min: datetime | None = None
    local_qual_max: datetime | None = None

    gt24_count: int = 0
    gt24_sum_ms: int = 0
    gt24_by_reason: Counter[str] = field(default_factory=Counter)
    gt7d_count: int = 0
    gt7d_sum_ms: int = 0

    media_duration_buckets_qualifying: Counter[str] = field(default_factory=Counter)
    gt_media_count: int = 0
    gt_media_excess_sum_ms: int = 0
    gt_media_by_reason: Counter[str] = field(default_factory=Counter)
    eq_media_count: int = 0
    lt_media_count: int = 0

    pair_stats: dict[tuple[str, str], list[Any]] = field(default_factory=dict)
    pair_eligible_rows: int = 0
    pair_eligible_ms: int = 0
    pair_excluded_rows: int = 0
    pair_excluded_ms: int = 0

    all_active_dates: set[str] = field(default_factory=set)
    year_local: dict[str, dict[str, Any]] = field(default_factory=dict)
    year_month_local: dict[str, dict[str, Any]] = field(default_factory=dict)
    month_local: dict[str, dict[str, Any]] = field(default_factory=_new_month_buckets)
    weekday_local: dict[str, dict[str, Any]] = field(default_factory=_new_weekday_buckets)
    hour_local: dict[str, dict[str, Any]] = field(default_factory=_new_hour_buckets)
    hour_local_excl_gt24: dict[str, dict[str, Any]] = field(
        default_factory=_new_hour_buckets
    )


def _normalize_csv_row(
    raw_row: list[str], ncols: int
) -> tuple[list[str], bool]:
    if len(raw_row) != ncols:
        if len(raw_row) < ncols:
            return raw_row + [""] * (ncols - len(raw_row)), True
        return raw_row[:ncols], True
    return raw_row, False


def _audit_missing_cells(acc: _HistoryAccumulator, row: list[str]) -> None:
    row_missing = 0
    for idx, value in enumerate(row):
        if not value or (value[0].isspace() and not value.strip()):
            acc.missing_counts[idx] += 1
            row_missing += 1
    acc.missing_cell_total += row_missing


def _audit_row_hash(acc: _HistoryAccumulator, row: list[str]) -> None:
    digest = hashlib.sha256(
        "\x1f".join(row).encode("utf-8", "surrogatepass")
    ).digest()
    if digest in acc.seen_row_hashes:
        acc.exact_duplicate_extra_rows += 1
    else:
        acc.seen_row_hashes.add(digest)


def _audit_event_type_counts(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    event_type: str,
    media_type: str,
    end_reason: str,
) -> None:
    acc.event_type_counts[event_type] += 1
    acc.media_type_counts[media_type] += 1
    acc.event_media_counts[f"{event_type}|{media_type}"] += 1
    acc.end_reason_type_counts[end_reason] += 1
    acc.end_reason_by_event_media[
        f"{event_type}|{media_type}|{end_reason}"
    ] += 1
    if columns.i_item is not None:
        acc.item_type_counts[row[columns.i_item].strip()] += 1
    if columns.i_container is not None:
        acc.container_type_counts[row[columns.i_container].strip()] += 1


def _audit_event_id(acc: _HistoryAccumulator, event_id: str) -> None:
    if not event_id:
        acc.missing_event_id_rows += 1
    elif event_id in acc.seen_event_ids:
        acc.duplicate_event_id_counts[event_id] = (
            acc.duplicate_event_id_counts.get(event_id, 1) + 1
        )
    else:
        acc.seen_event_ids.add(event_id)


def _audit_duration_bucket(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    event_media_key: str,
) -> tuple[str, int | None]:
    duration_bucket, duration_value = classify_duration_ms(
        row[columns.i_duration]
    )
    duration_stat = acc.all_duration_by_event_media[event_media_key]
    duration_stat["rows"] += 1
    duration_stat[duration_bucket] += 1
    if duration_bucket == "positive_integer":
        duration_stat["positive_sum_ms"] += duration_value or 0
    return duration_bucket, duration_value


def _audit_timestamp(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    event_type: str,
    media_type: str,
) -> tuple[str, datetime | None]:
    timestamp_status, utc_dt = parse_utc_timestamp(row[columns.i_start])
    if timestamp_status == "missing":
        acc.missing_timestamp_rows += 1
    elif timestamp_status == "invalid":
        acc.invalid_timestamp_rows += 1
    else:
        acc.valid_timestamp_rows += 1
        assert utc_dt is not None
        if acc.utc_min is None or utc_dt < acc.utc_min:
            acc.utc_min = utc_dt
        if acc.utc_max is None or utc_dt > acc.utc_max:
            acc.utc_max = utc_dt
        year_key = str(utc_dt.year)
        year_info = acc.by_utc_year.get(year_key)
        if year_info is None:
            year_info = {
                "rows": 0,
                "event_type_counts": Counter(),
                "audio_play_end_rows": 0,
                "first_utc": None,
                "last_utc": None,
            }
            acc.by_utc_year[year_key] = year_info
        year_info["rows"] += 1
        year_info["event_type_counts"][event_type] += 1
        if event_type == "PLAY_END" and media_type == "AUDIO":
            year_info["audio_play_end_rows"] += 1
        if year_info["first_utc"] is None or utc_dt < year_info["first_utc"]:
            year_info["first_utc"] = utc_dt
        if year_info["last_utc"] is None or utc_dt > year_info["last_utc"]:
            year_info["last_utc"] = utc_dt
    return timestamp_status, utc_dt


def _audit_offset(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    utc_dt: datetime | None,
) -> tuple[str, int | None, datetime | None]:
    offset_status, offset_seconds = classify_offset(row[columns.i_offset])
    local_dt_row: datetime | None = None
    if offset_status == "missing":
        acc.missing_offset_rows += 1
    elif offset_status == "invalid":
        acc.invalid_offset_rows += 1
    elif offset_status == "out_of_range":
        acc.out_of_range_offset_rows += 1
    else:
        assert offset_seconds is not None
        acc.offset_distribution[str(offset_seconds)] += 1
        if utc_dt is not None:
            local_dt_row = to_local_datetime(utc_dt, offset_seconds)
            acc.local_all_valid_rows += 1
            if acc.local_all_min is None or local_dt_row < acc.local_all_min:
                acc.local_all_min = local_dt_row
            if acc.local_all_max is None or local_dt_row > acc.local_all_max:
                acc.local_all_max = local_dt_row
    return offset_status, offset_seconds, local_dt_row


def _get_context_stat(
    store: dict[str, dict[str, Any]], label: str
) -> dict[str, Any]:
    stat = store.get(label)
    if stat is None:
        stat = _new_context_stat()
        store[label] = stat
    return stat


def _audit_audio_play_end_context(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    duration_bucket: str,
    end_reason: str,
) -> tuple[dict[str, Any], dict[str, Any] | None, dict[str, Any]]:
    acc.audio_play_end_total_rows += 1
    container_type_label = (
        _context_label(row[columns.i_container])
        if columns.i_container is not None
        else "(column_missing)"
    )
    container_origin_label = (
        _context_label(row[columns.i_container_origin])
        if columns.i_container_origin is not None
        else None
    )
    ct_stat = _get_context_stat(acc.container_context_stats, container_type_label)
    ct_stat["all_rows"] += 1
    ct_stat["buckets"][duration_bucket] += 1
    co_stat: dict[str, Any] | None = None
    if container_origin_label is not None:
        co_stat = _get_context_stat(acc.container_origin_stats, container_origin_label)
        co_stat["all_rows"] += 1
        co_stat["buckets"][duration_bucket] += 1

    reason_stat = acc.reason_stats.get(end_reason)
    if reason_stat is None:
        reason_stat = {
            "total_rows": 0,
            "buckets": Counter(),
            "qualifying_rows": 0,
            "sum_ms": 0,
            "durations": [],
        }
        acc.reason_stats[end_reason] = reason_stat
    reason_stat["total_rows"] += 1
    reason_stat["buckets"][duration_bucket] += 1
    acc.ap_buckets[duration_bucket] += 1
    return ct_stat, co_stat, reason_stat


def _record_local_breakdown(
    acc: _HistoryAccumulator,
    *,
    local_dt_row: datetime | None,
    utc_dt: datetime | None,
    duration_value: int,
    ct_stat: dict[str, Any],
    co_stat: dict[str, Any] | None,
) -> str | None:
    if utc_dt is not None and local_dt_row is not None:
        acc.local_valid_qualifying_rows += 1
        acc.local_valid_qualifying_ms += duration_value
        if acc.local_qual_min is None or local_dt_row < acc.local_qual_min:
            acc.local_qual_min = local_dt_row
        if acc.local_qual_max is None or local_dt_row > acc.local_qual_max:
            acc.local_qual_max = local_dt_row
        local_date = local_dt_row.date().isoformat()
        acc.all_active_dates.add(local_date)
        ct_stat["dates"].add(local_date)
        if co_stat is not None:
            co_stat["dates"].add(local_date)
        year_key = str(local_dt_row.year)
        if year_key not in acc.year_local:
            acc.year_local[year_key] = _new_bucket()
        _add_to_bucket(acc.year_local[year_key], duration_value, local_date)
        ym_key = f"{local_dt_row.year:04d}-{local_dt_row.month:02d}"
        if ym_key not in acc.year_month_local:
            acc.year_month_local[ym_key] = _new_bucket()
        _add_to_bucket(acc.year_month_local[ym_key], duration_value, local_date)
        month_key = f"{local_dt_row.month:02d}"
        _add_to_bucket(acc.month_local[month_key], duration_value, local_date)
        weekday_key = WEEKDAYS[local_dt_row.weekday()]
        _add_to_bucket(acc.weekday_local[weekday_key], duration_value, local_date)
        hour_key = f"{local_dt_row.hour:02d}"
        _add_to_bucket(acc.hour_local[hour_key], duration_value, local_date)
        if duration_value <= DAY_MS:
            _add_to_bucket(
                acc.hour_local_excl_gt24[hour_key],
                duration_value,
                local_date,
            )
        else:
            acc.local_valid_gt24_rows += 1
            acc.local_valid_gt24_sum_ms += duration_value
        if local_date != utc_dt.date().isoformat():
            acc.local_date_differs_rows += 1
        if local_dt_row.year != utc_dt.year:
            acc.local_year_differs_rows += 1
        return local_date

    acc.local_excluded_rows += 1
    acc.local_excluded_ms += duration_value
    exclusion_key = (
        "missing_or_invalid_timestamp"
        if utc_dt is None
        else "missing_or_invalid_offset"
    )
    acc.local_excluded_by_reason[exclusion_key]["rows"] += 1
    acc.local_excluded_by_reason[exclusion_key]["sum_ms"] += duration_value
    return None


def _record_duration_extremes(
    acc: _HistoryAccumulator, duration_value: int, end_reason: str
) -> None:
    if duration_value > DAY_MS:
        acc.gt24_count += 1
        acc.gt24_sum_ms += duration_value
        acc.gt24_by_reason[end_reason] += 1
    if duration_value > WEEK_MS:
        acc.gt7d_count += 1
        acc.gt7d_sum_ms += duration_value


def _record_media_duration_comparison(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    duration_value: int,
    end_reason: str,
) -> None:
    media_bucket, media_value = classify_duration_ms(
        row[columns.i_media_duration]
    )
    acc.media_duration_buckets_qualifying[media_bucket] += 1
    if media_bucket == "positive_integer":
        assert media_value is not None
        if duration_value > media_value:
            acc.gt_media_count += 1
            acc.gt_media_excess_sum_ms += duration_value - media_value
            acc.gt_media_by_reason[end_reason] += 1
        elif duration_value == media_value:
            acc.eq_media_count += 1
        else:
            acc.lt_media_count += 1


def _record_pair_stats(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    duration_value: int,
    local_date: str | None,
) -> None:
    song = row[columns.i_song].strip()
    album = row[columns.i_album].strip()
    if song and album:
        acc.pair_eligible_rows += 1
        acc.pair_eligible_ms += duration_value
        pair = acc.pair_stats.get((song, album))
        if pair is None:
            pair = [0, 0, set()]
            acc.pair_stats[(song, album)] = pair
        pair[0] += duration_value
        pair[1] += 1
        if local_date is not None:
            pair[2].add(local_date)
    else:
        acc.pair_excluded_rows += 1
        acc.pair_excluded_ms += duration_value


def _record_qualifying_audio_play_end(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    *,
    duration_value: int,
    offset_status: str,
    offset_seconds: int | None,
    utc_dt: datetime | None,
    local_dt_row: datetime | None,
    end_reason: str,
    ct_stat: dict[str, Any],
    co_stat: dict[str, Any] | None,
    reason_stat: dict[str, Any],
) -> None:
    acc.qualifying_rows += 1
    acc.qualifying_sum_ms += duration_value
    acc.audio_positive_values.append(duration_value)
    reason_stat["qualifying_rows"] += 1
    reason_stat["sum_ms"] += duration_value
    reason_stat["durations"].append(duration_value)
    ct_stat["qualifying_rows"] += 1
    ct_stat["sum_ms"] += duration_value
    ct_stat["durations"].append(duration_value)
    if co_stat is not None:
        co_stat["qualifying_rows"] += 1
        co_stat["sum_ms"] += duration_value
        co_stat["durations"].append(duration_value)

    if offset_status == "valid" and offset_seconds is not None:
        acc.offset_qualifying_distribution[str(offset_seconds)] += 1

    local_date = _record_local_breakdown(
        acc,
        local_dt_row=local_dt_row,
        utc_dt=utc_dt,
        duration_value=duration_value,
        ct_stat=ct_stat,
        co_stat=co_stat,
    )
    _record_duration_extremes(acc, duration_value, end_reason)
    _record_media_duration_comparison(
        acc, columns, row, duration_value, end_reason
    )
    _record_pair_stats(acc, columns, row, duration_value, local_date)


def _process_audio_play_end_row(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    row: list[str],
    *,
    duration_bucket: str,
    duration_value: int | None,
    end_reason: str,
    offset_status: str,
    offset_seconds: int | None,
    utc_dt: datetime | None,
    local_dt_row: datetime | None,
) -> None:
    ct_stat, co_stat, reason_stat = _audit_audio_play_end_context(
        acc, columns, row, duration_bucket, end_reason
    )
    if duration_bucket == "negative":
        assert duration_value is not None
        acc.ap_negative_sum_ms += duration_value
        if acc.ap_negative_min_ms is None or duration_value < acc.ap_negative_min_ms:
            acc.ap_negative_min_ms = duration_value
    elif duration_bucket == "positive_integer":
        assert duration_value is not None
        _record_qualifying_audio_play_end(
            acc,
            columns,
            row,
            duration_value=duration_value,
            offset_status=offset_status,
            offset_seconds=offset_seconds,
            utc_dt=utc_dt,
            local_dt_row=local_dt_row,
            end_reason=end_reason,
            ct_stat=ct_stat,
            co_stat=co_stat,
            reason_stat=reason_stat,
        )


def _process_csv_row(
    acc: _HistoryAccumulator, columns: _CsvColumns, raw_row: list[str]
) -> None:
    acc.rows_scanned += 1
    row, malformed = _normalize_csv_row(raw_row, columns.ncols)
    if malformed:
        acc.malformed_rows += 1

    _audit_missing_cells(acc, row)
    _audit_row_hash(acc, row)

    event_type = row[columns.i_event].strip()
    media_type = row[columns.i_media].strip()
    end_reason = row[columns.i_reason].strip()
    event_id = row[columns.i_event_id].strip()

    _audit_event_type_counts(
        acc, columns, row, event_type, media_type, end_reason
    )
    _audit_event_id(acc, event_id)

    event_media_key = f"{event_type}|{media_type}"
    duration_bucket, duration_value = _audit_duration_bucket(
        acc, columns, row, event_media_key
    )
    _timestamp_status, utc_dt = _audit_timestamp(
        acc, columns, row, event_type, media_type
    )
    offset_status, offset_seconds, local_dt_row = _audit_offset(
        acc, columns, row, utc_dt
    )

    if event_type == "PLAY_END" and media_type == "AUDIO":
        _process_audio_play_end_row(
            acc,
            columns,
            row,
            duration_bucket=duration_bucket,
            duration_value=duration_value,
            end_reason=end_reason,
            offset_status=offset_status,
            offset_seconds=offset_seconds,
            utc_dt=utc_dt,
            local_dt_row=local_dt_row,
        )
    elif event_type == "PLAY_END":
        acc.non_audio_play_end_rows += 1


def _scan_csv(path: Path, acc: _HistoryAccumulator) -> _CsvColumns:
    with open(path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header_raw = next(reader)
        except StopIteration:
            raise HistoryError("CSV file is empty (no header row)") from None
        except csv.Error:
            raise HistoryError(f"CSV parse error at line {reader.line_num}") from None

        columns = _parse_columns(list(header_raw))
        acc.missing_counts = [0] * columns.ncols

        try:
            for raw_row in reader:
                _process_csv_row(acc, columns, raw_row)
        except csv.Error:
            raise HistoryError(f"CSV parse error at line {reader.line_num}") from None
    return columns


def _build_duplicates_and_missing_section(
    acc: _HistoryAccumulator, columns: _CsvColumns
) -> dict[str, Any]:
    duplicate_id_count = len(acc.duplicate_event_id_counts)
    duplicate_id_rows_involved = sum(acc.duplicate_event_id_counts.values())
    duplicate_id_extra_rows = sum(
        count - 1 for count in acc.duplicate_event_id_counts.values()
    )

    missing_by_field = {
        columns.header[idx]: {
            "missing_rows": acc.missing_counts[idx],
            "missing_pct": common.pct_ratio(
                acc.missing_counts[idx], acc.rows_scanned
            ),
        }
        for idx in range(columns.ncols)
    }
    critical_missing = {
        name: {
            "missing_rows": acc.missing_counts[columns.col_index[name]],
            "missing_pct": common.pct_ratio(
                acc.missing_counts[columns.col_index[name]], acc.rows_scanned
            ),
        }
        for name in CRITICAL_FIELDS
    }
    return {
        "event_id": {
            "missing_rows": acc.missing_event_id_rows,
            "distinct_nonempty_ids": len(acc.seen_event_ids),
            "duplicate_ids": duplicate_id_count,
            "rows_involved_in_duplicate_ids": duplicate_id_rows_involved,
            "extra_rows_beyond_first": duplicate_id_extra_rows,
            "max_rows_for_one_id": max(
                acc.duplicate_event_id_counts.values(), default=1
            ),
        },
        "exact_duplicate_rows": {
            "distinct_row_contents": acc.rows_scanned
            - acc.exact_duplicate_extra_rows,
            "extra_duplicate_rows_beyond_first": acc.exact_duplicate_extra_rows,
            "extra_duplicate_pct_of_rows": common.pct_ratio(
                acc.exact_duplicate_extra_rows, acc.rows_scanned
            ),
            "method": "SHA-256 over normalized row cells (separator \\x1f).",
        },
        "missing_cells": {
            "total_missing_cells": acc.missing_cell_total,
            "columns_with_any_missing": sum(
                1 for count in acc.missing_counts if count > 0
            ),
            "columns_fully_populated": sum(
                1 for count in acc.missing_counts if count == 0
            ),
            "columns_fully_empty": sum(
                1
                for count in acc.missing_counts
                if acc.rows_scanned and count == acc.rows_scanned
            ),
            "critical_fields": critical_missing,
            "missing_by_field": missing_by_field,
        },
    }


def _build_utc_year_coverage(
    acc: _HistoryAccumulator,
) -> tuple[dict[str, Any], list[str]]:
    coverage_by_utc_year: dict[str, Any] = {}
    if acc.by_utc_year:
        all_years = sorted(int(year) for year in acc.by_utc_year)
        for year in range(all_years[0], all_years[-1] + 1):
            info = acc.by_utc_year.get(str(year))
            if info is None:
                coverage_by_utc_year[str(year)] = {
                    "rows": 0,
                    "event_type_counts": {},
                    "audio_play_end_rows": 0,
                    "first_utc": None,
                    "last_utc": None,
                }
            else:
                coverage_by_utc_year[str(year)] = {
                    "rows": info["rows"],
                    "event_type_counts": _sorted_counts(info["event_type_counts"]),
                    "audio_play_end_rows": info["audio_play_end_rows"],
                    "first_utc": _format_datetime(info["first_utc"], utc_suffix=True),
                    "last_utc": _format_datetime(info["last_utc"], utc_suffix=True),
                }
    empty_years = [
        year
        for year, info in coverage_by_utc_year.items()
        if info["rows"] == 0
    ]
    return coverage_by_utc_year, empty_years


def _build_duration_audit(
    acc: _HistoryAccumulator,
) -> tuple[dict[str, Any], dict[str, int]]:
    all_rows_duration_buckets = {
        bucket: sum(
            stat[bucket] for stat in acc.all_duration_by_event_media.values()
        )
        for bucket in DURATION_BUCKET_ORDER
    }
    all_rows_positive_sum_ms = sum(
        stat["positive_sum_ms"] for stat in acc.all_duration_by_event_media.values()
    )
    by_event_media_out = {
        key: {
            "rows": stat["rows"],
            "duration_buckets": {
                bucket: stat[bucket] for bucket in DURATION_BUCKET_ORDER
            },
            "positive_integer_sum_ms": stat["positive_sum_ms"],
        }
        for key, stat in sorted(acc.all_duration_by_event_media.items())
    }

    ap_bucket_counts = {
        bucket: acc.ap_buckets.get(bucket, 0) for bucket in DURATION_BUCKET_ORDER
    }
    audio_positive_summary = summarize_values(acc.audio_positive_values)
    audio_positive_summary["hours"] = round(
        audio_positive_summary["sum_ms"] / HOUR_MS, 6
    )

    negative_by_reason = {
        reason: stat["buckets"].get("negative", 0)
        for reason, stat in sorted(acc.reason_stats.items())
        if stat["buckets"].get("negative", 0)
    }
    zero_by_reason = {
        reason: stat["buckets"].get("zero", 0)
        for reason, stat in sorted(acc.reason_stats.items())
        if stat["buckets"].get("zero", 0)
    }

    duration_audit = {
        "bucket_definitions": {
            "positive_integer": "finite, integral, > 0 ms; included in comparable time sums when Event Type=PLAY_END and Media Type=AUDIO",
            "zero": "finite integral value equal to 0 ms; excluded from time sums",
            "negative": "finite integral value < 0 ms; excluded from time sums and flagged",
            "missing": "empty/whitespace-only cell; excluded from time sums",
            "non_integer": "finite numeric value with fractional part; excluded from time sums and flagged",
            "non_finite": "NaN/Infinity-like value; excluded from time sums and flagged",
            "non_numeric": "non-empty, unparseable numeric text; excluded from time sums and flagged",
        },
        "all_rows": {
            "rows": acc.rows_scanned,
            "duration_buckets": all_rows_duration_buckets,
            "positive_integer_sum_ms": all_rows_positive_sum_ms,
            "note": "All-row counts are audit context only; never used as the recorded audio baseline.",
        },
        "by_event_media": by_event_media_out,
        "audio_play_end": {
            "rows": acc.audio_play_end_total_rows,
            "duration_buckets": ap_bucket_counts,
            "positive_integer": audio_positive_summary,
            "anomalies_flagged_separately": {
                "note": "Anomalies are flagged descriptively; positive-integer AUDIO PLAY_END durations remain in comparable time sums without dedup, capping, or removal.",
                "play_duration_gt_media_duration": {
                    "rows": acc.gt_media_count,
                    "excess_ms": acc.gt_media_excess_sum_ms,
                    "by_end_reason": dict(sorted(acc.gt_media_by_reason.items())),
                    "comparison_definition": "Play Duration Milliseconds > Media Duration In Milliseconds, both finite positive integers; zero/missing/other media durations are not compared.",
                },
                "play_duration_eq_media_duration_rows": acc.eq_media_count,
                "play_duration_lt_media_duration_rows": acc.lt_media_count,
                "media_duration_buckets_for_qualifying_rows": {
                    bucket: acc.media_duration_buckets_qualifying.get(bucket, 0)
                    for bucket in DURATION_BUCKET_ORDER
                },
                "play_duration_gt_24h": {
                    "rows": acc.gt24_count,
                    "sum_ms": acc.gt24_sum_ms,
                    "threshold_ms": DAY_MS,
                    "by_end_reason": dict(sorted(acc.gt24_by_reason.items())),
                },
                "play_duration_gt_7d": {
                    "rows": acc.gt7d_count,
                    "sum_ms": acc.gt7d_sum_ms,
                    "threshold_ms": WEEK_MS,
                },
                "negative_play_duration": {
                    "rows": ap_bucket_counts["negative"],
                    "min_ms": acc.ap_negative_min_ms,
                    "sum_ms": acc.ap_negative_sum_ms,
                    "by_end_reason": negative_by_reason,
                },
                "zero_play_duration": {
                    "rows": ap_bucket_counts["zero"],
                    "by_end_reason": zero_by_reason,
                },
            },
        },
        "non_audio_play_end_rows": acc.non_audio_play_end_rows,
    }
    return duration_audit, ap_bucket_counts


def _finalize_bucket_store(
    store: dict[str, dict[str, Any]], total_ms: int
) -> dict[str, Any]:
    return {
        key: _finalize_bucket(bucket, total_ms)
        for key, bucket in store.items()
    }


def _build_local_time_breakdowns(acc: _HistoryAccumulator) -> dict[str, Any]:
    local_years: dict[str, Any] = {}
    if acc.year_local:
        local_year_ints = sorted(int(year) for year in acc.year_local)
        for year in range(local_year_ints[0], local_year_ints[-1] + 1):
            key = str(year)
            bucket = acc.year_local.get(key)
            if bucket is None:
                local_years[key] = _finalize_bucket(
                    _new_bucket(), acc.qualifying_sum_ms
                )
            else:
                local_years[key] = _finalize_bucket(
                    bucket, acc.qualifying_sum_ms
                )

    by_year_month = {
        key: _finalize_bucket(acc.year_month_local[key], acc.qualifying_sum_ms)
        for key in sorted(acc.year_month_local)
    }
    return {
        "by_local_year": local_years,
        "by_year_month": by_year_month,
        "by_month_of_year": _finalize_bucket_store(
            acc.month_local, acc.qualifying_sum_ms
        ),
        "by_weekday": _finalize_bucket_store(
            acc.weekday_local, acc.qualifying_sum_ms
        ),
        "by_local_hour": _finalize_bucket_store(
            acc.hour_local, acc.qualifying_sum_ms
        ),
    }


def _build_sensitivity_excluding_gt_24h(
    acc: _HistoryAccumulator, by_local_hour: dict[str, Any]
) -> dict[str, Any]:
    local_trimmed_qualifying_ms = (
        acc.local_valid_qualifying_ms - acc.local_valid_gt24_sum_ms
    )
    by_local_hour_excluding_gt_24h = {
        key: _finalize_bucket(bucket, local_trimmed_qualifying_ms)
        for key, bucket in acc.hour_local_excl_gt24.items()
    }
    raw_peak_local_hour = _peak_local_hour(by_local_hour)
    trimmed_peak_local_hour = _peak_local_hour(by_local_hour_excluding_gt_24h)
    raw_peak_hour = raw_peak_local_hour["hour"] if raw_peak_local_hour else None
    trimmed_peak_hour = (
        trimmed_peak_local_hour["hour"] if trimmed_peak_local_hour else None
    )
    return {
        "question": "Does excluding AUDIO PLAY_END rows with Play Duration Milliseconds > 24 hours change the peak local hour?",
        "baseline_retained": "The raw baseline above is unchanged and still includes all finite positive integer AUDIO PLAY_END durations, including >24h rows.",
        "threshold_ms": DAY_MS,
        "all_qualifying_gt_24h_rows": acc.gt24_count,
        "all_qualifying_gt_24h_sum_ms": acc.gt24_sum_ms,
        "local_gt_24h_rows": acc.local_valid_gt24_rows,
        "local_gt_24h_sum_ms": acc.local_valid_gt24_sum_ms,
        "raw_total_ms": acc.qualifying_sum_ms,
        "raw_total_hours": round(acc.qualifying_sum_ms / HOUR_MS, 6),
        "trimmed_total_ms": acc.qualifying_sum_ms - acc.gt24_sum_ms,
        "trimmed_total_hours": round(
            (acc.qualifying_sum_ms - acc.gt24_sum_ms) / HOUR_MS, 6
        ),
        "local_raw_total_ms": acc.local_valid_qualifying_ms,
        "local_trimmed_total_ms": local_trimmed_qualifying_ms,
        "raw_peak_local_hour": raw_peak_local_hour,
        "trimmed_peak_local_hour": trimmed_peak_local_hour,
        "peak_local_hour_changes": raw_peak_hour != trimmed_peak_hour,
        "by_local_hour_excluding_gt_24h": by_local_hour_excluding_gt_24h,
    }


def _build_playback_container_context(
    acc: _HistoryAccumulator, columns: _CsvColumns
) -> dict[str, Any]:
    container_type_out = _finalize_context_store(
        acc.container_context_stats, acc.qualifying_sum_ms
    )
    container_origin_out = (
        _finalize_context_store(acc.container_origin_stats, acc.qualifying_sum_ms)
        if columns.i_container_origin is not None
        else None
    )
    container_type_interpretations = {
        "PLAYLIST": "Playback originated in a playlist container context at event time. This is playlist-origin context, not proof that the song is currently a member of any library playlist or playlist reference, and not evidence of automatic library addition.",
        "ALBUM": "Playback occurred in an album container context. This does not establish ownership, saved-library status, exploration intent, or manual selection.",
        "UNKNOWN": "Container Type was reported as UNKNOWN; retained as unknown and not imputed, dropped, or reclassified.",
        "(empty)": "Container Type was empty; retained as empty and not imputed, dropped, or reclassified.",
        "RADIO": "Playback occurred in a radio container context; retained without library-membership or ownership assumptions.",
        "ARTIST": "Playback occurred in an artist container context; retained without library-membership or ownership assumptions.",
        "(column_missing)": "Container Type column was not present in the input; all rows retained under this audit key without library-membership assumptions.",
    }
    observed_container_interpretation = {
        key: container_type_interpretations.get(
            key,
            "Other reported Container Type value; retained as playback context without library-membership, ownership, or intent assumptions.",
        )
        for key in container_type_out
    }
    container_all_rows_sum = sum(
        item["audio_play_end_rows"] for item in container_type_out.values()
    )
    container_qualifying_rows_sum = sum(
        item["qualifying_rows"] for item in container_type_out.values()
    )
    container_sum_ms = sum(
        item["sum_ms"] for item in container_type_out.values()
    )
    return {
        "basis": "AUDIO PLAY_END rows only; qualifying_rows are finite positive-integer durations included in recorded_sum_ms. Container Type and Container Origin Type are event-time playback context labels; no library, playlist-reference, or favorites export is joined and no membership filter is applied.",
        "container_type_column_present": columns.i_container is not None,
        "container_origin_type_column_present": columns.i_container_origin is not None,
        "historical_listening_retained_independent_of_library": True,
        "library_membership_required_for_inclusion": False,
        "filters_applied_for_library_status_playlist_membership_or_favorites": False,
        "playlist_origin_vs_membership": "Container Type == PLAYLIST indicates playlist-origin playback context at event time; it does not establish current membership in any playlist, membership in the library, or whether automatic library additions were enabled. Playlist references, library flags, and favorites are independent and are not inferred or required here.",
        "by_container_type": container_type_out,
        "container_type_interpretation": observed_container_interpretation,
        "by_container_origin_type": container_origin_out,
        "container_origin_type_note": "Container Origin Type is the reported origin label for the playback container when present (for example USER_PLAYLIST, EDITORIAL_PLAYLIST, FAVORITE_SONGS_PLAYLIST, or radio station labels). FAVORITE_SONGS_PLAYLIST is a playback-context label, not a library favorite flag; origin labels are playback context, not playlist membership or library status.",
        "flags_and_limits": [
            "All historical AUDIO PLAY_END time is retained regardless of library status, library flags, playlist references, favorites, or container labels; inclusion never requires library or playlist membership.",
            "PLAYLIST container context means playlist-origin playback at event time, not current playlist membership, automatic library addition, saved-library status, or ownership.",
            "ALBUM container context may reflect saved albums or exploratory listening; this export does not identify which, and no ownership or intent is inferred.",
            "UNKNOWN and (empty) container contexts are retained and reported separately; they are not dropped, reclassified, or imputed.",
            "Presence or absence of library flags, playlist references, favorites, or container labels is never interpreted as abandonment, dislike, ownership, or manual intent.",
            "FAVORITE_SONGS_PLAYLIST in Container Origin Type is a playback-context label, not a library favorite flag.",
        ],
        "reconciliation": {
            "by_container_type_audio_play_end_rows": container_all_rows_sum,
            "audio_play_end_rows_total": acc.audio_play_end_total_rows,
            "reconciles_audio_play_end_rows": container_all_rows_sum
            == acc.audio_play_end_total_rows,
            "by_container_type_qualifying_rows": container_qualifying_rows_sum,
            "qualifying_rows": acc.qualifying_rows,
            "reconciles_qualifying_rows": container_qualifying_rows_sum
            == acc.qualifying_rows,
            "by_container_type_sum_ms": container_sum_ms,
            "qualifying_sum_ms": acc.qualifying_sum_ms,
            "reconciles_sum_ms": container_sum_ms == acc.qualifying_sum_ms,
        },
    }


def _build_library_membership_independence() -> dict[str, Any]:
    return {
        "historical_listening_retained_independent_of_library_status": True,
        "filters_applied_for_library_status": False,
        "filters_applied_for_playlist_membership_or_references": False,
        "filters_applied_for_favorites": False,
        "library_or_playlist_or_favorites_files_joined": False,
        "membership_required_for_inclusion": False,
        "container_type_is_playback_context_not_membership": True,
        "note": "All historical qualifying listening is retained independently of library status, library flags, playlist membership/references, and favorites. No membership or library flag is required for inclusion, and absence or presence of such flags is never interpreted as abandonment, dislike, ownership, or manual intent.",
    }


def _build_end_reason_comparison(acc: _HistoryAccumulator) -> dict[str, Any]:
    reason_rows: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
    for reason, stat in acc.reason_stats.items():
        summary = summarize_values(stat["durations"])
        reason_rows.append((reason, stat, summary))
    reason_rows.sort(
        key=lambda item: (-item[1]["sum_ms"], -item[1]["total_rows"], item[0])
    )

    by_end_reason = {
        reason: {
            "total_audio_play_end_rows": stat["total_rows"],
            "qualifying_rows": stat["qualifying_rows"],
            "duration_buckets": {
                bucket: stat["buckets"].get(bucket, 0)
                for bucket in DURATION_BUCKET_ORDER
            },
            "sum_ms": stat["sum_ms"],
            "hours": round(stat["sum_ms"] / HOUR_MS, 6),
            "pct_of_total_qualifying_ms": common.pct_ratio(
                stat["sum_ms"], acc.qualifying_sum_ms
            ),
            "mean_ms": (
                round(stat["sum_ms"] / stat["qualifying_rows"], 3)
                if stat["qualifying_rows"]
                else None
            ),
            "median_ms": summary["median_ms"],
        }
        for reason, stat, summary in reason_rows
    }

    segment_stats: dict[str, dict[str, Any]] = {
        segment: {
            "observed_end_reasons": [],
            "total_rows": 0,
            "buckets": Counter(),
            "qualifying_rows": 0,
            "sum_ms": 0,
            "durations": [],
        }
        for segment in SEGMENT_ORDER
    }
    for reason, stat in acc.reason_stats.items():
        segment = REASON_TO_SEGMENT.get(reason, "other")
        seg = segment_stats[segment]
        seg["observed_end_reasons"].append(reason)
        seg["total_rows"] += stat["total_rows"]
        seg["buckets"].update(stat["buckets"])
        seg["qualifying_rows"] += stat["qualifying_rows"]
        seg["sum_ms"] += stat["sum_ms"]
        seg["durations"].extend(stat["durations"])

    segments_out: dict[str, Any] = {}
    for segment in SEGMENT_ORDER:
        seg = segment_stats[segment]
        summary = summarize_values(seg["durations"])
        segments_out[segment] = {
            "definition_end_reasons": SEGMENT_DEFINITIONS[segment],
            "observed_end_reasons": sorted(seg["observed_end_reasons"]),
            "total_audio_play_end_rows": seg["total_rows"],
            "qualifying_rows": seg["qualifying_rows"],
            "excluded_non_positive_or_invalid_rows": seg["total_rows"]
            - seg["qualifying_rows"],
            "duration_buckets": {
                bucket: seg["buckets"].get(bucket, 0)
                for bucket in DURATION_BUCKET_ORDER
            },
            "sum_ms": seg["sum_ms"],
            "hours": round(seg["sum_ms"] / HOUR_MS, 6),
            "pct_of_total_qualifying_ms": common.pct_ratio(
                seg["sum_ms"], acc.qualifying_sum_ms
            ),
            "mean_ms": (
                round(seg["sum_ms"] / seg["qualifying_rows"], 3)
                if seg["qualifying_rows"]
                else None
            ),
            "median_ms": summary["median_ms"],
        }

    pause_seg = segment_stats["pause_or_suspend"]
    scrub_seg = segment_stats["scrub"]
    pause_scrub_durations = pause_seg["durations"] + scrub_seg["durations"]
    pause_scrub_summary = summarize_values(pause_scrub_durations)
    pause_scrub_rows = pause_seg["qualifying_rows"] + scrub_seg["qualifying_rows"]
    pause_scrub_sum_ms = pause_seg["sum_ms"] + scrub_seg["sum_ms"]
    pause_or_scrub_rollup = {
        "note": "Non-additive rollup of pause_or_suspend + scrub for direct comparison; do not add to the mutually exclusive segment table.",
        "qualifying_rows": pause_scrub_rows,
        "sum_ms": pause_scrub_sum_ms,
        "hours": round(pause_scrub_sum_ms / HOUR_MS, 6),
        "pct_of_total_qualifying_ms": common.pct_ratio(
            pause_scrub_sum_ms, acc.qualifying_sum_ms
        ),
        "mean_ms": (
            round(pause_scrub_sum_ms / pause_scrub_rows, 3)
            if pause_scrub_rows
            else None
        ),
        "median_ms": pause_scrub_summary["median_ms"],
    }

    return {
        "basis": "AUDIO PLAY_END rows only; qualifying rows are positive-integer durations included in recorded_sum_ms. Other rows are counted and excluded from segment time sums.",
        "reason_to_segment": {
            reason: REASON_TO_SEGMENT.get(reason, "other")
            for reason in sorted(acc.reason_stats)
        },
        "by_end_reason": by_end_reason,
        "segments": segments_out,
        "pause_or_scrub_rollup": pause_or_scrub_rollup,
    }


def _build_top_song_album_pairs(
    acc: _HistoryAccumulator, top_n: int
) -> dict[str, Any]:
    sorted_pairs = sorted(
        acc.pair_stats.items(),
        key=lambda kv: (-kv[1][0], -kv[1][1], kv[0][0], kv[0][1]),
    )
    top_pair_items = []
    for rank, ((song, album), pair) in enumerate(
        sorted_pairs[:top_n], start=1
    ):
        pair_ms = pair[0]
        top_pair_items.append(
            {
                "rank": rank,
                "song": song,
                "album": album,
                "qualifying_rows": pair[1],
                "sum_ms": pair_ms,
                "hours": round(pair_ms / HOUR_MS, 6),
                "pct_of_pair_eligible_ms": common.pct_ratio(
                    pair_ms, acc.pair_eligible_ms
                ),
                "pct_of_total_qualifying_ms": common.pct_ratio(
                    pair_ms, acc.qualifying_sum_ms
                ),
                "active_days": len(pair[2]),
            }
        )

    return {
        "grouping": "Exact trimmed Song Name + Album Name; rows missing either field are excluded and counted.",
        "eligible_rows": acc.pair_eligible_rows,
        "eligible_sum_ms": acc.pair_eligible_ms,
        "excluded_rows_missing_song_or_album": acc.pair_excluded_rows,
        "excluded_sum_ms_missing_song_or_album": acc.pair_excluded_ms,
        "distinct_pairs": len(acc.pair_stats),
        "limit": top_n,
        "items": top_pair_items,
        "active_days_note": "Distinct local dates among qualifying rows for that pair with valid timestamp+offset; pairs are ranked by sum_ms.",
        "reconciliation": {
            "eligible_rows_plus_excluded_rows": acc.pair_eligible_rows
            + acc.pair_excluded_rows,
            "qualifying_rows": acc.qualifying_rows,
            "eligible_ms_plus_excluded_ms": acc.pair_eligible_ms
            + acc.pair_excluded_ms,
            "qualifying_sum_ms": acc.qualifying_sum_ms,
        },
    }


def _build_recorded_audio_play_end(
    acc: _HistoryAccumulator,
    *,
    ap_bucket_counts: dict[str, int],
    local_time_breakdowns: dict[str, Any],
    sensitivity: dict[str, Any],
    end_reason_comparison: dict[str, Any],
    playback_container_context: dict[str, Any],
    top_song_album_pairs: dict[str, Any],
) -> dict[str, Any]:
    return {
        "definition": {
            "comparable_time_rows": "Event Type == PLAY_END AND Media Type == AUDIO AND Play Duration Milliseconds is a finite positive integer.",
            "comparable_time_sum": "Sum of Play Duration Milliseconds over all comparable_time_rows, without deduplication, caps, or anomaly removal.",
            "not_plays": "PLAY_END rows are end events/segments, not plays; do not equate row counts or summed end rows with play counts.",
            "local_time": "Local datetime = Event Start Timestamp (UTC) + UTC Offset In Seconds; local date/weekday/hour/year/month are derived from that local datetime.",
            "active_day": "A distinct local calendar date with at least one qualifying (comparable_time_rows) row having a valid timestamp and valid integer offset within +/-14h. Hour-bucket active_days count dates with qualifying activity in that local hour and can overlap across hours.",
        },
        "qualifying_rows": acc.qualifying_rows,
        "recorded_sum_ms": acc.qualifying_sum_ms,
        "recorded_hours": round(acc.qualifying_sum_ms / HOUR_MS, 6),
        "distinct_active_days": len(acc.all_active_dates),
        "library_and_membership_independence": _build_library_membership_independence(),
        "local_date_range": {
            "min": _format_datetime(acc.local_qual_min),
            "max": _format_datetime(acc.local_qual_max),
        },
        "local_breakdown_denominator": {
            "rows": acc.local_valid_qualifying_rows,
            "sum_ms": acc.local_valid_qualifying_ms,
            "hours": round(acc.local_valid_qualifying_ms / HOUR_MS, 6),
            "excluded_rows": acc.local_excluded_rows,
            "excluded_sum_ms": acc.local_excluded_ms,
            "excluded_by_reason": acc.local_excluded_by_reason,
            "reconciles_rows": acc.local_valid_qualifying_rows
            + acc.local_excluded_rows
            == acc.qualifying_rows,
            "reconciles_ms": acc.local_valid_qualifying_ms + acc.local_excluded_ms
            == acc.qualifying_sum_ms,
        },
        "exclusions": {
            "audio_play_end_rows_total": acc.audio_play_end_total_rows,
            "audio_play_end_non_positive_or_invalid_rows": {
                "rows": acc.audio_play_end_total_rows - acc.qualifying_rows,
                "by_bucket": {
                    bucket: ap_bucket_counts[bucket]
                    for bucket in DURATION_BUCKET_ORDER
                    if bucket != "positive_integer"
                },
            },
            "play_end_non_audio_rows": acc.non_audio_play_end_rows,
            "rows_that_are_neither_audio_nor_non_audio_play_end": acc.rows_scanned
            - acc.audio_play_end_total_rows
            - acc.non_audio_play_end_rows,
            "top_pairs_excluded_rows_missing_song_or_album": acc.pair_excluded_rows,
            "top_pairs_excluded_sum_ms_missing_song_or_album": acc.pair_excluded_ms,
            "local_breakdown_excluded_rows": acc.local_excluded_rows,
            "local_breakdown_excluded_sum_ms": acc.local_excluded_ms,
            "note": "Exclusion categories describe different filters and are not all mutually exclusive/additive.",
        },
        "offset_seconds_distribution_qualifying_rows": {
            key: acc.offset_qualifying_distribution[key]
            for key in sorted(acc.offset_qualifying_distribution, key=int)
        },
        "rows_where_local_date_differs_from_utc_date": acc.local_date_differs_rows,
        "rows_where_local_year_differs_from_utc_year": acc.local_year_differs_rows,
        "by_local_year": local_time_breakdowns["by_local_year"],
        "by_year_month": local_time_breakdowns["by_year_month"],
        "by_month_of_year": local_time_breakdowns["by_month_of_year"],
        "by_weekday": local_time_breakdowns["by_weekday"],
        "by_local_hour": local_time_breakdowns["by_local_hour"],
        "sensitivity_excluding_gt_24h": sensitivity,
        "end_reason_comparison": end_reason_comparison,
        "playback_container_context": playback_container_context,
        "top_song_album_pairs": top_song_album_pairs,
    }


def _build_limitations(empty_years: list[str]) -> list[str]:
    limitations = [
        "PLAY_END rows are playback end events/segments, not plays; skip, pause, scrub, suspend, manual-selection, and natural-end segments can all produce PLAY_END rows for the same underlying listening session. This baseline never equates end rows or start rows with distinct plays.",
        "PLAY_START and PLAY_END rows are not paired or deduplicated; no attempt is made to reconstruct plays, tracks, sessions, or unique listens. Duplicate Event IDs and exact duplicate rows remain in row counts and in comparable time sums as required, while being flagged separately.",
        "Recorded audio time includes every finite positive integer Play Duration Milliseconds on AUDIO PLAY_END rows without deduplication or caps. Zero, negative, missing, fractional, non-finite, and non-numeric play durations are excluded from time sums and counted; anomalies such as duration greater than media duration or greater than 24 hours are flagged separately but remain in the comparable sum if positive integer.",
        "Local date/weekday/hour/year/month use Event Start Timestamp (UTC) plus the recorded UTC Offset In Seconds. No historical timezone database is used, offsets are trusted as recorded, and rows with missing/invalid/out-of-range timestamps or offsets are excluded from local breakdowns (and reported).",
        "Distinct active days are unique local calendar dates with at least one qualifying AUDIO PLAY_END row; they are not listening sessions or plays. Local-hour active_days count dates with activity in that hour and overlap across hours. Month-of-year totals aggregate the same calendar month across years; year-month totals are shown separately.",
        "Top song+album pairs use exact trimmed Song Name and Album Name strings; metadata spelling/edition variations can split the same work, and rows missing either field are excluded from pair rankings and counted. Pair active days count distinct local dates among qualifying rows with valid timestamp+offset.",
        "All historical listening is retained independently of library status, library flags, playlist membership/references, and favorites; no library, playlist-reference, or favorites export is joined, membership is never required for inclusion, and absence or presence of any flag is never interpreted as abandonment, dislike, ownership, or manual intent.",
        "Playback Container Type/Origin describe event-time playback context only. PLAYLIST indicates playlist-origin context, not current membership in any playlist or library and not whether automatic library additions were enabled; ALBUM does not distinguish saved-library albums from exploratory listening; UNKNOWN/(empty)/other reported contexts are retained, not imputed, and no ownership, saving, or intent is inferred from container labels.",
        "This is a descriptive baseline only: no modeling, forecasting, causal inference, or imputation. Percentages and means are rounded for readability; exact millisecond sums are reported as integers. Empty coverage years or sparse periods reflect the export, not proof of no listening.",
        "The report contains private listening metadata (including top song+album names) and is written only under ignored analysis/local/; do not print raw records, identifiers, or names to shared logs or commit the outputs.",
    ]
    if empty_years:
        insert_at = next(
            (
                idx
                for idx, item in enumerate(limitations)
                if item.startswith("This is a descriptive baseline only")
            ),
            len(limitations),
        )
        limitations.insert(
            insert_at,
            "UTC year coverage has zero scanned rows in calendar years: "
            + ", ".join(empty_years)
            + "; treat these as missing export coverage rather than proof of no listening.",
        )
    return limitations


def _build_source_section(
    path: Path,
    file_size: int,
    columns: _CsvColumns,
    acc: _HistoryAccumulator,
) -> dict[str, Any]:
    return {
        "file_name": path.name,
        "bytes": file_size,
        "columns": columns.ncols,
        "rows_scanned": acc.rows_scanned,
        "malformed_rows_padded_or_truncated": acc.malformed_rows,
        "parser": "Python csv.reader streaming; utf-8-sig; standard library only; read-only; no network.",
        "read_only": True,
        "network_used": False,
    }


def _build_scope_section(
    acc: _HistoryAccumulator,
    columns: _CsvColumns,
    coverage_by_utc_year: dict[str, Any],
) -> dict[str, Any]:
    return {
        "event_type_counts": _sorted_counts(acc.event_type_counts),
        "media_type_counts": _sorted_counts(acc.media_type_counts),
        "event_media_type_counts": _sorted_counts(acc.event_media_counts),
        "end_reason_type_counts": _sorted_counts(acc.end_reason_type_counts),
        "end_reason_by_event_media": _sorted_counts(
            acc.end_reason_by_event_media
        ),
        "item_type_counts": _sorted_counts(acc.item_type_counts)
        if columns.i_item is not None
        else None,
        "container_type_counts": _sorted_counts(acc.container_type_counts)
        if columns.i_container is not None
        else None,
        "date_range": {
            "utc": {
                "min": _format_datetime(acc.utc_min, utc_suffix=True),
                "max": _format_datetime(acc.utc_max, utc_suffix=True),
            },
            "local": {
                "min": _format_datetime(acc.local_all_min),
                "max": _format_datetime(acc.local_all_max),
            },
            "timestamp_audit": {
                "valid_rows": acc.valid_timestamp_rows,
                "missing_rows": acc.missing_timestamp_rows,
                "invalid_rows": acc.invalid_timestamp_rows,
                "missing_or_invalid_pct_of_rows": common.pct_ratio(
                    acc.missing_timestamp_rows + acc.invalid_timestamp_rows,
                    acc.rows_scanned,
                ),
            },
            "local_valid_rows": acc.local_all_valid_rows,
            "local_excluded_rows": acc.rows_scanned - acc.local_all_valid_rows,
        },
        "offset_audit": {
            "valid_range_definition": "Integer seconds in [-50400, +50400] (inclusive, +/-14h); out-of-range offsets are flagged and excluded from local conversions.",
            "rows_valid": sum(acc.offset_distribution.values()),
            "rows_missing": acc.missing_offset_rows,
            "rows_invalid_non_integer": acc.invalid_offset_rows,
            "rows_out_of_range": acc.out_of_range_offset_rows,
            "distinct_valid_offsets": len(acc.offset_distribution),
            "distribution_valid_rows": {
                key: {
                    "rows": acc.offset_distribution[key],
                    "pct_of_rows": common.pct_ratio(
                        acc.offset_distribution[key], acc.rows_scanned
                    ),
                }
                for key in sorted(acc.offset_distribution, key=int)
            },
        },
        "coverage_by_utc_year": coverage_by_utc_year,
    }


def _assemble_result(
    *,
    path: Path,
    file_size: int,
    columns: _CsvColumns,
    acc: _HistoryAccumulator,
    coverage_by_utc_year: dict[str, Any],
    duration_audit: dict[str, Any],
    recorded_audio_play_end: dict[str, Any],
    limitations: list[str],
) -> dict[str, Any]:
    return {
        "schema_version": SCHEMA_VERSION,
        "source": _build_source_section(path, file_size, columns, acc),
        "scope": _build_scope_section(acc, columns, coverage_by_utc_year),
        "duplicates_and_missing": _build_duplicates_and_missing_section(
            acc, columns
        ),
        "duration_audit": duration_audit,
        "recorded_audio_play_end": recorded_audio_play_end,
        "limitations": limitations,
    }


def analyze_csv(csv_path: str | os.PathLike[str], top_n: int = DEFAULT_TOP_N) -> dict[str, Any]:
    """Stream the CSV and return a machine-readable descriptive aggregate."""
    if top_n < 0:
        raise HistoryError("--top must be >= 0")
    path = Path(csv_path)
    if not path.is_file():
        raise HistoryError(f"CSV file does not exist: {path}")

    file_size = path.stat().st_size
    acc = _HistoryAccumulator()
    columns = _scan_csv(path, acc)

    coverage_by_utc_year, empty_years = _build_utc_year_coverage(acc)
    duration_audit, ap_bucket_counts = _build_duration_audit(acc)
    local_time_breakdowns = _build_local_time_breakdowns(acc)
    sensitivity = _build_sensitivity_excluding_gt_24h(
        acc, local_time_breakdowns["by_local_hour"]
    )
    playback_container_context = _build_playback_container_context(acc, columns)
    end_reason_comparison = _build_end_reason_comparison(acc)
    top_song_album_pairs = _build_top_song_album_pairs(acc, top_n)
    recorded_audio_play_end = _build_recorded_audio_play_end(
        acc,
        ap_bucket_counts=ap_bucket_counts,
        local_time_breakdowns=local_time_breakdowns,
        sensitivity=sensitivity,
        end_reason_comparison=end_reason_comparison,
        playback_container_context=playback_container_context,
        top_song_album_pairs=top_song_album_pairs,
    )
    limitations = _build_limitations(empty_years)
    return _assemble_result(
        path=path,
        file_size=file_size,
        columns=columns,
        acc=acc,
        coverage_by_utc_year=coverage_by_utc_year,
        duration_audit=duration_audit,
        recorded_audio_play_end=recorded_audio_play_end,
        limitations=limitations,
    )


def _md_cell(value: Any) -> str:
    text = str(value)
    text = text.replace("\\", "\\\\").replace("|", "\\|")
    text = text.replace("\r", " ").replace("\n", " ").replace("\t", " ")
    return text


def _display_label(label: str) -> str:
    return label if label else "(empty)"


def _fmt_hours(ms: int | None) -> str:
    return "-" if ms is None else f"{(ms / HOUR_MS):,.2f} h"


def _fmt_seconds(ms: int | float | None) -> str:
    return "-" if ms is None else f"{(ms / 1000.0):,.2f} s"


def _table(headers: list[str], rows: list[list[Any]]) -> list[str]:
    lines = [
        "| " + " | ".join(headers) + " |",
        "| " + " | ".join("---" for _ in headers) + " |",
    ]
    for row in rows:
        lines.append("| " + " | ".join(_md_cell(cell) for cell in row) + " |")
    return lines


def _render_title_and_scope_section(result: dict[str, Any]) -> list[str]:
    source = result["source"]
    rec = result["recorded_audio_play_end"]
    local_denom = rec["local_breakdown_denominator"]
    lines: list[str] = [
        "# Apple Music Play Activity - Descriptive History Baseline",
        "",
        "> Private aggregate report. It contains top song+album metadata in local files only "
        "and is stored under ignored `analysis/local/`. Do not commit or share. "
        "Computed read-only from the local export with Python's standard library; no network, no modeling.",
        "",
        "## Scope, method, and exact denominators",
        "",
        f"- Source file: `{_md_cell(source['file_name'])}` ({common.fmt_int(source['bytes'])} bytes, {common.fmt_int(source['columns'])} columns, {common.fmt_int(source['rows_scanned'])} data rows scanned).",
        f"- Parser: {_md_cell(source['parser'])}",
        f"- Malformed rows padded/truncated while retaining fields: {common.fmt_int(source['malformed_rows_padded_or_truncated'])}.",
        "",
        "**Read this first: PLAY_END rows are end events/segments, not plays.** No row/play pairing or deduplication is performed. The recorded baseline below counts only `Event Type = PLAY_END` and `Media Type = AUDIO` rows with a finite positive integer `Play Duration Milliseconds`; every such row is included without deduplication or caps, including flagged anomalies.",
        "",
        "Key denominators:",
        "",
        f"- Total data rows scanned: **{common.fmt_int(source['rows_scanned'])}**.",
        f"- AUDIO PLAY_END rows (all durations): **{common.fmt_int(rec['exclusions']['audio_play_end_rows_total'])}**.",
        f"- Qualifying recorded-time rows (AUDIO PLAY_END with finite positive integer duration): **{common.fmt_int(rec['qualifying_rows'])}**; summed recorded time **{common.fmt_int(rec['recorded_sum_ms'])} ms** ({_fmt_hours(rec['recorded_sum_ms'])}).",
        f"- Local time-breakdown denominator (qualifying rows with valid timestamp and valid +/-14h integer offset): **{common.fmt_int(local_denom['rows'])}** rows, **{common.fmt_int(local_denom['sum_ms'])} ms**; excluded from local breakdowns: {common.fmt_int(local_denom['excluded_rows'])} rows / {common.fmt_int(local_denom['excluded_sum_ms'])} ms.",
        f"- Distinct local active days (unique local dates among the local breakdown rows): **{common.fmt_int(rec['distinct_active_days'])}**; local date range {rec['local_date_range']['min']} to {rec['local_date_range']['max']}.",
        f"- Top-pairs denominator (qualifying rows with non-empty trimmed Song Name and Album Name): **{common.fmt_int(rec['top_song_album_pairs']['eligible_rows'])}** rows / **{common.fmt_int(rec['top_song_album_pairs']['eligible_sum_ms'])} ms**; excluded {common.fmt_int(rec['top_song_album_pairs']['excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(rec['top_song_album_pairs']['excluded_sum_ms_missing_song_or_album'])} ms.",
        "- Historical listening is retained independently of library status, library flags, playlist membership/references, and favorites; inclusion never requires membership, and absence or presence of flags is never interpreted as abandonment, dislike, ownership, or manual intent.",
        "",
    ]
    return lines


def _render_row_event_type_section(result: dict[str, Any]) -> list[str]:
    source = result["source"]
    scope = result["scope"]
    lines: list[str] = [
        "## 1. Row and event-type audit",
        "",
        "### Event types (all rows)",
        "",
    ]
    event_rows = [
        [
            _display_label(key),
            common.fmt_int(count),
            common.fmt_pct(
                common.pct_ratio(count, source["rows_scanned"]),
                digits=2,
                scale=1.0,
                missing="-",
            ),
        ]
        for key, count in scope["event_type_counts"].items()
    ]
    lines.extend(_table(["Event Type", "Rows", "% of rows"], event_rows))
    lines.extend(["", "### Event type x media type (all rows)", ""])
    em_rows = [
        [
            _display_label(key.split("|", 1)[0]),
            _display_label(key.split("|", 1)[1]) if "|" in key else "",
            common.fmt_int(count),
            common.fmt_pct(
                common.pct_ratio(count, source["rows_scanned"]),
                digits=2,
                scale=1.0,
                missing="-",
            ),
        ]
        for key, count in scope["event_media_type_counts"].items()
    ]
    lines.extend(_table(["Event Type", "Media Type", "Rows", "% of rows"], em_rows))
    lines.extend(["", "### End Reason Type (all rows)", ""])
    er_rows = [
        [
            _display_label(key),
            common.fmt_int(count),
            common.fmt_pct(
                common.pct_ratio(count, source["rows_scanned"]),
                digits=2,
                scale=1.0,
                missing="-",
            ),
        ]
        for key, count in scope["end_reason_type_counts"].items()
    ]
    lines.extend(_table(["End Reason Type", "Rows", "% of rows"], er_rows))
    lines.append("")
    if scope.get("item_type_counts") is not None:
        lines.extend(["### Item Type (all rows, audit context)", ""])
        it_rows = [
            [_display_label(key), common.fmt_int(count)]
            for key, count in scope["item_type_counts"].items()
        ]
        lines.extend(_table(["Item Type", "Rows"], it_rows))
        lines.append("")
    lines.append(
        "Event/media rows are audit context only. In particular, non-PLAY_END events and non-AUDIO media are excluded from the recorded audio baseline."
    )
    lines.append("")
    return lines


def _render_date_offset_coverage_section(result: dict[str, Any]) -> list[str]:
    scope = result["scope"]
    lines: list[str] = [
        "## 2. Date range, offset, and coverage audit",
        "",
    ]
    dr = scope["date_range"]
    ts_audit = dr["timestamp_audit"]
    lines.append(
        f"- UTC Event Start Timestamp range (valid timestamps): **{dr['utc']['min']}** to **{dr['utc']['max']}**."
    )
    lines.append(
        f"- Timestamps: {common.fmt_int(ts_audit['valid_rows'])} valid, {common.fmt_int(ts_audit['missing_rows'])} missing, {common.fmt_int(ts_audit['invalid_rows'])} invalid ({common.fmt_pct(ts_audit['missing_or_invalid_pct_of_rows'], digits=2, scale=1.0, missing='-')} missing or invalid)."
    )
    lines.append(
        f"- Local datetime range (valid timestamp + valid offset, all rows): **{dr['local']['min']}** to **{dr['local']['max']}**; {common.fmt_int(dr['local_valid_rows'])} rows included, {common.fmt_int(dr['local_excluded_rows'])} excluded from local conversions."
    )
    lines.append("")
    oa = scope["offset_audit"]
    lines.extend(["### UTC Offset In Seconds audit", ""])
    lines.append(
        f"- Valid offsets: {common.fmt_int(oa['rows_valid'])} rows across {common.fmt_int(oa['distinct_valid_offsets'])} distinct offsets; missing {common.fmt_int(oa['rows_missing'])}; non-integer/invalid {common.fmt_int(oa['rows_invalid_non_integer'])}; out-of-range {common.fmt_int(oa['rows_out_of_range'])}."
    )
    lines.append(f"- Range definition: {_md_cell(oa['valid_range_definition'])}")
    lines.append("")
    offset_rows = [
        [
            key,
            f"{int(key) / 3600.0:+.2f} h",
            common.fmt_int(item["rows"]),
            common.fmt_pct(item["pct_of_rows"], digits=2, scale=1.0, missing="-"),
        ]
        for key, item in sorted(
            oa["distribution_valid_rows"].items(), key=lambda kv: int(kv[0])
        )
    ]
    lines.extend(
        _table(["Offset (seconds)", "Offset (hours)", "Rows", "% of rows"], offset_rows)
    )
    lines.extend(
        [
            "",
            "### Coverage by UTC year (all rows with valid UTC timestamps)",
            "",
        ]
    )
    event_type_columns = list(scope["event_type_counts"].keys())
    year_rows = []
    for year, info in scope["coverage_by_utc_year"].items():
        year_row = [year, common.fmt_int(info["rows"])]
        for ev in event_type_columns:
            year_row.append(common.fmt_int(info["event_type_counts"].get(ev, 0)))
        year_row.extend(
            [
                common.fmt_int(info["audio_play_end_rows"]),
                info["first_utc"] or "-",
                info["last_utc"] or "-",
            ]
        )
        year_rows.append(year_row)
    lines.extend(
        _table(
            ["UTC year", "Rows"]
            + event_type_columns
            + ["AUDIO PLAY_END rows", "First UTC event", "Last UTC event"],
            year_rows,
        )
    )
    lines.extend(
        [
            "",
            "Zero-row years in the table are gaps in export coverage, not evidence of no listening.",
            "",
        ]
    )
    return lines


def _render_duplicate_missing_section(result: dict[str, Any]) -> list[str]:
    dup = result["duplicates_and_missing"]
    lines: list[str] = [
        "## 3. Duplicate and missing field audit",
        "",
    ]
    eid = dup["event_id"]
    lines.append(
        f"- Event ID: {common.fmt_int(eid['missing_rows'])} missing; {common.fmt_int(eid['distinct_nonempty_ids'])} distinct non-empty IDs; {common.fmt_int(eid['duplicate_ids'])} duplicate IDs covering {common.fmt_int(eid['rows_involved_in_duplicate_ids'])} rows ({common.fmt_int(eid['extra_rows_beyond_first'])} extra rows beyond first occurrence; max multiplicity {common.fmt_int(eid['max_rows_for_one_id'])}). Duplicates are not removed from any metric."
    )
    ex = dup["exact_duplicate_rows"]
    lines.append(
        f"- Exact duplicate rows: {common.fmt_int(ex['extra_duplicate_rows_beyond_first'])} extra copies beyond first ({common.fmt_pct(ex['extra_duplicate_pct_of_rows'], digits=2, scale=1.0, missing='-')} of rows), leaving {common.fmt_int(ex['distinct_row_contents'])} distinct row contents ({_md_cell(ex['method'])})."
    )
    mc = dup["missing_cells"]
    lines.append(
        f"- Missing cells: {common.fmt_int(mc['total_missing_cells'])} total; {common.fmt_int(mc['columns_with_any_missing'])} columns have at least one missing cell; {common.fmt_int(mc['columns_fully_populated'])} columns are fully populated; {common.fmt_int(mc['columns_fully_empty'])} columns are fully empty."
    )
    lines.extend(["", "### Critical field missingness", ""])
    critical_rows = [
        [
            field,
            common.fmt_int(info["missing_rows"]),
            common.fmt_pct(info["missing_pct"], digits=2, scale=1.0, missing="-"),
        ]
        for field, info in mc["critical_fields"].items()
    ]
    lines.extend(_table(["Field", "Missing rows", "% of rows"], critical_rows))
    lines.extend(
        [
            "",
            "### Fields with the most missing values (top 20; full list in JSON)",
            "",
        ]
    )
    nonempty_missing = [
        (field, info)
        for field, info in mc["missing_by_field"].items()
        if info["missing_rows"] > 0
    ]
    nonempty_missing.sort(key=lambda item: (-item[1]["missing_rows"], item[0]))
    top_missing_rows = [
        [
            field,
            common.fmt_int(info["missing_rows"]),
            common.fmt_pct(info["missing_pct"], digits=2, scale=1.0, missing="-"),
        ]
        for field, info in nonempty_missing[:20]
    ]
    lines.extend(_table(["Field", "Missing rows", "% of rows"], top_missing_rows))
    lines.append("")
    return lines


def _render_duration_buckets_section(result: dict[str, Any]) -> list[str]:
    dur = result["duration_audit"]
    ap_dur = dur["audio_play_end"]
    lines: list[str] = [
        "## 4. Duration audit and anomalies",
        "",
        "### Duration buckets by Event Type / Media Type (all rows, audit-only sums)",
        "",
    ]
    by_em_rows = []
    for key, stat in dur["by_event_media"].items():
        ev, sep, media = key.partition("|")
        buckets = stat["duration_buckets"]
        by_em_rows.append(
            [
                _display_label(ev),
                _display_label(media) if sep else "",
                common.fmt_int(stat["rows"]),
                common.fmt_int(buckets["positive_integer"]),
                common.fmt_int(stat["positive_integer_sum_ms"]),
                common.fmt_int(buckets["zero"]),
                common.fmt_int(buckets["negative"]),
                common.fmt_int(buckets["missing"]),
                common.fmt_int(buckets["non_integer"]),
                common.fmt_int(buckets["non_finite"]),
                common.fmt_int(buckets["non_numeric"]),
            ]
        )
    lines.extend(
        _table(
            [
                "Event Type",
                "Media Type",
                "Rows",
                "Positive int",
                "Positive sum ms (audit)",
                "Zero",
                "Negative",
                "Missing",
                "Non-int",
                "Non-finite",
                "Non-numeric",
            ],
            by_em_rows,
        )
    )
    lines.extend(["", "### AUDIO PLAY_END duration buckets", ""])
    ap_rows = [
        [
            bucket,
            common.fmt_int(count),
            common.fmt_pct(
                common.pct_ratio(count, ap_dur["rows"]),
                digits=2,
                scale=1.0,
                missing="-",
            ),
        ]
        for bucket, count in ap_dur["duration_buckets"].items()
    ]
    lines.extend(_table(["Bucket", "Rows", "% of AUDIO PLAY_END rows"], ap_rows))
    lines.append("")
    pos = ap_dur["positive_integer"]
    lines.append(
        f"Finite positive integer AUDIO PLAY_END rows: **{common.fmt_int(pos['count'])}**, sum **{common.fmt_int(pos['sum_ms'])} ms** "
        f"({_fmt_hours(pos['sum_ms'])}), min {common.fmt_int(pos['min_ms'])} ms, median {common.fmt_int(pos['median_ms'])} ms, "
        f"mean {common.fmt_int(pos['mean_ms'])} ms, p90 {common.fmt_int(pos['p90_ms'])} ms, p99 {common.fmt_int(pos['p99_ms'])} ms, "
        f"p999 {common.fmt_int(pos['p999_ms'])} ms, max {common.fmt_int(pos['max_ms'])} ms."
    )
    lines.append("")
    return lines


def _render_duration_anomalies_section(result: dict[str, Any]) -> list[str]:
    ap_anom = result["duration_audit"]["audio_play_end"][
        "anomalies_flagged_separately"
    ]
    lines: list[str] = [
        "### Flagged anomalies (reported separately; positive-integer rows remain in comparable sums)",
        "",
    ]
    gt_media = ap_anom["play_duration_gt_media_duration"]
    gt24 = ap_anom["play_duration_gt_24h"]
    gt7d = ap_anom["play_duration_gt_7d"]
    neg = ap_anom["negative_play_duration"]
    zero = ap_anom["zero_play_duration"]
    anomaly_rows = [
        [
            "Play duration > media duration",
            common.fmt_int(gt_media["rows"]),
            common.fmt_int(gt_media["excess_ms"]),
            "Included in comparable sum; excess ms is excess over recorded media duration",
        ],
        [
            "Play duration > 24h",
            common.fmt_int(gt24["rows"]),
            common.fmt_int(gt24["sum_ms"]),
            f"Threshold {common.fmt_int(gt24['threshold_ms'])} ms; included in comparable sum",
        ],
        [
            "Play duration > 7d",
            common.fmt_int(gt7d["rows"]),
            common.fmt_int(gt7d["sum_ms"]),
            f"Threshold {common.fmt_int(gt7d['threshold_ms'])} ms; included in comparable sum",
        ],
        [
            "Negative play duration",
            common.fmt_int(neg["rows"]),
            common.fmt_int(neg["sum_ms"]),
            f"Excluded from sums; min {common.fmt_int(neg['min_ms'])} ms",
        ],
        [
            "Zero play duration",
            common.fmt_int(zero["rows"]),
            "0",
            "Excluded from comparable time sums",
        ],
    ]
    lines.extend(_table(["Anomaly", "Rows", "Milliseconds", "Treatment"], anomaly_rows))
    lines.append("")
    media_buckets = ap_anom["media_duration_buckets_for_qualifying_rows"]
    lines.append(
        "Media duration comparison basis (qualifying rows): "
        + ", ".join(
            f"{bucket}={common.fmt_int(count)}"
            for bucket, count in media_buckets.items()
        )
        + f"; less than media duration={common.fmt_int(ap_anom['play_duration_lt_media_duration_rows'])}, "
        + f"equal={common.fmt_int(ap_anom['play_duration_eq_media_duration_rows'])}. "
        + "Only positive-integer media durations are compared; zero/missing/other media durations are counted but not compared."
    )
    lines.append("")
    return lines


def _render_duration_section(result: dict[str, Any]) -> list[str]:
    lines: list[str] = []
    lines.extend(_render_duration_buckets_section(result))
    lines.extend(_render_duration_anomalies_section(result))
    return lines


def _render_recorded_baseline_section(result: dict[str, Any]) -> list[str]:
    rec = result["recorded_audio_play_end"]
    local_denom = rec["local_breakdown_denominator"]
    lines: list[str] = [
        "## 5. Recorded AUDIO PLAY_END time baseline",
        "",
        f"- Qualifying `PLAY_END` + `AUDIO` rows with finite positive integer `Play Duration Milliseconds`: **{common.fmt_int(rec['qualifying_rows'])}**.",
        f"- Comparable recorded time sum: **{common.fmt_int(rec['recorded_sum_ms'])} ms** = **{_fmt_hours(rec['recorded_sum_ms'])}** (hours shown at 3,600,000 ms/hour). No deduplication, no caps, no anomaly removal.",
        f"- Distinct local active days: **{common.fmt_int(rec['distinct_active_days'])}**; local qualifying date range {rec['local_date_range']['min']} to {rec['local_date_range']['max']}.",
        f"- Local date differs from UTC date for **{common.fmt_int(rec['rows_where_local_date_differs_from_utc_date'])}** qualifying rows; local year differs from UTC year for **{common.fmt_int(rec['rows_where_local_year_differs_from_utc_year'])}** qualifying rows.",
        "",
        "### Exclusions and reconciliation",
        "",
    ]
    exclusions = rec["exclusions"]
    nonpos = exclusions["audio_play_end_non_positive_or_invalid_rows"]
    lines.append(
        f"- AUDIO PLAY_END rows excluded from time sum because duration is non-positive/missing/invalid: {common.fmt_int(nonpos['rows'])} rows ("
        + ", ".join(
            f"{bucket}={common.fmt_int(count)}"
            for bucket, count in nonpos["by_bucket"].items()
        )
        + ")."
    )
    lines.append(
        f"- Non-AUDIO PLAY_END rows excluded from audio baseline: {common.fmt_int(exclusions['play_end_non_audio_rows'])}."
    )
    lines.append(
        f"- Rows that are neither AUDIO PLAY_END nor non-AUDIO PLAY_END (e.g., PLAY_START, LYRIC_DISPLAY): {common.fmt_int(exclusions['rows_that_are_neither_audio_nor_non_audio_play_end'])}."
    )
    lines.append(
        f"- Local breakdown rows excluded for missing/invalid timestamp or offset: {common.fmt_int(local_denom['excluded_rows'])} rows / {common.fmt_int(local_denom['excluded_sum_ms'])} ms; reconciliation rows={local_denom['reconciles_rows']}, ms={local_denom['reconciles_ms']}."
    )
    lines.append(
        f"- Top-pair rows excluded for missing Song Name or Album Name: {common.fmt_int(exclusions['top_pairs_excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(exclusions['top_pairs_excluded_sum_ms_missing_song_or_album'])} ms."
    )
    lines.append(
        f"- Offset distribution among qualifying rows (seconds): "
        + ", ".join(
            f"{key}={common.fmt_int(value)}"
            for key, value in rec["offset_seconds_distribution_qualifying_rows"].items()
        )
        + "."
    )
    lines.append("")
    return lines


def _render_bucket_table(
    title: str, store: dict[str, Any], label: str
) -> list[str]:
    lines: list[str] = [f"### {title}", ""]
    rows = [
        [
            key,
            common.fmt_int(info["rows"]),
            common.fmt_int(info["sum_ms"]),
            _fmt_hours(info["sum_ms"]),
            common.fmt_pct(info["pct_of_total_ms"], digits=2, scale=1.0, missing="-"),
            common.fmt_int(info["active_days"]),
        ]
        for key, info in store.items()
    ]
    lines.extend(
        _table(
            [label, "Qualifying rows", "Recorded ms", "Hours", "% of total ms", "Active days"],
            rows,
        )
    )
    lines.append("")
    return lines


def _format_peak_hour(peak: dict[str, Any] | None) -> str:
    if not peak:
        return "none"
    return (
        f"hour {peak['hour']} ({common.fmt_int(peak['sum_ms'])} ms, "
        f"{common.fmt_pct(peak['pct_of_total_ms'], digits=2, scale=1.0, missing='-')})"
    )


def _render_time_breakdowns_section(result: dict[str, Any]) -> list[str]:
    rec = result["recorded_audio_play_end"]
    lines: list[str] = [
        "## 6. Time breakdowns (local = UTC event start + signed offset)",
        "",
        "All tables below use the **local breakdown denominator** above. `active_days` = distinct local calendar dates represented in that bucket. "
        "For local-hour buckets, `active_days` counts dates with at least one qualifying row in that hour, so hour active-day counts overlap and do not sum to the overall active-day count. "
        "Percentages use total qualifying `recorded_sum_ms` as denominator (including any local-excluded rows), so they may sum to slightly less than 100% if local exclusions exist.",
        "",
    ]
    lines.extend(
        _render_bucket_table(
            "By local year", rec["by_local_year"], "Local year"
        )
    )
    lines.extend(
        _render_bucket_table(
            "By local year-month (observed year-months only)",
            rec["by_year_month"],
            "Year-month",
        )
    )
    lines.extend(
        _render_bucket_table(
            "By calendar month of year (aggregated across years)",
            rec["by_month_of_year"],
            "Month",
        )
    )
    lines.extend(
        _render_bucket_table(
            "By local weekday", rec["by_weekday"], "Weekday"
        )
    )
    lines.extend(
        _render_bucket_table(
            "By local hour (0-23)", rec["by_local_hour"], "Local hour"
        )
    )

    sens = rec["sensitivity_excluding_gt_24h"]
    lines.extend(
        [
            "### Sensitivity check: excluding >24h durations (raw baseline retained)",
            "",
        ]
    )
    lines.append(
        f"- Question: {_md_cell(sens['question'])} Raw baseline above is unchanged and still includes every positive-integer row."
    )
    lines.append(
        f"- Qualifying rows with duration > {common.fmt_int(sens['threshold_ms'])} ms: {common.fmt_int(sens['all_qualifying_gt_24h_rows'])} row(s) / {common.fmt_int(sens['all_qualifying_gt_24h_sum_ms'])} ms total; local-valid portion {common.fmt_int(sens['local_gt_24h_rows'])} row(s) / {common.fmt_int(sens['local_gt_24h_sum_ms'])} ms."
    )
    lines.append(
        f"- Raw total: {common.fmt_int(sens['raw_total_ms'])} ms; trimmed total excluding >24h rows: {common.fmt_int(sens['trimmed_total_ms'])} ms ({_fmt_hours(sens['trimmed_total_ms'])})."
    )
    lines.append(
        f"- Peak local hour raw: {_format_peak_hour(sens['raw_peak_local_hour'])}; excluding >24h: {_format_peak_hour(sens['trimmed_peak_local_hour'])}; peak local hour changes: **{'yes' if sens['peak_local_hour_changes'] else 'no'}**."
    )
    lines.append("")
    return lines


def _render_end_reason_section(result: dict[str, Any]) -> list[str]:
    rec = result["recorded_audio_play_end"]
    lines: list[str] = [
        "## 7. End reason comparison (AUDIO PLAY_END segments, not plays)",
        "",
        "### Exact End Reason Type for AUDIO PLAY_END rows",
        "",
    ]
    reason_out = rec["end_reason_comparison"]["by_end_reason"]
    exact_rows = []
    for reason, info in reason_out.items():
        buckets = info["duration_buckets"]
        other_invalid = (
            buckets["missing"]
            + buckets["non_integer"]
            + buckets["non_finite"]
            + buckets["non_numeric"]
        )
        exact_rows.append(
            [
                _display_label(reason),
                common.fmt_int(info["total_audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(buckets["zero"]),
                common.fmt_int(buckets["negative"]),
                common.fmt_int(other_invalid),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(
                    info["pct_of_total_qualifying_ms"],
                    digits=2,
                    scale=1.0,
                    missing="-",
                ),
                _fmt_seconds(info["mean_ms"]),
                _fmt_seconds(info["median_ms"]),
            ]
        )
    lines.extend(
        _table(
            [
                "End Reason Type",
                "All AUDIO PLAY_END rows",
                "Qualifying rows",
                "Zero",
                "Negative",
                "Missing/non-int/non-finite/non-numeric",
                "Sum ms",
                "Hours",
                "% of total ms",
                "Mean (qualifying)",
                "Median (qualifying)",
            ],
            exact_rows,
        )
    )
    lines.extend(
        [
            "",
            "### Segment comparison (mutually exclusive groupings of AUDIO PLAY_END rows)",
            "",
        ]
    )
    seg_rows = []
    for segment, info in rec["end_reason_comparison"]["segments"].items():
        seg_rows.append(
            [
                segment,
                ", ".join(
                    _display_label(r) for r in info["observed_end_reasons"]
                )
                or "-",
                common.fmt_int(info["total_audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(
                    info["pct_of_total_qualifying_ms"],
                    digits=2,
                    scale=1.0,
                    missing="-",
                ),
                _fmt_seconds(info["mean_ms"]),
                _fmt_seconds(info["median_ms"]),
            ]
        )
    lines.extend(
        _table(
            [
                "Segment",
                "Observed end reasons",
                "All AUDIO PLAY_END rows",
                "Qualifying rows",
                "Sum ms",
                "Hours",
                "% of total ms",
                "Mean (qualifying)",
                "Median (qualifying)",
            ],
            seg_rows,
        )
    )
    lines.append("")
    rollup = rec["end_reason_comparison"]["pause_or_scrub_rollup"]
    lines.append(
        f"Non-additive pause-or-scrub rollup: {common.fmt_int(rollup['qualifying_rows'])} qualifying rows, "
        f"{common.fmt_int(rollup['sum_ms'])} ms ({_fmt_hours(rollup['sum_ms'])}), "
        f"{common.fmt_pct(rollup['pct_of_total_qualifying_ms'], digits=2, scale=1.0, missing='-')} of total qualifying ms, "
        f"mean {_fmt_seconds(rollup['mean_ms'])}, median {_fmt_seconds(rollup['median_ms'])}."
    )
    lines.extend(
        [
            "",
            "End reasons describe why a recorded segment ended, not user intent or completed track listens; skips, pauses, scrubs, and natural ends are different segment types over a population of PLAY_END rows.",
            "",
        ]
    )
    return lines


def _render_container_type_section(result: dict[str, Any]) -> list[str]:
    rec = result["recorded_audio_play_end"]
    pcc = rec["playback_container_context"]
    lines: list[str] = [
        "## 8. Playback container context (playlist-origin vs membership; independent of library status)",
        "",
        f"- Basis: {_md_cell(pcc['basis'])}",
        "- All historical listening is retained independent of library status, library flags, playlist membership/references, and favorites; membership is never required for inclusion. Absence or presence of flags or container labels is never interpreted as abandonment, dislike, ownership, or manual intent.",
        "- Playlist-origin distinction: `PLAYLIST` Container Type means playback originated in a playlist context at event time, not that the track is a current member of any library playlist or playlist reference and not whether automatic library additions were enabled. `ALBUM` context does not establish saved-library ownership or exploratory intent; `UNKNOWN`/(empty)/other reported contexts are retained, not imputed.",
        "",
    ]
    ct_out = pcc["by_container_type"]
    if ct_out:
        lines.extend(["### By Container Type (AUDIO PLAY_END rows)", ""])
        ct_rows = [
            [
                key,
                common.fmt_int(info["audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["excluded_non_positive_or_invalid_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(
                    info["pct_of_total_qualifying_ms"],
                    digits=2,
                    scale=1.0,
                    missing="-",
                ),
                _fmt_seconds(info["mean_ms"]),
                _fmt_seconds(info["median_ms"]),
                common.fmt_int(info["active_days"]),
            ]
            for key, info in ct_out.items()
        ]
        lines.extend(
            _table(
                [
                    "Container Type",
                    "All AUDIO PLAY_END rows",
                    "Qualifying rows",
                    "Excluded non-positive/invalid",
                    "Recorded ms",
                    "Hours",
                    "% of total ms",
                    "Mean (qualifying)",
                    "Median (qualifying)",
                    "Active days",
                ],
                ct_rows,
            )
        )
        lines.append("")
        recon = pcc["reconciliation"]
        lines.append(
            f"Container Type reconciliation: qualifying rows {common.fmt_int(recon['by_container_type_qualifying_rows'])} vs total {common.fmt_int(recon['qualifying_rows'])} ({recon['reconciles_qualifying_rows']}); "
            f"recorded ms {common.fmt_int(recon['by_container_type_sum_ms'])} vs total {common.fmt_int(recon['qualifying_sum_ms'])} ({recon['reconciles_sum_ms']}); "
            f"all AUDIO PLAY_END rows {common.fmt_int(recon['by_container_type_audio_play_end_rows'])} vs total {common.fmt_int(recon['audio_play_end_rows_total'])} ({recon['reconciles_audio_play_end_rows']})."
        )
        lines.extend(["", "Container Type interpretations and flags:", ""])
        for key, _info in ct_out.items():
            lines.append(
                f"- `{_md_cell(key)}`: {_md_cell(pcc['container_type_interpretation'].get(key, ''))}"
            )
        lines.append("")
    else:
        lines.extend(
            [
                "No AUDIO PLAY_END rows available for Container Type breakdown.",
                "",
            ]
        )
    return lines


def _render_container_origin_section(result: dict[str, Any]) -> list[str]:
    pcc = result["recorded_audio_play_end"]["playback_container_context"]
    lines: list[str] = []
    co_out = pcc["by_container_origin_type"]
    if co_out is not None:
        lines.extend(
            [
                "### By Container Origin Type (AUDIO PLAY_END rows, playback-context label)",
                "",
            ]
        )
        co_rows = [
            [
                key,
                common.fmt_int(info["audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(
                    info["pct_of_total_qualifying_ms"],
                    digits=2,
                    scale=1.0,
                    missing="-",
                ),
                _fmt_seconds(info["mean_ms"]),
                _fmt_seconds(info["median_ms"]),
                common.fmt_int(info["active_days"]),
            ]
            for key, info in co_out.items()
        ]
        lines.extend(
            _table(
                [
                    "Container Origin Type",
                    "All AUDIO PLAY_END rows",
                    "Qualifying rows",
                    "Recorded ms",
                    "Hours",
                    "% of total ms",
                    "Mean (qualifying)",
                    "Median (qualifying)",
                    "Active days",
                ],
                co_rows,
            )
        )
        lines.extend(["", f"- {_md_cell(pcc['container_origin_type_note'])}", ""])
    else:
        lines.extend(
            [
                "Container Origin Type column absent; origin breakdown unavailable.",
                "",
            ]
        )
    return lines


def _render_container_flags_section(result: dict[str, Any]) -> list[str]:
    pcc = result["recorded_audio_play_end"]["playback_container_context"]
    lines: list[str] = ["### Container context flags and limits", ""]
    for flag in pcc["flags_and_limits"]:
        lines.append(f"- {flag}")
    lines.append("")
    return lines


def _render_container_section(result: dict[str, Any]) -> list[str]:
    lines: list[str] = []
    lines.extend(_render_container_type_section(result))
    lines.extend(_render_container_origin_section(result))
    lines.extend(_render_container_flags_section(result))
    return lines


def _render_top_pairs_section(result: dict[str, Any]) -> list[str]:
    rec = result["recorded_audio_play_end"]
    lines: list[str] = [
        "## 9. Top song+album pairs by recorded AUDIO PLAY_END time",
        "",
    ]
    tp = rec["top_song_album_pairs"]
    lines.append(f"- Grouping: {_md_cell(tp['grouping'])}")
    lines.append(
        f"- Eligible rows/ms: {common.fmt_int(tp['eligible_rows'])} rows / {common.fmt_int(tp['eligible_sum_ms'])} ms across {common.fmt_int(tp['distinct_pairs'])} distinct pairs; excluded {common.fmt_int(tp['excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(tp['excluded_sum_ms_missing_song_or_album'])} ms with missing Song Name or Album Name. Showing top {common.fmt_int(tp['limit'])} by `sum_ms`."
    )
    lines.append(f"- {_md_cell(tp['active_days_note'])}")
    lines.append("")
    if tp["items"]:
        top_rows = [
            [
                item["rank"],
                item["song"],
                item["album"],
                common.fmt_int(item["qualifying_rows"]),
                common.fmt_int(item["sum_ms"]),
                _fmt_hours(item["sum_ms"]),
                common.fmt_pct(
                    item["pct_of_total_qualifying_ms"],
                    digits=2,
                    scale=1.0,
                    missing="-",
                ),
                common.fmt_int(item["active_days"]),
            ]
            for item in tp["items"]
        ]
        lines.extend(
            _table(
                [
                    "Rank",
                    "Song Name",
                    "Album Name",
                    "Qualifying rows",
                    "Recorded ms",
                    "Hours",
                    "% of total ms",
                    "Active days",
                ],
                top_rows,
            )
        )
    else:
        lines.append("No eligible song+album pairs.")
    lines.extend(
        [
            "",
            "Strings are shown only in this ignored local report/JSON and are deliberately omitted from console output.",
            "",
        ]
    )
    return lines


def _render_limitations_section(result: dict[str, Any]) -> list[str]:
    lines: list[str] = [
        "## 10. Limitations and interpretation caveats",
        "",
    ]
    for item in result["limitations"]:
        lines.append(f"- {item}")
    lines.extend(
        [
            "",
            "## 11. Machine-readable output",
            "",
            f"- JSON schema version: {result['schema_version']}. Full field-level missingness, all event/media end-reason combinations, per-bucket aggregates, playback container context, >24h sensitivity, and the top-pair list are in the companion JSON file (`analysis/local/history.json` by default).",
            "",
        ]
    )
    return lines


def build_markdown_report(result: dict[str, Any]) -> str:
    """Build a readable aggregate report from the analyzed result."""
    lines: list[str] = []
    lines.extend(_render_title_and_scope_section(result))
    lines.extend(_render_row_event_type_section(result))
    lines.extend(_render_date_offset_coverage_section(result))
    lines.extend(_render_duplicate_missing_section(result))
    lines.extend(_render_duration_section(result))
    lines.extend(_render_recorded_baseline_section(result))
    lines.extend(_render_time_breakdowns_section(result))
    lines.extend(_render_end_reason_section(result))
    lines.extend(_render_container_section(result))
    lines.extend(_render_top_pairs_section(result))
    lines.extend(_render_limitations_section(result))
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Stream Apple Music Play Activity.csv and write descriptive aggregate "
            "history analysis to ignored local JSON and Markdown outputs."
        )
    )
    parser.add_argument(
        "--input",
        default=DEFAULT_INPUT,
        help=(
            "CSV file or directory to search recursively for "
            f"'{CSV_NAME}' (default: {DEFAULT_INPUT})."
        ),
    )
    parser.add_argument(
        "--output-prefix",
        default=str(Path(__file__).resolve().parents[2] / "local" / "history"),
        help=(
            "Output path prefix; writes <prefix>.json and <prefix>.md "
            "(default: analysis/local/history)."
        ),
    )
    parser.add_argument(
        "--top",
        type=int,
        default=DEFAULT_TOP_N,
        help=f"Number of top song+album pairs to include (default: {DEFAULT_TOP_N}).",
    )
    args = parser.parse_args(argv)

    try:
        if args.top < 0:
            raise HistoryError("--top must be >= 0")
        csv_path = find_activity_csv(args.input)
        prefix = Path(args.output_prefix)
        json_path = Path(str(prefix) + ".json")
        md_path = Path(str(prefix) + ".md")
        from amstats.storage import export_cache

        key = None
        try:
            key = export_cache.compute_key(
                "history",
                1,
                inputs=[("play_activity", csv_path)],
                options={
                    "input": str(args.input),
                    "output_prefix": str(args.output_prefix),
                    "top": args.top,
                },
                modules=[sys.modules[__name__]],
            )
            cached = export_cache.load_cached(
                "history", 1, key, ["json", "md", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(json_path, cached["json"])
                export_cache.write_atomic_bytes(md_path, cached["md"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        result = analyze_csv(csv_path, top_n=args.top)

        json_text = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
        md_text = build_markdown_report(result)
        json_bytes = json_text.encode("utf-8")
        md_bytes = md_text.encode("utf-8")
        private_io.write_outputs_atomic(
            [(str(json_path), json_text), (str(md_path), md_text)]
        )

        rec = result["recorded_audio_play_end"]
        # Safe aggregate summary only: no names, identifiers, or raw rows.
        stdout_text = "\n".join(
            [
                f"Input file: {result['source']['file_name']}",
                f"Rows scanned: {result['source']['rows_scanned']}",
                f"Qualifying AUDIO PLAY_END rows: {rec['qualifying_rows']}",
                "Recorded AUDIO PLAY_END time: "
                f"{rec['recorded_sum_ms']} ms ({rec['recorded_hours']} hours)",
                f"Distinct local active days: {rec['distinct_active_days']}",
                f"Wrote {json_path}",
                f"Wrote {md_path}",
            ]
        ) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "history",
                1,
                key,
                {
                    "json": json_bytes,
                    "md": md_bytes,
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
        return 0
    except HistoryError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2
    except UnicodeError:
        print("Error: Input file is not valid UTF-8", file=sys.stderr)
        return 2
    except csv.Error:
        print("Error: CSV parse error", file=sys.stderr)
        return 2
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"Error: {detail}", file=sys.stderr)
        return 2
    except (OverflowError, ValueError, TypeError, KeyError):
        print("Error: Input file is malformed", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
