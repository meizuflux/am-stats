#!/usr/bin/env python3
"""Privacy-safe listening topography export for Apple Music Play Activity CSV.

Streams the CSV with ``csv.DictReader`` and emits aggregate-only JSON:
hourly, weekday, weekday-hour, month-hour, and per-year month-hour duration
totals plus active-day streaks, device/source environment shares, and peak indices.
No identifiers, titles, or artist names are ever emitted.
"""

from __future__ import annotations

import argparse
import csv
import sys
from collections import defaultdict
from datetime import date, datetime, timedelta
from pathlib import Path

from amstats import eligibility  # noqa: E402
from amstats.eligibility import is_audio_play_end  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.reports import dashboard  # noqa: E402
from amstats.storage import private_io  # noqa: E402

CSV_FILENAME = "Apple Music Play Activity.csv"
TIMEZONE_NOTE = (
    "Converted to local time using UTC Offset In Seconds; invalid or missing "
    "timestamps or offsets are excluded."
)
ENVIRONMENT_TOP_N = 6
EXPORT_CACHE_VERSION = 2


def resolve_csv_path(input_path: Path) -> Path:
    if input_path.is_dir():
        candidate = input_path / CSV_FILENAME
        if candidate.is_file():
            return candidate
        matches = sorted(p for p in input_path.rglob(CSV_FILENAME) if p.is_file())
        if len(matches) == 1:
            return matches[0]
        if matches:
            return matches[0]
        raise SystemExit(f"Could not find {CSV_FILENAME} in {input_path}")
    if not input_path.is_file():
        raise SystemExit(f"Input path not found: {input_path}")
    return input_path


def cell(row: dict[str, str | None], key: str) -> str:
    value = row.get(key)
    return "" if value is None else str(value).strip()


def parse_duration_ms(raw: str) -> int | None:
    value, _category = library.parse_duration_ms(raw)
    return value


def parse_local_datetime(row: dict[str, str | None]) -> datetime | None:
    local_dt, _status = dashboard.parse_local_event_start(
        cell(row, "Event Start Timestamp"), cell(row, "UTC Offset In Seconds")
    )
    return local_dt


SOURCE_TYPE_LABELS = {
    "PLAYSTATION": "PlayStation",
    "CHROMECAST": "Chromecast",
    "GOOGLE_HOME": "Google Home",
    "WEB_APP": "Web",
}

DEVICE_TYPE_LABELS = {
    "IPHONE": "iPhone",
    "IPAD": "iPad",
    "MACINTOSH": "Mac",
    "WINDOWS": "Windows",
    "WATCH": "Apple Watch",
    "ANDROID": "Android",
    "APPLE_TV": "Apple TV",
    "HOMEPOD": "HomePod",
    "GAME_CONSOLE": "Game Console",
}

OS_NAME_LABELS = {
    "ios": "iPhone",
    "ipados": "iPad",
    "macos": "Mac",
    "macintosh": "Mac",
    "windows": "Windows",
    "watchos": "Apple Watch",
    "android": "Android",
    "chromeos": "ChromeOS",
    "linux": "Linux",
}

OPAQUE_CLIENT_PLATFORMS = {"FUSE", "TILT"}


def environment_label(row: dict[str, str | None]) -> str:
    """Map raw Apple Music playback fields to a readable device/source label."""
    source_type = cell(row, "Source Type").upper()
    if source_type in SOURCE_TYPE_LABELS:
        return SOURCE_TYPE_LABELS[source_type]

    device_type = cell(row, "Device Type").upper()
    if device_type in DEVICE_TYPE_LABELS:
        return DEVICE_TYPE_LABELS[device_type]

    os_name = cell(row, "Device OS Name")
    os_key = os_name.lower()
    if os_key in OS_NAME_LABELS:
        return OS_NAME_LABELS[os_key]
    if "windows" in os_key:
        return "Windows"
    if "macos" in os_key or "macintosh" in os_key:
        return "Mac"
    if "chromeos" in os_key:
        return "ChromeOS"
    if "android" in os_key:
        return "Android"
    if os_name and os_key not in {"unidentified os", "unknown"}:
        return os_name

    client_platform = cell(row, "Client Platform")
    if client_platform and client_platform.upper() not in OPAQUE_CLIENT_PLATFORMS:
        return client_platform
    return "Unknown"


def empty_month_hour() -> list[list[int]]:
    return [[0] * 24 for _ in range(12)]


def empty_weekday_hour() -> list[list[int]]:
    return [[0] * 24 for _ in range(7)]


def empty_month_weekday_hour() -> list[list[list[int]]]:
    return [[[0] * 24 for _ in range(7)] for _ in range(12)]


def argmax_index(values: list[int]) -> int:
    best_index = 0
    best_value = values[0] if values else 0
    for index, value in enumerate(values):
        if value > best_value:
            best_value = value
            best_index = index
    return best_index


def compute_streaks(active_dates: set[date], through_date: date | None) -> dict:
    if not active_dates:
        return {
            "activeDays": 0,
            "currentStreak": 0,
            "longestStreak": 0,
            "longestStreakStart": None,
            "longestStreakEnd": None,
        }
    ordered = sorted(active_dates)
    longest = 1
    longest_start = ordered[0]
    longest_end = ordered[0]
    run_length = 1
    run_start = ordered[0]
    for previous, current in zip(ordered, ordered[1:]):
        if (current - previous).days == 1:
            run_length += 1
            if run_length > longest:
                longest = run_length
                longest_start = run_start
                longest_end = current
        else:
            run_length = 1
            run_start = current
    current_streak = 0
    if through_date is not None and through_date in active_dates:
        cursor = through_date
        while cursor in active_dates:
            current_streak += 1
            cursor -= timedelta(days=1)
    return {
        "activeDays": len(ordered),
        "currentStreak": current_streak,
        "longestStreak": longest,
        "longestStreakStart": longest_start.isoformat(),
        "longestStreakEnd": longest_end.isoformat(),
    }


def build_export(csv_path: Path) -> dict:
    total_rows_read = 0
    valid_rows = 0
    total_ms = 0
    by_hour = [0] * 24
    by_weekday = [0] * 7
    by_weekday_hour = [[0] * 24 for _ in range(7)]
    by_month_hour = empty_month_hour()
    by_year: dict[str, dict] = {}
    environment_totals: dict[str, int] = defaultdict(int)
    active_dates: set[date] = set()
    through_date: date | None = None

    # Large exports can carry long descriptive fields; keep the parser robust.
    try:
        csv.field_size_limit(10 * 1024 * 1024)
    except (OverflowError, ValueError):
        pass

    with csv_path.open("r", encoding="utf-8-sig", errors="replace", newline="") as handle:
        reader = csv.DictReader(handle)
        required_columns = {
            "Event Type",
            "Media Type",
            "Event Start Timestamp",
            "UTC Offset In Seconds",
            "Play Duration Milliseconds",
        }
        fieldnames = set(reader.fieldnames or ())
        missing_columns = required_columns - fieldnames
        if missing_columns:
            raise ValueError("Play Activity CSV is missing required columns")
        for row in reader:
            total_rows_read += 1
            if not is_audio_play_end(
                cell(row, "Event Type"), cell(row, "Media Type")
            ):
                continue
            duration_ms = parse_duration_ms(cell(row, "Play Duration Milliseconds"))
            if duration_ms is None:
                continue
            local_dt = parse_local_datetime(row)
            if local_dt is None:
                continue

            valid_rows += 1
            total_ms += duration_ms
            hour = local_dt.hour
            weekday = local_dt.weekday()  # Mon=0 .. Sun=6
            month = local_dt.month - 1  # Jan=0 .. Dec=11
            year_key = f"{local_dt.year:04d}"
            local_date = local_dt.date()

            by_hour[hour] += duration_ms
            by_weekday[weekday] += duration_ms
            by_weekday_hour[weekday][hour] += duration_ms
            by_month_hour[month][hour] += duration_ms

            year_bucket = by_year.get(year_key)
            if year_bucket is None:
                year_bucket = {
                    "monthHour": empty_month_hour(),
                    "weekdayHour": empty_weekday_hour(),
                    "monthWeekdayHour": empty_month_weekday_hour(),
                    "totalMs": 0,
                }
                by_year[year_key] = year_bucket
            year_bucket["monthHour"][month][hour] += duration_ms
            year_bucket["weekdayHour"][weekday][hour] += duration_ms
            year_bucket["monthWeekdayHour"][month][weekday][hour] += duration_ms
            year_bucket["totalMs"] += duration_ms

            environment_totals[environment_label(row)] += duration_ms
            active_dates.add(local_date)
            if through_date is None or local_date > through_date:
                through_date = local_date

    ranked_environment = sorted(
        environment_totals.items(), key=lambda item: (-item[1], item[0])
    )
    environment: list[dict] = []
    for label, ms in ranked_environment[:ENVIRONMENT_TOP_N]:
        share = (ms / total_ms) if total_ms > 0 else 0.0
        environment.append({"label": label, "ms": ms, "share": share})
    remaining_ms = sum(ms for _, ms in ranked_environment[ENVIRONMENT_TOP_N:])
    if remaining_ms > 0:
        existing_other = next(
            (entry for entry in environment if entry["label"] == "Other"), None
        )
        if existing_other is not None:
            existing_other["ms"] += remaining_ms
            existing_other["share"] = (
                existing_other["ms"] / total_ms if total_ms > 0 else 0.0
            )
        else:
            environment.append(
                {
                    "label": "Other",
                    "ms": remaining_ms,
                    "share": (remaining_ms / total_ms) if total_ms > 0 else 0.0,
                }
            )

    month_totals = [sum(row) for row in by_month_hour]
    peak_ms = 0
    peak_month = 0
    peak_month_hour = 0
    for month_index, row in enumerate(by_month_hour):
        for hour_index, value in enumerate(row):
            if value > peak_ms:
                peak_ms = value
                peak_month = month_index
                peak_month_hour = hour_index

    patterns = {
        "peakHour": argmax_index(by_hour),
        "peakWeekday": argmax_index(by_weekday),
        "peakMonth": argmax_index(month_totals),
        "peakMonthHour": {
            "month": peak_month,
            "hour": peak_month_hour,
            "ms": peak_ms,
        },
    }

    return {
        "schemaVersion": 1,
        "throughDate": through_date.isoformat() if through_date else None,
        "totalRowsRead": total_rows_read,
        "validRows": valid_rows,
        "totalMs": total_ms,
        "timezoneNote": TIMEZONE_NOTE,
        "byHour": by_hour,
        "byWeekday": by_weekday,
        "byWeekdayHour": by_weekday_hour,
        "byMonthHour": by_month_hour,
        "byYear": {key: by_year[key] for key in sorted(by_year)},
        "streaks": compute_streaks(active_dates, through_date),
        "environment": environment,
        "peaks": patterns,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Export privacy-safe listening topography aggregates from Apple Music Play Activity CSV."
    )
    parser.add_argument(
        "--input",
        required=True,
        type=Path,
        help="Path to the CSV file or directory containing 'Apple Music Play Activity.csv'.",
    )
    parser.add_argument(
        "--output",
        required=True,
        type=Path,
        help="Path to write the aggregate JSON output.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    csv_path = resolve_csv_path(args.input)
    from amstats.storage import export_cache

    key = None
    try:
        key = export_cache.compute_key(
            "topography",
            EXPORT_CACHE_VERSION,
            inputs=[("play_activity", csv_path)],
            options={"input": str(args.input)},
            modules=[
                sys.modules[__name__],
                eligibility,
                library,
                dashboard,
            ],
        )
        cached = export_cache.load_cached(
            "topography", EXPORT_CACHE_VERSION, key, ["json"]
        )
        if cached is not None:
            export_cache.write_atomic_bytes(args.output, cached["json"])
            return 0
    except export_cache.CacheError:
        key = None
    payload = build_export(csv_path)
    private_io.write_json_atomic(args.output, payload)
    if key is not None:
        export_cache.store_cached(
            "topography",
            EXPORT_CACHE_VERSION,
            key,
            {"json": Path(args.output).read_bytes()},
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
