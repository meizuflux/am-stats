#!/usr/bin/env python3
"""Build private per-song playback behavior for the Song Explorer.

Reads ``Apple Music - Play History Daily Tracks.csv`` (streamed, standard
library only, offline) and, when present, ``Apple Music Play Activity.csv``.
Writes a private ``analysis/local/song_behavior.json`` (schemaVersion 1) beside
``songs.json`` and ``dashboard.json``. Only aggregate counts are printed.

Definitions (also embedded in the JSON ``definitions`` object):

* Daily Tracks ``plays``/``skips`` are Apple's daily counters, not segment
  counts. ``attempts = plays + skips``; ``skipRate = skips / attempts`` when
  attempts > 0 (otherwise null). Skips are separate from plays.
* ``repeatPlays`` is the sum over song-days of ``max(plays - 1, 0)``: extra
  same-day plays beyond the first. ``repeatDays`` counts days with plays >= 2.
  ``repeatRate = repeatPlays / plays``. It is a same-day repetition signal,
  not proof of consecutive-track loop behavior.
* Daily Tracks ``End Reason Type`` is a row-level (day/track) dominant reason,
  not a per-play count. ``naturalEndDays`` counts song-days whose recorded
  reason is ``NATURAL_END_OF_TRACK``; ``naturalEndDayRate`` uses days with a
  recorded reason as its denominator and is reported separately from the
  Play Activity segment completion rate.
* Play Activity rows are ``PLAY_END`` segments, not distinct plays. They are
  matched conservatively to a Daily Tracks identity only when an unambiguous
  Daily Tracks (UTC date, normalized title) artist and a unique
  (normalized title, normalized artist) Track Identifier agree. Match rules
  never guess or fuzzy-match. Segment signals: ``segments``,
  ``naturalEndSegments``, ``completionRate`` (natural end / all matched
  PLAY_END segments), ``skippedForwardSegments``, ``skippedBackwardSegments``,
  ``repeatPlaySegments`` (Repeat Play true), and ``averageListenShare``
  (sum Play Duration / sum Media Duration over matched segments with
  positive integer media duration).
* ``hours`` counts Daily Tracks rows per parsed local ``Hours`` value (0-23);
  multiple comma/semicolon-separated hours on one row count once each.
* ``months`` carries sparse active year-month cells; months with no source
  row are absent (no data is distinct from a recorded zero). At most the most
  recent ``maxMonthsPerSong`` (240) active months are retained per song.
* Outliers are deterministic, labeled, minimum-sample findings; every entry
  includes its sample sizes. Missing or invalid Play Activity leaves segment
  fields and segment-based outliers explicitly unavailable rather than zeroed.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import os
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.storage import private_io  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.metrics import statistics_export  # noqa: E402

CSV_NAME = library.DAILY_TRACKS_CSV
PLAY_ACTIVITY_NAME = library.PLAY_ACTIVITY_CSV
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/song_behavior.json"
SCHEMA_VERSION = 1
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
    "attempts": "plays + skips from Daily Tracks Play Count and Skip Count counters.",
    "skipRate": "skips / (plays + skips); null when attempts is 0.",
    "repeatPlays": "sum over song-days of max(plays - 1, 0); same-day repeat signal.",
    "repeatRate": "repeatPlays / plays; null when plays is 0.",
    "naturalEndDayRate": "song-days with dominant End Reason Type NATURAL_END_OF_TRACK / song-days with any recorded End Reason Type; row-level evidence, not per-play completion.",
    "completionRate": "Play Activity NATURAL_END_OF_TRACK PLAY_END segments / all matched PLAY_END segments; segments are not distinct plays.",
    "averageListenShare": "sum Play Duration / sum Media Duration over matched Play Activity segments with positive integer media duration.",
    "hours": "Daily Tracks row count per parsed Hours value (0-23); missing/invalid Hours are omitted.",
    "months": "Sparse active YYYY-MM cells from Daily Tracks; absent months mean no source row, not zero activity.",
    "missingData": "Songs absent from the behavior list have no included Daily Tracks rows; Play Activity segment fields are null when the file is unavailable or the song has no unambiguous match.",
}

class SongBehaviorError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


@dataclass(frozen=True)
class DailyBehaviorRow:
    day: str
    track_id: str
    description: str
    plays: int
    skips: int
    milliseconds: int
    end_reason: str
    hours: tuple[int, ...]


def _parse_hours(raw: Any) -> tuple[int, ...]:
    text = "" if raw is None else str(raw).strip()
    if not text:
        return ()
    values: set[int] = set()
    for part in text.replace(";", ",").split(","):
        token = part.strip()
        if token.isascii() and token.isdigit():
            hour = int(token)
            if 0 <= hour <= 23:
                values.add(hour)
    return tuple(sorted(values))


def _locate_play_activity(daily_csv: Path, input_path: str | os.PathLike[str]) -> Path | None:
    sibling = daily_csv.with_name(PLAY_ACTIVITY_NAME)
    if sibling.is_file():
        return sibling
    try:
        activity_dir = library.locate_activity_dir(input_path)
    except FileNotFoundError:
        return None
    candidate = activity_dir / PLAY_ACTIVITY_NAME
    return candidate if candidate.is_file() else None


def _read_daily_rows(input_path: str | os.PathLike[str]) -> tuple[list[DailyBehaviorRow], dict[str, int]]:
    try:
        csv_path = statistics_export.find_daily_tracks_csv(input_path)
    except statistics_export.StatisticsExportError as exc:
        raise SongBehaviorError(str(exc)) from exc
    stats: dict[str, int] = defaultdict(
        int,
        {
            "rowsScanned": 0,
            "audioRows": 0,
            "nonAudioRowsExcluded": 0,
            "radioRowsExcluded": 0,
            "invalidRowsExcluded": 0,
            "includedRows": 0,
        },
    )
    rows: list[DailyBehaviorRow] = []
    try:
        handle = csv_path.open("r", encoding="utf-8-sig", newline="")
    except OSError as exc:
        raise SongBehaviorError("Could not read Daily Tracks CSV") from exc
    try:
        with handle:
            reader = csv.DictReader(handle)
            fieldnames = reader.fieldnames or []
            required = set(statistics_export.REQUIRED_COLUMNS)
            missing = sorted(name for name in required if name not in fieldnames)
            if missing:
                raise SongBehaviorError(
                    "Daily Tracks CSV is missing required column(s): " + ", ".join(missing)
                )
            for raw in reader:
                stats["rowsScanned"] += 1
                if library.clean_display(raw.get("Media type")).upper() != "AUDIO":
                    stats["nonAudioRowsExcluded"] += 1
                    continue
                stats["audioRows"] += 1
                description = library.clean_display(raw.get("Track Description"))
                if description in statistics_export.EXPLICIT_APPLE_RADIO_STATIONS:
                    stats["radioRowsExcluded"] += 1
                    continue
                day = statistics_export.parse_day(raw.get("Date Played"))
                plays = statistics_export.parse_nonnegative_int(raw.get("Play Count"))
                skips = statistics_export.parse_nonnegative_int(raw.get("Skip Count"))
                milliseconds = statistics_export.parse_nonnegative_int(
                    raw.get("Play Duration Milliseconds")
                )
                if day is None or plays is None or skips is None or milliseconds is None:
                    stats["invalidRowsExcluded"] += 1
                    continue
                day_iso = day.isoformat()
                rows.append(
                    DailyBehaviorRow(
                        day=day_iso,
                        track_id=library.clean_display(raw.get("Track Identifier")),
                        description=description,
                        plays=plays,
                        skips=skips,
                        milliseconds=milliseconds,
                        end_reason=library.clean_display(raw.get("End Reason Type")),
                        hours=_parse_hours(raw.get("Hours")),
                    )
                )
    except (UnicodeError, csv.Error, OSError) as exc:
        raise SongBehaviorError("Daily Tracks CSV could not be read") from exc
    except (OverflowError, ValueError, TypeError, KeyError) as exc:
        raise SongBehaviorError("Daily Tracks CSV contains a malformed value") from exc
    if not rows:
        raise SongBehaviorError("No included AUDIO Daily Tracks rows were found")
    stats["includedRows"] = len(rows)
    return rows, dict(stats)


def _read_play_activity(
    path: Path | None,
    identity_by_title_artist: dict[tuple[str, str], str],
    artist_by_day_title: dict[tuple[str, str], str],
) -> tuple[dict[str, dict[str, Any]], dict[str, Any]]:
    """Stream Play Activity PLAY_END segments and match conservatively."""
    coverage: dict[str, Any] = {
        "available": False,
        "rowsScanned": 0,
        "playEndAudioRows": 0,
        "matchedRows": 0,
        "unmatchedRows": 0,
    }
    result: dict[str, dict[str, Any]] = {}
    if path is None or not path.is_file():
        coverage["unavailableReason"] = "missing_file"
        return result, coverage
    try:
        handle = path.open("r", encoding="utf-8-sig", newline="")
    except OSError:
        coverage["unavailableReason"] = "unreadable"
        return result, coverage
    try:
        with handle:
            reader = csv.DictReader(handle)
            fieldnames = set(reader.fieldnames or [])
            required = {"Event Type", "Media Type", "Song Name", "Event Start Timestamp"}
            if not required.issubset(fieldnames):
                coverage["unavailableReason"] = "missing_columns"
                return result, coverage
            coverage["available"] = True
            has_repeat = "Repeat Play" in fieldnames
            for raw in reader:
                coverage["rowsScanned"] += 1
                if library.clean_display(raw.get("Event Type")).upper() != "PLAY_END":
                    continue
                if library.clean_display(raw.get("Media Type")).upper() != "AUDIO":
                    continue
                coverage["playEndAudioRows"] += 1
                duration = statistics_export.parse_nonnegative_int(
                    raw.get("Play Duration Milliseconds")
                )
                if not duration:
                    continue
                timestamp = library.clean_display(raw.get("Event Start Timestamp"))
                if not timestamp:
                    continue
                normalized = timestamp[:-1] + "+00:00" if timestamp.endswith(("Z", "z")) else timestamp
                try:
                    parsed = dt.datetime.fromisoformat(normalized)
                except ValueError:
                    continue
                if parsed.tzinfo is None:
                    continue
                utc_day = parsed.astimezone(dt.timezone.utc).date().isoformat()
                title_key = library.normalize_text(raw.get("Song Name"))
                if not title_key:
                    continue
                artist_key = artist_by_day_title.get((utc_day, title_key))
                if not artist_key:
                    coverage["unmatchedRows"] += 1
                    continue
                track_id = identity_by_title_artist.get((title_key, artist_key))
                if not track_id:
                    coverage["unmatchedRows"] += 1
                    continue
                coverage["matchedRows"] += 1
                bucket = result.get(track_id)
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
                    result[track_id] = bucket
                bucket["segments"] += 1
                reason = library.clean_display(raw.get("End Reason Type")).upper()
                if reason == "NATURAL_END_OF_TRACK":
                    bucket["naturalEndSegments"] += 1
                elif reason == "TRACK_SKIPPED_FORWARDS":
                    bucket["skippedForwardSegments"] += 1
                elif reason == "TRACK_SKIPPED_BACKWARDS":
                    bucket["skippedBackwardSegments"] += 1
                if has_repeat and library.clean_display(raw.get("Repeat Play")).casefold() in (
                    "true",
                    "1",
                    "yes",
                ):
                    bucket["repeatPlaySegments"] += 1
                media_ms = statistics_export.parse_nonnegative_int(
                    raw.get("Media Duration In Milliseconds")
                )
                if media_ms:
                    bucket["playedMs"] += duration
                    bucket["mediaMs"] += media_ms
                    bucket["mediaDurationKnownSegments"] += 1
    except (UnicodeError, csv.Error, OSError):
        coverage["available"] = False
        coverage["unavailableReason"] = "unreadable"
        return {}, coverage
    return result, coverage


def _confidence(attempts: int, active_days: int) -> str:
    if attempts == 0:
        return "none"
    if attempts >= THRESHOLDS["confidenceMediumAttempts"] and active_days >= 5:
        return "high"
    if attempts >= THRESHOLDS["confidenceLowAttempts"]:
        return "medium"
    return "low"


def _rate(numerator: int, denominator: int) -> float | None:
    if denominator <= 0:
        return None
    return round(numerator / denominator, 6)


def build_behavior(
    input_path: str | os.PathLike[str],
    *,
    play_activity_path: str | os.PathLike[str] | None = None,
) -> tuple[dict[str, Any], dict[str, int]]:
    """Build the private song_behavior payload and aggregate-only stats."""
    daily_rows, stats = _read_daily_rows(input_path)
    csv_path = statistics_export.find_daily_tracks_csv(input_path)

    descriptions_by_id: dict[str, set[str]] = defaultdict(set)
    for row in daily_rows:
        if row.track_id:
            descriptions_by_id[row.track_id].add(row.description)
    colliding_ids = {
        track_id
        for track_id, descriptions in descriptions_by_id.items()
        if len(descriptions) > 1
    }

    # Daily per-song aggregates; exclude rows with missing ID/description or colliding IDs.
    per_song: dict[str, dict[str, dict[str, Any]]] = {}
    hours_by_id: dict[str, Counter[int]] = defaultdict(Counter)
    artist_by_id: dict[str, str] = {}
    title_key_by_id: dict[str, str] = {}
    excluded_missing = 0
    excluded_colliding = 0
    for row in daily_rows:
        if not row.track_id or not row.description:
            excluded_missing += 1
            continue
        if row.track_id in colliding_ids:
            excluded_colliding += 1
            continue
        parsed = statistics_export.split_description(row.description)
        if parsed is not None:
            artist, title = parsed
            artist_key = library.normalize_text(artist)
            title_key = library.normalize_text(title)
            if artist_key and title_key:
                artist_by_id[row.track_id] = artist_key
                title_key_by_id[row.track_id] = title_key
        days = per_song.setdefault(row.track_id, {})
        cell = days.get(row.day)
        if cell is None:
            cell = {
                "plays": 0,
                "skips": 0,
                "milliseconds": 0,
                "natural_day": False,
                "reason_day": False,
            }
            days[row.day] = cell
        cell["plays"] += row.plays
        cell["skips"] += row.skips
        cell["milliseconds"] += row.milliseconds
        if row.end_reason:
            cell["reason_day"] = True
            if row.end_reason.upper() == "NATURAL_END_OF_TRACK":
                cell["natural_day"] = True
        if row.hours:
            for hour in row.hours:
                hours_by_id[row.track_id][hour] += 1
    stats["excludedMissingIdRows"] = excluded_missing
    stats["excludedCollidingRows"] = excluded_colliding
    stats["collidingTrackIds"] = len(colliding_ids)

    # Conservative identity map for Play Activity matching: only unique ids per pair.
    ids_by_pair: dict[tuple[str, str], set[str]] = defaultdict(set)
    for track_id in per_song:
        if track_id in title_key_by_id and track_id in artist_by_id:
            ids_by_pair[(title_key_by_id[track_id], artist_by_id[track_id])].add(track_id)
    identity_by_title_artist: dict[tuple[str, str], str] = {
        key: next(iter(ids)) for key, ids in ids_by_pair.items() if len(ids) == 1
    }
    artists_by_day_title: dict[tuple[str, str], set[str]] = defaultdict(set)
    for row in daily_rows:
        if not row.track_id or row.track_id in colliding_ids:
            continue
        parsed = statistics_export.split_description(row.description)
        if parsed is None:
            continue
        artist_key = library.normalize_text(parsed[0])
        title_key = library.normalize_text(parsed[1])
        if artist_key and title_key:
            artists_by_day_title[(row.day, title_key)].add(artist_key)
    artist_by_day_title = {
        key: next(iter(artists)) for key, artists in artists_by_day_title.items() if len(artists) == 1
    }

    if play_activity_path is None:
        play_path = _locate_play_activity(csv_path, input_path)
    else:
        play_path = Path(play_activity_path)
    activity, activity_coverage = _read_play_activity(
        play_path, identity_by_title_artist, artist_by_day_title
    )

    through = max(row.day for row in daily_rows)
    through_day = dt.date.fromisoformat(through)
    recent_cutoff = (through_day - dt.timedelta(days=THRESHOLDS["recentWindowDays"] - 1)).isoformat()

    songs_payload: list[dict[str, Any]] = []
    for track_id in sorted(per_song):
        days = per_song[track_id]
        total_plays = 0
        total_skips = 0
        total_ms = 0
        repeat_plays = 0
        repeat_days = 0
        natural_days = 0
        reason_days = 0
        active_days = 0
        first_day: str | None = None
        last_day: str | None = None
        months: dict[str, dict[str, int]] = {}
        for day in sorted(days):
            cell = days[day]
            plays = cell["plays"]
            skips = cell["skips"]
            milliseconds = cell["milliseconds"]
            if plays > 0 or skips > 0 or milliseconds > 0:
                active_days += 1
            total_plays += plays
            total_skips += skips
            total_ms += milliseconds
            extra = max(plays - 1, 0)
            repeat_plays += extra
            if plays >= 2:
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
                    "plays": 0,
                    "skips": 0,
                    "milliseconds": 0,
                    "repeatPlays": 0,
                    "naturalEndDays": 0,
                }
                months[month] = bucket
            bucket["plays"] += plays
            bucket["skips"] += skips
            bucket["milliseconds"] += milliseconds
            bucket["repeatPlays"] += extra
            bucket["naturalEndDays"] += day_natural
        attempts = total_plays + total_skips
        month_keys = sorted(months)
        truncated = len(month_keys) > MAX_MONTHS_PER_SONG
        if truncated:
            month_keys = month_keys[-MAX_MONTHS_PER_SONG:]
        months_list = [{"month": month, **months[month]} for month in month_keys]
        segment = activity.get(track_id)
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
        hours_counter = hours_by_id.get(track_id)
        entry: dict[str, Any] = {
            "id": track_id,
            "summary": {
                "totalPlays": total_plays,
                "totalSkips": total_skips,
                "attempts": attempts,
                "skipRate": _rate(total_skips, attempts),
                "repeatPlays": repeat_plays,
                "repeatDays": repeat_days,
                "repeatRate": _rate(repeat_plays, total_plays),
                "naturalEndDays": natural_days,
                "completionEvidenceDays": reason_days,
                "naturalEndDayRate": _rate(natural_days, reason_days),
                "milliseconds": total_ms,
                "avgPlayDurationMs": (
                    round(total_ms / total_plays, 2) if total_plays > 0 else None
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

    def _top(entries: list[dict[str, Any]], key: str) -> list[dict[str, Any]]:
        limit = THRESHOLDS["maxOutliersPerCategory"]
        entries.sort(key=lambda item: (-item[key], -item.get("attempts", 0), item["id"]))
        return entries[:limit]

    songs_by_id = {entry["id"]: entry for entry in songs_payload}
    most_skipped: list[dict[str, Any]] = []
    most_replayed: list[dict[str, Any]] = []
    held_to_end: list[dict[str, Any]] = []
    skip_backs: list[dict[str, Any]] = []
    recent_shifts: list[dict[str, Any]] = []
    for track_id, days in per_song.items():
        summary = songs_by_id[track_id]["summary"]
        if summary["attempts"] >= THRESHOLDS["minOutlierAttempts"] and summary["totalSkips"] >= THRESHOLDS["minOutlierSkips"] and summary["skipRate"] is not None:
            most_skipped.append(
                {
                    "id": track_id,
                    "value": summary["skipRate"],
                    "skipRate": summary["skipRate"],
                    "skips": summary["totalSkips"],
                    "plays": summary["totalPlays"],
                    "attempts": summary["attempts"],
                }
            )
        if summary["totalPlays"] >= THRESHOLDS["minReplayPlays"] and summary["repeatPlays"] >= THRESHOLDS["minReplayRepeatPlays"]:
            most_replayed.append(
                {
                    "id": track_id,
                    "value": summary["repeatPlays"],
                    "repeatPlays": summary["repeatPlays"],
                    "repeatRate": summary["repeatRate"],
                    "plays": summary["totalPlays"],
                    "attempts": summary["attempts"],
                }
            )
        segment = summary["playActivity"]
        if segment is not None:
            if segment["segments"] >= THRESHOLDS["minCompletionSegments"] and segment["completionRate"] is not None:
                held_to_end.append(
                    {
                        "id": track_id,
                        "value": segment["completionRate"],
                        "completionRate": segment["completionRate"],
                        "naturalEndSegments": segment["naturalEndSegments"],
                        "segments": segment["segments"],
                        "attempts": summary["attempts"],
                    }
                )
            if segment["segments"] >= THRESHOLDS["minSkipBackSegments"] and segment["skippedBackwardSegments"] >= THRESHOLDS["minSkipBackCount"]:
                skip_backs.append(
                    {
                        "id": track_id,
                        "value": segment["skippedBackwardSegments"],
                        "skippedBackwardSegments": segment["skippedBackwardSegments"],
                        "segments": segment["segments"],
                        "attempts": summary["attempts"],
                    }
                )
        recent_plays = 0
        recent_skips = 0
        prior_plays = 0
        prior_skips = 0
        for day in days:
            plays = days[day]["plays"]
            skips = days[day]["skips"]
            if day >= recent_cutoff:
                recent_plays += plays
                recent_skips += skips
            else:
                prior_plays += plays
                prior_skips += skips
        recent_attempts = recent_plays + recent_skips
        prior_attempts = prior_plays + prior_skips
        min_window = THRESHOLDS["minRecentAttemptsPerWindow"]
        if recent_attempts >= min_window and prior_attempts >= min_window:
            recent_rate = recent_skips / recent_attempts
            prior_rate = prior_skips / prior_attempts
            shift = recent_rate - prior_rate
            if abs(shift) >= THRESHOLDS["minSkipRateShift"]:
                recent_shifts.append(
                    {
                        "id": track_id,
                        "value": round(abs(shift), 6),
                        "direction": "higher" if shift > 0 else "lower",
                        "recentSkipRate": round(recent_rate, 6),
                        "priorSkipRate": round(prior_rate, 6),
                        "recentAttempts": recent_attempts,
                        "priorAttempts": prior_attempts,
                        "recentWindowDays": THRESHOLDS["recentWindowDays"],
                        "attempts": summary["attempts"],
                    }
                )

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
        "playActivity": activity_coverage,
        "thresholds": THRESHOLDS,
        "definitions": DEFINITIONS,
        "outliers": outliers,
        "songs": songs_payload,
    }
    stats["throughOrdinal"] = dt.date.fromisoformat(through).toordinal()
    stats["songs"] = len(songs_payload)
    stats["songsWithPlays"] = sum(1 for song in songs_payload if song["summary"]["totalPlays"] > 0)
    stats["songsWithSkips"] = sum(1 for song in songs_payload if song["summary"]["totalSkips"] > 0)
    stats["songsWithRepeats"] = sum(1 for song in songs_payload if song["summary"]["repeatPlays"] > 0)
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


def write_json_atomic(path: str | os.PathLike[str], payload: Any) -> Path:
    return private_io.write_json_atomic(path, payload)


def export_behavior(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    play_activity_path: str | os.PathLike[str] | None = None,
) -> tuple[Path, dict[str, int]]:
    payload, stats = build_behavior(input_path, play_activity_path=play_activity_path)
    destination = private_io.write_json_atomic(output_path, payload)
    return destination, stats


def format_summary(stats: dict[str, int]) -> str:
    through = dt.date.fromordinal(stats["throughOrdinal"]).isoformat()
    return (
        "song_behavior: "
        f"rows_scanned={stats['rowsScanned']} "
        f"audio_rows={stats['audioRows']} "
        f"included_rows={stats['includedRows']} "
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
        description="Build private per-song playback behavior to analysis/local/song_behavior.json."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Daily Tracks CSV")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private JSON output path")
    parser.add_argument(
        "--play-activity",
        default=None,
        help="Optional explicit Play Activity CSV path (default: beside Daily Tracks/export)",
    )
    args = parser.parse_args(argv)
    try:
        from amstats.storage import export_cache

        key = None
        destination = Path(args.output)
        try:
            csv_path = statistics_export.find_daily_tracks_csv(args.input)
            if args.play_activity is None:
                play_path = _locate_play_activity(csv_path, args.input)
            else:
                play_path = Path(args.play_activity)
            key = export_cache.compute_key(
                "song_behavior",
                1,
                inputs=[
                    ("daily_tracks", csv_path),
                    ("play_activity", play_path),
                ],
                options={
                    "input": str(args.input),
                    "play_activity": (
                        str(args.play_activity)
                        if args.play_activity is not None
                        else None
                    ),
                },
                modules=[sys.modules[__name__], statistics_export, library],
            )
            cached = export_cache.load_cached(
                "song_behavior", 1, key, ["json", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(destination, cached["json"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except (export_cache.CacheError, statistics_export.StatisticsExportError):
            key = None
        _, stats = export_behavior(args.input, args.output, play_activity_path=args.play_activity)
        stdout_text = format_summary(stats) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "song_behavior",
                1,
                key,
                {
                    "json": Path(destination).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except SongBehaviorError as exc:
        print(f"song_behavior error: {exc}", file=sys.stderr)
        return 1
    except UnicodeError:
        print("song_behavior error: input is not valid UTF-8", file=sys.stderr)
        return 1
    except csv.Error:
        print("song_behavior error: CSV could not be parsed", file=sys.stderr)
        return 1
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"song_behavior error: {detail}", file=sys.stderr)
        return 1
    except (OverflowError, ValueError, TypeError, KeyError):
        print("song_behavior error: input contains a malformed value", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
