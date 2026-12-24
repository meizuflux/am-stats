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
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import library  # noqa: E402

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


class DashboardError(Exception):
    """Expected, user-facing dashboard error without raw personal data."""


def parse_local_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> tuple[dt.datetime | None, str]:
    """Convert Event Start Timestamp (UTC) with recorded offset to local time.

    Returns (naive_local_datetime_or_None, status). Status is "ok" or one of
    LOCAL_TIME_EXCLUSION_REASONS. Timestamps must include a UTC designator or
    explicit offset; offsets must be integral seconds within +/-14 hours.
    """
    timestamp_text = "" if timestamp_raw is None else str(timestamp_raw).strip()
    if not timestamp_text:
        return None, "missing_timestamp"

    offset_text = "" if offset_raw is None else str(offset_raw).strip()
    if not offset_text:
        return None, "missing_offset"
    offset = library.parse_utc_offset_seconds(offset_text)
    if offset is None:
        return None, "invalid_offset"
    if abs(offset) > MAX_ABS_OFFSET_SECONDS:
        return None, "out_of_range_offset"

    normalized_timestamp = (
        timestamp_text[:-1] + "+00:00"
        if timestamp_text.endswith(("Z", "z"))
        else timestamp_text
    )
    try:
        parsed = dt.datetime.fromisoformat(normalized_timestamp)
    except (TypeError, ValueError):
        return None, "invalid_timestamp"
    if parsed.tzinfo is None:
        return None, "invalid_timestamp"

    local_dt = library.local_from_event(normalized_timestamp, offset_text)
    if local_dt is None:
        return None, "invalid_timestamp"
    return local_dt, "ok"


def _display_or_none(index: dict[str, Any], display_map: str, key: str) -> str | None:
    if not key:
        return None
    display = library.clean_display(index[display_map].get(key))
    return display or None


def stream_play_activity(
    csv_path: Path, index: dict[str, Any]
) -> tuple[dict[tuple[str, str | None, str | None], int], dict[str, Any]]:
    """Stream the Play Activity CSV into grouped millisecond totals plus audits.

    Only rows with Media Type == AUDIO and Event Type == PLAY_END are selected.
    Every finite positive integer duration is eligible; zero, negative, blank,
    fractional, non-finite, and non-numeric durations are excluded and counted.
    Rows missing a usable local date are excluded and counted separately.
    Unmatched and ambiguous rows with a valid date remain in the rows with
    artist=None and genre=None.
    """
    grouped: dict[tuple[str, str | None, str | None], int] = defaultdict(int)
    dates: set[str] = set()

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

        for row in reader:
            rows_scanned += 1
            event_type = library.clean_display(cell(row, "Event Type"))
            media_type = library.clean_display(cell(row, "Media Type"))
            if event_type != "PLAY_END":
                other_rows += 1
                continue
            if media_type != "AUDIO":
                non_audio_play_end_rows += 1
                continue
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
            status, reason, artist_key, genre_key = library.classify_match(
                song, album, index
            )
            match_events[status] += 1
            match_ms[status] += duration_ms
            if status == "unmatched":
                unmatched_reason_events[reason] += 1
                unmatched_reason_ms[reason] += duration_ms

            if status == "unique":
                artist = _display_or_none(index, "artist_display", artist_key)
                genre = _display_or_none(index, "genre_display", genre_key)
            else:
                artist = None
                genre = None

            if artist is None:
                unknown_artist_events += 1
                unknown_artist_ms += duration_ms
            if genre is None:
                unknown_genre_events += 1
                unknown_genre_ms += duration_ms

            local_dt, time_status = parse_local_event_start(
                cell(row, "Event Start Timestamp"),
                cell(row, "UTC Offset In Seconds"),
            )
            if local_dt is None:
                local_time_exclusions[time_status] += 1
                local_time_excluded_ms += duration_ms
                continue

            included_rows += 1
            included_ms += duration_ms
            date_iso = local_dt.date().isoformat()
            dates.add(date_iso)
            grouped[(date_iso, artist, genre)] += duration_ms

    excluded_duration_rows = sum(
        duration_categories.get(category, 0)
        for category in DURATION_EXCLUSION_CATEGORIES
    )
    excluded_local_time_rows = sum(local_time_exclusions.values())

    report: dict[str, Any] = {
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
        "endDate": max(dates) if dates else None,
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
    }
    return grouped, report


def analyze_export(input_path: str | os.PathLike[str]) -> tuple[dict[str, Any], dict[str, Any]]:
    """Read a local export and return (handoff_payload, aggregate_report)."""
    activity_dir = library.locate_activity_dir(input_path)
    tracks_path = activity_dir / library.TRACKS_ZIP
    if not tracks_path.is_file():
        raise DashboardError("Library Tracks zip is missing from the export")
    tracks = library.load_json_zip(tracks_path)
    if not isinstance(tracks, list):
        raise DashboardError("Library Tracks archive did not contain a JSON list")
    index = library.build_track_index(tracks)

    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    if not csv_path.is_file():
        raise DashboardError("Play Activity CSV is missing from the export")
    grouped, report = stream_play_activity(csv_path, index)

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


def write_json_atomic(path: str | os.PathLike[str], payload: dict[str, Any]) -> Path:
    """Write UTF-8 JSON to path via a same-directory temporary file + replace."""
    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=destination.parent
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp_name, destination)
    except BaseException:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass
        raise
    return destination


def format_summary(report: dict[str, Any], output_path: str | os.PathLike[str] | None = None) -> str:
    """Render aggregate-only diagnostics; never include metadata or row values."""
    excluded_durations = report["excludedDurationByCategory"]
    excluded_times = report["excludedLocalTimeByReason"]
    anomalies = report["durationAnomalies"]
    outcomes = report["matchOutcomes"]
    reasons = report["unmatchedReasons"]
    unknown = report["unknownAttribution"]

    def outcome_text(name: str) -> str:
        item = outcomes[name]
        return f"{name}={item['events']} ({item['ms']} ms)"

    def reason_text(name: str) -> str:
        item = reasons[name]
        return f"{name}={item['events']} ({item['ms']} ms)"

    lines = [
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
    ]
    if output_path is not None:
        lines.append(f"Wrote {output_path}")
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
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        payload, report = analyze_export(args.input)
        destination = write_json_atomic(args.output, payload)
    except DashboardError as exc:
        print(f"Dashboard build failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:  # Avoid echoing raw values or paths from unexpected errors.
        print(f"Dashboard build failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    print(format_summary(report, destination))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
