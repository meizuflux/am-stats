#!/usr/bin/env python3
"""Read-only preliminary segment quality audit for Apple Music Play Activity.

This is a data-quality check before any classical inference. It never fits,
trains, deduplicates, or caps events. Every qualifying AUDIO PLAY_END row is
treated as a recorded segment and optionally as a half-open interval
[start, start + duration). Private output goes to analysis/local/segments.md;
stdout reports aggregate diagnostics only.

Run from the repository root:
    uv run --project analysis python analysis/segments.py
"""

from __future__ import annotations

import argparse
import csv
import os
import sys
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable

import history

DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/segments.md"
EXPECTED_BASELINE_MS = 13_280_322_659
DAY_MS = 86_400_000
HOUR_MS = 3_600_000
WEEK_MS = 7 * DAY_MS
THIRTY_DAYS_MS = 30 * DAY_MS
EPOCH_NAIVE = datetime(1970, 1, 1)

REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Media Duration In Milliseconds",
)


class SegmentError(Exception):
    """Expected, user-facing error without raw row content."""


def utc_datetime_to_ms(dt: datetime) -> int:
    """Convert a naive UTC datetime to integer Unix milliseconds."""
    delta = dt - EPOCH_NAIVE
    return (
        delta.days * DAY_MS
        + delta.seconds * 1000
        + delta.microseconds // 1000
    )


def valid_duration_ms(raw: str | None) -> int | None:
    """Return a positive integer duration, otherwise None (invalid duration)."""
    bucket, value = history.classify_duration_ms(raw)
    if bucket != "positive_integer" or value is None or value <= 0:
        return None
    return value


def make_interval(start_ms: int, duration_ms: int) -> tuple[int, int] | None:
    """Build a half-open [start, end) interval; invalid durations return None."""
    if duration_ms <= 0:
        return None
    return (start_ms, start_ms + duration_ms)


def merge_intervals(intervals: Iterable[tuple[int, int]]) -> list[tuple[int, int]]:
    """Merge overlapping and touching half-open intervals.

    Touching intervals [a, b) and [b, c) merge into [a, c) without creating
    overlap time. Non-positive intervals are ignored.
    """
    ordered = sorted(
        (start, end) for start, end in intervals if end > start
    )
    merged: list[tuple[int, int]] = []
    for start, end in ordered:
        if merged and start <= merged[-1][1]:
            prev_start, prev_end = merged[-1]
            if end > prev_end:
                merged[-1] = (prev_start, end)
        else:
            merged.append((start, end))
    return merged


def union_ms(intervals: Iterable[tuple[int, int]]) -> int:
    """Total covered time of the union of half-open intervals."""
    return sum(end - start for start, end in merge_intervals(intervals))


def recorded_ms(intervals: Iterable[tuple[int, int]]) -> int:
    """Sum of individual interval lengths, before any union."""
    return sum(end - start for start, end in intervals if end > start)


def overlap_ms(intervals: Iterable[tuple[int, int]]) -> int:
    """Sum of lengths double-counted by overlapping intervals."""
    materialized = [(s, e) for s, e in intervals if e > s]
    return recorded_ms(materialized) - union_ms(materialized)


def coverage_gaps(merged: Iterable[tuple[int, int]]) -> list[int]:
    """Positive uncovered gaps between consecutive merged intervals."""
    ordered = list(merged)
    return [
        ordered[i][0] - ordered[i - 1][1]
        for i in range(1, len(ordered))
        if ordered[i][0] > ordered[i - 1][1]
    ]


def summarize_gaps(gaps: Iterable[int]) -> dict[str, int]:
    values = [gap for gap in gaps if gap > 0]
    return {
        "gap_count": len(values),
        "gap_total_ms": sum(values),
        "gap_max_ms": max(values) if values else 0,
        "gaps_over_24h": sum(1 for gap in values if gap > DAY_MS),
        "gaps_over_7d": sum(1 for gap in values if gap > WEEK_MS),
        "gaps_over_30d": sum(1 for gap in values if gap > THIRTY_DAYS_MS),
    }


def local_hour_from_ms(utc_ms: int, offset_seconds: int) -> int:
    """Local hour using the recorded fixed UTC offset (0-23)."""
    return ((utc_ms + offset_seconds * 1000) // HOUR_MS) % 24


def split_local_hour_chunks(
    start_ms: int, duration_ms: int, offset_seconds: int
) -> list[tuple[int, int]]:
    """Split a half-open interval across fixed-offset local hour buckets.

    Returns (local_hour, milliseconds) chunks. Duration is conserved exactly;
    an end on a boundary belongs to the next half-open interval, not the previous.
    """
    if duration_ms <= 0:
        return []
    pos = start_ms + offset_seconds * 1000
    end = pos + duration_ms
    chunks: list[tuple[int, int]] = []
    while pos < end:
        hour_index = pos // HOUR_MS
        chunk_end = min(end, (hour_index + 1) * HOUR_MS)
        chunks.append((hour_index % 24, chunk_end - pos))
        pos = chunk_end
    return chunks


def is_crossfade_marked(row: dict[str, str]) -> bool:
    transition = (row.get("Transition Type") or "").casefold()
    user_transition = (row.get("User's Transition Type") or "").casefold()
    return "crossfade" in transition or "crossfade" in user_transition


def summarize_intervals(intervals: list[tuple[int, int]]) -> dict[str, int]:
    merged = merge_intervals(intervals)
    gaps = coverage_gaps(merged)
    recorded = recorded_ms(intervals)
    union = sum(end - start for start, end in merged)
    span = (merged[-1][1] - merged[0][0]) if merged else 0
    out = {
        "events": len(intervals),
        "recorded_ms": recorded,
        "union_ms": union,
        "overlap_ms": recorded - union,
        "span_ms": span,
        "uncovered_span_ms": span - union,
    }
    out.update(summarize_gaps(gaps))
    return out


def analyze_csv(csv_path: str | os.PathLike[str]) -> dict[str, Any]:
    """Stream the CSV and return aggregate segment quality diagnostics."""
    path = Path(csv_path)
    if not path.is_file():
        raise SegmentError(f"CSV file does not exist: {path}")

    rows_scanned = 0
    audio_play_end_rows = 0
    duration_buckets: Counter[str] = Counter()
    duration_bucket_ms: Counter[str] = Counter()
    positive_rows = 0
    positive_sum_ms = 0
    invalid_time_rows = 0
    invalid_time_ms = 0
    end_timestamp_status: Counter[str] = Counter()
    end_timestamp_abs_diff_ms = 0

    events: list[dict[str, Any]] = []
    devices: dict[str, dict[str, Any]] = defaultdict(
        lambda: {
            "events": [],
            "types": Counter(),
            "scrub_events": 0,
            "scrub_ms": 0,
            "gt24_events": 0,
            "gt24_ms": 0,
            "crossfade_events": 0,
            "crossfade_ms": 0,
        }
    )

    overruns = {
        "events": 0,
        "excess_ms": 0,
        "crossfade_events": 0,
        "crossfade_excess_ms": 0,
        "ordinary_events": 0,
        "ordinary_excess_ms": 0,
    }
    crossfade_totals = {"events": 0, "recorded_ms": 0}
    non_crossfade_totals = {"events": 0, "recorded_ms": 0}
    scrub = {"events": 0, "recorded_ms": 0, "gt24_events": 0, "gt24_ms": 0}
    gt24 = {"events": 0, "recorded_ms": 0, "overlap_ms_with_others": 0}
    start_hour_ms = [0] * 24
    end_hour_ms = [0] * 24
    split_hour_ms = [0] * 24
    trimmed_start_hour_ms = [0] * 24
    trimmed_end_hour_ms = [0] * 24
    trimmed_split_hour_ms = [0] * 24
    trimmed_recorded_ms = 0
    start_hour_events = [0] * 24
    end_hour_events = [0] * 24
    shifted_rows = 0
    shifted_ms = 0
    shift_pairs: Counter[tuple[int, int]] = Counter()

    with open(path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        if reader.fieldnames is None:
            raise SegmentError("Play Activity CSV is empty (no header row)")
        missing = [col for col in REQUIRED_COLUMNS if col not in reader.fieldnames]
        if missing:
            raise SegmentError(
                "Missing required CSV column(s): " + ", ".join(missing)
            )

        for row in reader:
            rows_scanned += 1
            if row.get("Event Type") != "PLAY_END" or row.get("Media Type") != "AUDIO":
                continue
            audio_play_end_rows += 1
            bucket, raw_duration = history.classify_duration_ms(
                row.get("Play Duration Milliseconds")
            )
            duration_buckets[bucket] += 1
            if raw_duration is not None:
                duration_bucket_ms[bucket] += raw_duration
            if bucket != "positive_integer":
                continue

            assert raw_duration is not None
            positive_rows += 1
            positive_sum_ms += raw_duration

            event_type = row.get("Event Type")
            media_type = row.get("Media Type")
            if event_type != "PLAY_END" or media_type != "AUDIO":
                continue  # pragma: no cover - guarded above

            ts_status, start_dt = history.parse_utc_timestamp(
                row.get("Event Start Timestamp")
            )
            offset_status, offset_seconds = history.classify_offset(
                row.get("UTC Offset In Seconds")
            )
            if (
                ts_status != "ok"
                or start_dt is None
                or offset_status != "valid"
                or offset_seconds is None
            ):
                invalid_time_rows += 1
                invalid_time_ms += raw_duration
                continue

            start_ms = utc_datetime_to_ms(start_dt)
            end_ms = start_ms + raw_duration
            device_key = (row.get("Device Identifier") or "").strip() or "__missing__"
            device_type = (row.get("Device Type") or "").strip() or "UNKNOWN"
            reason = (row.get("End Reason Type") or "").strip() or "(blank)"
            crossfade = is_crossfade_marked(row)

            # Compare recorded Event End Timestamp with the modeled interval end.
            end_status, event_end_dt = history.parse_utc_timestamp(
                row.get("Event End Timestamp")
            )
            if end_status == "ok" and event_end_dt is not None:
                diff_ms = abs(utc_datetime_to_ms(event_end_dt) - end_ms)
                end_timestamp_abs_diff_ms += diff_ms
                if diff_ms == 0:
                    end_timestamp_status["exact_match"] += 1
                elif diff_ms <= 1000:
                    end_timestamp_status["within_1s"] += 1
                else:
                    end_timestamp_status["gt_1s"] += 1
            else:
                end_timestamp_status["missing_or_invalid"] += 1

            start_hour = local_hour_from_ms(start_ms, offset_seconds)
            end_hour = local_hour_from_ms(end_ms, offset_seconds)
            start_hour_ms[start_hour] += raw_duration
            end_hour_ms[end_hour] += raw_duration
            start_hour_events[start_hour] += 1
            end_hour_events[end_hour] += 1
            for chunk_hour, chunk_ms in split_local_hour_chunks(
                start_ms, raw_duration, offset_seconds
            ):
                split_hour_ms[chunk_hour] += chunk_ms
            if raw_duration <= DAY_MS:
                trimmed_recorded_ms += raw_duration
                trimmed_start_hour_ms[start_hour] += raw_duration
                trimmed_end_hour_ms[end_hour] += raw_duration
                for chunk_hour, chunk_ms in split_local_hour_chunks(
                    start_ms, raw_duration, offset_seconds
                ):
                    trimmed_split_hour_ms[chunk_hour] += chunk_ms
            if start_hour != end_hour:
                shifted_rows += 1
                shifted_ms += raw_duration
                shift_pairs[(start_hour, end_hour)] += 1

            event = {
                "start_ms": start_ms,
                "end_ms": end_ms,
                "duration_ms": raw_duration,
                "start_hour": start_hour,
                "end_hour": end_hour,
                "reason": reason,
                "crossfade": crossfade,
                "device_key": device_key,
            }
            events.append(event)
            dev = devices[device_key]
            dev["events"].append((start_ms, end_ms))
            dev["types"][device_type] += 1
            dev["scrub_events"] += reason == "SCRUB_BEGIN"
            dev["scrub_ms"] += raw_duration if reason == "SCRUB_BEGIN" else 0
            dev["gt24_events"] += raw_duration > DAY_MS
            dev["gt24_ms"] += raw_duration if raw_duration > DAY_MS else 0
            dev["crossfade_events"] += crossfade
            dev["crossfade_ms"] += raw_duration if crossfade else 0

            if crossfade:
                crossfade_totals["events"] += 1
                crossfade_totals["recorded_ms"] += raw_duration
            else:
                non_crossfade_totals["events"] += 1
                non_crossfade_totals["recorded_ms"] += raw_duration

            if reason == "SCRUB_BEGIN":
                scrub["events"] += 1
                scrub["recorded_ms"] += raw_duration
                if raw_duration > DAY_MS:
                    scrub["gt24_events"] += 1
                    scrub["gt24_ms"] += raw_duration

            if raw_duration > DAY_MS:
                gt24["events"] += 1
                gt24["recorded_ms"] += raw_duration

            media_bucket, media_duration = history.classify_duration_ms(
                row.get("Media Duration In Milliseconds")
            )
            if (
                media_bucket == "positive_integer"
                and media_duration is not None
                and raw_duration > media_duration
            ):
                excess = raw_duration - media_duration
                overruns["events"] += 1
                overruns["excess_ms"] += excess
                if crossfade:
                    overruns["crossfade_events"] += 1
                    overruns["crossfade_excess_ms"] += excess
                else:
                    overruns["ordinary_events"] += 1
                    overruns["ordinary_excess_ms"] += excess

    if positive_rows == 0:
        raise SegmentError("No positive-duration AUDIO PLAY_END rows found")

    all_intervals = [(event["start_ms"], event["end_ms"]) for event in events]
    overall = summarize_intervals(all_intervals)
    split_raw_total = sum(split_hour_ms)
    split_trimmed_total = sum(trimmed_split_hour_ms)
    if split_raw_total != overall["recorded_ms"]:
        raise SegmentError("Raw hourly splitting did not conserve recorded duration")
    if split_trimmed_total != trimmed_recorded_ms:
        raise SegmentError("Trimmed hourly splitting did not conserve recorded duration")

    # Sensitivity of union/overlap to the flagged anomalies.
    sensitivity: dict[str, dict[str, int]] = {}
    for label, predicate in (
        ("all_events", lambda e: True),
        ("exclude_over_24h", lambda e: e["duration_ms"] <= DAY_MS),
        ("exclude_scrub", lambda e: e["reason"] != "SCRUB_BEGIN"),
        (
            "exclude_scrub_and_over_24h",
            lambda e: e["reason"] != "SCRUB_BEGIN" and e["duration_ms"] <= DAY_MS,
        ),
    ):
        chosen = [
            (e["start_ms"], e["end_ms"]) for e in events if predicate(e)
        ]
        sensitivity[label] = summarize_intervals(chosen)

    # Per-device summaries. Alias sorted by recorded time descending; never
    # retain raw device identifiers in the returned structure or report.
    device_rows: list[dict[str, Any]] = []
    for raw_key, dev in sorted(
        devices.items(),
        key=lambda item: (
            -sum(end - start for start, end in item[1]["events"]),
            sorted(item[1]["types"])[0] if item[1]["types"] else "",
        ),
    ):
        summary = summarize_intervals(dev["events"])
        summary.update(
            {
                "device_key": raw_key,
                "types": dict(dev["types"]),
                "scrub_events": dev["scrub_events"],
                "scrub_ms": dev["scrub_ms"],
                "gt24_events": dev["gt24_events"],
                "gt24_ms": dev["gt24_ms"],
                "crossfade_events": dev["crossfade_events"],
                "crossfade_ms": dev["crossfade_ms"],
            }
        )
        device_rows.append(summary)

    for idx, dev in enumerate(device_rows, start=1):
        dev["alias"] = f"D{idx:02d}"
        dev["missing_identifier"] = dev.pop("device_key") == "__missing__"

    sum_device_unions = sum(row["union_ms"] for row in device_rows)
    cross_device_overlap_ms = max(0, sum_device_unions - overall["union_ms"])
    gt24["overlap_ms_with_others"] = max(
        0,
        overall["overlap_ms"] - sensitivity["exclude_over_24h"]["overlap_ms"],
    )

    return {
        "input": {
            "rows_scanned": rows_scanned,
            "audio_play_end_rows": audio_play_end_rows,
            "duration_buckets": dict(duration_buckets),
            "duration_bucket_ms": dict(duration_bucket_ms),
            "positive_rows": positive_rows,
            "positive_sum_ms": positive_sum_ms,
            "invalid_time_rows": invalid_time_rows,
            "invalid_time_ms": invalid_time_ms,
            "end_timestamp_status": dict(end_timestamp_status),
            "end_timestamp_mean_abs_diff_ms": (
                end_timestamp_abs_diff_ms / max(1, sum(
                    count for key, count in end_timestamp_status.items()
                    if key != "missing_or_invalid"
                ))
            ),
        },
        "baseline": {
            "expected_ms": EXPECTED_BASELINE_MS,
            "recorded_ms": positive_sum_ms,
            "delta_ms": positive_sum_ms - EXPECTED_BASELINE_MS,
            "matches_expected": positive_sum_ms == EXPECTED_BASELINE_MS,
        },
        "overall": overall,
        "sensitivity": sensitivity,
        "devices": device_rows,
        "cross_device_overlap_ms": cross_device_overlap_ms,
        "sum_device_union_ms": sum_device_unions,
        "crossfade": {
            "marked_totals": crossfade_totals,
            "unmarked_totals": non_crossfade_totals,
            "overruns": overruns,
        },
        "scrub": scrub,
        "gt24": gt24,
        "overruns": overruns,
        "start_vs_end_hour": {
            "start_hour_ms": start_hour_ms,
            "end_hour_ms": end_hour_ms,
            "split_hour_ms": split_hour_ms,
            "trimmed_start_hour_ms": trimmed_start_hour_ms,
            "trimmed_end_hour_ms": trimmed_end_hour_ms,
            "trimmed_split_hour_ms": trimmed_split_hour_ms,
            "start_hour_events": start_hour_events,
            "end_hour_events": end_hour_events,
            "shifted_rows": shifted_rows,
            "shifted_ms": shifted_ms,
            "shift_pairs": dict(shift_pairs),
            "peak_start_hour": max(range(24), key=lambda h: start_hour_ms[h]),
            "peak_end_hour": max(range(24), key=lambda h: end_hour_ms[h]),
            "peak_split_hour": max(range(24), key=lambda h: split_hour_ms[h]),
            "trimmed_peak_start_hour": max(
                range(24), key=lambda h: trimmed_start_hour_ms[h]
            ),
            "trimmed_peak_end_hour": max(
                range(24), key=lambda h: trimmed_end_hour_ms[h]
            ),
            "trimmed_peak_split_hour": max(
                range(24), key=lambda h: trimmed_split_hour_ms[h]
            ),
            "raw_split_conservation": {
                "recorded_ms": overall["recorded_ms"],
                "allocated_ms": split_raw_total,
                "delta_ms": split_raw_total - overall["recorded_ms"],
            },
            "trimmed_split_conservation": {
                "recorded_ms": trimmed_recorded_ms,
                "allocated_ms": split_trimmed_total,
                "delta_ms": split_trimmed_total - trimmed_recorded_ms,
            },
        },
        "assumptions": [
            "Qualifying rows are Event Type == PLAY_END, Media Type == AUDIO, and finite positive integer Play Duration Milliseconds; all such rows are included without deduplication or caps.",
            "Each event interval is half-open [Event Start Timestamp UTC, start + Play Duration Milliseconds). Recorded Event End Timestamp was checked against this modeled end, not used to alter it.",
            "Local time adds the recorded UTC Offset In Seconds as a fixed offset to both start and end; no historical timezone database or DST transition is inferred.",
            "Device grouping uses Device Identifier when present; blank identifiers are one unnamed group. Aliases are assigned by recorded time.",
            "Interval union measures covered recorded time, not verified listening; gaps between merged intervals are gaps in recorded segment coverage, not silence.",
        ],
    }


def fmt_int(value: int | float) -> str:
    return f"{int(round(value)):,}"


def fmt_ms(value: int | float) -> str:
    ms = int(round(value))
    return f"{ms:,} ms ({ms / HOUR_MS:,.2f} h)"


def fmt_hours(value_ms: int | float) -> str:
    return f"{value_ms / HOUR_MS:,.2f} h"


def pct(part: int | float, total: int | float) -> str:
    if not total:
        return "0.00%"
    return f"{(part / total) * 100:,.2f}%"


def render_markdown(result: dict[str, Any]) -> str:
    inp = result["input"]
    base = result["baseline"]
    overall = result["overall"]
    cf = result["crossfade"]
    over = cf["overruns"]
    lines: list[str] = []
    add = lines.append

    add("# Preliminary segment data-quality check (read-only)")
    add("")
    add("This report is generated privately under `analysis/local/` from the local Apple Music Play Activity export. It performs no fitting, training, deduplication, capping, or external transmission. Figures are aggregates and anonymized device aliases only.")
    add("")
    add("## 1. Baseline reconciliation and input audit")
    add("")
    add(f"- CSV rows scanned: **{fmt_int(inp['rows_scanned'])}**.")
    add(f"- `PLAY_END` + `AUDIO` rows: **{fmt_int(inp['audio_play_end_rows'])}**.")
    buckets = inp["duration_buckets"]
    add(
        "- Duration classes: positive integer **{:,}**, zero **{:,}**, negative **{:,}**, "
        "missing **{:,}**, non-integer **{:,}**, non-finite **{:,}**, non-numeric **{:,}**.".format(
            buckets.get("positive_integer", 0),
            buckets.get("zero", 0),
            buckets.get("negative", 0),
            buckets.get("missing", 0),
            buckets.get("non_integer", 0),
            buckets.get("non_finite", 0),
            buckets.get("non_numeric", 0),
        )
    )
    add(f"- Positive-integer rows included in recorded baseline: **{fmt_int(inp['positive_rows'])}**.")
    add(f"- Recorded positive-integer sum: **{fmt_ms(base['recorded_ms'])}**.")
    add(
        f"- Expected uncapped baseline: **{fmt_int(base['expected_ms'])} ms**; "
        f"delta **{fmt_int(base['delta_ms'])} ms**; "
        f"reconciled: **{'yes' if base['matches_expected'] else 'no'}**."
    )
    add(
        f"- Positive rows excluded from interval timing for missing/invalid timestamp or offset: "
        f"**{fmt_int(inp['invalid_time_rows'])}** rows, **{fmt_ms(inp['invalid_time_ms'])}**."
    )
    end_status = inp["end_timestamp_status"]
    timed_end = sum(
        count for key, count in end_status.items() if key != "missing_or_invalid"
    )
    add(
        "- Recorded `Event End Timestamp` vs modeled start+duration: "
        f"exact **{fmt_int(end_status.get('exact_match', 0))}**, "
        f"within 1 s **{fmt_int(end_status.get('within_1s', 0))}**, "
        f"over 1 s **{fmt_int(end_status.get('gt_1s', 0))}**, "
        f"missing/invalid **{fmt_int(end_status.get('missing_or_invalid', 0))}**; "
        f"mean absolute difference **{inp['end_timestamp_mean_abs_diff_ms']:,.3f} ms** "
        f"across {fmt_int(timed_end)} timed rows."
    )
    add("")
    add("## 2. Assumptions and interpretation limits")
    add("")
    for assumption in result["assumptions"]:
        add(f"- {assumption}")
    add("- These are recorded event segments, not distinct plays or proof of audio heard. Overlap and interval-union figures describe timestamp geometry only. Wall-clock span, uncovered gaps, and quiet-looking periods are not evidence of silence, absence of listening, or device inactivity.")
    add("")
    add("## 3. Recorded time vs interval union")
    add("")
    add(f"- Interval events: **{fmt_int(overall['events'])}**.")
    add(f"- Recorded segment time: **{fmt_ms(overall['recorded_ms'])}**.")
    add(f"- Interval-union covered time (global): **{fmt_ms(overall['union_ms'])}**.")
    add(f"- Double-counted overlap time (recorded minus global union): **{fmt_ms(overall['overlap_ms'])}** ({pct(overall['overlap_ms'], overall['recorded_ms'])} of recorded).")
    add(f"- Sum of per-device unions: **{fmt_ms(result['sum_device_union_ms'])}**.")
    add(f"- Cross-device overlap (sum of per-device unions minus global union): **{fmt_ms(result['cross_device_overlap_ms'])}**.")
    add("")
    add("### Per-device recorded vs union")
    add("")
    add("| Alias | Device type(s) | Events | Recorded ms | Union ms | Overlap ms | Overlap % |")
    add("|---|---|---:|---:|---:|---:|---:|")
    for dev in result["devices"]:
        types = ", ".join(
            f"{name} ({count})" for name, count in sorted(dev["types"].items())
        )
        alias = dev["alias"] + (" (missing ID)" if dev["missing_identifier"] else "")
        add(
            f"| {alias} | {types} | {fmt_int(dev['events'])} | "
            f"{fmt_int(dev['recorded_ms'])} | {fmt_int(dev['union_ms'])} | "
            f"{fmt_int(dev['overlap_ms'])} | {pct(dev['overlap_ms'], dev['recorded_ms'])} |"
        )
    add(
        f"| **Across devices (global)** | all | **{fmt_int(overall['events'])}** | "
        f"**{fmt_int(overall['recorded_ms'])}** | **{fmt_int(overall['union_ms'])}** | "
        f"**{fmt_int(overall['overlap_ms'])}** | "
        f"**{pct(overall['overlap_ms'], overall['recorded_ms'])}** |"
    )
    add("")
    add("## 4. Crossfade vs ordinary overruns")
    add("")
    add("An overrun is a qualifying event whose `Play Duration Milliseconds` exceeds a finite positive integer `Media Duration In Milliseconds`. Crossfade-marked means either `Transition Type` or `User's Transition Type` contains `crossfade`; ordinary means all other qualifying events.")
    add("")
    cross_tot = cf["marked_totals"]
    non_tot = cf["unmarked_totals"]
    add(f"- Crossfade-marked events: **{fmt_int(cross_tot['events'])}**, recorded **{fmt_ms(cross_tot['recorded_ms'])}**.")
    add(f"- Non-crossfade events: **{fmt_int(non_tot['events'])}**, recorded **{fmt_ms(non_tot['recorded_ms'])}**.")
    add(f"- All overruns: **{fmt_int(over['events'])}** events, excess duration **{fmt_ms(over['excess_ms'])}**.")
    add(
        f"- Crossfade-marked overruns: **{fmt_int(over['crossfade_events'])}** events "
        f"({pct(over['crossfade_events'], cross_tot['events'])} of crossfade-marked events), "
        f"excess **{fmt_ms(over['crossfade_excess_ms'])}**."
    )
    add(
        f"- Ordinary (non-crossfade) overruns: **{fmt_int(over['ordinary_events'])}** events "
        f"({pct(over['ordinary_events'], non_tot['events'])} of non-crossfade events), "
        f"excess **{fmt_ms(over['ordinary_excess_ms'])}**."
    )
    add("")
    add("## 5. Scrub and >24 h anomalies")
    add("")
    scrub = result["scrub"]
    gt24 = result["gt24"]
    add(f"- `SCRUB_BEGIN` events: **{fmt_int(scrub['events'])}**, recorded **{fmt_ms(scrub['recorded_ms'])}**; of these, over 24 h: **{fmt_int(scrub['gt24_events'])}** events, **{fmt_ms(scrub['gt24_ms'])}**.")
    add(f"- Events over 24 h: **{fmt_int(gt24['events'])}**, recorded **{fmt_ms(gt24['recorded_ms'])}**; their incremental overlap with other events: **{fmt_ms(gt24['overlap_ms_with_others'])}**.")
    add("")
    add("### Anomaly sensitivity of union and overlap")
    add("")
    add("| Set | Events | Recorded ms | Union ms | Overlap ms | Overlap % of recorded |")
    add("|---|---:|---:|---:|---:|---:|")
    labels = (
        ("all_events", "All events"),
        ("exclude_over_24h", "Exclude over 24 h"),
        ("exclude_scrub", "Exclude SCRUB_BEGIN"),
        ("exclude_scrub_and_over_24h", "Exclude SCRUB_BEGIN and over 24 h"),
    )
    for key, label in labels:
        row = result["sensitivity"][key]
        add(
            f"| {label} | {fmt_int(row['events'])} | {fmt_int(row['recorded_ms'])} | "
            f"{fmt_int(row['union_ms'])} | {fmt_int(row['overlap_ms'])} | "
            f"{pct(row['overlap_ms'], row['recorded_ms'])} |"
        )
    add("")
    add("## 6. Timestamp coverage gaps")
    add("")
    add("Gaps are positive distances between consecutive merged intervals in recorded timestamp order. They measure uncovered export coverage, not silence or confirmed non-listening.")
    add("")
    add(
        f"- Global first-to-last span: **{fmt_ms(overall['span_ms'])}**; "
        f"union **{fmt_ms(overall['union_ms'])}**; uncovered wall span "
        f"**{fmt_ms(overall['uncovered_span_ms'])}** "
        f"({pct(overall['uncovered_span_ms'], overall['span_ms'])} of span)."
    )
    add(
        f"- Global gaps: **{fmt_int(overall['gap_count'])}**, total **{fmt_ms(overall['gap_total_ms'])}**, "
        f"largest **{fmt_ms(overall['gap_max_ms'])}**; "
        f"over 24 h **{fmt_int(overall['gaps_over_24h'])}**, "
        f"over 7 d **{fmt_int(overall['gaps_over_7d'])}**, "
        f"over 30 d **{fmt_int(overall['gaps_over_30d'])}**."
    )
    add("")
    add("| Alias | Gaps | Gap total ms | Max gap h | Gaps >24 h | Gaps >7 d | Gaps >30 d |")
    add("|---|---:|---:|---:|---:|---:|---:|")
    for dev in result["devices"]:
        alias = dev["alias"] + (" (missing ID)" if dev["missing_identifier"] else "")
        add(
            f"| {alias} | {fmt_int(dev['gap_count'])} | {fmt_int(dev['gap_total_ms'])} | "
            f"{fmt_hours(dev['gap_max_ms'])} | {fmt_int(dev['gaps_over_24h'])} | "
            f"{fmt_int(dev['gaps_over_7d'])} | {fmt_int(dev['gaps_over_30d'])} |"
        )
    add("")
    add("## 7. Start, end and split hourly grouping")
    add("")
    sve = result["start_vs_end_hour"]
    raw_cons = sve["raw_split_conservation"]
    trim_cons = sve["trimmed_split_conservation"]
    add("Local start hour uses Event Start Timestamp + recorded offset; local end hour uses start + Play Duration with the same fixed recorded offset. Split hourly totals distribute each half-open [start, start + Play Duration) interval across fixed-offset local clock-hour boundaries, using the same recorded offset for the whole event and no DST inference.")
    add("")
    add(
        f"- Duration conservation (all events): recorded **{fmt_int(raw_cons['recorded_ms'])} ms**, "
        f"split allocated **{fmt_int(raw_cons['allocated_ms'])} ms**, "
        f"delta **{fmt_int(raw_cons['delta_ms'])} ms**."
    )
    add(
        f"- Duration conservation (excluding >24 h): recorded **{fmt_int(trim_cons['recorded_ms'])} ms**, "
        f"split allocated **{fmt_int(trim_cons['allocated_ms'])} ms**, "
        f"delta **{fmt_int(trim_cons['delta_ms'])} ms**."
    )
    add(
        f"- Rows whose local hour differs between start and end: **{fmt_int(sve['shifted_rows'])}** "
        f"({pct(sve['shifted_rows'], overall['events'])} of events), covering **{fmt_ms(sve['shifted_ms'])}**."
    )
    add("")
    add("### Peak local hour by method (raw vs excluding >24 h)")
    add("")
    add("| Scope | Method | Peak hour | Duration ms | Hours |")
    add("|---|---|---:|---:|---:|")
    for scope, prefix in (("All events", ""), ("Excluding >24 h", "trimmed_")):
        for label, key, values_key in (
            ("Start", "peak_start_hour", "start_hour_ms"),
            ("End", "peak_end_hour", "end_hour_ms"),
            ("Split", "peak_split_hour", "split_hour_ms"),
        ):
            if prefix:
                key = prefix + key
                values_key = prefix + values_key
            hour = sve[key]
            value = sve[values_key][hour]
            add(
                f"| {scope} | {label} | {hour:02d}:00 | {fmt_int(value)} | "
                f"{fmt_hours(value)} |"
            )
    add("")
    add("- Start, end, and split hourly methods answer different questions and are not interchangeable. Start-hour matches the existing handoff and does not redistribute duration across clock hours; end-hour attributes all duration to the finishing hour; split-hour spreads duration across the hours actually crossed. The >24 h anomaly materially shifts raw end-hour totals, so trimmed comparisons are shown alongside raw.")
    add("")
    add("| Local hour | Start events | Start ms | End ms | Split ms | Trim start ms | Trim end ms | Trim split ms |")
    add("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for hour in range(24):
        add(
            f"| {hour:02d}:00 | {fmt_int(sve['start_hour_events'][hour])} | "
            f"{fmt_int(sve['start_hour_ms'][hour])} | "
            f"{fmt_int(sve['end_hour_ms'][hour])} | "
            f"{fmt_int(sve['split_hour_ms'][hour])} | "
            f"{fmt_int(sve['trimmed_start_hour_ms'][hour])} | "
            f"{fmt_int(sve['trimmed_end_hour_ms'][hour])} | "
            f"{fmt_int(sve['trimmed_split_hour_ms'][hour])} |"
        )
    add("")
    add("## 8. Practical limitations")
    add("")
    add("- This is a preliminary audit of recorded timestamps and durations only; no causal, preference, genre, or listening-intent inference is made.")
    add("- Fixed recorded offsets do not model timezone changes or DST transitions mid-segment.")
    add("- Missing device identifiers reduce device attribution; blank-ID rows are grouped together rather than guessed.")
    add("- Overlapping intervals may arise from crossfades, pauses, concurrent devices, repeated exports, or logging quirks; overlap alone does not identify the cause.")
    add("- Gaps and wall-clock span depend on export boundaries and may reflect non-exported periods, app inactivity, or absent logs; do not treat them as silence or non-listening.")
    add("")
    return "\n".join(lines)


def write_atomic(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + f".tmp.{os.getpid()}")
    try:
        tmp.write_text(content, encoding="utf-8")
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)
    try:
        csv_path = history.find_activity_csv(args.input)
        result = analyze_csv(csv_path)
    except (history.HistoryError, SegmentError, OSError, csv.Error) as exc:
        print(f"segments: error: {exc}", file=sys.stderr)
        return 2
    content = render_markdown(result)
    out = Path(args.output)
    write_atomic(out, content)
    overall = result["overall"]
    base = result["baseline"]
    print(
        "segments: "
        f"events={overall['events']} "
        f"recorded_ms={overall['recorded_ms']} "
        f"expected_baseline_ms={base['expected_ms']} "
        f"baseline_delta_ms={base['delta_ms']} "
        f"union_ms={overall['union_ms']} "
        f"overlap_ms={overall['overlap_ms']} "
        f"gaps={overall['gap_count']} "
        f"gaps_over_24h={overall['gaps_over_24h']} "
        f"overlaps_events={result['overruns']['events']} "
        f"scrub_events={result['scrub']['events']} "
        f"over_24h_events={result['gt24']['events']} "
        f"shifted_hour_rows={result['start_vs_end_hour']['shifted_rows']} "
        f"raw_split_peak_hour={result['start_vs_end_hour']['peak_split_hour']} "
        f"trimmed_split_peak_hour={result['start_vs_end_hour']['trimmed_peak_split_hour']} "
        f"trimmed_end_peak_hour={result['start_vs_end_hour']['trimmed_peak_end_hour']} "
        f"split_conserved={result['start_vs_end_hour']['raw_split_conservation']['delta_ms'] == 0 and result['start_vs_end_hour']['trimmed_split_conservation']['delta_ms'] == 0} "
        f"output={out}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
