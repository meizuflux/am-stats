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


def analyze_csv(csv_path: str | os.PathLike[str], top_n: int = DEFAULT_TOP_N) -> dict[str, Any]:
    """Stream the CSV and return a machine-readable descriptive aggregate."""
    if top_n < 0:
        raise HistoryError("--top must be >= 0")
    path = Path(csv_path)
    if not path.is_file():
        raise HistoryError(f"CSV file does not exist: {path}")

    file_size = path.stat().st_size

    rows_scanned = 0
    malformed_rows = 0
    missing_counts: list[int] = []
    missing_cell_total = 0

    event_type_counts: Counter[str] = Counter()
    media_type_counts: Counter[str] = Counter()
    event_media_counts: Counter[str] = Counter()
    end_reason_type_counts: Counter[str] = Counter()
    end_reason_by_event_media: Counter[str] = Counter()
    item_type_counts: Counter[str] = Counter()
    container_type_counts: Counter[str] = Counter()

    missing_timestamp_rows = 0
    invalid_timestamp_rows = 0
    valid_timestamp_rows = 0
    utc_min: datetime | None = None
    utc_max: datetime | None = None
    local_all_min: datetime | None = None
    local_all_max: datetime | None = None
    local_all_valid_rows = 0

    missing_offset_rows = 0
    invalid_offset_rows = 0
    out_of_range_offset_rows = 0
    offset_distribution: Counter[str] = Counter()
    offset_qualifying_distribution: Counter[str] = Counter()

    by_utc_year: dict[str, dict[str, Any]] = {}

    seen_event_ids: set[str] = set()
    missing_event_id_rows = 0
    duplicate_event_id_counts: dict[str, int] = {}
    seen_row_hashes: set[bytes] = set()
    exact_duplicate_extra_rows = 0

    all_duration_by_event_media: dict[str, dict[str, Any]] = defaultdict(
        lambda: {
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
    )

    audio_play_end_total_rows = 0
    non_audio_play_end_rows = 0
    ap_buckets: Counter[str] = Counter()
    ap_negative_sum_ms = 0
    ap_negative_min_ms: int | None = None

    reason_stats: dict[str, dict[str, Any]] = {}
    container_context_stats: dict[str, dict[str, Any]] = {}
    container_origin_stats: dict[str, dict[str, Any]] = {}
    qualifying_rows = 0
    qualifying_sum_ms = 0
    audio_positive_values: list[int] = []

    local_valid_qualifying_rows = 0
    local_valid_qualifying_ms = 0
    local_valid_gt24_rows = 0
    local_valid_gt24_sum_ms = 0
    local_excluded_rows = 0
    local_excluded_ms = 0
    local_excluded_by_reason = {
        "missing_or_invalid_timestamp": {"rows": 0, "sum_ms": 0},
        "missing_or_invalid_offset": {"rows": 0, "sum_ms": 0},
    }
    local_date_differs_rows = 0
    local_year_differs_rows = 0
    local_qual_min: datetime | None = None
    local_qual_max: datetime | None = None

    gt24_count = 0
    gt24_sum_ms = 0
    gt24_by_reason: Counter[str] = Counter()
    gt7d_count = 0
    gt7d_sum_ms = 0

    media_duration_buckets_qualifying: Counter[str] = Counter()
    gt_media_count = 0
    gt_media_excess_sum_ms = 0
    gt_media_by_reason: Counter[str] = Counter()
    eq_media_count = 0
    lt_media_count = 0

    pair_stats: dict[tuple[str, str], list[Any]] = {}
    pair_eligible_rows = 0
    pair_eligible_ms = 0
    pair_excluded_rows = 0
    pair_excluded_ms = 0

    all_active_dates: set[str] = set()
    year_local: dict[str, dict[str, Any]] = {}
    year_month_local: dict[str, dict[str, Any]] = {}
    month_local = {f"{month:02d}": _new_bucket() for month in range(1, 13)}
    weekday_local = {day: _new_bucket() for day in WEEKDAYS}
    hour_local = {f"{hour:02d}": _new_bucket() for hour in range(24)}
    hour_local_excl_gt24 = {
        f"{hour:02d}": _new_bucket() for hour in range(24)
    }

    with open(path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header_raw = next(reader)
        except StopIteration:
            raise HistoryError("CSV file is empty (no header row)") from None
        except csv.Error:
            raise HistoryError(f"CSV parse error at line {reader.line_num}") from None

        header = list(header_raw)
        ncols = len(header)
        col_index = {name: idx for idx, name in enumerate(header)}
        missing_required = [name for name in REQUIRED_COLUMNS if name not in col_index]
        if missing_required:
            raise HistoryError(
                "Missing required CSV column(s): " + ", ".join(missing_required)
            )
        missing_counts = [0] * ncols

        i_event = col_index["Event Type"]
        i_media = col_index["Media Type"]
        i_start = col_index["Event Start Timestamp"]
        i_offset = col_index["UTC Offset In Seconds"]
        i_duration = col_index["Play Duration Milliseconds"]
        i_reason = col_index["End Reason Type"]
        i_event_id = col_index["Event ID"]
        i_song = col_index["Song Name"]
        i_album = col_index["Album Name"]
        i_media_duration = col_index["Media Duration In Milliseconds"]
        i_item = col_index.get("Item Type")
        i_container = col_index.get("Container Type")
        i_container_origin = col_index.get("Container Origin Type")

        try:
            for raw_row in reader:
                rows_scanned += 1
                if len(raw_row) != ncols:
                    malformed_rows += 1
                    if len(raw_row) < ncols:
                        row = raw_row + [""] * (ncols - len(raw_row))
                    else:
                        row = raw_row[:ncols]
                else:
                    row = raw_row

                row_missing = 0
                for idx, value in enumerate(row):
                    if not value or (value[0].isspace() and not value.strip()):
                        missing_counts[idx] += 1
                        row_missing += 1
                missing_cell_total += row_missing

                digest = hashlib.sha256(
                    "\x1f".join(row).encode("utf-8", "surrogatepass")
                ).digest()
                if digest in seen_row_hashes:
                    exact_duplicate_extra_rows += 1
                else:
                    seen_row_hashes.add(digest)

                event_type = row[i_event].strip()
                media_type = row[i_media].strip()
                end_reason = row[i_reason].strip()
                event_id = row[i_event_id].strip()

                event_type_counts[event_type] += 1
                media_type_counts[media_type] += 1
                event_media_key = f"{event_type}|{media_type}"
                event_media_counts[event_media_key] += 1
                end_reason_type_counts[end_reason] += 1
                end_reason_by_event_media[
                    f"{event_type}|{media_type}|{end_reason}"
                ] += 1
                if i_item is not None:
                    item_type_counts[row[i_item].strip()] += 1
                if i_container is not None:
                    container_type_counts[row[i_container].strip()] += 1

                if not event_id:
                    missing_event_id_rows += 1
                elif event_id in seen_event_ids:
                    duplicate_event_id_counts[event_id] = (
                        duplicate_event_id_counts.get(event_id, 1) + 1
                    )
                else:
                    seen_event_ids.add(event_id)

                duration_bucket, duration_value = classify_duration_ms(
                    row[i_duration]
                )
                duration_stat = all_duration_by_event_media[event_media_key]
                duration_stat["rows"] += 1
                duration_stat[duration_bucket] += 1
                if duration_bucket == "positive_integer":
                    duration_stat["positive_sum_ms"] += duration_value or 0

                timestamp_status, utc_dt = parse_utc_timestamp(row[i_start])
                if timestamp_status == "missing":
                    missing_timestamp_rows += 1
                elif timestamp_status == "invalid":
                    invalid_timestamp_rows += 1
                else:
                    valid_timestamp_rows += 1
                    assert utc_dt is not None
                    if utc_min is None or utc_dt < utc_min:
                        utc_min = utc_dt
                    if utc_max is None or utc_dt > utc_max:
                        utc_max = utc_dt
                    year_key = str(utc_dt.year)
                    year_info = by_utc_year.get(year_key)
                    if year_info is None:
                        year_info = {
                            "rows": 0,
                            "event_type_counts": Counter(),
                            "audio_play_end_rows": 0,
                            "first_utc": None,
                            "last_utc": None,
                        }
                        by_utc_year[year_key] = year_info
                    year_info["rows"] += 1
                    year_info["event_type_counts"][event_type] += 1
                    if event_type == "PLAY_END" and media_type == "AUDIO":
                        year_info["audio_play_end_rows"] += 1
                    if year_info["first_utc"] is None or utc_dt < year_info["first_utc"]:
                        year_info["first_utc"] = utc_dt
                    if year_info["last_utc"] is None or utc_dt > year_info["last_utc"]:
                        year_info["last_utc"] = utc_dt

                offset_status, offset_seconds = classify_offset(row[i_offset])
                local_dt_row: datetime | None = None
                if offset_status == "missing":
                    missing_offset_rows += 1
                elif offset_status == "invalid":
                    invalid_offset_rows += 1
                elif offset_status == "out_of_range":
                    out_of_range_offset_rows += 1
                else:
                    assert offset_seconds is not None
                    offset_distribution[str(offset_seconds)] += 1
                    if utc_dt is not None:
                        local_dt_row = to_local_datetime(utc_dt, offset_seconds)
                        local_all_valid_rows += 1
                        if local_all_min is None or local_dt_row < local_all_min:
                            local_all_min = local_dt_row
                        if local_all_max is None or local_dt_row > local_all_max:
                            local_all_max = local_dt_row

                if event_type == "PLAY_END" and media_type == "AUDIO":
                    audio_play_end_total_rows += 1
                    container_type_label = (
                        _context_label(row[i_container])
                        if i_container is not None
                        else "(column_missing)"
                    )
                    container_origin_label = (
                        _context_label(row[i_container_origin])
                        if i_container_origin is not None
                        else None
                    )
                    ct_stat = container_context_stats.get(container_type_label)
                    if ct_stat is None:
                        ct_stat = _new_context_stat()
                        container_context_stats[container_type_label] = ct_stat
                    ct_stat["all_rows"] += 1
                    ct_stat["buckets"][duration_bucket] += 1
                    co_stat: dict[str, Any] | None = None
                    if container_origin_label is not None:
                        co_stat = container_origin_stats.get(container_origin_label)
                        if co_stat is None:
                            co_stat = _new_context_stat()
                            container_origin_stats[container_origin_label] = co_stat
                        co_stat["all_rows"] += 1
                        co_stat["buckets"][duration_bucket] += 1

                    reason_stat = reason_stats.get(end_reason)
                    if reason_stat is None:
                        reason_stat = {
                            "total_rows": 0,
                            "buckets": Counter(),
                            "qualifying_rows": 0,
                            "sum_ms": 0,
                            "durations": [],
                        }
                        reason_stats[end_reason] = reason_stat
                    reason_stat["total_rows"] += 1
                    reason_stat["buckets"][duration_bucket] += 1
                    ap_buckets[duration_bucket] += 1

                    if duration_bucket == "negative":
                        assert duration_value is not None
                        ap_negative_sum_ms += duration_value
                        if ap_negative_min_ms is None or duration_value < ap_negative_min_ms:
                            ap_negative_min_ms = duration_value
                    elif duration_bucket == "positive_integer":
                        assert duration_value is not None
                        qualifying_rows += 1
                        qualifying_sum_ms += duration_value
                        audio_positive_values.append(duration_value)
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
                            offset_qualifying_distribution[str(offset_seconds)] += 1

                        local_date: str | None = None
                        if utc_dt is not None and local_dt_row is not None:
                            assert offset_seconds is not None
                            local_valid_qualifying_rows += 1
                            local_valid_qualifying_ms += duration_value
                            if local_qual_min is None or local_dt_row < local_qual_min:
                                local_qual_min = local_dt_row
                            if local_qual_max is None or local_dt_row > local_qual_max:
                                local_qual_max = local_dt_row
                            local_date = local_dt_row.date().isoformat()
                            all_active_dates.add(local_date)
                            ct_stat["dates"].add(local_date)
                            if co_stat is not None:
                                co_stat["dates"].add(local_date)
                            year_key = str(local_dt_row.year)
                            if year_key not in year_local:
                                year_local[year_key] = _new_bucket()
                            _add_to_bucket(year_local[year_key], duration_value, local_date)
                            ym_key = f"{local_dt_row.year:04d}-{local_dt_row.month:02d}"
                            if ym_key not in year_month_local:
                                year_month_local[ym_key] = _new_bucket()
                            _add_to_bucket(year_month_local[ym_key], duration_value, local_date)
                            month_key = f"{local_dt_row.month:02d}"
                            _add_to_bucket(month_local[month_key], duration_value, local_date)
                            weekday_key = WEEKDAYS[local_dt_row.weekday()]
                            _add_to_bucket(weekday_local[weekday_key], duration_value, local_date)
                            hour_key = f"{local_dt_row.hour:02d}"
                            _add_to_bucket(hour_local[hour_key], duration_value, local_date)
                            if duration_value <= DAY_MS:
                                _add_to_bucket(
                                    hour_local_excl_gt24[hour_key],
                                    duration_value,
                                    local_date,
                                )
                            else:
                                local_valid_gt24_rows += 1
                                local_valid_gt24_sum_ms += duration_value
                            if local_date != utc_dt.date().isoformat():
                                local_date_differs_rows += 1
                            if local_dt_row.year != utc_dt.year:
                                local_year_differs_rows += 1
                        else:
                            local_excluded_rows += 1
                            local_excluded_ms += duration_value
                            exclusion_key = (
                                "missing_or_invalid_timestamp"
                                if utc_dt is None
                                else "missing_or_invalid_offset"
                            )
                            local_excluded_by_reason[exclusion_key]["rows"] += 1
                            local_excluded_by_reason[exclusion_key]["sum_ms"] += duration_value

                        if duration_value > DAY_MS:
                            gt24_count += 1
                            gt24_sum_ms += duration_value
                            gt24_by_reason[end_reason] += 1
                        if duration_value > WEEK_MS:
                            gt7d_count += 1
                            gt7d_sum_ms += duration_value

                        media_bucket, media_value = classify_duration_ms(
                            row[i_media_duration]
                        )
                        media_duration_buckets_qualifying[media_bucket] += 1
                        if media_bucket == "positive_integer":
                            assert media_value is not None
                            if duration_value > media_value:
                                gt_media_count += 1
                                gt_media_excess_sum_ms += duration_value - media_value
                                gt_media_by_reason[end_reason] += 1
                            elif duration_value == media_value:
                                eq_media_count += 1
                            else:
                                lt_media_count += 1

                        song = row[i_song].strip()
                        album = row[i_album].strip()
                        if song and album:
                            pair_eligible_rows += 1
                            pair_eligible_ms += duration_value
                            pair = pair_stats.get((song, album))
                            if pair is None:
                                pair = [0, 0, set()]
                                pair_stats[(song, album)] = pair
                            pair[0] += duration_value
                            pair[1] += 1
                            if local_date is not None:
                                pair[2].add(local_date)
                        else:
                            pair_excluded_rows += 1
                            pair_excluded_ms += duration_value
                elif event_type == "PLAY_END":
                    non_audio_play_end_rows += 1
        except csv.Error:
            raise HistoryError(f"CSV parse error at line {reader.line_num}") from None

    # ---- Duplicate and missing field audit ---------------------------------
    duplicate_id_count = len(duplicate_event_id_counts)
    duplicate_id_rows_involved = sum(duplicate_event_id_counts.values())
    duplicate_id_extra_rows = sum(
        count - 1 for count in duplicate_event_id_counts.values()
    )

    missing_by_field = {
        header[idx]: {
            "missing_rows": missing_counts[idx],
            "missing_pct": common.pct_ratio(missing_counts[idx], rows_scanned),
        }
        for idx in range(ncols)
    }
    critical_missing = {
        name: {
            "missing_rows": missing_counts[col_index[name]],
            "missing_pct": common.pct_ratio(missing_counts[col_index[name]], rows_scanned),
        }
        for name in CRITICAL_FIELDS
    }

    # ---- Year coverage (UTC) ------------------------------------------------
    coverage_by_utc_year: dict[str, Any] = {}
    if by_utc_year:
        all_years = sorted(int(year) for year in by_utc_year)
        for year in range(all_years[0], all_years[-1] + 1):
            info = by_utc_year.get(str(year))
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

    # ---- Duration audit -----------------------------------------------------
    all_rows_duration_buckets = {
        bucket: sum(
            stat[bucket] for stat in all_duration_by_event_media.values()
        )
        for bucket in DURATION_BUCKET_ORDER
    }
    all_rows_positive_sum_ms = sum(
        stat["positive_sum_ms"] for stat in all_duration_by_event_media.values()
    )
    by_event_media_out = {
        key: {
            "rows": stat["rows"],
            "duration_buckets": {
                bucket: stat[bucket] for bucket in DURATION_BUCKET_ORDER
            },
            "positive_integer_sum_ms": stat["positive_sum_ms"],
        }
        for key, stat in sorted(all_duration_by_event_media.items())
    }

    ap_bucket_counts = {
        bucket: ap_buckets.get(bucket, 0) for bucket in DURATION_BUCKET_ORDER
    }
    audio_positive_summary = summarize_values(audio_positive_values)
    audio_positive_summary["hours"] = round(
        audio_positive_summary["sum_ms"] / HOUR_MS, 6
    )

    negative_by_reason = {
        reason: stat["buckets"].get("negative", 0)
        for reason, stat in sorted(reason_stats.items())
        if stat["buckets"].get("negative", 0)
    }
    zero_by_reason = {
        reason: stat["buckets"].get("zero", 0)
        for reason, stat in sorted(reason_stats.items())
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
            "rows": rows_scanned,
            "duration_buckets": all_rows_duration_buckets,
            "positive_integer_sum_ms": all_rows_positive_sum_ms,
            "note": "All-row counts are audit context only; never used as the recorded audio baseline.",
        },
        "by_event_media": by_event_media_out,
        "audio_play_end": {
            "rows": audio_play_end_total_rows,
            "duration_buckets": ap_bucket_counts,
            "positive_integer": audio_positive_summary,
            "anomalies_flagged_separately": {
                "note": "Anomalies are flagged descriptively; positive-integer AUDIO PLAY_END durations remain in comparable time sums without dedup, capping, or removal.",
                "play_duration_gt_media_duration": {
                    "rows": gt_media_count,
                    "excess_ms": gt_media_excess_sum_ms,
                    "by_end_reason": dict(sorted(gt_media_by_reason.items())),
                    "comparison_definition": "Play Duration Milliseconds > Media Duration In Milliseconds, both finite positive integers; zero/missing/other media durations are not compared.",
                },
                "play_duration_eq_media_duration_rows": eq_media_count,
                "play_duration_lt_media_duration_rows": lt_media_count,
                "media_duration_buckets_for_qualifying_rows": {
                    bucket: media_duration_buckets_qualifying.get(bucket, 0)
                    for bucket in DURATION_BUCKET_ORDER
                },
                "play_duration_gt_24h": {
                    "rows": gt24_count,
                    "sum_ms": gt24_sum_ms,
                    "threshold_ms": DAY_MS,
                    "by_end_reason": dict(sorted(gt24_by_reason.items())),
                },
                "play_duration_gt_7d": {
                    "rows": gt7d_count,
                    "sum_ms": gt7d_sum_ms,
                    "threshold_ms": WEEK_MS,
                },
                "negative_play_duration": {
                    "rows": ap_bucket_counts["negative"],
                    "min_ms": ap_negative_min_ms,
                    "sum_ms": ap_negative_sum_ms,
                    "by_end_reason": negative_by_reason,
                },
                "zero_play_duration": {
                    "rows": ap_bucket_counts["zero"],
                    "by_end_reason": zero_by_reason,
                },
            },
        },
        "non_audio_play_end_rows": non_audio_play_end_rows,
    }

    # ---- Recorded local-time breakdowns ------------------------------------
    def finalize_store(store: dict[str, dict[str, Any]]) -> dict[str, Any]:
        return {
            key: _finalize_bucket(bucket, qualifying_sum_ms)
            for key, bucket in store.items()
        }

    local_years: dict[str, Any] = {}
    if year_local:
        local_year_ints = sorted(int(year) for year in year_local)
        for year in range(local_year_ints[0], local_year_ints[-1] + 1):
            key = str(year)
            bucket = year_local.get(key)
            if bucket is None:
                local_years[key] = _finalize_bucket(_new_bucket(), qualifying_sum_ms)
            else:
                local_years[key] = _finalize_bucket(bucket, qualifying_sum_ms)

    by_year_month = {
        key: _finalize_bucket(year_month_local[key], qualifying_sum_ms)
        for key in sorted(year_month_local)
    }
    by_month_of_year = finalize_store(month_local)
    by_weekday = finalize_store(weekday_local)
    by_local_hour = finalize_store(hour_local)

    local_trimmed_qualifying_ms = (
        local_valid_qualifying_ms - local_valid_gt24_sum_ms
    )
    by_local_hour_excluding_gt_24h = {
        key: _finalize_bucket(bucket, local_trimmed_qualifying_ms)
        for key, bucket in hour_local_excl_gt24.items()
    }
    raw_peak_local_hour = _peak_local_hour(by_local_hour)
    trimmed_peak_local_hour = _peak_local_hour(by_local_hour_excluding_gt_24h)
    raw_peak_hour = raw_peak_local_hour["hour"] if raw_peak_local_hour else None
    trimmed_peak_hour = (
        trimmed_peak_local_hour["hour"] if trimmed_peak_local_hour else None
    )
    sensitivity_excluding_gt_24h = {
        "question": "Does excluding AUDIO PLAY_END rows with Play Duration Milliseconds > 24 hours change the peak local hour?",
        "baseline_retained": "The raw baseline above is unchanged and still includes all finite positive integer AUDIO PLAY_END durations, including >24h rows.",
        "threshold_ms": DAY_MS,
        "all_qualifying_gt_24h_rows": gt24_count,
        "all_qualifying_gt_24h_sum_ms": gt24_sum_ms,
        "local_gt_24h_rows": local_valid_gt24_rows,
        "local_gt_24h_sum_ms": local_valid_gt24_sum_ms,
        "raw_total_ms": qualifying_sum_ms,
        "raw_total_hours": round(qualifying_sum_ms / HOUR_MS, 6),
        "trimmed_total_ms": qualifying_sum_ms - gt24_sum_ms,
        "trimmed_total_hours": round(
            (qualifying_sum_ms - gt24_sum_ms) / HOUR_MS, 6
        ),
        "local_raw_total_ms": local_valid_qualifying_ms,
        "local_trimmed_total_ms": local_trimmed_qualifying_ms,
        "raw_peak_local_hour": raw_peak_local_hour,
        "trimmed_peak_local_hour": trimmed_peak_local_hour,
        "peak_local_hour_changes": raw_peak_hour != trimmed_peak_hour,
        "by_local_hour_excluding_gt_24h": by_local_hour_excluding_gt_24h,
    }

    container_type_out = _finalize_context_store(
        container_context_stats, qualifying_sum_ms
    )
    container_origin_out = (
        _finalize_context_store(container_origin_stats, qualifying_sum_ms)
        if i_container_origin is not None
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
    playback_container_context = {
        "basis": "AUDIO PLAY_END rows only; qualifying_rows are finite positive-integer durations included in recorded_sum_ms. Container Type and Container Origin Type are event-time playback context labels; no library, playlist-reference, or favorites export is joined and no membership filter is applied.",
        "container_type_column_present": i_container is not None,
        "container_origin_type_column_present": i_container_origin is not None,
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
            "audio_play_end_rows_total": audio_play_end_total_rows,
            "reconciles_audio_play_end_rows": container_all_rows_sum
            == audio_play_end_total_rows,
            "by_container_type_qualifying_rows": container_qualifying_rows_sum,
            "qualifying_rows": qualifying_rows,
            "reconciles_qualifying_rows": container_qualifying_rows_sum
            == qualifying_rows,
            "by_container_type_sum_ms": container_sum_ms,
            "qualifying_sum_ms": qualifying_sum_ms,
            "reconciles_sum_ms": container_sum_ms == qualifying_sum_ms,
        },
    }
    library_and_membership_independence = {
        "historical_listening_retained_independent_of_library_status": True,
        "filters_applied_for_library_status": False,
        "filters_applied_for_playlist_membership_or_references": False,
        "filters_applied_for_favorites": False,
        "library_or_playlist_or_favorites_files_joined": False,
        "membership_required_for_inclusion": False,
        "container_type_is_playback_context_not_membership": True,
        "note": "All historical qualifying listening is retained independently of library status, library flags, playlist membership/references, and favorites. No membership or library flag is required for inclusion, and absence or presence of such flags is never interpreted as abandonment, dislike, ownership, or manual intent.",
    }

    # End-reason exact stats and segments.
    reason_rows: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
    for reason, stat in reason_stats.items():
        summary = summarize_values(stat["durations"])
        reason_rows.append((reason, stat, summary))
    reason_rows.sort(key=lambda item: (-item[1]["sum_ms"], -item[1]["total_rows"], item[0]))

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
            "pct_of_total_qualifying_ms": common.pct_ratio(stat["sum_ms"], qualifying_sum_ms),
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
    for reason, stat in reason_stats.items():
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
            "pct_of_total_qualifying_ms": common.pct_ratio(seg["sum_ms"], qualifying_sum_ms),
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
        "pct_of_total_qualifying_ms": common.pct_ratio(pause_scrub_sum_ms, qualifying_sum_ms),
        "mean_ms": (
            round(pause_scrub_sum_ms / pause_scrub_rows, 3)
            if pause_scrub_rows
            else None
        ),
        "median_ms": pause_scrub_summary["median_ms"],
    }

    # Top song+album pairs.
    sorted_pairs = sorted(
        pair_stats.items(),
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
                "pct_of_pair_eligible_ms": common.pct_ratio(pair_ms, pair_eligible_ms),
                "pct_of_total_qualifying_ms": common.pct_ratio(pair_ms, qualifying_sum_ms),
                "active_days": len(pair[2]),
            }
        )

    top_song_album_pairs = {
        "grouping": "Exact trimmed Song Name + Album Name; rows missing either field are excluded and counted.",
        "eligible_rows": pair_eligible_rows,
        "eligible_sum_ms": pair_eligible_ms,
        "excluded_rows_missing_song_or_album": pair_excluded_rows,
        "excluded_sum_ms_missing_song_or_album": pair_excluded_ms,
        "distinct_pairs": len(pair_stats),
        "limit": top_n,
        "items": top_pair_items,
        "active_days_note": "Distinct local dates among qualifying rows for that pair with valid timestamp+offset; pairs are ranked by sum_ms.",
        "reconciliation": {
            "eligible_rows_plus_excluded_rows": pair_eligible_rows + pair_excluded_rows,
            "qualifying_rows": qualifying_rows,
            "eligible_ms_plus_excluded_ms": pair_eligible_ms + pair_excluded_ms,
            "qualifying_sum_ms": qualifying_sum_ms,
        },
    }

    recorded_audio_play_end = {
        "definition": {
            "comparable_time_rows": "Event Type == PLAY_END AND Media Type == AUDIO AND Play Duration Milliseconds is a finite positive integer.",
            "comparable_time_sum": "Sum of Play Duration Milliseconds over all comparable_time_rows, without deduplication, caps, or anomaly removal.",
            "not_plays": "PLAY_END rows are end events/segments, not plays; do not equate row counts or summed end rows with play counts.",
            "local_time": "Local datetime = Event Start Timestamp (UTC) + UTC Offset In Seconds; local date/weekday/hour/year/month are derived from that local datetime.",
            "active_day": "A distinct local calendar date with at least one qualifying (comparable_time_rows) row having a valid timestamp and valid integer offset within +/-14h. Hour-bucket active_days count dates with qualifying activity in that local hour and can overlap across hours.",
        },
        "qualifying_rows": qualifying_rows,
        "recorded_sum_ms": qualifying_sum_ms,
        "recorded_hours": round(qualifying_sum_ms / HOUR_MS, 6),
        "distinct_active_days": len(all_active_dates),
        "library_and_membership_independence": library_and_membership_independence,
        "local_date_range": {
            "min": _format_datetime(local_qual_min),
            "max": _format_datetime(local_qual_max),
        },
        "local_breakdown_denominator": {
            "rows": local_valid_qualifying_rows,
            "sum_ms": local_valid_qualifying_ms,
            "hours": round(local_valid_qualifying_ms / HOUR_MS, 6),
            "excluded_rows": local_excluded_rows,
            "excluded_sum_ms": local_excluded_ms,
            "excluded_by_reason": local_excluded_by_reason,
            "reconciles_rows": local_valid_qualifying_rows + local_excluded_rows
            == qualifying_rows,
            "reconciles_ms": local_valid_qualifying_ms + local_excluded_ms
            == qualifying_sum_ms,
        },
        "exclusions": {
            "audio_play_end_rows_total": audio_play_end_total_rows,
            "audio_play_end_non_positive_or_invalid_rows": {
                "rows": audio_play_end_total_rows - qualifying_rows,
                "by_bucket": {
                    bucket: ap_bucket_counts[bucket]
                    for bucket in DURATION_BUCKET_ORDER
                    if bucket != "positive_integer"
                },
            },
            "play_end_non_audio_rows": non_audio_play_end_rows,
            "rows_that_are_neither_audio_nor_non_audio_play_end": rows_scanned
            - audio_play_end_total_rows
            - non_audio_play_end_rows,
            "top_pairs_excluded_rows_missing_song_or_album": pair_excluded_rows,
            "top_pairs_excluded_sum_ms_missing_song_or_album": pair_excluded_ms,
            "local_breakdown_excluded_rows": local_excluded_rows,
            "local_breakdown_excluded_sum_ms": local_excluded_ms,
            "note": "Exclusion categories describe different filters and are not all mutually exclusive/additive.",
        },
        "offset_seconds_distribution_qualifying_rows": {
            key: offset_qualifying_distribution[key]
            for key in sorted(offset_qualifying_distribution, key=int)
        },
        "rows_where_local_date_differs_from_utc_date": local_date_differs_rows,
        "rows_where_local_year_differs_from_utc_year": local_year_differs_rows,
        "by_local_year": local_years,
        "by_year_month": by_year_month,
        "by_month_of_year": by_month_of_year,
        "by_weekday": by_weekday,
        "by_local_hour": by_local_hour,
        "sensitivity_excluding_gt_24h": sensitivity_excluding_gt_24h,
        "end_reason_comparison": {
            "basis": "AUDIO PLAY_END rows only; qualifying rows are positive-integer durations included in recorded_sum_ms. Other rows are counted and excluded from segment time sums.",
            "reason_to_segment": {
                reason: REASON_TO_SEGMENT.get(reason, "other")
                for reason in sorted(reason_stats)
            },
            "by_end_reason": by_end_reason,
            "segments": segments_out,
            "pause_or_scrub_rollup": pause_or_scrub_rollup,
        },
        "playback_container_context": playback_container_context,
        "top_song_album_pairs": top_song_album_pairs,
    }

    # ---- Limitations --------------------------------------------------------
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

    result: dict[str, Any] = {
        "schema_version": SCHEMA_VERSION,
        "source": {
            "file_name": path.name,
            "bytes": file_size,
            "columns": ncols,
            "rows_scanned": rows_scanned,
            "malformed_rows_padded_or_truncated": malformed_rows,
            "parser": "Python csv.reader streaming; utf-8-sig; standard library only; read-only; no network.",
            "read_only": True,
            "network_used": False,
        },
        "scope": {
            "event_type_counts": _sorted_counts(event_type_counts),
            "media_type_counts": _sorted_counts(media_type_counts),
            "event_media_type_counts": _sorted_counts(event_media_counts),
            "end_reason_type_counts": _sorted_counts(end_reason_type_counts),
            "end_reason_by_event_media": _sorted_counts(end_reason_by_event_media),
            "item_type_counts": _sorted_counts(item_type_counts)
            if i_item is not None
            else None,
            "container_type_counts": _sorted_counts(container_type_counts)
            if i_container is not None
            else None,
            "date_range": {
                "utc": {
                    "min": _format_datetime(utc_min, utc_suffix=True),
                    "max": _format_datetime(utc_max, utc_suffix=True),
                },
                "local": {
                    "min": _format_datetime(local_all_min),
                    "max": _format_datetime(local_all_max),
                },
                "timestamp_audit": {
                    "valid_rows": valid_timestamp_rows,
                    "missing_rows": missing_timestamp_rows,
                    "invalid_rows": invalid_timestamp_rows,
                    "missing_or_invalid_pct_of_rows": common.pct_ratio(missing_timestamp_rows + invalid_timestamp_rows, rows_scanned),
                },
                "local_valid_rows": local_all_valid_rows,
                "local_excluded_rows": rows_scanned - local_all_valid_rows,
            },
            "offset_audit": {
                "valid_range_definition": "Integer seconds in [-50400, +50400] (inclusive, +/-14h); out-of-range offsets are flagged and excluded from local conversions.",
                "rows_valid": sum(offset_distribution.values()),
                "rows_missing": missing_offset_rows,
                "rows_invalid_non_integer": invalid_offset_rows,
                "rows_out_of_range": out_of_range_offset_rows,
                "distinct_valid_offsets": len(offset_distribution),
                "distribution_valid_rows": {
                    key: {
                        "rows": offset_distribution[key],
                        "pct_of_rows": common.pct_ratio(offset_distribution[key], rows_scanned),
                    }
                    for key in sorted(offset_distribution, key=int)
                },
            },
            "coverage_by_utc_year": coverage_by_utc_year,
        },
        "duplicates_and_missing": {
            "event_id": {
                "missing_rows": missing_event_id_rows,
                "distinct_nonempty_ids": len(seen_event_ids),
                "duplicate_ids": duplicate_id_count,
                "rows_involved_in_duplicate_ids": duplicate_id_rows_involved,
                "extra_rows_beyond_first": duplicate_id_extra_rows,
                "max_rows_for_one_id": max(
                    duplicate_event_id_counts.values(), default=1
                ),
            },
            "exact_duplicate_rows": {
                "distinct_row_contents": rows_scanned - exact_duplicate_extra_rows,
                "extra_duplicate_rows_beyond_first": exact_duplicate_extra_rows,
                "extra_duplicate_pct_of_rows": common.pct_ratio(exact_duplicate_extra_rows, rows_scanned),
                "method": "SHA-256 over normalized row cells (separator \\x1f).",
            },
            "missing_cells": {
                "total_missing_cells": missing_cell_total,
                "columns_with_any_missing": sum(
                    1 for count in missing_counts if count > 0
                ),
                "columns_fully_populated": sum(
                    1 for count in missing_counts if count == 0
                ),
                "columns_fully_empty": sum(
                    1 for count in missing_counts if rows_scanned and count == rows_scanned
                ),
                "critical_fields": critical_missing,
                "missing_by_field": missing_by_field,
            },
        },
        "duration_audit": duration_audit,
        "recorded_audio_play_end": recorded_audio_play_end,
        "limitations": limitations,
    }
    return result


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


def build_markdown_report(result: dict[str, Any]) -> str:
    """Build a readable aggregate report from the analyzed result."""
    source = result["source"]
    scope = result["scope"]
    dup = result["duplicates_and_missing"]
    dur = result["duration_audit"]
    rec = result["recorded_audio_play_end"]
    ap_dur = dur["audio_play_end"]
    ap_anom = ap_dur["anomalies_flagged_separately"]
    local_denom = rec["local_breakdown_denominator"]

    lines: list[str] = []

    def add(text: str = "") -> None:
        lines.append(text)

    add("# Apple Music Play Activity - Descriptive History Baseline")
    add()
    add(
        "> Private aggregate report. It contains top song+album metadata in local files only "
        "and is stored under ignored `analysis/local/`. Do not commit or share. "
        "Computed read-only from the local export with Python's standard library; no network, no modeling."
    )
    add()
    add("## Scope, method, and exact denominators")
    add()
    add(f"- Source file: `{_md_cell(source['file_name'])}` ({common.fmt_int(source['bytes'])} bytes, {common.fmt_int(source['columns'])} columns, {common.fmt_int(source['rows_scanned'])} data rows scanned).")
    add(f"- Parser: {_md_cell(source['parser'])}")
    add(f"- Malformed rows padded/truncated while retaining fields: {common.fmt_int(source['malformed_rows_padded_or_truncated'])}.")
    add()
    add("**Read this first: PLAY_END rows are end events/segments, not plays.** No row/play pairing or deduplication is performed. The recorded baseline below counts only `Event Type = PLAY_END` and `Media Type = AUDIO` rows with a finite positive integer `Play Duration Milliseconds`; every such row is included without deduplication or caps, including flagged anomalies.")
    add()
    add("Key denominators:")
    add()
    add(f"- Total data rows scanned: **{common.fmt_int(source['rows_scanned'])}**.")
    add(f"- AUDIO PLAY_END rows (all durations): **{common.fmt_int(rec['exclusions']['audio_play_end_rows_total'])}**.")
    add(f"- Qualifying recorded-time rows (AUDIO PLAY_END with finite positive integer duration): **{common.fmt_int(rec['qualifying_rows'])}**; summed recorded time **{common.fmt_int(rec['recorded_sum_ms'])} ms** ({_fmt_hours(rec['recorded_sum_ms'])}).")
    add(f"- Local time-breakdown denominator (qualifying rows with valid timestamp and valid +/-14h integer offset): **{common.fmt_int(local_denom['rows'])}** rows, **{common.fmt_int(local_denom['sum_ms'])} ms**; excluded from local breakdowns: {common.fmt_int(local_denom['excluded_rows'])} rows / {common.fmt_int(local_denom['excluded_sum_ms'])} ms.")
    add(f"- Distinct local active days (unique local dates among the local breakdown rows): **{common.fmt_int(rec['distinct_active_days'])}**; local date range {rec['local_date_range']['min']} to {rec['local_date_range']['max']}.")
    add(f"- Top-pairs denominator (qualifying rows with non-empty trimmed Song Name and Album Name): **{common.fmt_int(rec['top_song_album_pairs']['eligible_rows'])}** rows / **{common.fmt_int(rec['top_song_album_pairs']['eligible_sum_ms'])} ms**; excluded {common.fmt_int(rec['top_song_album_pairs']['excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(rec['top_song_album_pairs']['excluded_sum_ms_missing_song_or_album'])} ms.")
    add("- Historical listening is retained independently of library status, library flags, playlist membership/references, and favorites; inclusion never requires membership, and absence or presence of flags is never interpreted as abandonment, dislike, ownership, or manual intent.")
    add()

    add("## 1. Row and event-type audit")
    add()
    add("### Event types (all rows)")
    add()
    event_rows = [
        [ _display_label(key), common.fmt_int(count), common.fmt_pct(common.pct_ratio(count, source["rows_scanned"]), digits=2, scale=1.0, missing="-") ]
        for key, count in scope["event_type_counts"].items()
    ]
    lines.extend(_table(["Event Type", "Rows", "% of rows"], event_rows))
    add()
    add("### Event type x media type (all rows)")
    add()
    em_rows = [
        [
            _display_label(key.split("|", 1)[0]),
            _display_label(key.split("|", 1)[1]) if "|" in key else "",
            common.fmt_int(count),
            common.fmt_pct(common.pct_ratio(count, source["rows_scanned"]), digits=2, scale=1.0, missing="-"),
        ]
        for key, count in scope["event_media_type_counts"].items()
    ]
    lines.extend(_table(["Event Type", "Media Type", "Rows", "% of rows"], em_rows))
    add()
    add("### End Reason Type (all rows)")
    add()
    er_rows = [
        [_display_label(key), common.fmt_int(count), common.fmt_pct(common.pct_ratio(count, source["rows_scanned"]), digits=2, scale=1.0, missing="-")]
        for key, count in scope["end_reason_type_counts"].items()
    ]
    lines.extend(_table(["End Reason Type", "Rows", "% of rows"], er_rows))
    add()
    if scope.get("item_type_counts") is not None:
        add("### Item Type (all rows, audit context)")
        add()
        it_rows = [
            [_display_label(key), common.fmt_int(count)]
            for key, count in scope["item_type_counts"].items()
        ]
        lines.extend(_table(["Item Type", "Rows"], it_rows))
        add()
    add("Event/media rows are audit context only. In particular, non-PLAY_END events and non-AUDIO media are excluded from the recorded audio baseline.")
    add()

    add("## 2. Date range, offset, and coverage audit")
    add()
    dr = scope["date_range"]
    ts_audit = dr["timestamp_audit"]
    add(f"- UTC Event Start Timestamp range (valid timestamps): **{dr['utc']['min']}** to **{dr['utc']['max']}**.")
    add(f"- Timestamps: {common.fmt_int(ts_audit['valid_rows'])} valid, {common.fmt_int(ts_audit['missing_rows'])} missing, {common.fmt_int(ts_audit['invalid_rows'])} invalid ({common.fmt_pct(ts_audit['missing_or_invalid_pct_of_rows'], digits=2, scale=1.0, missing="-")} missing or invalid).")
    add(f"- Local datetime range (valid timestamp + valid offset, all rows): **{dr['local']['min']}** to **{dr['local']['max']}**; {common.fmt_int(dr['local_valid_rows'])} rows included, {common.fmt_int(dr['local_excluded_rows'])} excluded from local conversions.")
    add()
    oa = scope["offset_audit"]
    add("### UTC Offset In Seconds audit")
    add()
    add(f"- Valid offsets: {common.fmt_int(oa['rows_valid'])} rows across {common.fmt_int(oa['distinct_valid_offsets'])} distinct offsets; missing {common.fmt_int(oa['rows_missing'])}; non-integer/invalid {common.fmt_int(oa['rows_invalid_non_integer'])}; out-of-range {common.fmt_int(oa['rows_out_of_range'])}.")
    add(f"- Range definition: {_md_cell(oa['valid_range_definition'])}")
    add()
    offset_rows = [
        [
            key,
            f"{int(key) / 3600.0:+.2f} h",
            common.fmt_int(item["rows"]),
            common.fmt_pct(item["pct_of_rows"], digits=2, scale=1.0, missing="-"),
        ]
        for key, item in sorted(oa["distribution_valid_rows"].items(), key=lambda kv: int(kv[0]))
    ]
    lines.extend(_table(["Offset (seconds)", "Offset (hours)", "Rows", "% of rows"], offset_rows))
    add()
    add("### Coverage by UTC year (all rows with valid UTC timestamps)")
    add()
    event_type_columns = list(scope["event_type_counts"].keys())
    year_rows = []
    for year, info in scope["coverage_by_utc_year"].items():
        row = [year, common.fmt_int(info["rows"])]
        for ev in event_type_columns:
            row.append(common.fmt_int(info["event_type_counts"].get(ev, 0)))
        row.extend(
            [
                common.fmt_int(info["audio_play_end_rows"]),
                info["first_utc"] or "-",
                info["last_utc"] or "-",
            ]
        )
        year_rows.append(row)
    lines.extend(
        _table(
            ["UTC year", "Rows"] + event_type_columns + ["AUDIO PLAY_END rows", "First UTC event", "Last UTC event"],
            year_rows,
        )
    )
    add()
    add("Zero-row years in the table are gaps in export coverage, not evidence of no listening.")
    add()

    add("## 3. Duplicate and missing field audit")
    add()
    eid = dup["event_id"]
    add(f"- Event ID: {common.fmt_int(eid['missing_rows'])} missing; {common.fmt_int(eid['distinct_nonempty_ids'])} distinct non-empty IDs; {common.fmt_int(eid['duplicate_ids'])} duplicate IDs covering {common.fmt_int(eid['rows_involved_in_duplicate_ids'])} rows ({common.fmt_int(eid['extra_rows_beyond_first'])} extra rows beyond first occurrence; max multiplicity {common.fmt_int(eid['max_rows_for_one_id'])}). Duplicates are not removed from any metric.")
    ex = dup["exact_duplicate_rows"]
    add(f"- Exact duplicate rows: {common.fmt_int(ex['extra_duplicate_rows_beyond_first'])} extra copies beyond first ({common.fmt_pct(ex['extra_duplicate_pct_of_rows'], digits=2, scale=1.0, missing="-")} of rows), leaving {common.fmt_int(ex['distinct_row_contents'])} distinct row contents ({_md_cell(ex['method'])}).")
    mc = dup["missing_cells"]
    add(f"- Missing cells: {common.fmt_int(mc['total_missing_cells'])} total; {common.fmt_int(mc['columns_with_any_missing'])} columns have at least one missing cell; {common.fmt_int(mc['columns_fully_populated'])} columns are fully populated; {common.fmt_int(mc['columns_fully_empty'])} columns are fully empty.")
    add()
    add("### Critical field missingness")
    add()
    critical_rows = [
        [field, common.fmt_int(info["missing_rows"]), common.fmt_pct(info["missing_pct"], digits=2, scale=1.0, missing="-")]
        for field, info in mc["critical_fields"].items()
    ]
    lines.extend(_table(["Field", "Missing rows", "% of rows"], critical_rows))
    add()
    add("### Fields with the most missing values (top 20; full list in JSON)")
    add()
    nonempty_missing = [
        (field, info)
        for field, info in mc["missing_by_field"].items()
        if info["missing_rows"] > 0
    ]
    nonempty_missing.sort(key=lambda item: (-item[1]["missing_rows"], item[0]))
    top_missing_rows = [
        [field, common.fmt_int(info["missing_rows"]), common.fmt_pct(info["missing_pct"], digits=2, scale=1.0, missing="-")]
        for field, info in nonempty_missing[:20]
    ]
    lines.extend(_table(["Field", "Missing rows", "% of rows"], top_missing_rows))
    add()

    add("## 4. Duration audit and anomalies")
    add()
    add("### Duration buckets by Event Type / Media Type (all rows, audit-only sums)")
    add()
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
    add()
    add("### AUDIO PLAY_END duration buckets")
    add()
    ap_rows = [
        [
            bucket,
            common.fmt_int(count),
            common.fmt_pct(common.pct_ratio(count, ap_dur["rows"]), digits=2, scale=1.0, missing="-"),
        ]
        for bucket, count in ap_dur["duration_buckets"].items()
    ]
    lines.extend(_table(["Bucket", "Rows", "% of AUDIO PLAY_END rows"], ap_rows))
    add()
    pos = ap_dur["positive_integer"]
    add(
        f"Finite positive integer AUDIO PLAY_END rows: **{common.fmt_int(pos['count'])}**, sum **{common.fmt_int(pos['sum_ms'])} ms** "
        f"({_fmt_hours(pos['sum_ms'])}), min {common.fmt_int(pos['min_ms'])} ms, median {common.fmt_int(pos['median_ms'])} ms, "
        f"mean {common.fmt_int(pos['mean_ms'])} ms, p90 {common.fmt_int(pos['p90_ms'])} ms, p99 {common.fmt_int(pos['p99_ms'])} ms, "
        f"p999 {common.fmt_int(pos['p999_ms'])} ms, max {common.fmt_int(pos['max_ms'])} ms."
    )
    add()
    add("### Flagged anomalies (reported separately; positive-integer rows remain in comparable sums)")
    add()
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
    add()
    media_buckets = ap_anom["media_duration_buckets_for_qualifying_rows"]
    add(
        "Media duration comparison basis (qualifying rows): "
        + ", ".join(f"{bucket}={common.fmt_int(count)}" for bucket, count in media_buckets.items())
        + f"; less than media duration={common.fmt_int(ap_anom['play_duration_lt_media_duration_rows'])}, "
        + f"equal={common.fmt_int(ap_anom['play_duration_eq_media_duration_rows'])}. "
        + "Only positive-integer media durations are compared; zero/missing/other media durations are counted but not compared."
    )
    add()

    add("## 5. Recorded AUDIO PLAY_END time baseline")
    add()
    add(f"- Qualifying `PLAY_END` + `AUDIO` rows with finite positive integer `Play Duration Milliseconds`: **{common.fmt_int(rec['qualifying_rows'])}**.")
    add(f"- Comparable recorded time sum: **{common.fmt_int(rec['recorded_sum_ms'])} ms** = **{_fmt_hours(rec['recorded_sum_ms'])}** (hours shown at 3,600,000 ms/hour). No deduplication, no caps, no anomaly removal.")
    add(f"- Distinct local active days: **{common.fmt_int(rec['distinct_active_days'])}**; local qualifying date range {rec['local_date_range']['min']} to {rec['local_date_range']['max']}.")
    add(f"- Local date differs from UTC date for **{common.fmt_int(rec['rows_where_local_date_differs_from_utc_date'])}** qualifying rows; local year differs from UTC year for **{common.fmt_int(rec['rows_where_local_year_differs_from_utc_year'])}** qualifying rows.")
    add()
    add("### Exclusions and reconciliation")
    add()
    exclusions = rec["exclusions"]
    nonpos = exclusions["audio_play_end_non_positive_or_invalid_rows"]
    add(f"- AUDIO PLAY_END rows excluded from time sum because duration is non-positive/missing/invalid: {common.fmt_int(nonpos['rows'])} rows (" + ", ".join(f"{bucket}={common.fmt_int(count)}" for bucket, count in nonpos["by_bucket"].items()) + ").")
    add(f"- Non-AUDIO PLAY_END rows excluded from audio baseline: {common.fmt_int(exclusions['play_end_non_audio_rows'])}.")
    add(f"- Rows that are neither AUDIO PLAY_END nor non-AUDIO PLAY_END (e.g., PLAY_START, LYRIC_DISPLAY): {common.fmt_int(exclusions['rows_that_are_neither_audio_nor_non_audio_play_end'])}.")
    add(f"- Local breakdown rows excluded for missing/invalid timestamp or offset: {common.fmt_int(local_denom['excluded_rows'])} rows / {common.fmt_int(local_denom['excluded_sum_ms'])} ms; reconciliation rows={local_denom['reconciles_rows']}, ms={local_denom['reconciles_ms']}.")
    add(f"- Top-pair rows excluded for missing Song Name or Album Name: {common.fmt_int(exclusions['top_pairs_excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(exclusions['top_pairs_excluded_sum_ms_missing_song_or_album'])} ms.")
    add(f"- Offset distribution among qualifying rows (seconds): " + ", ".join(f"{key}={common.fmt_int(value)}" for key, value in rec["offset_seconds_distribution_qualifying_rows"].items()) + ".")
    add()

    add("## 6. Time breakdowns (local = UTC event start + signed offset)")
    add()
    add(
        "All tables below use the **local breakdown denominator** above. `active_days` = distinct local calendar dates represented in that bucket. "
        "For local-hour buckets, `active_days` counts dates with at least one qualifying row in that hour, so hour active-day counts overlap and do not sum to the overall active-day count. "
        "Percentages use total qualifying `recorded_sum_ms` as denominator (including any local-excluded rows), so they may sum to slightly less than 100% if local exclusions exist."
    )
    add()

    def add_bucket_table(title: str, store: dict[str, Any], label: str) -> None:
        add(f"### {title}")
        add()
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
        add()

    add_bucket_table("By local year", rec["by_local_year"], "Local year")
    add_bucket_table("By local year-month (observed year-months only)", rec["by_year_month"], "Year-month")
    add_bucket_table("By calendar month of year (aggregated across years)", rec["by_month_of_year"], "Month")
    add_bucket_table("By local weekday", rec["by_weekday"], "Weekday")
    add_bucket_table("By local hour (0-23)", rec["by_local_hour"], "Local hour")

    sens = rec["sensitivity_excluding_gt_24h"]

    def _fmt_peak(peak: dict[str, Any] | None) -> str:
        if not peak:
            return "none"
        return (
            f"hour {peak['hour']} ({common.fmt_int(peak['sum_ms'])} ms, "
            f"{common.fmt_pct(peak['pct_of_total_ms'], digits=2, scale=1.0, missing="-")})"
        )

    add("### Sensitivity check: excluding >24h durations (raw baseline retained)")
    add()
    add(f"- Question: {_md_cell(sens['question'])} Raw baseline above is unchanged and still includes every positive-integer row.")
    add(f"- Qualifying rows with duration > {common.fmt_int(sens['threshold_ms'])} ms: {common.fmt_int(sens['all_qualifying_gt_24h_rows'])} row(s) / {common.fmt_int(sens['all_qualifying_gt_24h_sum_ms'])} ms total; local-valid portion {common.fmt_int(sens['local_gt_24h_rows'])} row(s) / {common.fmt_int(sens['local_gt_24h_sum_ms'])} ms.")
    add(f"- Raw total: {common.fmt_int(sens['raw_total_ms'])} ms; trimmed total excluding >24h rows: {common.fmt_int(sens['trimmed_total_ms'])} ms ({_fmt_hours(sens['trimmed_total_ms'])}).")
    add(f"- Peak local hour raw: {_fmt_peak(sens['raw_peak_local_hour'])}; excluding >24h: {_fmt_peak(sens['trimmed_peak_local_hour'])}; peak local hour changes: **{'yes' if sens['peak_local_hour_changes'] else 'no'}**.")
    add()

    add("## 7. End reason comparison (AUDIO PLAY_END segments, not plays)")
    add()
    add("### Exact End Reason Type for AUDIO PLAY_END rows")
    add()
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
                common.fmt_pct(info["pct_of_total_qualifying_ms"], digits=2, scale=1.0, missing="-"),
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
    add()
    add("### Segment comparison (mutually exclusive groupings of AUDIO PLAY_END rows)")
    add()
    seg_rows = []
    for segment, info in rec["end_reason_comparison"]["segments"].items():
        seg_rows.append(
            [
                segment,
                ", ".join(_display_label(r) for r in info["observed_end_reasons"]) or "-",
                common.fmt_int(info["total_audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(info["pct_of_total_qualifying_ms"], digits=2, scale=1.0, missing="-"),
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
    add()
    rollup = rec["end_reason_comparison"]["pause_or_scrub_rollup"]
    add(
        f"Non-additive pause-or-scrub rollup: {common.fmt_int(rollup['qualifying_rows'])} qualifying rows, "
        f"{common.fmt_int(rollup['sum_ms'])} ms ({_fmt_hours(rollup['sum_ms'])}), "
        f"{common.fmt_pct(rollup['pct_of_total_qualifying_ms'], digits=2, scale=1.0, missing="-")} of total qualifying ms, "
        f"mean {_fmt_seconds(rollup['mean_ms'])}, median {_fmt_seconds(rollup['median_ms'])}."
    )
    add()
    add("End reasons describe why a recorded segment ended, not user intent or completed track listens; skips, pauses, scrubs, and natural ends are different segment types over a population of PLAY_END rows.")
    add()

    add("## 8. Playback container context (playlist-origin vs membership; independent of library status)")
    add()
    pcc = rec["playback_container_context"]
    add(f"- Basis: {_md_cell(pcc['basis'])}")
    add("- All historical listening is retained independent of library status, library flags, playlist membership/references, and favorites; membership is never required for inclusion. Absence or presence of flags or container labels is never interpreted as abandonment, dislike, ownership, or manual intent.")
    add("- Playlist-origin distinction: `PLAYLIST` Container Type means playback originated in a playlist context at event time, not that the track is a current member of any library playlist or playlist reference and not whether automatic library additions were enabled. `ALBUM` context does not establish saved-library ownership or exploratory intent; `UNKNOWN`/(empty)/other reported contexts are retained, not imputed.")
    add()
    ct_out = pcc["by_container_type"]
    if ct_out:
        add("### By Container Type (AUDIO PLAY_END rows)")
        add()
        ct_rows = [
            [
                key,
                common.fmt_int(info["audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["excluded_non_positive_or_invalid_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(info["pct_of_total_qualifying_ms"], digits=2, scale=1.0, missing="-"),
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
        add()
        recon = pcc["reconciliation"]
        add(
            f"Container Type reconciliation: qualifying rows {common.fmt_int(recon['by_container_type_qualifying_rows'])} vs total {common.fmt_int(recon['qualifying_rows'])} ({recon['reconciles_qualifying_rows']}); "
            f"recorded ms {common.fmt_int(recon['by_container_type_sum_ms'])} vs total {common.fmt_int(recon['qualifying_sum_ms'])} ({recon['reconciles_sum_ms']}); "
            f"all AUDIO PLAY_END rows {common.fmt_int(recon['by_container_type_audio_play_end_rows'])} vs total {common.fmt_int(recon['audio_play_end_rows_total'])} ({recon['reconciles_audio_play_end_rows']})."
        )
        add()
        add("Container Type interpretations and flags:")
        add()
        for key, info in ct_out.items():
            add(f"- `{_md_cell(key)}`: {_md_cell(pcc['container_type_interpretation'].get(key, ''))}")
        add()
    else:
        add("No AUDIO PLAY_END rows available for Container Type breakdown.")
        add()

    co_out = pcc["by_container_origin_type"]
    if co_out is not None:
        add("### By Container Origin Type (AUDIO PLAY_END rows, playback-context label)")
        add()
        co_rows = [
            [
                key,
                common.fmt_int(info["audio_play_end_rows"]),
                common.fmt_int(info["qualifying_rows"]),
                common.fmt_int(info["sum_ms"]),
                _fmt_hours(info["sum_ms"]),
                common.fmt_pct(info["pct_of_total_qualifying_ms"], digits=2, scale=1.0, missing="-"),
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
        add()
        add(f"- {_md_cell(pcc['container_origin_type_note'])}")
        add()
    else:
        add("Container Origin Type column absent; origin breakdown unavailable.")
        add()
    add("### Container context flags and limits")
    add()
    for flag in pcc["flags_and_limits"]:
        add(f"- {flag}")
    add()

    add("## 9. Top song+album pairs by recorded AUDIO PLAY_END time")
    add()
    tp = rec["top_song_album_pairs"]
    add(f"- Grouping: {_md_cell(tp['grouping'])}")
    add(f"- Eligible rows/ms: {common.fmt_int(tp['eligible_rows'])} rows / {common.fmt_int(tp['eligible_sum_ms'])} ms across {common.fmt_int(tp['distinct_pairs'])} distinct pairs; excluded {common.fmt_int(tp['excluded_rows_missing_song_or_album'])} rows / {common.fmt_int(tp['excluded_sum_ms_missing_song_or_album'])} ms with missing Song Name or Album Name. Showing top {common.fmt_int(tp['limit'])} by `sum_ms`.")
    add(f"- {_md_cell(tp['active_days_note'])}")
    add()
    if tp["items"]:
        top_rows = [
            [
                item["rank"],
                item["song"],
                item["album"],
                common.fmt_int(item["qualifying_rows"]),
                common.fmt_int(item["sum_ms"]),
                _fmt_hours(item["sum_ms"]),
                common.fmt_pct(item["pct_of_total_qualifying_ms"], digits=2, scale=1.0, missing="-"),
                common.fmt_int(item["active_days"]),
            ]
            for item in tp["items"]
        ]
        lines.extend(
            _table(
                ["Rank", "Song Name", "Album Name", "Qualifying rows", "Recorded ms", "Hours", "% of total ms", "Active days"],
                top_rows,
            )
        )
    else:
        add("No eligible song+album pairs.")
    add()
    add("Strings are shown only in this ignored local report/JSON and are deliberately omitted from console output.")
    add()

    add("## 10. Limitations and interpretation caveats")
    add()
    for item in result["limitations"]:
        add(f"- {item}")
    add()
    add("## 11. Machine-readable output")
    add()
    add(f"- JSON schema version: {result['schema_version']}. Full field-level missingness, all event/media end-reason combinations, per-bucket aggregates, playback container context, >24h sensitivity, and the top-pair list are in the companion JSON file (`analysis/local/history.json` by default).")
    add()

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
