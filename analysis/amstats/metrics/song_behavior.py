#!/usr/bin/env python3
"""Build private per-song playback behavior (schemaVersion 2) from a v2 DuckDB snapshot.

Reads resolved v2 snapshot relations (``v_counts``, ``v_activity``,
``source_rows``, ``sources``, ``metadata``) offline. Writes a private
``analysis/local/song_behavior.json`` (schemaVersion 2) with aggregate-only stdout.

Key v2 contracts (#12):
* **Song identity key:** Every song record and outlier uses the canonical v2
  song key shared with ``v_songs_catalog`` and Swift:
  - ``"recording:<recording_id>"`` for confirmed recording groups (rolling up
    all member ``raw_track_id`` values across releases).
  - ``"track:<standalone_track_id>"`` for ungrouped tracks.
  Each song entry also carries typed nullable ``recording_id`` and
  ``standalone_track_id`` fields. Unresolved Daily Tracks rows (neither
  ``recording_id`` nor ``track_id``) are excluded from per-song records and
  counted in aggregate stats.
* **Clock:** Daily Tracks ``reported_hours`` (0–23) are documented and treated
  as **UTC end** hours (matching Phase 1), never local hours. Play Activity
  segments never join Daily Tracks by ``Event Start Timestamp`` UTC date.
* **Partial counters:** Every included ``daily_track_counts`` row with at least
  one non-null counter (``plays``, ``skips``, or ``reported_ms``) is preserved.
  Missing counters stay ``None`` (never coerced to ``0``). ``through`` equals
  ``max(source_day)`` across those eligible rows (matching
  ``v_coverage_bounds.daily_through_day``).
* **Non-circular activity link:** Play Activity ``PLAY_END`` segments link to
  songs strictly via v2 resolved ``v_activity`` (``recording_id`` /
  ``track_id``), never via Daily Tracks ``(utc_day, title_key) -> artist_key``.
"""

from __future__ import annotations

import argparse
import datetime as dt
import os
import sys
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path
from typing import Any

import duckdb

from amstats.storage import private_io

DEFAULT_OUTPUT = "analysis/local/song_behavior.json"
SCHEMA_VERSION = 2
MAX_MONTHS_PER_SONG = 240

THRESHOLDS = {
    "minOutlierAttempts": 10,
    "minOutlierSkips": 3,
    "minReplayPlays": 10,
    "minReplayRepeatPlays": 2,
    "minCompletionSegments": 10,
    "minSkipBackSegments": 5,
    "minSkipBackCount": 2,
    "minRecentAttemptsPerWindow": 5,
    "recentWindowDays": 30,
    "minSkipRateShift": 0.25,
    "maxMonthsPerSong": MAX_MONTHS_PER_SONG,
    "maxOutliersPerCategory": 8,
    "confidenceLowAttempts": 10,
    "confidenceMediumAttempts": 30,
}

DEFINITIONS = {
    "id": "Canonical v2 song key: 'recording:<recording_id>' for confirmed recordings, or 'track:<standalone_track_id>' for ungrouped tracks.",
    "attempts": "paired_plays + paired_skips over Daily Tracks rows where both plays and skips are observed; null when no paired row exists.",
    "skipRate": "paired_skips / (paired_plays + paired_skips) over rows where both plays and skips are observed; null when attempts is 0 or unobserved.",
    "repeatPlays": "sum over song-days of max(plays - 1, 0) where plays is observed; null when plays is never observed.",
    "repeatRate": "repeatPlays / plays; null when plays is 0 or unobserved.",
    "naturalEndDayRate": "song-days with dominant End Reason Type NATURAL_END_OF_TRACK / song-days with any recorded End Reason Type; row-level evidence, not per-play completion.",
    "completionRate": "Play Activity NATURAL_END_OF_TRACK PLAY_END segments / all matched PLAY_END segments linked via v2 v_activity; segments are not distinct plays.",
    "averageListenShare": "sum Play Duration / sum Media Duration over matched Play Activity segments with positive integer media duration.",
    "hours": "Daily Tracks row count per reported UTC end hour (0-23); missing/invalid hours are omitted.",
    "months": "Sparse active YYYY-MM cells on Daily Tracks source_day; absent months mean no source row, not zero activity. Null counters stay null rather than becoming zero.",
    "missingData": "Unresolved Daily Tracks rows without recording_id or track_id are excluded from per-song entries. Play Activity segment fields are null when unavailable or unmatched via v2 identity.",
}


class SongBehaviorError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


def song_key(recording_id: int | None, standalone_track_id: int | None) -> str | None:
    if recording_id is not None:
        return f"recording:{recording_id}"
    if standalone_track_id is not None:
        return f"track:{standalone_track_id}"
    return None


def _confidence(attempts: int | None, active_days: int) -> str:
    if not attempts:
        return "none"
    if attempts >= THRESHOLDS["confidenceMediumAttempts"] and active_days >= 5:
        return "high"
    if attempts >= THRESHOLDS["confidenceLowAttempts"]:
        return "medium"
    return "low"


def _rate(numerator: int | None, denominator: int | None) -> float | None:
    if numerator is None or denominator is None or denominator <= 0:
        return None
    return round(numerator / denominator, 6)


def _add_nullable(current: int | None, value: int | None) -> int | None:
    if value is None:
        return current
    return value if current is None else current + value


def build_behavior_from_db(db: duckdb.DuckDBPyConnection) -> tuple[dict[str, Any], dict[str, int]]:
    """Build the private v2 song_behavior payload directly from a resolved v2 DuckDB."""
    meta = dict(db.execute("SELECT key, value FROM metadata").fetchall())
    if meta.get("schema_version") != "2":
        raise SongBehaviorError("Expected v2 DuckDB snapshot (schema_version='2')")

    # Ensure v_counts and v_activity exist (views.sql may be preinstalled or installed by caller).
    existing_views = {
        row[0]
        for row in db.execute(
            "SELECT table_name FROM information_schema.tables WHERE table_schema='main'"
        ).fetchall()
    }
    if "v_counts" not in existing_views or "v_activity" not in existing_views:
        raise SongBehaviorError("Missing required v2 views (v_counts, v_activity)")

    through_row = db.execute("""
        SELECT max(source_day)
        FROM daily_track_counts
        WHERE plays IS NOT NULL OR skips IS NOT NULL OR reported_ms IS NOT NULL
    """).fetchone()
    through_date: dt.date | None = through_row[0] if through_row else None
    if through_date is None:
        raise SongBehaviorError("No included AUDIO Daily Tracks rows were found")
    through = through_date.isoformat()

    daily_rows = db.execute("""
        SELECT source_day, recording_id,
               CASE WHEN recording_id IS NULL THEN track_id END AS standalone_track_id,
               plays, skips, reported_ms, end_reason, reported_hours
        FROM v_counts
        WHERE plays IS NOT NULL OR skips IS NOT NULL OR reported_ms IS NOT NULL
        ORDER BY source_day, count_id
    """).fetchall()

    stats: dict[str, int] = defaultdict(int)
    stats["includedRows"] = len(daily_rows)

    per_song: dict[str, dict[str, dict[str, Any]]] = {}
    song_ids: dict[str, tuple[int | None, int | None]] = {}
    hours_by_key: dict[str, Counter[int]] = defaultdict(Counter)
    excluded_unresolved = 0
    partial_rows = 0

    for source_day, rec_id, track_id, plays, skips, reported_ms, end_reason, reported_hours in daily_rows:
        if plays is None or skips is None or reported_ms is None:
            partial_rows += 1
        key = song_key(rec_id, track_id)
        if key is None:
            excluded_unresolved += 1
            continue
        song_ids[key] = (rec_id, None if rec_id is not None else track_id)
        day_iso = source_day.isoformat()
        days = per_song.setdefault(key, {})
        cell = days.get(day_iso)
        if cell is None:
            cell = {
                "plays": None,
                "skips": None,
                "milliseconds": None,
                "paired_plays": 0,
                "paired_skips": 0,
                "has_paired": False,
                "natural_day": False,
                "reason_day": False,
            }
            days[day_iso] = cell
        cell["plays"] = _add_nullable(cell["plays"], plays)
        cell["skips"] = _add_nullable(cell["skips"], skips)
        cell["milliseconds"] = _add_nullable(cell["milliseconds"], reported_ms)
        if plays is not None and skips is not None:
            cell["paired_plays"] += plays
            cell["paired_skips"] += skips
            cell["has_paired"] = True
        if end_reason:
            cell["reason_day"] = True
            if end_reason.upper() == "NATURAL_END_OF_TRACK":
                cell["natural_day"] = True
        if reported_hours:
            for hour in sorted({int(h) for h in reported_hours if 0 <= int(h) <= 23}):
                hours_by_key[key][hour] += 1

    stats["excludedUnresolvedRows"] = excluded_unresolved
    stats["partialRows"] = partial_rows

    # Activity segments linked strictly via v2 resolved v_activity (non-circular).
    act_source = db.execute("""
        SELECT coalesce(bool_or(availability IN ('available', 'partial')), false)
        FROM sources WHERE source_kind='activity'
    """).fetchone()
    act_rows = db.execute("""
        SELECT a.recording_id,
               CASE WHEN a.recording_id IS NULL THEN a.track_id END AS standalone_track_id,
               a.end_reason, a.duration_ms, o.duration_ms AS media_ms, a.repeat_play
        FROM v_activity a
        LEFT JOIN observations o ON o.row_id=a.event_id
    """).fetchall()
    activity_available = bool((act_source and act_source[0]) or act_rows)
    activity_coverage: dict[str, Any] = {
        "available": activity_available,
        "rowsScanned": len(act_rows),
        "playEndAudioRows": len(act_rows),
        "matchedRows": 0,
        "unmatchedRows": 0,
    }
    if not activity_available:
        activity_coverage["unavailableReason"] = "missing_file"

    activity_by_key: dict[str, dict[str, Any]] = {}
    for rec_id, track_id, end_reason, play_ms, media_ms, repeat_play in act_rows:
        key = song_key(rec_id, track_id)
        if key is None or key not in per_song:
            activity_coverage["unmatchedRows"] += 1
            continue
        activity_coverage["matchedRows"] += 1
        bucket = activity_by_key.get(key)
        if bucket is None:
            bucket = {
                "segments": 0,
                "naturalEndSegments": 0,
                "skippedForwardSegments": 0,
                "skippedBackwardSegments": 0,
                "repeatPlaySegments": 0,
                "playedMs": 0,
                "mediaMs": 0,
                "mediaDurationKnownSegments": 0,
            }
            activity_by_key[key] = bucket
        bucket["segments"] += 1
        reason = (end_reason or "").upper()
        if reason == "NATURAL_END_OF_TRACK":
            bucket["naturalEndSegments"] += 1
        elif reason == "TRACK_SKIPPED_FORWARDS":
            bucket["skippedForwardSegments"] += 1
        elif reason == "TRACK_SKIPPED_BACKWARDS":
            bucket["skippedBackwardSegments"] += 1
        if repeat_play and repeat_play.upper() in ("REPEAT_ONE", "TRUE", "1", "YES"):
            bucket["repeatPlaySegments"] += 1
        if play_ms is not None and media_ms is not None and media_ms > 0:
            bucket["playedMs"] += play_ms
            bucket["mediaMs"] += media_ms
            bucket["mediaDurationKnownSegments"] += 1

    recent_cutoff = (through_date - dt.timedelta(days=THRESHOLDS["recentWindowDays"] - 1)).isoformat()

    songs_payload: list[dict[str, Any]] = []
    for key in sorted(per_song):
        rec_id, standalone_track_id = song_ids[key]
        days = per_song[key]
        total_plays: int | None = None
        total_skips: int | None = None
        total_ms: int | None = None
        paired_plays = 0
        paired_skips = 0
        repeat_plays: int | None = None
        repeat_days = 0
        natural_days = 0
        reason_days = 0
        active_days = 0
        first_day: str | None = None
        last_day: str | None = None
        months: dict[str, dict[str, Any]] = {}
        for day in sorted(days):
            cell = days[day]
            plays = cell["plays"]
            skips = cell["skips"]
            milliseconds = cell["milliseconds"]
            if (plays or 0) > 0 or (skips or 0) > 0 or (milliseconds or 0) > 0:
                active_days += 1
            total_plays = _add_nullable(total_plays, plays)
            total_skips = _add_nullable(total_skips, skips)
            total_ms = _add_nullable(total_ms, milliseconds)
            paired_plays += cell["paired_plays"]
            paired_skips += cell["paired_skips"]
            extra = max(plays - 1, 0) if plays is not None else None
            if extra is not None:
                repeat_plays = _add_nullable(repeat_plays, extra)
            if plays is not None and plays >= 2:
                repeat_days += 1
            day_natural = int(cell["natural_day"])
            day_reason = int(cell["reason_day"])
            natural_days += day_natural
            reason_days += day_reason
            first_day = first_day or day
            last_day = day
            month = day[:7]
            bucket = months.get(month)
            if bucket is None:
                bucket = {
                    "plays": None,
                    "skips": None,
                    "milliseconds": None,
                    "repeatPlays": None,
                    "naturalEndDays": 0,
                }
                months[month] = bucket
            bucket["plays"] = _add_nullable(bucket["plays"], plays)
            bucket["skips"] = _add_nullable(bucket["skips"], skips)
            bucket["milliseconds"] = _add_nullable(bucket["milliseconds"], milliseconds)
            bucket["repeatPlays"] = _add_nullable(bucket["repeatPlays"], extra)
            bucket["naturalEndDays"] += day_natural

        paired_attempts = paired_plays + paired_skips
        attempts = paired_attempts if any(c["has_paired"] for c in days.values()) else None
        month_keys = sorted(months)
        truncated = len(month_keys) > MAX_MONTHS_PER_SONG
        if truncated:
            month_keys = month_keys[-MAX_MONTHS_PER_SONG:]
        months_list = [{"month": month, **months[month]} for month in month_keys]

        segment = activity_by_key.get(key)
        activity_summary: dict[str, Any] | None = None
        if segment is not None and segment["segments"] > 0:
            segments = segment["segments"]
            media_segments = segment["mediaDurationKnownSegments"]
            activity_summary = {
                "segments": segments,
                "naturalEndSegments": segment["naturalEndSegments"],
                "completionRate": _rate(segment["naturalEndSegments"], segments),
                "skippedForwardSegments": segment["skippedForwardSegments"],
                "skippedBackwardSegments": segment["skippedBackwardSegments"],
                "repeatPlaySegments": segment["repeatPlaySegments"],
                "averageListenShare": (
                    round(segment["playedMs"] / segment["mediaMs"], 6)
                    if media_segments > 0 and segment["mediaMs"] > 0
                    else None
                ),
            }

        hours_counter = hours_by_key.get(key)
        entry: dict[str, Any] = {
            "id": key,
            "recording_id": rec_id,
            "standalone_track_id": standalone_track_id,
            "summary": {
                "totalPlays": total_plays,
                "totalSkips": total_skips,
                "attempts": attempts,
                "skipRate": _rate(paired_skips, paired_attempts) if paired_attempts > 0 else None,
                "repeatPlays": repeat_plays,
                "repeatDays": repeat_days,
                "repeatRate": _rate(repeat_plays, total_plays),
                "naturalEndDays": natural_days,
                "completionEvidenceDays": reason_days,
                "naturalEndDayRate": _rate(natural_days, reason_days),
                "milliseconds": total_ms,
                "avgPlayDurationMs": (
                    round(total_ms / total_plays, 2)
                    if total_ms is not None and total_plays is not None and total_plays > 0
                    else None
                ),
                "activeDays": active_days,
                "firstDay": first_day,
                "lastDay": last_day,
                "confidence": _confidence(attempts, active_days),
                "playActivity": activity_summary,
            },
            "months": months_list,
        }
        if truncated:
            entry["monthsTruncated"] = True
        if hours_counter:
            entry["hours"] = {str(hour): hours_counter[hour] for hour in sorted(hours_counter)}
        songs_payload.append(entry)

    def _top(entries: list[dict[str, Any]], metric: str) -> list[dict[str, Any]]:
        limit = THRESHOLDS["maxOutliersPerCategory"]
        entries.sort(key=lambda item: (-item[metric], -item.get("attempts", 0), item["id"]))
        return entries[:limit]

    songs_by_id = {entry["id"]: entry for entry in songs_payload}
    most_skipped: list[dict[str, Any]] = []
    most_replayed: list[dict[str, Any]] = []
    held_to_end: list[dict[str, Any]] = []
    skip_backs: list[dict[str, Any]] = []
    recent_shifts: list[dict[str, Any]] = []
    for key, days in per_song.items():
        summary = songs_by_id[key]["summary"]
        attempts = summary["attempts"]
        skips = summary["totalSkips"]
        plays = summary["totalPlays"]
        repeats = summary["repeatPlays"]
        paired_plays = sum(cell["paired_plays"] for cell in days.values())
        paired_skips = sum(cell["paired_skips"] for cell in days.values())
        if (attempts is not None
                and attempts >= THRESHOLDS["minOutlierAttempts"]
                and paired_skips >= THRESHOLDS["minOutlierSkips"]
                and summary["skipRate"] is not None):
            most_skipped.append({
                "id": key,
                "value": summary["skipRate"],
                "skipRate": summary["skipRate"],
                "skips": paired_skips,
                "plays": paired_plays,
                "attempts": attempts,
            })
        if (plays is not None and repeats is not None
                and plays >= THRESHOLDS["minReplayPlays"]
                and repeats >= THRESHOLDS["minReplayRepeatPlays"]):
            most_replayed.append({
                "id": key,
                "value": repeats,
                "repeatPlays": repeats,
                "repeatRate": summary["repeatRate"],
                "plays": plays,
                "attempts": attempts or 0,
            })
        segment = summary["playActivity"]
        if segment is not None:
            if segment["segments"] >= THRESHOLDS["minCompletionSegments"] and segment["completionRate"] is not None:
                held_to_end.append({
                    "id": key,
                    "value": segment["completionRate"],
                    "completionRate": segment["completionRate"],
                    "naturalEndSegments": segment["naturalEndSegments"],
                    "segments": segment["segments"],
                    "attempts": attempts or 0,
                })
            if segment["segments"] >= THRESHOLDS["minSkipBackSegments"] and segment["skippedBackwardSegments"] >= THRESHOLDS["minSkipBackCount"]:
                skip_backs.append({
                    "id": key,
                    "value": segment["skippedBackwardSegments"],
                    "skippedBackwardSegments": segment["skippedBackwardSegments"],
                    "segments": segment["segments"],
                    "attempts": attempts or 0,
                })
        recent_plays = 0
        recent_skips = 0
        prior_plays = 0
        prior_skips = 0
        for day, cell in days.items():
            if day >= recent_cutoff:
                recent_plays += cell["paired_plays"]
                recent_skips += cell["paired_skips"]
            else:
                prior_plays += cell["paired_plays"]
                prior_skips += cell["paired_skips"]
        recent_attempts = recent_plays + recent_skips
        prior_attempts = prior_plays + prior_skips
        min_window = THRESHOLDS["minRecentAttemptsPerWindow"]
        if recent_attempts >= min_window and prior_attempts >= min_window:
            recent_rate = recent_skips / recent_attempts
            prior_rate = prior_skips / prior_attempts
            shift = recent_rate - prior_rate
            if abs(shift) >= THRESHOLDS["minSkipRateShift"]:
                recent_shifts.append({
                    "id": key,
                    "value": round(abs(shift), 6),
                    "direction": "higher" if shift > 0 else "lower",
                    "recentSkipRate": round(recent_rate, 6),
                    "priorSkipRate": round(prior_rate, 6),
                    "recentAttempts": recent_attempts,
                    "priorAttempts": prior_attempts,
                    "recentWindowDays": THRESHOLDS["recentWindowDays"],
                    "attempts": attempts or 0,
                })

    outliers = {
        "mostSkipped": _top(most_skipped, "value"),
        "mostReplayed": _top(most_replayed, "value"),
        "heldToEnd": _top(held_to_end, "value"),
        "skipBacks": _top(skip_backs, "value"),
        "recentShifts": _top(recent_shifts, "value"),
    }
    payload = {
        "schemaVersion": SCHEMA_VERSION,
        "through": through,
        "dailyTracksThrough": through,
        "hoursBasis": "utc_end",
        "playActivity": activity_coverage,
        "thresholds": THRESHOLDS,
        "definitions": DEFINITIONS,
        "outliers": outliers,
        "songs": songs_payload,
    }
    stats["throughOrdinal"] = through_date.toordinal()
    stats["songs"] = len(songs_payload)
    stats["songsWithPlays"] = sum(1 for song in songs_payload if (song["summary"]["totalPlays"] or 0) > 0)
    stats["songsWithSkips"] = sum(1 for song in songs_payload if (song["summary"]["totalSkips"] or 0) > 0)
    stats["songsWithRepeats"] = sum(1 for song in songs_payload if (song["summary"]["repeatPlays"] or 0) > 0)
    stats["songsWithPlayActivity"] = sum(
        1 for song in songs_payload if song["summary"]["playActivity"] is not None
    )
    stats["monthCells"] = sum(len(song["months"]) for song in songs_payload)
    stats["outliersMostSkipped"] = len(outliers["mostSkipped"])
    stats["outliersMostReplayed"] = len(outliers["mostReplayed"])
    stats["outliersHeldToEnd"] = len(outliers["heldToEnd"])
    stats["outliersSkipBacks"] = len(outliers["skipBacks"])
    stats["outliersRecentShifts"] = len(outliers["recentShifts"])
    stats["playActivityAvailable"] = 1 if activity_coverage.get("available") else 0
    stats["playActivityMatchedRows"] = activity_coverage.get("matchedRows", 0)
    return payload, dict(stats)


def build_behavior_from_database_path(database_path: str | os.PathLike[str]) -> tuple[dict[str, Any], dict[str, int]]:
    path = Path(database_path)
    if not path.is_file():
        raise SongBehaviorError("v2 DuckDB snapshot file not found")
    with closing(duckdb.connect(str(path), read_only=True)) as db:
        return build_behavior_from_db(db)


def export_behavior(
    database_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
) -> tuple[Path, dict[str, int]]:
    payload, stats = build_behavior_from_database_path(database_path)
    destination = private_io.write_json_atomic(output_path, payload)
    return destination, stats


write_json_atomic = private_io.write_json_atomic


def format_summary(stats: dict[str, int]) -> str:
    through = dt.date.fromordinal(stats["throughOrdinal"]).isoformat()
    return (
        "song_behavior: "
        f"included_rows={stats['includedRows']} "
        f"partial_rows={stats['partialRows']} "
        f"excluded_unresolved={stats['excludedUnresolvedRows']} "
        f"songs={stats['songs']} "
        f"songs_with_plays={stats['songsWithPlays']} "
        f"songs_with_skips={stats['songsWithSkips']} "
        f"songs_with_repeats={stats['songsWithRepeats']} "
        f"songs_with_play_activity={stats['songsWithPlayActivity']} "
        f"month_cells={stats['monthCells']} "
        f"outliers_most_skipped={stats['outliersMostSkipped']} "
        f"outliers_most_replayed={stats['outliersMostReplayed']} "
        f"outliers_held_to_end={stats['outliersHeldToEnd']} "
        f"outliers_skip_backs={stats['outliersSkipBacks']} "
        f"outliers_recent_shifts={stats['outliersRecentShifts']} "
        f"play_activity_available={stats['playActivityAvailable']} "
        f"play_activity_matched_rows={stats['playActivityMatchedRows']} "
        f"through={through}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Build private v2 per-song playback behavior from a v2 DuckDB snapshot."
    )
    parser.add_argument("--database", required=True, help="Path to resolved v2 listening.duckdb")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private JSON output path")
    args = parser.parse_args(argv)
    try:
        _, stats = export_behavior(args.database, args.output)
        sys.stdout.write(format_summary(stats) + "\n")
    except SongBehaviorError as exc:
        print(f"song_behavior error: {exc}", file=sys.stderr)
        return 1
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"song_behavior error: {detail}", file=sys.stderr)
        return 1
    except (OverflowError, ValueError, TypeError, KeyError, duckdb.Error):
        print("song_behavior error: database contains an invalid or unexpected value", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
