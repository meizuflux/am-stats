#!/usr/bin/env python3
"""Validated common segment table for Apple Music Play Activity.

Read-only, local, standard-library-only loader for the shared event table used
by downstream segmentation, session, diurnal, and inference modules.

Semantics are reused from the existing analysis modules:
- qualifying rows are Media Type == AUDIO and Event Type == PLAY_END with a
  finite positive integer Play Duration Milliseconds (history/segments);
- timing uses Event Start Timestamp (UTC) plus the recorded integer
  UTC Offset In Seconds within +/-14 hours (dashboard/segments);
- artist/genre attribution follows dashboard.py default enrich mode:
  unique normalized (Song Name, Album Name) library matches, then
  artist-consistent ambiguous-key recovery (genre only when genre is also
  unique), then the Daily Tracks UTC-date + normalized-title artist fallback;
- crossfade is marked by segments.is_crossfade_marked.

Device and track identities are opaque SHA-256 keys of conservative exact
inputs, never raw identifiers or titles. Unknown shuffle/autoplay flags stay
None. The private report is written under ignored analysis/local/events.md;
stdout contains aggregate counts only.

Run from the repository root:
    uv run --project analysis python -m amstats.ingestion.events
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import os
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from amstats import common  # noqa: E402
from amstats.common import EXPECTED_RECORDED_MS, EXPECTED_SEGMENTS  # noqa: E402
from amstats.storage import private_io  # noqa: E402
from amstats.reports import dashboard  # noqa: E402
from amstats.metrics import history  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.ingestion import segments  # noqa: E402

DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/events.md"

DAY_MS = 86_400_000
WEEK_MS = 7 * DAY_MS
HOUR_MS = 3_600_000

EXPECTED_ENRICHED_ARTIST_NULL_MS = 1_027_290_373

REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Song Name",
    "Album Name",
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

ARTIST_PROVENANCE = (
    "library_exact",
    "library_artist_consistent",
    "daily_tracks_utc_date_title",
    "unresolved",
)
GENRE_PROVENANCE = (
    "library_exact",
    "library_artist_consistent",
    "unresolved",
)
MODE_VALUES = (True, False, None)


class EventsError(Exception):
    """User-facing loader error without raw row content or identifiers."""


@dataclass(frozen=True)
class Event:
    """One validated qualifying segment (frozen shared interface)."""

    row: int
    start_ms: int
    duration_ms: int
    offset_s: int
    device: str | None
    track: str | None
    context: str | None
    end_reason: str
    genre: str | None
    artist: str | None
    shuffle: bool | None
    autoplay: bool | None
    crossfade: bool
    item_type: str | None = None


def _hash_key(prefix: str, value: str) -> str:
    digest = hashlib.sha256((prefix + "\x00" + value).encode("utf-8")).hexdigest()
    return f"{prefix}_{digest}"


def device_key(raw: str | None) -> str | None:
    """Opaque key for an exact trimmed Device Identifier; blank -> None."""
    text = (raw or "").strip()
    if not text:
        return None
    return _hash_key("dev", text)


def track_key(song: str | None, album: str | None) -> str | None:
    """Opaque key for exact normalized Song Name + Album Name; blank -> None."""
    song_key = library.normalize_text(song)
    album_key = library.normalize_text(album)
    if not song_key or not album_key:
        return None
    return _hash_key("trk", song_key + "\x1f" + album_key)


def parse_flag(raw: str | None, on_value: str, off_value: str) -> bool | None:
    """Map only exact ON/OFF enum values to bool; everything else stays None."""
    text = library.clean_display(raw).upper()
    if text == on_value:
        return True
    if text == off_value:
        return False
    return None


def flag_category(raw: str | None, on_value: str, off_value: str) -> str:
    """Aggregate-only audit category for a flag cell."""
    text = library.clean_display(raw).upper()
    if text == on_value:
        return "on"
    if text == off_value:
        return "off"
    if not text:
        return "missing"
    if text.endswith("_UNKNOWN"):
        return "unknown"
    return "other"


def context_label(raw: str | None) -> str | None:
    """Playback Container Type as cleaned categorical context; blank -> None."""
    text = library.clean_display(raw)
    return text or None


def item_type_label(raw: str | None) -> str | None:
    """Playback Item Type classification; missing/blank -> None explicitly."""
    text = library.clean_display(raw)
    return text or None


def _add_event_ms(counter: dict[str, Any], key: str, ms: int) -> None:
    bucket = counter.setdefault(key, {"events": 0, "ms": 0})
    bucket["events"] += 1
    bucket["ms"] += ms


def _resolve_enriched(
    song: str,
    album: str,
    index: dict[str, Any],
    daily_index: dict[str, Any] | None,
    utc_date: str | None,
    *,
    title_key: str | None = None,
    album_key: str | None = None,
) -> tuple[str | None, str | None, str, str, str | None, str | None]:
    """Mirror dashboard.py enrich-mode attribution for one qualifying row.

    Returns (artist, genre, artist_provenance, genre_provenance,
    baseline_artist, baseline_genre).
    """
    if title_key is None:
        title_key = library.normalize_text(song)
    if album_key is None:
        album_key = library.normalize_text(album)
    if not title_key or not album_key:
        status, artist_key, genre_key = "unmatched", "", ""
    else:
        candidates = index["by_key"].get((title_key, album_key))
        if not candidates:
            status, artist_key, genre_key = "unmatched", "", ""
        else:
            metadata_pairs = set(candidates)
            if len(metadata_pairs) != 1:
                status, artist_key, genre_key = "ambiguous", "", ""
            else:
                artist_key, genre_key = next(iter(metadata_pairs))
                status = "unique"
    baseline_artist = (
        dashboard._display_or_none(index, "artist_display", artist_key)
        if status == "unique"
        else None
    )
    baseline_genre = (
        dashboard._display_or_none(index, "genre_display", genre_key)
        if status == "unique"
        else None
    )
    artist = baseline_artist
    genre = baseline_genre
    artist_prov = "library_exact" if artist is not None else None
    genre_prov = "library_exact" if genre is not None else None

    if status == "ambiguous":
        candidates = index["by_key"].get((title_key, album_key), [])
        artist_keys = {pair[0] for pair in candidates}
        genre_keys = {pair[1] for pair in candidates}
        if len(artist_keys) == 1:
            only_artist = next(iter(artist_keys))
            if only_artist:
                artist = dashboard._display_or_none(
                    index, "artist_display", only_artist
                )
                if artist is not None:
                    artist_prov = "library_artist_consistent"
                    if len(genre_keys) == 1:
                        only_genre = next(iter(genre_keys))
                        if only_genre:
                            genre = dashboard._display_or_none(
                                index, "genre_display", only_genre
                            )
                            if genre is not None:
                                genre_prov = "library_artist_consistent"

    if artist is None:
        recovered_artist = None
        if (
            daily_index is not None
            and daily_index.get("available")
            and utc_date
            and title_key
        ):
            lookup_key = (utc_date, title_key)
            recovered_artist = daily_index.get("artists", {}).get(lookup_key)
        if recovered_artist is not None:
            artist = recovered_artist
            artist_prov = "daily_tracks_utc_date_title"

    return (
        artist,
        genre,
        artist_prov or "unresolved",
        genre_prov if genre is not None else "unresolved",
        baseline_artist,
        baseline_genre,
    )


def load_events_with_report(
    root: str | os.PathLike[str] = DEFAULT_INPUT,
) -> tuple[list[Event], dict[str, Any]]:
    """Stream the export and return (events sorted by start_ms,row, report)."""
    try:
        activity_dir = dashboard.locate_activity_dir(root)
    except dashboard.DashboardError as exc:
        raise EventsError(str(exc)) from None

    tracks_path = activity_dir / library.TRACKS_ZIP
    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    if not tracks_path.is_file():
        raise EventsError("Library Tracks zip is missing from the export")
    if not csv_path.is_file():
        raise EventsError("Play Activity CSV is missing from the export")

    try:
        tracks = library.load_json_zip(tracks_path)
    except (OSError, ValueError) as exc:
        raise EventsError(f"Could not read Library Tracks archive: {exc}") from None
    if not isinstance(tracks, list):
        raise EventsError("Library Tracks archive did not contain a JSON list")
    index = library.build_track_index(tracks)
    daily_index, daily_stats = dashboard.load_daily_tracks_index(
        activity_dir / library.DAILY_TRACKS_CSV
    )

    events: list[Event] = []
    rows_scanned = 0
    audio_play_end_rows = 0
    non_audio_play_end_rows = 0
    other_rows = 0
    duration_buckets: Counter[str] = Counter()
    positive_rows = 0
    positive_sum_ms = 0
    negative_rows = 0
    negative_sum_ms = 0
    excluded_time_rows = 0
    excluded_time_ms = 0
    excluded_time_reasons: Counter[str] = Counter()
    flag_categories = {
        "shuffle": Counter(),
        "autoplay": Counter(),
    }
    artist_prov_stats: dict[str, dict[str, int]] = {
        key: {"events": 0, "ms": 0} for key in ARTIST_PROVENANCE
    }
    genre_prov_stats: dict[str, dict[str, int]] = {
        key: {"events": 0, "ms": 0} for key in GENRE_PROVENANCE
    }
    baseline_unknown_artist = {"events": 0, "ms": 0}
    baseline_unknown_genre = {"events": 0, "ms": 0}
    enriched_unknown_artist = {"events": 0, "ms": 0}
    enriched_unknown_genre = {"events": 0, "ms": 0}
    mode_combos: dict[tuple[bool | None, bool | None], dict[str, int]] = {
        (shuffle, autoplay): {
            "events": 0,
            "ms": 0,
            "missing_genre_events": 0,
            "missing_genre_ms": 0,
        }
        for shuffle in MODE_VALUES
        for autoplay in MODE_VALUES
    }
    missing_device = {"events": 0, "ms": 0}
    missing_track = {"events": 0, "ms": 0}
    missing_context = {"events": 0, "ms": 0}
    context_counts: dict[str, dict[str, int]] = {}
    missing_item_type = {"events": 0, "ms": 0}
    item_type_counts: dict[str, dict[str, int]] = {}
    end_reason_counts: dict[str, dict[str, int]] = {}
    over_24h = {"events": 0, "ms": 0}
    over_7d = {"events": 0, "ms": 0}
    over_media = {"events": 0, "excess_ms": 0}
    scrub = {"events": 0, "ms": 0}
    crossfade = {"events": 0, "ms": 0}
    non_crossfade = {"events": 0, "ms": 0}
    local_dates: set[str] = set()
    intervals: list[tuple[int, int]] = []
    device_union: dict[str, list[tuple[int, int]]] = defaultdict(list)

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration:
            raise EventsError("Play Activity CSV is empty (no header row)") from None
        column_index = {name: idx for idx, name in enumerate(header)}
        missing_columns = [name for name in REQUIRED_COLUMNS if name not in column_index]
        if missing_columns:
            raise EventsError(
                "Missing required CSV column(s): " + ", ".join(missing_columns)
            )

        def cell(row: list[str], name: str) -> str:
            idx = column_index.get(name)
            if idx is None or idx >= len(row):
                return ""
            return row[idx]

        try:
            for raw_row in reader:
                ordinal = rows_scanned
                rows_scanned += 1
                event_type = library.clean_display(cell(raw_row, "Event Type"))
                media_type = library.clean_display(cell(raw_row, "Media Type"))
                if event_type != "PLAY_END":
                    other_rows += 1
                    continue
                if media_type != "AUDIO":
                    non_audio_play_end_rows += 1
                    continue
                audio_play_end_rows += 1

                raw_duration = cell(raw_row, "Play Duration Milliseconds")
                duration_bucket, duration_ms = history.classify_duration_ms(
                    raw_duration
                )
                duration_buckets[duration_bucket] += 1
                if duration_bucket == "negative" and duration_ms is not None:
                    negative_rows += 1
                    negative_sum_ms += duration_ms
                    continue
                if duration_bucket != "positive_integer" or duration_ms is None:
                    continue
                if duration_ms <= 0:  # pragma: no cover - classify invariant
                    continue
                positive_rows += 1
                positive_sum_ms += duration_ms

                timestamp_raw = cell(raw_row, "Event Start Timestamp")
                offset_raw = cell(raw_row, "UTC Offset In Seconds")
                local_dt, start_dt, time_status = dashboard._parse_event_start(
                    timestamp_raw, offset_raw
                )
                if local_dt is None:
                    excluded_time_rows += 1
                    excluded_time_ms += duration_ms
                    excluded_time_reasons[time_status] += 1
                    continue
                offset_status, offset_seconds = history.classify_offset(offset_raw)
                if (
                    start_dt is None
                    or offset_status != "valid"
                    or offset_seconds is None
                ):  # pragma: no cover - dashboard invariant
                    raise EventsError("Timing parser inconsistency")
                start_ms = segments.utc_datetime_to_ms(start_dt)
                end_ms = start_ms + duration_ms
                utc_date = start_dt.date().isoformat()
                local_date = local_dt.date().isoformat()
                local_dates.add(local_date)

                song = library.clean_display(cell(raw_row, "Song Name"))
                album = library.clean_display(cell(raw_row, "Album Name"))
                title_key = library.normalize_text(song)
                album_key = library.normalize_text(album)
                (
                    artist,
                    genre,
                    artist_prov,
                    genre_prov,
                    baseline_artist,
                    baseline_genre,
                ) = _resolve_enriched(
                    song,
                    album,
                    index,
                    daily_index,
                    utc_date,
                    title_key=title_key,
                    album_key=album_key,
                )

                shuffle_raw = cell(raw_row, "Shuffle Play")
                autoplay_raw = cell(raw_row, "Auto Play")
                shuffle = parse_flag(shuffle_raw, "SHUFFLE_ON", "SHUFFLE_OFF")
                autoplay = parse_flag(autoplay_raw, "AUTO_ON", "AUTO_OFF")
                flag_categories["shuffle"][
                    flag_category(shuffle_raw, "SHUFFLE_ON", "SHUFFLE_OFF")
                ] += 1
                flag_categories["autoplay"][
                    flag_category(autoplay_raw, "AUTO_ON", "AUTO_OFF")
                ] += 1

                transition_marked = segments.is_crossfade_marked(
                    {
                        "Transition Type": cell(raw_row, "Transition Type"),
                        "User's Transition Type": cell(
                            raw_row, "User's Transition Type"
                        ),
                    }
                )
                if transition_marked:
                    crossfade["events"] += 1
                    crossfade["ms"] += duration_ms
                else:
                    non_crossfade["events"] += 1
                    non_crossfade["ms"] += duration_ms

                if duration_ms > DAY_MS:
                    over_24h["events"] += 1
                    over_24h["ms"] += duration_ms
                if duration_ms > WEEK_MS:
                    over_7d["events"] += 1
                    over_7d["ms"] += duration_ms
                media_bucket, media_ms = history.classify_duration_ms(
                    cell(raw_row, "Media Duration In Milliseconds")
                )
                if (
                    media_bucket == "positive_integer"
                    and media_ms is not None
                    and duration_ms > media_ms
                ):
                    over_media["events"] += 1
                    over_media["excess_ms"] += duration_ms - media_ms

                end_reason = (
                    library.clean_display(cell(raw_row, "End Reason Type"))
                    or "(blank)"
                )
                if end_reason == "SCRUB_BEGIN":
                    scrub["events"] += 1
                    scrub["ms"] += duration_ms
                end_reason_bucket = end_reason_counts.setdefault(
                    end_reason, {"events": 0, "ms": 0}
                )

                device = device_key(cell(raw_row, "Device Identifier"))
                track = (
                    _hash_key("trk", title_key + "\x1f" + album_key)
                    if title_key and album_key
                    else None
                )
                context = context_label(cell(raw_row, "Container Type"))
                item_type = item_type_label(cell(raw_row, "Item Type"))
                if item_type is None:
                    missing_item_type["events"] += 1
                    missing_item_type["ms"] += duration_ms
                else:
                    _add_event_ms(item_type_counts, item_type, duration_ms)

                event = Event(
                    row=ordinal,
                    start_ms=start_ms,
                    duration_ms=duration_ms,
                    offset_s=offset_seconds,
                    device=device,
                    track=track,
                    context=context,
                    end_reason=end_reason,
                    genre=genre,
                    artist=artist,
                    shuffle=shuffle,
                    autoplay=autoplay,
                    crossfade=transition_marked,
                    item_type=item_type,
                )
                events.append(event)
                intervals.append((start_ms, end_ms))
                if device is not None:
                    device_union[device].append((start_ms, end_ms))

                artist_prov_stats[artist_prov]["events"] += 1
                artist_prov_stats[artist_prov]["ms"] += duration_ms
                genre_prov_stats[genre_prov]["events"] += 1
                genre_prov_stats[genre_prov]["ms"] += duration_ms
                if baseline_artist is None:
                    baseline_unknown_artist["events"] += 1
                    baseline_unknown_artist["ms"] += duration_ms
                if baseline_genre is None:
                    baseline_unknown_genre["events"] += 1
                    baseline_unknown_genre["ms"] += duration_ms
                if artist is None:
                    enriched_unknown_artist["events"] += 1
                    enriched_unknown_artist["ms"] += duration_ms
                if genre is None:
                    enriched_unknown_genre["events"] += 1
                    enriched_unknown_genre["ms"] += duration_ms

                combo = mode_combos[(shuffle, autoplay)]
                combo["events"] += 1
                combo["ms"] += duration_ms
                if genre is None:
                    combo["missing_genre_events"] += 1
                    combo["missing_genre_ms"] += duration_ms

                for target, value in (
                    (missing_device, device),
                    (missing_track, track),
                    (missing_context, context),
                ):
                    if value is None:
                        target["events"] += 1
                        target["ms"] += duration_ms
                context_key = context if context is not None else "(none)"
                _add_event_ms(context_counts, context_key, duration_ms)
                end_reason_bucket["events"] += 1
                end_reason_bucket["ms"] += duration_ms
        except csv.Error as exc:  # pragma: no cover - defensive
            raise EventsError(f"CSV parse error: {exc}") from None

    if positive_rows == 0:
        raise EventsError("No positive-duration AUDIO PLAY_END rows found")

    events.sort(key=lambda event: (event.start_ms, event.row))
    interval_summary = segments.summarize_intervals(intervals)
    per_device_union = sum(
        segments.union_ms(items) for items in device_union.values()
    )
    sum_excluded_time = excluded_time_ms
    # Conservation: positive duration total = included segment total + excluded timing rows.
    included_sum_ms = sum(event.duration_ms for event in events)
    if included_sum_ms + sum_excluded_time != positive_sum_ms:
        raise EventsError("Duration conservation check failed")

    report: dict[str, Any] = {
        "input": {
            "rows_scanned": rows_scanned,
            "audio_play_end_rows": audio_play_end_rows,
            "non_audio_play_end_rows": non_audio_play_end_rows,
            "other_rows": other_rows,
            "duration_buckets": {
                bucket: duration_buckets.get(bucket, 0)
                for bucket in DURATION_BUCKET_ORDER
            },
            "positive_rows": positive_rows,
            "positive_sum_ms": positive_sum_ms,
            "negative_rows": negative_rows,
            "negative_sum_ms": negative_sum_ms,
            "excluded_time_rows": excluded_time_rows,
            "excluded_time_ms": excluded_time_ms,
            "excluded_time_by_reason": dict(sorted(excluded_time_reasons.items())),
        },
        "coverage": {
            "segments": len(events),
            "recorded_ms": included_sum_ms,
            "hours": round(included_sum_ms / HOUR_MS, 4),
            "distinct_local_dates": len(local_dates),
            "first_utc_date": (
                datetime.fromtimestamp(
                    events[0].start_ms / 1000, tz=timezone.utc
                ).date().isoformat()
                if events
                else None
            ),
            "last_utc_date": (
                datetime.fromtimestamp(
                    events[-1].start_ms / 1000, tz=timezone.utc
                ).date().isoformat()
                if events
                else None
            ),
            "distinct_devices": len({e.device for e in events if e.device is not None}),
            "missing_device": missing_device,
            "distinct_tracks": len({e.track for e in events if e.track is not None}),
            "missing_track": missing_track,
            "context_counts": {
                key: value
                for key, value in sorted(
                    context_counts.items(),
                    key=lambda item: (-item[1]["ms"], item[0]),
                )
            },
            "missing_context": missing_context,
            "missing_item_type": missing_item_type,
            "item_type_counts": {
                key: value
                for key, value in sorted(
                    item_type_counts.items(),
                    key=lambda item: (-item[1]["ms"], item[0]),
                )
            },
            "end_reason_count": len(end_reason_counts),
        },
        "attribution": {
            "artist_provenance": artist_prov_stats,
            "genre_provenance": genre_prov_stats,
            "enriched_unknown_artist": enriched_unknown_artist,
            "enriched_unknown_genre": enriched_unknown_genre,
            "baseline_unknown_artist": baseline_unknown_artist,
            "baseline_unknown_genre": baseline_unknown_genre,
            "daily_tracks": daily_stats,
        },
        "flags": {
            "shuffle_categories": {
                key: flag_categories["shuffle"].get(key, 0)
                for key in ("on", "off", "unknown", "missing", "other")
            },
            "autoplay_categories": {
                key: flag_categories["autoplay"].get(key, 0)
                for key in ("on", "off", "unknown", "missing", "other")
            },
            "mode_combinations": {
                (shuffle, autoplay): mode_combos[(shuffle, autoplay)]
                for shuffle in MODE_VALUES
                for autoplay in MODE_VALUES
            },
        },
        "anomalies": {
            "over_24h": over_24h,
            "over_7d": over_7d,
            "over_media_duration": over_media,
            "scrub_begin": scrub,
            "crossfade_marked": crossfade,
            "non_crossfade": non_crossfade,
            "intervals": interval_summary,
            "per_device_union_ms": per_device_union,
            "cross_device_overlap_ms": max(
                0, per_device_union - interval_summary["union_ms"]
            ),
        },
        "reconciliation": {
            "segments": {
                "expected": EXPECTED_SEGMENTS,
                "actual": len(events),
                "delta": len(events) - EXPECTED_SEGMENTS,
                "matches": len(events) == EXPECTED_SEGMENTS,
            },
            "recorded_ms": {
                "expected": EXPECTED_RECORDED_MS,
                "actual": included_sum_ms,
                "delta": included_sum_ms - EXPECTED_RECORDED_MS,
                "matches": included_sum_ms == EXPECTED_RECORDED_MS,
            },
            "enriched_artist_null_ms": {
                "expected": EXPECTED_ENRICHED_ARTIST_NULL_MS,
                "actual": enriched_unknown_artist["ms"],
                "delta": enriched_unknown_artist["ms"]
                - EXPECTED_ENRICHED_ARTIST_NULL_MS,
                "matches": enriched_unknown_artist["ms"]
                == EXPECTED_ENRICHED_ARTIST_NULL_MS,
            },
            "duration_conservation": {
                "positive_sum_ms": positive_sum_ms,
                "included_sum_ms": included_sum_ms,
                "excluded_time_ms": excluded_time_ms,
                "delta_ms": positive_sum_ms
                - included_sum_ms
                - excluded_time_ms,
                "conserved": True,
            },
        },
        "assumptions": [
            "Qualifying rows are Media Type == AUDIO, Event Type == PLAY_END, finite positive integer Play Duration Milliseconds, with valid UTC timestamp and recorded integer UTC Offset In Seconds within +/-14 hours; all are kept without deduplication or capping.",
            "row is the 0-based data-row ordinal in the Play Activity CSV (header excluded), unique in the source; events are returned sorted by (start_ms, row).",
            "Intervals are half-open [start_ms, start_ms + duration_ms); recorded offsets are fixed and no DST/timezone inference is made.",
            "device and track are opaque SHA-256 keys of exact trimmed Device Identifier and exact normalized Song Name + Album Name; blanks stay None and are never guessed.",
            "context is the cleaned Container Type playback label (or None if blank); it is event-time playback context, not library/playlist membership or intent.",
            "item_type is the cleaned Item Type playback classification (or None if blank/column missing); structural values AGGREGATE_NON_CATALOG_PLAY_TIME, STREAM, and TIMED_METADATA_PING are preserved for downstream exclusion without changing segment eligibility.",
            "shuffle/autoplay are True only for SHUFFLE_ON/AUTO_ON and False only for SHUFFLE_OFF/AUTO_OFF; unknown, unsupported, blank, or other values stay None.",
            "artist/genre follow dashboard enrich mode; unresolved values stay None and are never inferred from duration, membership, or other fields.",
            "No causal or preference claims are made; single-user observational data only.",
        ],
    }
    return events, report


def load_events(root: Path) -> list[Event]:
    """Load validated common segments sorted by start_ms then row."""
    events, _report = load_events_with_report(root)
    return events


def _fmt_ms(value: int | float) -> str:
    ms = int(round(value))
    return f"{ms:,} ms ({ms / HOUR_MS:,.2f} h)"


def render_markdown(report: dict[str, Any]) -> str:
    inp = report["input"]
    cov = report["coverage"]
    attr = report["attribution"]
    flags = report["flags"]
    anom = report["anomalies"]
    rec = report["reconciliation"]
    lines: list[str] = []
    add = lines.append
    add("# Validated common segment table (private report)")
    add("")
    add(
        "Generated locally and read-only from the Apple Music Play Activity export. "
        "Contains aggregate diagnostics only: no names, titles, raw identifiers, "
        "track keys, device keys, or rows. Private file under ignored `analysis/local/`."
    )
    add("")
    add("## 1. Reconciliation")
    add("")
    add("| Metric | Expected | Actual | Delta | Matches |")
    add("|---|---:|---:|---:|---|")
    for label, key in (
        ("Segments", "segments"),
        ("Recorded ms", "recorded_ms"),
        ("Enriched artist-null ms", "enriched_artist_null_ms"),
    ):
        item = rec[key]
        add(
            f"| {label} | {common.fmt_int(item['expected'])} | {common.fmt_int(item['actual'])} | "
            f"{common.fmt_int(item['delta'])} | {'yes' if item['matches'] else 'no'} |"
        )
    cons = rec["duration_conservation"]
    add("")
    add(
        f"- Positive-duration recorded total: **{_fmt_ms(cons['positive_sum_ms'])}**; "
        f"included segments **{_fmt_ms(cons['included_sum_ms'])}**; "
        f"excluded timing rows **{_fmt_ms(cons['excluded_time_ms'])}**; "
        f"conservation delta **{common.fmt_int(cons['delta_ms'])} ms**."
    )
    add(
        f"- Baseline exact-library unknown artist: "
        f"**{common.fmt_int(attr['baseline_unknown_artist']['events'])} events**, "
        f"**{_fmt_ms(attr['baseline_unknown_artist']['ms'])}**."
    )
    add(
        f"- Enriched unknown artist: "
        f"**{common.fmt_int(attr['enriched_unknown_artist']['events'])} events**, "
        f"**{_fmt_ms(attr['enriched_unknown_artist']['ms'])}**."
    )
    add(
        "- Deviation note: any segment or millisecond deviation equals positive-duration "
        "rows excluded for missing/invalid timestamp or offset (see anomalies), since no "
        "deduplication or capping is applied. Attribution deviations would indicate a "
        "difference from dashboard enrich-mode rules."
    )
    add("")
    add("## 2. Coverage")
    add("")
    add(f"- Rows scanned: **{common.fmt_int(inp['rows_scanned'])}**.")
    add(f"- AUDIO PLAY_END rows: **{common.fmt_int(inp['audio_play_end_rows'])}**.")
    add(
        f"- Non-AUDIO PLAY_END rows: **{common.fmt_int(inp['non_audio_play_end_rows'])}**; "
        f"other event rows: **{common.fmt_int(inp['other_rows'])}**."
    )
    add(
        f"- Validated segments: **{common.fmt_int(cov['segments'])}**; "
        f"recorded time **{_fmt_ms(cov['recorded_ms'])}**."
    )
    add(
        f"- Distinct local dates: **{common.fmt_int(cov['distinct_local_dates'])}**; "
        f"UTC date range **{cov['first_utc_date']}** to **{cov['last_utc_date']}**."
    )
    add(
        f"- Distinct non-null devices: **{common.fmt_int(cov['distinct_devices'])}**; "
        f"missing device: **{common.fmt_int(cov['missing_device']['events'])}** "
        f"({_fmt_ms(cov['missing_device']['ms'])})."
    )
    add(
        f"- Distinct non-null tracks: **{common.fmt_int(cov['distinct_tracks'])}**; "
        f"missing track: **{common.fmt_int(cov['missing_track']['events'])}** "
        f"({_fmt_ms(cov['missing_track']['ms'])})."
    )
    add(
        f"- Missing context: **{common.fmt_int(cov['missing_context']['events'])}** "
        f"({_fmt_ms(cov['missing_context']['ms'])}); "
        f"distinct context labels: **{common.fmt_int(len(cov['context_counts']))}**; "
        f"distinct end reasons: **{common.fmt_int(cov['end_reason_count'])}**."
    )
    add("")
    add("### Context categories (aggregate)")
    add("")
    add("| Context | Events | Recorded ms |")
    add("|---|---:|---:|")
    for key, item in cov["context_counts"].items():
        add(f"| {key} | {common.fmt_int(item['events'])} | {common.fmt_int(item['ms'])} |")
    add("")
    add("### Item Type categories (aggregate)")
    add("")
    add("| Item Type | Events | Recorded ms |")
    add("|---|---:|---:|")
    item_type_counts = cov.get("item_type_counts", {})
    if item_type_counts:
        for key, item in item_type_counts.items():
            add(f"| {key} | {common.fmt_int(item['events'])} | {common.fmt_int(item['ms'])} |")
    else:
        add("| (none) | 0 | 0 |")
    missing_item_type = cov.get("missing_item_type", {"events": 0, "ms": 0})
    add("")
    add(
        f"- Missing/blank Item Type: **{common.fmt_int(missing_item_type['events'])}** "
        f"events, **{_fmt_ms(missing_item_type['ms'])}**."
    )
    add("")
    add("## 3. Missing genre and attribution provenance")
    add("")
    unknown_genre = attr["enriched_unknown_genre"]
    unknown_artist = attr["enriched_unknown_artist"]
    add(
        f"- Missing genre: **{common.fmt_int(unknown_genre['events'])}** events, "
        f"**{_fmt_ms(unknown_genre['ms'])}** "
        f"({common.fmt_pct_ratio(unknown_genre['ms'], cov['recorded_ms'], digits=2, commas=True)} of recorded)."
    )
    add(
        f"- Missing artist: **{common.fmt_int(unknown_artist['events'])}** events, "
        f"**{_fmt_ms(unknown_artist['ms'])}** "
        f"({common.fmt_pct_ratio(unknown_artist['ms'], cov['recorded_ms'], digits=2, commas=True)} of recorded)."
    )
    add("")
    add("| Artist provenance | Events | Recorded ms |")
    add("|---|---:|---:|")
    for key in ARTIST_PROVENANCE:
        item = attr["artist_provenance"][key]
        add(f"| {key} | {common.fmt_int(item['events'])} | {common.fmt_int(item['ms'])} |")
    add("")
    add("| Genre provenance | Events | Recorded ms |")
    add("|---|---:|---:|")
    for key in GENRE_PROVENANCE:
        item = attr["genre_provenance"][key]
        add(f"| {key} | {common.fmt_int(item['events'])} | {common.fmt_int(item['ms'])} |")
    add("")
    daily = attr.get("daily_tracks", {})
    add(
        f"- Daily Tracks index: available **{bool(daily.get('available'))}**; "
        f"parsed rows **{common.fmt_int(daily.get('parsedRows', 0))}**; "
        f"unique keys **{common.fmt_int(daily.get('uniqueKeys', 0))}**; "
        f"collision keys **{common.fmt_int(daily.get('collisionKeys', 0))}**; "
        f"skipped rows **{common.fmt_int(daily.get('skippedRows', 0))}**."
    )
    add("")
    add("## 4. Flag value audit and mode combinations")
    add("")
    add("| Flag | On | Off | Unknown | Missing | Other |")
    add("|---|---:|---:|---:|---:|---:|")
    for label, key in (("Shuffle Play", "shuffle_categories"), ("Auto Play", "autoplay_categories")):
        cats = flags[key]
        add(
            f"| {label} | {common.fmt_int(cats['on'])} | {common.fmt_int(cats['off'])} | "
            f"{common.fmt_int(cats['unknown'])} | {common.fmt_int(cats['missing'])} | "
            f"{common.fmt_int(cats['other'])} |"
        )
    add("")
    add(
        "Only exact ON/OFF enum values map to bool; unknown, unsupported, blank, and "
        "other values remain None in the Event table."
    )
    add("")
    add("| Shuffle | Autoplay | Events | Recorded ms | Missing genre events | Missing genre ms |")
    add("|---|---|---:|---:|---:|---:|")
    for (shuffle, autoplay), item in flags["mode_combinations"].items():
        add(
            f"| {shuffle} | {autoplay} | {common.fmt_int(item['events'])} | "
            f"{common.fmt_int(item['ms'])} | {common.fmt_int(item['missing_genre_events'])} | "
            f"{common.fmt_int(item['missing_genre_ms'])} |"
        )
    add("")
    add("## 5. Anomalies and coverage geometry")
    add("")
    buckets = inp["duration_buckets"]
    add(
        "- Duration classes: "
        + ", ".join(f"{key} **{common.fmt_int(buckets[key])}**" for key in DURATION_BUCKET_ORDER)
        + "."
    )
    add(
        f"- Negative duration sum: **{common.fmt_int(inp['negative_sum_ms'])} ms** "
        f"across **{common.fmt_int(inp['negative_rows'])}** rows."
    )
    add(
        f"- Excluded timing rows: **{common.fmt_int(inp['excluded_time_rows'])}** "
        f"({_fmt_ms(inp['excluded_time_ms'])}); reasons: "
        + (
            ", ".join(
                f"{key} **{common.fmt_int(value)}**"
                for key, value in inp["excluded_time_by_reason"].items()
            )
            or "none"
        )
        + "."
    )
    add(
        f"- Over 24 h: **{common.fmt_int(anom['over_24h']['events'])}** ({_fmt_ms(anom['over_24h']['ms'])}); "
        f"over 7 d: **{common.fmt_int(anom['over_7d']['events'])}** ({_fmt_ms(anom['over_7d']['ms'])})."
    )
    add(
        f"- Play duration over positive media duration: "
        f"**{common.fmt_int(anom['over_media_duration']['events'])}** events, excess "
        f"**{_fmt_ms(anom['over_media_duration']['excess_ms'])}**."
    )
    add(
        f"- SCRUB_BEGIN: **{common.fmt_int(anom['scrub_begin']['events'])}** "
        f"({_fmt_ms(anom['scrub_begin']['ms'])}); crossfade-marked: "
        f"**{common.fmt_int(anom['crossfade_marked']['events'])}** "
        f"({_fmt_ms(anom['crossfade_marked']['ms'])}); non-crossfade: "
        f"**{common.fmt_int(anom['non_crossfade']['events'])}** "
        f"({_fmt_ms(anom['non_crossfade']['ms'])})."
    )
    iv = anom["intervals"]
    add(
        f"- Interval geometry: recorded **{_fmt_ms(iv['recorded_ms'])}**, union "
        f"**{_fmt_ms(iv['union_ms'])}**, overlap **{_fmt_ms(iv['overlap_ms'])}**; "
        f"cross-device overlap **{_fmt_ms(anom['cross_device_overlap_ms'])}**."
    )
    add(
        f"- Coverage gaps: **{common.fmt_int(iv['gap_count'])}** gaps totaling "
        f"**{_fmt_ms(iv['gap_total_ms'])}**, largest **{_fmt_ms(iv['gap_max_ms'])}**; "
        f"over 24 h **{common.fmt_int(iv['gaps_over_24h'])}**, over 7 d "
        f"**{common.fmt_int(iv['gaps_over_7d'])}**, over 30 d **{common.fmt_int(iv['gaps_over_30d'])}**."
    )
    add("")
    add("## 6. Assumptions and limitations")
    add("")
    for item in report["assumptions"]:
        add(f"- {item}")
    add("- Gaps and overlaps describe recorded timestamp geometry, not silence, intent, or confirmed listening.")
    add("- Offset handling uses fixed recorded offsets; DST and timezone travel are not modeled beyond the recorded value.")
    add("")
    return "\n".join(lines)


write_atomic = private_io.write_text_atomic


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)
    try:
        events, report = load_events_with_report(args.input)
    except (EventsError, OSError, csv.Error) as exc:
        print(f"events: error: {exc}", file=sys.stderr)
        return 2
    out = Path(args.output)
    write_atomic(out, render_markdown(report))
    cov = report["coverage"]
    rec = report["reconciliation"]
    print(
        "events: "
        f"segments={cov['segments']} "
        f"recorded_ms={cov['recorded_ms']} "
        f"expected_segments={EXPECTED_SEGMENTS} "
        f"expected_ms={EXPECTED_RECORDED_MS} "
        f"enriched_artist_null_ms={rec['enriched_artist_null_ms']['actual']} "
        f"expected_artist_null_ms={EXPECTED_ENRICHED_ARTIST_NULL_MS} "
        f"missing_genre_events={report['attribution']['enriched_unknown_genre']['events']} "
        f"over_24h_events={report['anomalies']['over_24h']['events']} "
        f"excluded_time_rows={report['input']['excluded_time_rows']} "
        f"reconciled={rec['segments']['matches'] and rec['recorded_ms']['matches'] and rec['enriched_artist_null_ms']['matches']} "
        f"output={out}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
