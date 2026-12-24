#!/usr/bin/env python3
"""Conservative local metadata recovery for non-catalog aggregate segments.

Read-only, offline, standard-library-only analysis over an extracted Apple
Music export under ``temp/`` (or another explicit input). The target is the
positive-integer AUDIO PLAY_END ``AGGREGATE_NON_CATALOG_PLAY_TIME`` stratum
(blank Song/Album in this export). All exposure figures are weighted by Play
Duration Milliseconds.

Core rule
---------
The only automatic candidate join is an exact positive Media Duration In
Milliseconds match against the positive integer Track Duration of ALL tracks
in the current Library Tracks snapshot. A unique exact match is a *candidate*
only; ambiguity, misses, missing timestamps, and contradictions are preserved.
No fuzzy duration tolerance, title, album, or membership rule is applied.

Evidence and tiers
------------------
Per unique candidate we record transparent evidence and reason codes:
- library and iCloud-library addition timestamps relative to event start;
- newest Last Played Date corroboration only when it falls inside this event's
  play interval (so later plays never leak corroboration to earlier events);
- track play count, historical Library Activity reference count, playlist
  references, and Playlist Only Track flag as supporting context only;
- absence/presence of Apple Music/Purchased catalog identifiers as a proxy,
  never proof of upload or catalog ownership.

No probabilities are invented. High confidence requires a unique exact duration
match with no catalog identifier proxy, both library/iCloud addition times at
or before the event, valid event timestamp, and Last Played Date inside the
event's play window. Everything else remains an unpromoted candidate,
ambiguous collision, contradicted candidate, or no-match.

Outputs
-------
The CLI writes private outputs atomically under ignored ``analysis/local/``:
- ``<output-dir>/overlay.json``: row-keyed candidate overlay separating
  observed event fields from inferred candidate attribution and evidence;
- ``<output-dir>/ranked-tracks.md``: private ranked review of candidate tracks;
- ``<output-dir>/coverage.json`` and ``coverage.md``: aggregate coverage,
  provenance, reconciliation, conservation, and false-match controls.

Stdout contains aggregate counts and milliseconds only. It never prints names,
titles, identifiers, rows, or raw metadata labels.

Run from the repository root:
    uv run --project analysis python analysis/local_recovery.py
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import sys
import tempfile
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import dashboard  # noqa: E402
import history  # noqa: E402
import library  # noqa: E402
import segments  # noqa: E402

DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT_DIR = "analysis/local/local-recovery"
OVERLAY_SCHEMA_VERSION = 1

TARGET_ITEM_TYPE = "AGGREGATE_NON_CATALOG_PLAY_TIME"

EXPECTED_TARGET_SEGMENTS = 3_155
EXPECTED_TARGET_PLAY_MS = 633_285_086
EXPECTED_EXPORT_SEGMENTS = 172_949
EXPECTED_EXPORT_PLAY_MS = 13_280_322_659
EXPECTED_BUCKET_COUNTS = {
    "unique_no_catalog_id": 2_073,
    "unique_catalog_id": 12,
    "duration_collision": 411,
    "no_duration_match": 659,
}

HOUR_MS = 3_600_000

MATCH_BUCKETS = (
    "unique_no_catalog_id",
    "unique_catalog_id",
    "duration_collision",
    "no_duration_match",
    "invalid_media_duration",
)
TIERS = (
    "high_confidence_corroborated",
    "candidate_uncorroborated",
    "candidate_contradicted",
    "ambiguous_collision",
    "no_match",
    "no_match_invalid_media_duration",
)

REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Item Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "End Reason Type",
    "Song Name",
    "Album Name",
)

TOLERANCE_MS = (0, 1, 10, 100, 1000)
SHIFT_OFFSETS_MS = (-1000, -100, -10, 1, 10, 100, 1000, 5000)


class LocalRecoveryError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


# ---------------------------------------------------------------------------
# Parsing and atomic output helpers


def parse_iso_ms(raw: Any) -> int | None:
    """Parse an ISO UTC timestamp to epoch milliseconds, or return None."""
    status, parsed = history.parse_utc_timestamp(None if raw is None else str(raw))
    if status != "ok" or parsed is None:
        return None
    return segments.utc_datetime_to_ms(parsed)


def clean_optional(raw: Any) -> str | None:
    text = library.clean_display(raw)
    return text or None


def parse_optional_int(raw: Any) -> int | None:
    if raw is None or isinstance(raw, bool):
        return None
    try:
        value = int(raw)
    except (TypeError, ValueError):
        return None
    return value


def opaque_track_key(track_identifier: Any, fallback_index: int = 0) -> str:
    canonical = library.canonical_id(track_identifier)
    base = canonical if canonical else f"missing:{fallback_index}"
    digest = hashlib.sha256(("library_track\x00" + base).encode("utf-8")).hexdigest()
    return "ltrk_" + digest


def write_text_atomic(path: str | os.PathLike[str], content: str) -> Path:
    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=destination.parent
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(content)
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


def write_json_atomic(path: str | os.PathLike[str], payload: Any) -> Path:
    content = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    return write_text_atomic(path, content)


# ---------------------------------------------------------------------------
# Library, playlist, activity, and target row inputs


@dataclass(frozen=True)
class TrackRecord:
    key: str
    title: str | None
    album: str | None
    artist: str | None
    genre: str | None
    duration_ms: int
    has_apple_music_id: bool
    has_purchased_id: bool
    has_catalog_id: bool
    library_added_ms: int | None
    icloud_added_ms: int | None
    last_played_ms: int | None
    last_modified_ms: int | None
    track_play_count: int | None
    playlist_only: bool | None
    playlist_referenced: bool
    historical_activity_references: int


@dataclass(frozen=True)
class LibraryIndex:
    tracks: tuple[TrackRecord, ...]
    by_duration: dict[int, tuple[TrackRecord, ...]]
    duration_counts: dict[int, int]
    sorted_durations: tuple[int, ...]
    duration_prefix_counts: tuple[int, ...]
    total_tracks: int
    tracks_with_positive_duration: int
    missing_duration_tracks: int
    distinct_durations: int
    colliding_durations: int


@dataclass(frozen=True)
class TargetRow:
    row: int
    start_ms: int | None
    end_ms: int | None
    play_duration_ms: int
    media_duration_ms: int | None
    item_type: str
    end_reason: str
    timestamp_status: str
    offset_s: int | None
    offset_status: str
    song_name: str | None
    album_name: str | None


@dataclass(frozen=True)
class InputBundle:
    activity_dir: Path
    rows: list[TargetRow]
    index: LibraryIndex
    stats: dict[str, Any]


def _playlist_reference_ids(playlists: Iterable[Any]) -> set[str]:
    referenced: set[str] = set()
    for playlist in playlists:
        if not isinstance(playlist, dict):
            continue
        items = playlist.get("Playlist Item Identifiers")
        if isinstance(items, list):
            for item in items:
                key = library.canonical_id(item)
                if key:
                    referenced.add(key)
    return referenced


def _historical_activity_counts(activity: Iterable[Any]) -> Counter[str]:
    counts: Counter[str] = Counter()
    for transaction in activity:
        if not isinstance(transaction, dict):
            continue
        tracks = transaction.get("Tracks")
        if isinstance(tracks, list):
            for track in tracks:
                if isinstance(track, dict):
                    key = library.canonical_id(track.get("Track Identifier"))
                    if key:
                        counts[key] += 1
        for field in ("Track Identifiers", "Playlist Item Identifiers Appended"):
            values = transaction.get(field)
            if isinstance(values, list):
                for value in values:
                    key = library.canonical_id(value)
                    if key:
                        counts[key] += 1
    return counts


def build_library_index(
    tracks: Iterable[Any],
    playlists: Iterable[Any] | None = None,
    library_activity: Iterable[Any] | None = None,
) -> LibraryIndex:
    """Build the duration and supporting-context index from local metadata."""
    playlist_ids = _playlist_reference_ids(playlists or [])
    historical_counts = _historical_activity_counts(library_activity or [])

    track_list = list(tracks)
    records: list[TrackRecord] = []
    by_duration_lists: dict[int, list[TrackRecord]] = defaultdict(list)
    missing_duration = 0
    for idx, raw in enumerate(track_list):
        if not isinstance(raw, dict):
            continue
        duration_ms, category = library.parse_duration_ms(
            raw.get("Track Duration")
        )
        if category != "positive_integer" or duration_ms is None:
            missing_duration += 1
            continue
        track_identifier = raw.get("Track Identifier")
        monkey = library.canonical_id(track_identifier)
        apple_id = library.canonical_id(raw.get("Apple Music Track Identifier"))
        purchased_id = library.canonical_id(raw.get("Purchased Track Identifier"))
        referenced = any(
            value and value in playlist_ids
            for value in (monkey, apple_id, purchased_id)
        )
        playlist_only_raw = raw.get("Playlist Only Track")
        playlist_only = (
            playlist_only_raw if isinstance(playlist_only_raw, bool) else None
        )
        play_count = parse_optional_int(raw.get("Track Play Count"))
        record = TrackRecord(
            key=opaque_track_key(track_identifier, idx),
            title=clean_optional(raw.get("Title")),
            album=clean_optional(raw.get("Album")),
            artist=clean_optional(raw.get("Artist")),
            genre=clean_optional(raw.get("Genre")),
            duration_ms=duration_ms,
            has_apple_music_id=bool(apple_id),
            has_purchased_id=bool(purchased_id),
            has_catalog_id=bool(apple_id or purchased_id),
            library_added_ms=parse_iso_ms(raw.get("Date Added To Library")),
            icloud_added_ms=parse_iso_ms(
                raw.get("Date Added To iCloud Music Library")
            ),
            last_played_ms=parse_iso_ms(raw.get("Last Played Date")),
            last_modified_ms=parse_iso_ms(raw.get("Last Modified Date")),
            track_play_count=play_count,
            playlist_only=playlist_only,
            playlist_referenced=referenced,
            historical_activity_references=historical_counts.get(monkey, 0),
        )
        records.append(record)
        by_duration_lists[duration_ms].append(record)

    by_duration = {
        duration: tuple(items)
        for duration, items in sorted(by_duration_lists.items())
    }
    duration_counts = {duration: len(items) for duration, items in by_duration.items()}
    sorted_durations = tuple(sorted(duration_counts))
    prefix = [0]
    for duration in sorted_durations:
        prefix.append(prefix[-1] + duration_counts[duration])
    return LibraryIndex(
        tracks=tuple(records),
        by_duration=by_duration,
        duration_counts=duration_counts,
        sorted_durations=sorted_durations,
        duration_prefix_counts=tuple(prefix),
        total_tracks=len(track_list),
        tracks_with_positive_duration=len(records),
        missing_duration_tracks=missing_duration,
        distinct_durations=len(sorted_durations),
        colliding_durations=sum(
            1 for count in duration_counts.values() if count > 1
        ),
    )


def select_target_rows(activity_dir: Path) -> tuple[list[TargetRow], dict[str, Any]]:
    """Stream Play Activity and select the target aggregate segment stratum."""
    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    if not csv_path.is_file():
        raise LocalRecoveryError("Play Activity CSV is missing from the export")

    rows: list[TargetRow] = []
    rows_scanned = 0
    audio_play_end_rows = 0
    positive_audio_play_end_rows = 0
    positive_audio_play_end_ms = 0
    other_rows = 0

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration:
            raise LocalRecoveryError("Play Activity CSV is empty (no header row)") from None
        column_index = {name: idx for idx, name in enumerate(header)}
        missing = [name for name in REQUIRED_COLUMNS if name not in column_index]
        if missing:
            raise LocalRecoveryError(
                "Missing required CSV column(s): " + ", ".join(missing)
            )

        def cell(raw_row: list[str], name: str) -> str:
            idx = column_index.get(name)
            if idx is None or idx >= len(raw_row):
                return ""
            return raw_row[idx]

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
                    continue
                audio_play_end_rows += 1
                duration_bucket, duration_ms = history.classify_duration_ms(
                    cell(raw_row, "Play Duration Milliseconds")
                )
                if (
                    duration_bucket != "positive_integer"
                    or duration_ms is None
                    or duration_ms <= 0
                ):
                    continue
                positive_audio_play_end_rows += 1
                positive_audio_play_end_ms += duration_ms
                item_type = library.clean_display(cell(raw_row, "Item Type"))
                if item_type != TARGET_ITEM_TYPE:
                    continue

                media_bucket, media_ms = history.classify_duration_ms(
                    cell(raw_row, "Media Duration In Milliseconds")
                )
                media_duration_ms = (
                    media_ms
                    if media_bucket == "positive_integer"
                    and media_ms is not None
                    and media_ms > 0
                    else None
                )
                ts_status, start_dt = history.parse_utc_timestamp(
                    cell(raw_row, "Event Start Timestamp")
                )
                start_ms = (
                    segments.utc_datetime_to_ms(start_dt)
                    if ts_status == "ok" and start_dt is not None
                    else None
                )
                offset_status, offset_s = history.classify_offset(
                    cell(raw_row, "UTC Offset In Seconds")
                )
                rows.append(
                    TargetRow(
                        row=ordinal,
                        start_ms=start_ms,
                        end_ms=(
                            start_ms + duration_ms
                            if start_ms is not None
                            else None
                        ),
                        play_duration_ms=duration_ms,
                        media_duration_ms=media_duration_ms,
                        item_type=item_type,
                        end_reason=(
                            library.clean_display(cell(raw_row, "End Reason Type"))
                            or "(blank)"
                        ),
                        timestamp_status=ts_status,
                        offset_s=(
                            offset_s if offset_status == "valid" else None
                        ),
                        offset_status=offset_status,
                        song_name=clean_optional(cell(raw_row, "Song Name")),
                        album_name=clean_optional(cell(raw_row, "Album Name")),
                    )
                )
        except csv.Error as exc:
            raise LocalRecoveryError(f"CSV parse error: {exc}") from None

    stats = {
        "rows_scanned": rows_scanned,
        "audio_play_end_rows": audio_play_end_rows,
        "other_event_rows": other_rows,
        "positive_audio_play_end_rows": positive_audio_play_end_rows,
        "positive_audio_play_end_ms": positive_audio_play_end_ms,
        "target_rows": len(rows),
        "target_play_ms": sum(row.play_duration_ms for row in rows),
        "target_missing_event_timestamps": sum(
            1 for row in rows if row.start_ms is None
        ),
        "target_missing_media_durations": sum(
            1 for row in rows if row.media_duration_ms is None
        ),
        "target_observed_song_or_album_present": sum(
            1
            for row in rows
            if row.song_name is not None or row.album_name is not None
        ),
    }
    return rows, stats


def load_optional_json_zip(path: Path) -> list[Any]:
    if not path.is_file():
        return []
    try:
        data = library.load_json_zip(path)
    except (OSError, ValueError):
        return []
    return data if isinstance(data, list) else []


def load_inputs(root: str | os.PathLike[str]) -> InputBundle:
    try:
        activity_dir = dashboard.locate_activity_dir(root)
    except dashboard.DashboardError as exc:
        raise LocalRecoveryError(str(exc)) from None
    tracks_path = activity_dir / library.TRACKS_ZIP
    if not tracks_path.is_file():
        raise LocalRecoveryError("Library Tracks zip is missing from the export")
    try:
        tracks = library.load_json_zip(tracks_path)
    except (OSError, ValueError) as exc:
        raise LocalRecoveryError(
            f"Could not read Library Tracks archive: {exc}"
        ) from None
    if not isinstance(tracks, list):
        raise LocalRecoveryError("Library Tracks archive did not contain a JSON list")
    playlists = load_optional_json_zip(activity_dir / "Apple Music Library Playlists.json.zip")
    activity = load_optional_json_zip(
        activity_dir / "Apple Music Library Activity.json.zip"
    )
    index = build_library_index(tracks, playlists, activity)
    rows, stats = select_target_rows(activity_dir)
    if not rows:
        raise LocalRecoveryError(
            f"No positive-duration AUDIO PLAY_END {TARGET_ITEM_TYPE} rows found"
        )
    return InputBundle(
        activity_dir=activity_dir,
        rows=rows,
        index=index,
        stats=stats,
    )


# ---------------------------------------------------------------------------
# Conservative resolution, evidence, and confidence tiers


def _candidate_evidence(
    track: TrackRecord, row: TargetRow
) -> tuple[dict[str, Any], dict[str, Any], list[str], bool, bool]:
    """Return (candidate_record, checks, reasons, contradicted, corroborated)."""
    reasons: list[str] = ["exact_unique_duration_match"]
    contradictions: list[str] = []
    corroborated = False

    catalog_reason = (
        "catalog_identifier_present"
        if track.has_catalog_id
        else "no_catalog_identifier_proxy"
    )
    reasons.append(catalog_reason)

    checks: dict[str, Any] = {
        "eventTimestampValid": row.start_ms is not None,
        "libraryAddedBeforeEvent": None,
        "icloudAddedBeforeEvent": None,
        "additionDatesDiffer": None,
        "lastPlayedStatus": "unknown_event_timestamp",
        "lastPlayedCorroboratesEvent": None,
        "contradictions": [],
        "supportingContextOnly": True,
    }

    if row.start_ms is None:
        reasons.append("missing_event_timestamp")
    else:
        assert row.start_ms is not None
        for label, added_ms, reason_missing, reason_before, key in (
            (
                "library",
                track.library_added_ms,
                "missing_library_addition_timestamp",
                "event_before_library_addition",
                "libraryAddedBeforeEvent",
            ),
            (
                "icloud",
                track.icloud_added_ms,
                "missing_icloud_addition_timestamp",
                "event_before_icloud_addition",
                "icloudAddedBeforeEvent",
            ),
        ):
            if added_ms is None:
                reasons.append(reason_missing)
                checks[key] = None
            elif row.start_ms < added_ms:
                reasons.append(reason_before)
                contradictions.append(reason_before)
                checks[key] = False
            else:
                checks[key] = True
        if track.library_added_ms is not None and track.icloud_added_ms is not None:
            differ = track.library_added_ms != track.icloud_added_ms
            checks["additionDatesDiffer"] = differ
            if differ:
                reasons.append("library_icloud_addition_dates_differ")

        if track.last_played_ms is None:
            reasons.append("missing_last_played_timestamp")
            checks["lastPlayedStatus"] = "missing"
            checks["lastPlayedCorroboratesEvent"] = None
        elif track.last_played_ms < row.start_ms:
            reasons.append("last_played_before_event")
            contradictions.append("last_played_before_event")
            checks["lastPlayedStatus"] = "before_event"
            checks["lastPlayedCorroboratesEvent"] = False
        elif row.end_ms is not None and track.last_played_ms <= row.end_ms:
            reasons.append("last_played_in_event_window")
            checks["lastPlayedStatus"] = "in_event_window"
            checks["lastPlayedCorroboratesEvent"] = True
            corroborated = True
        else:
            # The snapshot's newest play is later than this event. It must not
            # be used to corroborate an earlier event.
            reasons.append("last_played_after_event_not_used")
            checks["lastPlayedStatus"] = "after_event"
            checks["lastPlayedCorroboratesEvent"] = False

    checks["contradictions"] = contradictions

    # Supporting context only: never overrides duration ambiguity or timing
    # contradictions and never assumes playlist/library membership.
    play_count = track.track_play_count
    if play_count is None:
        reasons.append("missing_track_play_count")
    elif play_count > 0:
        reasons.append("track_play_count_positive")
    else:
        reasons.append("track_play_count_zero")

    if track.historical_activity_references > 0:
        reasons.append("historical_activity_references_present")
    else:
        reasons.append("historical_activity_references_none")

    reasons.append(
        "playlist_reference_present"
        if track.playlist_referenced
        else "playlist_reference_absent"
    )
    if track.playlist_only is True:
        reasons.append("playlist_only_flag_true")
    elif track.playlist_only is False:
        reasons.append("playlist_only_flag_false")
    else:
        reasons.append("playlist_only_flag_missing")

    if track.artist is None:
        reasons.append("candidate_artist_missing")
    if track.genre is None:
        reasons.append("candidate_genre_missing")

    candidate = {
        "trackKey": track.key,
        "durationMs": track.duration_ms,
        "artist": track.artist,
        "genre": track.genre,
        "catalogIdentifierPresent": track.has_catalog_id,
        "metadataProvenance": {
            "duration": "library_tracks_snapshot",
            "artist": (
                "library_tracks_snapshot" if track.artist is not None else None
            ),
            "genre": "library_tracks_snapshot" if track.genre is not None else None,
            "additionTiming": "library_tracks_snapshot",
            "lastPlayed": "library_tracks_snapshot",
            "trackPlayCount": "library_tracks_snapshot",
            "playlistReference": "library_playlists_snapshot",
            "historicalActivityReferences": "library_activity_snapshot",
        },
        "checks": checks,
        "reasons": reasons,
    }
    contradicted = bool(contradictions)
    return candidate, checks, reasons, contradicted, corroborated


def resolve_row(row: TargetRow, index: LibraryIndex) -> dict[str, Any]:
    """Resolve one target row into an observed/inferred overlay entry."""
    observed = {
        "row": row.row,
        "startMs": row.start_ms,
        "endMs": row.end_ms,
        "playDurationMs": row.play_duration_ms,
        "mediaDurationMs": row.media_duration_ms,
        "itemType": row.item_type,
        "endReason": row.end_reason,
        "timestampStatus": row.timestamp_status,
        "offsetSeconds": row.offset_s,
        "offsetStatus": row.offset_status,
        "songName": row.song_name,
        "albumName": row.album_name,
    }

    if row.media_duration_ms is None:
        inferred = {
            "matchBucket": "invalid_media_duration",
            "confidenceTier": "no_match_invalid_media_duration",
            "highConfidence": False,
            "reasons": ["missing_or_invalid_media_duration"],
            "candidateCount": 0,
            "candidate": None,
            "candidates": [],
        }
        return {"row": row.row, "observed": observed, "inferred": inferred}

    candidates = index.by_duration.get(row.media_duration_ms, ())
    if not candidates:
        inferred = {
            "matchBucket": "no_duration_match",
            "confidenceTier": "no_match",
            "highConfidence": False,
            "reasons": ["no_exact_track_duration_match"],
            "candidateCount": 0,
            "candidate": None,
            "candidates": [],
        }
        return {"row": row.row, "observed": observed, "inferred": inferred}

    if len(candidates) > 1:
        row_reasons = ["duration_collision_multiple_tracks"]
        if row.start_ms is None:
            row_reasons.append("missing_event_timestamp")
        candidate_records = []
        for track in sorted(candidates, key=lambda item: item.key):
            candidate, _checks, _reasons, _contradicted, _corroborated = (
                _candidate_evidence(track, row)
            )
            candidate_records.append(candidate)
        inferred = {
            "matchBucket": "duration_collision",
            "confidenceTier": "ambiguous_collision",
            "highConfidence": False,
            "reasons": row_reasons,
            "candidateCount": len(candidate_records),
            "candidate": None,
            "candidates": candidate_records,
        }
        return {"row": row.row, "observed": observed, "inferred": inferred}

    track = candidates[0]
    candidate, checks, reasons, contradicted, corroborated = _candidate_evidence(
        track, row
    )
    bucket = (
        "unique_catalog_id" if track.has_catalog_id else "unique_no_catalog_id"
    )
    high_confidence = (
        bucket == "unique_no_catalog_id"
        and row.start_ms is not None
        and not contradicted
        and checks.get("libraryAddedBeforeEvent") is True
        and checks.get("icloudAddedBeforeEvent") is True
        and checks.get("lastPlayedCorroboratesEvent") is True
        and corroborated
    )
    if high_confidence:
        tier = "high_confidence_corroborated"
    elif contradicted:
        tier = "candidate_contradicted"
    else:
        tier = "candidate_uncorroborated"
    inferred = {
        "matchBucket": bucket,
        "confidenceTier": tier,
        "highConfidence": high_confidence,
        "reasons": reasons,
        "candidateCount": 1,
        "candidate": candidate,
        "candidates": [candidate],
    }
    return {"row": row.row, "observed": observed, "inferred": inferred}


# ---------------------------------------------------------------------------
# False-match controls and aggregation


def _bucket_counts_for_media(
    rows: list[TargetRow],
    index: LibraryIndex,
    tolerance_ms: int,
    shift_ms: int = 0,
) -> dict[str, Any]:
    import bisect

    result: dict[str, dict[str, int]] = {
        "unique": {"events": 0, "play_ms": 0},
        "collision": {"events": 0, "play_ms": 0},
        "miss": {"events": 0, "play_ms": 0},
        "invalid": {"events": 0, "play_ms": 0},
    }
    durations = index.sorted_durations
    prefix = index.duration_prefix_counts
    for row in rows:
        if row.media_duration_ms is None:
            key = "invalid"
        else:
            target = row.media_duration_ms + shift_ms
            if target <= 0:
                key = "miss"
            elif tolerance_ms == 0:
                count = index.duration_counts.get(target, 0)
                key = "miss" if count == 0 else ("unique" if count == 1 else "collision")
            else:
                lo = bisect.bisect_left(durations, target - tolerance_ms)
                hi = bisect.bisect_right(durations, target + tolerance_ms)
                count = prefix[hi] - prefix[lo]
                key = "miss" if count == 0 else ("unique" if count == 1 else "collision")
        result[key]["events"] += 1
        result[key]["play_ms"] += row.play_duration_ms
    return result


def tolerance_sensitivity(
    rows: list[TargetRow], index: LibraryIndex, tolerances: Iterable[int] = TOLERANCE_MS
) -> list[dict[str, Any]]:
    table: list[dict[str, Any]] = []
    for tolerance in tolerances:
        buckets = _bucket_counts_for_media(rows, index, tolerance)
        table.append(
            {
                "toleranceMs": tolerance,
                "buckets": buckets,
                "uniqueEvents": buckets["unique"]["events"],
                "uniquePlayMs": buckets["unique"]["play_ms"],
                "collisionEvents": buckets["collision"]["events"],
                "collisionPlayMs": buckets["collision"]["play_ms"],
                "missEvents": buckets["miss"]["events"],
                "missPlayMs": buckets["miss"]["play_ms"],
            }
        )
    return table


def shift_controls(
    rows: list[TargetRow],
    index: LibraryIndex,
    offsets_ms: Iterable[int] = SHIFT_OFFSETS_MS,
) -> list[dict[str, Any]]:
    table: list[dict[str, Any]] = []
    for offset in offsets_ms:
        buckets = _bucket_counts_for_media(rows, index, 0, offset)
        table.append(
            {
                "shiftMs": offset,
                "buckets": buckets,
                "uniqueEvents": buckets["unique"]["events"],
                "uniquePlayMs": buckets["unique"]["play_ms"],
                "collisionEvents": buckets["collision"]["events"],
                "collisionPlayMs": buckets["collision"]["play_ms"],
                "missEvents": buckets["miss"]["events"],
                "missPlayMs": buckets["miss"]["play_ms"],
            }
        )
    return table


def quantization_audit(rows: list[TargetRow], index: LibraryIndex) -> dict[str, Any]:
    track_durations = [track.duration_ms for track in index.tracks]
    media_durations = [
        row.media_duration_ms
        for row in rows
        if row.media_duration_ms is not None
    ]
    return {
        "libraryTracksWithPositiveDuration": len(track_durations),
        "libraryDistinctDurations": index.distinct_durations,
        "libraryCollidingDurations": index.colliding_durations,
        "libraryTracksDurationMultipleOf1000Ms": sum(
            1 for value in track_durations if value % 1000 == 0
        ),
        "libraryTracksDurationMultipleOf10Ms": sum(
            1 for value in track_durations if value % 10 == 0
        ),
        "targetMediaDurationEvents": len(media_durations),
        "targetMediaDurationMultipleOf1000MsEvents": sum(
            1 for value in media_durations if value % 1000 == 0
        ),
        "targetMediaDurationMultipleOf10MsEvents": sum(
            1 for value in media_durations if value % 10 == 0
        ),
        "targetMediaDurationMinMs": min(media_durations) if media_durations else None,
        "targetMediaDurationMaxMs": max(media_durations) if media_durations else None,
        "note": (
            "Library Track Duration and target Media Duration are integer "
            "milliseconds; exact equality is used with no tolerance or rounding."
        ),
    }


def _add_event_ms(
    store: dict[str, dict[str, int]], key: str, play_ms: int
) -> None:
    bucket = store.setdefault(key, {"events": 0, "play_ms": 0})
    bucket["events"] += 1
    bucket["play_ms"] += play_ms


def summarize_entries(
    entries: list[dict[str, Any]],
    rows: list[TargetRow],
    index: LibraryIndex,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """Aggregate bucket, tier, provenance, context, and ranked track summaries."""
    bucket_stats: dict[str, dict[str, int]] = {}
    tier_stats: dict[str, dict[str, int]] = {}
    bucket_tier_stats: dict[str, dict[str, dict[str, int]]] = {}
    reason_stats: dict[str, dict[str, int]] = {}
    observed_artist_present = {"events": 0, "play_ms": 0}
    observed_genre_present = {"events": 0, "play_ms": 0}

    provenance = {
        "uniqueCandidateEvents": 0,
        "uniqueCandidatePlayMs": 0,
        "artistPresent": {"events": 0, "play_ms": 0},
        "artistMissing": {"events": 0, "play_ms": 0},
        "genrePresent": {"events": 0, "play_ms": 0},
        "genreMissing": {"events": 0, "play_ms": 0},
        "highConfidenceArtistPresent": {"events": 0, "play_ms": 0},
        "highConfidenceGenrePresent": {"events": 0, "play_ms": 0},
        "byBucket": {},
    }
    for bucket in ("unique_no_catalog_id", "unique_catalog_id"):
        provenance["byBucket"][bucket] = {
            "events": 0,
            "play_ms": 0,
            "artistPresent": {"events": 0, "play_ms": 0},
            "artistMissing": {"events": 0, "play_ms": 0},
            "genrePresent": {"events": 0, "play_ms": 0},
            "genreMissing": {"events": 0, "play_ms": 0},
        }

    context: dict[str, dict[str, dict[str, int]]] = {
        "catalogIdentifierProxy": {},
        "libraryAdditionTiming": {},
        "icloudAdditionTiming": {},
        "additionDatesDiffer": {},
        "lastPlayedStatus": {},
        "trackPlayCount": {},
        "historicalActivityReferences": {},
        "playlistReference": {},
        "playlistOnlyFlag": {},
    }

    collision_sizes: dict[str, dict[str, int]] = {}
    ranked: dict[str, dict[str, Any]] = {}
    tracks_by_key = {track.key: track for track in index.tracks}

    for entry in entries:
        row = entry["observed"]
        inferred = entry["inferred"]
        play_ms = row["playDurationMs"]
        bucket = inferred["matchBucket"]
        tier = inferred["confidenceTier"]
        _add_event_ms(bucket_stats, bucket, play_ms)
        _add_event_ms(tier_stats, tier, play_ms)
        _add_event_ms(bucket_tier_stats.setdefault(bucket, {}), tier, play_ms)
        for reason in inferred["reasons"]:
            _add_event_ms(reason_stats, reason, play_ms)
        if row["songName"] is not None:
            observed_artist_present["events"] += 1
            observed_artist_present["play_ms"] += play_ms
        if row["albumName"] is not None:
            observed_genre_present["events"] += 1
            observed_genre_present["play_ms"] += play_ms

        candidate = inferred.get("candidate")
        if bucket == "duration_collision":
            size = str(inferred["candidateCount"])
            _add_event_ms(collision_sizes, size, play_ms)
            for colliding in inferred["candidates"]:
                track = tracks_by_key[colliding["trackKey"]]
                rec = ranked.setdefault(
                    colliding["trackKey"],
                    _new_ranked_record(track),
                )
                rec["collisionCandidateEvents"] += 1
                rec["collisionCandidatePlayMs"] += play_ms
            continue

        if candidate is None:
            continue
        track = tracks_by_key[candidate["trackKey"]]
        checks = candidate["checks"]
        prov = provenance
        prov["uniqueCandidateEvents"] += 1
        prov["uniqueCandidatePlayMs"] += play_ms
        bucket_prov = prov["byBucket"][bucket]
        bucket_prov["events"] += 1
        bucket_prov["play_ms"] += play_ms
        for field, present, missing in (
            ("artist", "artistPresent", "artistMissing"),
            ("genre", "genrePresent", "genreMissing"),
        ):
            key = present if candidate[field] is not None else missing
            prov[key]["events"] += 1
            prov[key]["play_ms"] += play_ms
            bucket_prov[key]["events"] += 1
            bucket_prov[key]["play_ms"] += play_ms
            if tier == "high_confidence_corroborated":
                if field == "artist" and candidate[field] is not None:
                    prov["highConfidenceArtistPresent"]["events"] += 1
                    prov["highConfidenceArtistPresent"]["play_ms"] += play_ms
                if field == "genre" and candidate[field] is not None:
                    prov["highConfidenceGenrePresent"]["events"] += 1
                    prov["highConfidenceGenrePresent"]["play_ms"] += play_ms

        _add_event_ms(
            context["catalogIdentifierProxy"],
            "absent_proxy" if not track.has_catalog_id else "present",
            play_ms,
        )
        for context_key, field_key, library_bucket in (
            ("libraryAdditionTiming", "libraryAddedBeforeEvent", "library"),
            ("icloudAdditionTiming", "icloudAddedBeforeEvent", "icloud"),
        ):
            value = checks.get(field_key)
            label = (
                "unknown_event_timestamp"
                if value is None and row["startMs"] is None
                else (
                    "missing_timestamp"
                    if value is None
                    else ("added_before_event" if value else "added_after_event")
                )
            )
            _add_event_ms(context[context_key], label, play_ms)
        differ = checks.get("additionDatesDiffer")
        _add_event_ms(
            context["additionDatesDiffer"],
            "missing" if differ is None else ("differ" if differ else "equal"),
            play_ms,
        )
        _add_event_ms(
            context["lastPlayedStatus"],
            str(checks.get("lastPlayedStatus", "unknown")),
            play_ms,
        )
        if track.track_play_count is None:
            pc = "missing"
        elif track.track_play_count > 0:
            pc = "positive"
        else:
            pc = "zero"
        _add_event_ms(context["trackPlayCount"], pc, play_ms)
        _add_event_ms(
            context["historicalActivityReferences"],
            "present" if track.historical_activity_references > 0 else "none",
            play_ms,
        )
        _add_event_ms(
            context["playlistReference"],
            "present" if track.playlist_referenced else "absent",
            play_ms,
        )
        _add_event_ms(
            context["playlistOnlyFlag"],
            "true"
            if track.playlist_only is True
            else ("false" if track.playlist_only is False else "missing"),
            play_ms,
        )

        rec = ranked.setdefault(candidate["trackKey"], _new_ranked_record(track))
        rec["uniqueCandidateEvents"] += 1
        rec["uniqueCandidatePlayMs"] += play_ms
        rec["tiers"][tier] += 1
        rec["tierPlayMs"][tier] += play_ms
        if tier == "high_confidence_corroborated":
            rec["highConfidenceEvents"] += 1
            rec["highConfidencePlayMs"] += play_ms
        if candidate["artist"] is None:
            rec["missingArtistEvents"] += 1
        if candidate["genre"] is None:
            rec["missingGenreEvents"] += 1

    # Preserve zero entries for all canonical buckets/tiers.
    for bucket in MATCH_BUCKETS:
        bucket_stats.setdefault(bucket, {"events": 0, "play_ms": 0})
    for tier in TIERS:
        tier_stats.setdefault(tier, {"events": 0, "play_ms": 0})

    unique_candidate_events = (
        bucket_stats["unique_no_catalog_id"]["events"]
        + bucket_stats["unique_catalog_id"]["events"]
    )
    unique_candidate_ms = (
        bucket_stats["unique_no_catalog_id"]["play_ms"]
        + bucket_stats["unique_catalog_id"]["play_ms"]
    )
    high_events = tier_stats["high_confidence_corroborated"]["events"]
    high_ms = tier_stats["high_confidence_corroborated"]["play_ms"]
    summary = {
        "target": {
            "events": len(rows),
            "play_ms": sum(row.play_duration_ms for row in rows),
        },
        "buckets": bucket_stats,
        "tiers": tier_stats,
        "bucketTiers": bucket_tier_stats,
        "reasons": reason_stats,
        "coverage": {
            "uniqueExactDurationCandidates": {
                "events": unique_candidate_events,
                "play_ms": unique_candidate_ms,
            },
            "uniqueNoCatalogCandidates": dict(bucket_stats["unique_no_catalog_id"]),
            "uniqueCatalogCandidates": dict(bucket_stats["unique_catalog_id"]),
            "highConfidenceCoverage": {"events": high_events, "play_ms": high_ms},
            "candidateOnlyUncorroborated": dict(
                tier_stats["candidate_uncorroborated"]
            ),
            "candidateContradicted": dict(tier_stats["candidate_contradicted"]),
            "candidateOnlyTotal": {
                "events": unique_candidate_events - high_events,
                "play_ms": unique_candidate_ms - high_ms,
            },
            "ambiguousCollision": dict(tier_stats["ambiguous_collision"]),
            "noMatch": dict(tier_stats["no_match"]),
            "invalidMediaDuration": dict(
                tier_stats["no_match_invalid_media_duration"]
            ),
            "unresolvedNoCandidate": {
                "events": len(rows) - unique_candidate_events,
                "play_ms": sum(row.play_duration_ms for row in rows)
                - unique_candidate_ms,
            },
        },
        "provenance": {
            **provenance,
            "observedTargetChecks": {
                "songNamePresent": observed_artist_present,
                "albumNamePresent": observed_genre_present,
                "note": (
                    "Observed target Song/Album cells stay separate from inferred "
                    "candidate artist/genre; candidate labels come only from the "
                    "current Library Tracks snapshot and stay null when absent."
                ),
            },
        },
        "context": {
            key: {
                label: value
                for label, value in sorted(
                    store.items(), key=lambda item: (-item[1]["play_ms"], item[0])
                )
            }
            for key, store in context.items()
        },
        "collisionDurationSizes": {
            size: value
            for size, value in sorted(
                collision_sizes.items(), key=lambda item: int(item[0])
            )
        },
        "rankedTrackCount": len(ranked),
    }

    ranked_list = sorted(
        ranked.values(),
        key=lambda item: (
            -item["uniqueCandidatePlayMs"],
            -item["uniqueCandidateEvents"],
            -item["collisionCandidatePlayMs"],
            item["trackKey"],
        ),
    )
    for rank, item in enumerate(ranked_list, start=1):
        item["rank"] = rank
    return summary, ranked_list


def _new_ranked_record(track: TrackRecord) -> dict[str, Any]:
    return {
        "rank": 0,
        "trackKey": track.key,
        "title": track.title,
        "album": track.album,
        "artist": track.artist,
        "genre": track.genre,
        "durationMs": track.duration_ms,
        "catalogIdentifierPresent": track.has_catalog_id,
        "playlistReferenced": track.playlist_referenced,
        "playlistOnly": track.playlist_only,
        "trackPlayCount": track.track_play_count,
        "historicalActivityReferences": track.historical_activity_references,
        "libraryAddedMs": track.library_added_ms,
        "icloudAddedMs": track.icloud_added_ms,
        "lastPlayedMs": track.last_played_ms,
        "uniqueCandidateEvents": 0,
        "uniqueCandidatePlayMs": 0,
        "collisionCandidateEvents": 0,
        "collisionCandidatePlayMs": 0,
        "highConfidenceEvents": 0,
        "highConfidencePlayMs": 0,
        "missingArtistEvents": 0,
        "missingGenreEvents": 0,
        "tiers": Counter(),
        "tierPlayMs": Counter(),
    }


def _json_safe_ranked(ranked: list[dict[str, Any]]) -> list[dict[str, Any]]:
    output = []
    for item in ranked:
        converted = dict(item)
        converted["tiers"] = dict(item["tiers"])
        converted["tierPlayMs"] = dict(item["tierPlayMs"])
        output.append(converted)
    return output


def build_recovery(
    bundle: InputBundle,
) -> tuple[dict[str, Any], dict[str, Any], list[dict[str, Any]]]:
    entries = [resolve_row(row, bundle.index) for row in bundle.rows]
    overlay_rows = {str(entry["row"]): entry for entry in entries}
    summary, ranked = summarize_entries(entries, bundle.rows, bundle.index)
    target_ms = summary["target"]["play_ms"]
    target_events = summary["target"]["events"]

    bucket_expected = {
        bucket: {
            "expected": EXPECTED_BUCKET_COUNTS.get(bucket),
            "actual": summary["buckets"][bucket]["events"],
            "delta": (
                summary["buckets"][bucket]["events"]
                - EXPECTED_BUCKET_COUNTS[bucket]
                if bucket in EXPECTED_BUCKET_COUNTS
                else None
            ),
            "matches": (
                summary["buckets"][bucket]["events"]
                == EXPECTED_BUCKET_COUNTS[bucket]
                if bucket in EXPECTED_BUCKET_COUNTS
                else None
            ),
        }
        for bucket in MATCH_BUCKETS
    }
    bucket_ms_sum = sum(value["play_ms"] for value in summary["buckets"].values())
    conserv = {
        "targetEvents": target_events,
        "targetPlayMs": target_ms,
        "bucketEventsSum": sum(
            value["events"] for value in summary["buckets"].values()
        ),
        "bucketPlayMsSum": bucket_ms_sum,
        "eventsDelta": target_events
        - sum(value["events"] for value in summary["buckets"].values()),
        "playMsDelta": target_ms - bucket_ms_sum,
        "conserved": (
            target_ms == bucket_ms_sum
            and target_events
            == sum(value["events"] for value in summary["buckets"].values())
        ),
    }

    controls = {
        "toleranceSensitivity": tolerance_sensitivity(bundle.rows, bundle.index),
        "shiftControls": shift_controls(bundle.rows, bundle.index),
        "quantizationAudit": quantization_audit(bundle.rows, bundle.index),
    }

    export_stats = bundle.stats
    reconciliation = {
        "targetSegments": {
            "expected": EXPECTED_TARGET_SEGMENTS,
            "actual": target_events,
            "delta": target_events - EXPECTED_TARGET_SEGMENTS,
            "matches": target_events == EXPECTED_TARGET_SEGMENTS,
        },
        "targetPlayMs": {
            "expected": EXPECTED_TARGET_PLAY_MS,
            "actual": target_ms,
            "delta": target_ms - EXPECTED_TARGET_PLAY_MS,
            "matches": target_ms == EXPECTED_TARGET_PLAY_MS,
        },
        "exportPositiveAudioPlayEndSegments": {
            "expected": EXPECTED_EXPORT_SEGMENTS,
            "actual": export_stats["positive_audio_play_end_rows"],
            "delta": export_stats["positive_audio_play_end_rows"]
            - EXPECTED_EXPORT_SEGMENTS,
            "matches": export_stats["positive_audio_play_end_rows"]
            == EXPECTED_EXPORT_SEGMENTS,
        },
        "exportPositiveAudioPlayEndMs": {
            "expected": EXPECTED_EXPORT_PLAY_MS,
            "actual": export_stats["positive_audio_play_end_ms"],
            "delta": export_stats["positive_audio_play_end_ms"]
            - EXPECTED_EXPORT_PLAY_MS,
            "matches": export_stats["positive_audio_play_end_ms"]
            == EXPECTED_EXPORT_PLAY_MS,
        },
        "buckets": bucket_expected,
        "durationConservation": conserv,
    }

    coverage_report = {
        "schemaVersion": OVERLAY_SCHEMA_VERSION,
        "targetItemType": TARGET_ITEM_TYPE,
        "inputStats": export_stats,
        "librarySummary": {
            "totalTracks": bundle.index.total_tracks,
            "tracksWithPositiveDuration": bundle.index.tracks_with_positive_duration,
            "missingDurationTracks": bundle.index.missing_duration_tracks,
            "distinctDurations": bundle.index.distinct_durations,
            "collidingDurations": bundle.index.colliding_durations,
        },
        "reconciliation": reconciliation,
        "coverage": summary["coverage"],
        "buckets": summary["buckets"],
        "tiers": summary["tiers"],
        "bucketTiers": summary["bucketTiers"],
        "reasons": summary["reasons"],
        "provenance": summary["provenance"],
        "context": summary["context"],
        "collisionDurationSizes": summary["collisionDurationSizes"],
        "rankedTrackCount": summary["rankedTrackCount"],
        "falseMatchControls": controls,
        "assumptions": [
            "Target rows are Event Type == PLAY_END, Media Type == AUDIO, positive integer Play Duration Milliseconds, and Item Type == AGGREGATE_NON_CATALOG_PLAY_TIME, included without capping or deduplication.",
            "Candidate matching uses only exact equality of positive integer Media Duration In Milliseconds to positive integer Track Duration across all current Library Tracks; no tolerance, fuzzy title/album, or membership rule is applied.",
            "Candidate artist/genre metadata is observed library metadata copied into an inferred candidate; missing values stay null and no genre is invented.",
            "Library/iCloud addition times are necessary availability checks, not proof of playback; a Last Played Date after an event is never used to corroborate that earlier event.",
            "Track play count, historical Library Activity references, playlist references, and Playlist Only Track are supporting context only, never hard membership or attribution rules.",
            "Absence of Apple Music/Purchased catalog identifiers is a proxy and not proof of upload or unreleased status; catalog-ID matches remain candidates only.",
            "High confidence is a deterministic rule tier with reasons, not a probability; every bucket and tier is conserved against total target play duration.",
            "Single-user offline local snapshot analysis only; no external lookups, no causal claims, and no modification of baseline dashboard or inference outputs.",
        ],
    }

    overlay = {
        "schemaVersion": OVERLAY_SCHEMA_VERSION,
        "targetItemType": TARGET_ITEM_TYPE,
        "rowIndex": "0-based Play Activity CSV data-row ordinal (header excluded); aligns with events.Event.row",
        "observedInferredBoundary": (
            "observed contains event CSV facts only; inferred contains candidate "
            "attribution, row-keyed candidate evidence, tier/reasons, and nulls "
            "when unresolved. The overlay never mutates baseline outputs."
        ),
        "rows": overlay_rows,
    }
    return overlay, coverage_report, _json_safe_ranked(ranked)


# ---------------------------------------------------------------------------
# Rendering


def _fmt_int(value: int | float) -> str:
    return f"{int(round(value)):,}"


def _fmt_ms(value: int | float) -> str:
    ms = int(round(value))
    return f"{ms:,} ms ({ms / HOUR_MS:,.2f} h)"


def _pct(part: int | float, total: int | float) -> str:
    if not total:
        return "0.00%"
    return f"{(part / total) * 100:,.2f}%"


def _bucket_label(bucket: str) -> str:
    return bucket.replace("_", " ")


def render_coverage_markdown(report: dict[str, Any]) -> str:
    lines: list[str] = []
    add = lines.append
    target = report["reconciliation"]
    cov = report["coverage"]
    buckets = report["buckets"]
    tiers = report["tiers"]
    total_events = target["targetSegments"]["actual"]
    total_ms = target["targetPlayMs"]["actual"]

    add("# Local recovery coverage report (private aggregate)")
    add("")
    add(
        "Offline, read-only analysis of positive-integer AUDIO PLAY_END "
        f"`{report['targetItemType']}` segments. Aggregates only; no names, "
        "titles, identifiers, or rows appear in this report."
    )
    add("")
    add("## 1. Reconciliation and conservation")
    add("")
    add("| Metric | Expected | Actual | Delta | Matches |")
    add("|---|---:|---:|---:|---|")
    for label, key in (
        ("Target segments", "targetSegments"),
        ("Target play ms", "targetPlayMs"),
        ("Export positive AUDIO PLAY_END segments", "exportPositiveAudioPlayEndSegments"),
        ("Export positive AUDIO PLAY_END ms", "exportPositiveAudioPlayEndMs"),
    ):
        item = target[key]
        add(
            f"| {label} | {_fmt_int(item['expected'])} | {_fmt_int(item['actual'])} | "
            f"{_fmt_int(item['delta'])} | {'yes' if item['matches'] else 'no'} |"
        )
    add("")
    add("| Bucket | Expected | Actual | Delta | Matches |")
    add("|---|---:|---:|---:|---|")
    for bucket in MATCH_BUCKETS:
        item = target["buckets"][bucket]
        if item["expected"] is None:
            add(
                f"| {_bucket_label(bucket)} | n/a | {_fmt_int(item['actual'])} | n/a | n/a |"
            )
        else:
            add(
                f"| {_bucket_label(bucket)} | {_fmt_int(item['expected'])} | "
                f"{_fmt_int(item['actual'])} | {_fmt_int(item['delta'])} | "
                f"{'yes' if item['matches'] else 'no'} |"
            )
    cons = target["durationConservation"]
    add("")
    add(
        f"- Duration conservation: target **{_fmt_int(total_events)} events / "
        f"{_fmt_ms(total_ms)}**; bucket sum **{_fmt_int(cons['bucketEventsSum'])} "
        f"events / {_fmt_ms(cons['bucketPlayMsSum'])}**; deltas "
        f"**{_fmt_int(cons['eventsDelta'])} events**, "
        f"**{_fmt_int(cons['playMsDelta'])} ms**; conserved: "
        f"**{'yes' if cons['conserved'] else 'no'}**."
    )
    inp = report["inputStats"]
    add(
        f"- Streamed rows: **{_fmt_int(inp['rows_scanned'])}**; AUDIO PLAY_END rows: "
        f"**{_fmt_int(inp['audio_play_end_rows'])}**; positive-duration AUDIO PLAY_END: "
        f"**{_fmt_int(inp['positive_audio_play_end_rows'])}** "
        f"({_fmt_ms(inp['positive_audio_play_end_ms'])}); target missing event timestamps "
        f"**{_fmt_int(inp['target_missing_event_timestamps'])}**; missing media durations "
        f"**{_fmt_int(inp['target_missing_media_durations'])}**; observed target "
        f"Song/Album populated **{_fmt_int(inp['target_observed_song_or_album_present'])}**."
    )
    lib = report["librarySummary"]
    add(
        f"- Library snapshot: **{_fmt_int(lib['totalTracks'])}** tracks, "
        f"**{_fmt_int(lib['tracksWithPositiveDuration'])}** with positive duration, "
        f"**{_fmt_int(lib['missingDurationTracks'])}** missing duration, "
        f"**{_fmt_int(lib['distinctDurations'])}** distinct durations, "
        f"**{_fmt_int(lib['collidingDurations'])}** colliding durations."
    )
    add("")
    add("## 2. Candidate vs high-confidence coverage")
    add("")
    add("| Coverage block | Events | Play ms | Share of target ms |")
    add("|---|---:|---:|---:|")
    rows = [
        ("Target total", {"events": total_events, "play_ms": total_ms}),
        ("Unique exact-duration candidates (all)", cov["uniqueExactDurationCandidates"]),
        ("  unique without catalog identifier", cov["uniqueNoCatalogCandidates"]),
        ("  unique with catalog identifier", cov["uniqueCatalogCandidates"]),
        ("High-confidence corroborated", cov["highConfidenceCoverage"]),
        ("Candidate-only total (unique minus high-confidence)", cov["candidateOnlyTotal"]),
        ("  candidate uncorroborated", cov["candidateOnlyUncorroborated"]),
        ("  candidate contradicted", cov["candidateContradicted"]),
        ("Ambiguous duration collision", cov["ambiguousCollision"]),
        ("No exact duration match", cov["noMatch"]),
        ("Invalid/missing media duration", cov["invalidMediaDuration"]),
        ("Unresolved without unique candidate", cov["unresolvedNoCandidate"]),
    ]
    for label, item in rows:
        add(
            f"| {label} | {_fmt_int(item['events'])} | {_fmt_int(item['play_ms'])} | "
            f"{_pct(item['play_ms'], total_ms)} |"
        )
    add("")
    add("### Match buckets")
    add("")
    add("| Bucket | Events | Play ms | Share of target ms |")
    add("|---|---:|---:|---:|")
    for bucket in MATCH_BUCKETS:
        item = buckets[bucket]
        add(
            f"| {_bucket_label(bucket)} | {_fmt_int(item['events'])} | "
            f"{_fmt_int(item['play_ms'])} | {_pct(item['play_ms'], total_ms)} |"
        )
    add("")
    add("### Confidence tiers")
    add("")
    add("| Tier | Events | Play ms | Share of target ms |")
    add("|---|---:|---:|---:|")
    for tier in TIERS:
        item = tiers[tier]
        add(
            f"| {tier} | {_fmt_int(item['events'])} | {_fmt_int(item['play_ms'])} | "
            f"{_pct(item['play_ms'], total_ms)} |"
        )
    add("")
    add(
        "Tiers are deterministic rule outcomes with per-event reason codes, not "
        "invented probabilities. Only the high-confidence tier is corroborated; "
        "all other unique duration matches remain candidate-only and are not "
        "automatically assigned."
    )
    add("")
    add("## 3. Artist and genre provenance")
    add("")
    prov = report["provenance"]
    add(
        "Candidate artist/genre values come only from the current Library Tracks "
        "snapshot. Unresolved rows and missing metadata stay null; no genre is "
        "inferred from artist or other files."
    )
    add("")
    add("| Scope | Events | Play ms | Artist present | Artist missing | Genre present | Genre missing |")
    add("|---|---:|---:|---:|---:|---:|---:|")
    add(
        f"| Unique candidates | {_fmt_int(prov['uniqueCandidateEvents'])} | "
        f"{_fmt_int(prov['uniqueCandidatePlayMs'])} | "
        f"{_fmt_int(prov['artistPresent']['events'])} | "
        f"{_fmt_int(prov['artistMissing']['events'])} | "
        f"{_fmt_int(prov['genrePresent']['events'])} | "
        f"{_fmt_int(prov['genreMissing']['events'])} |"
    )
    for bucket in ("unique_no_catalog_id", "unique_catalog_id"):
        item = prov["byBucket"][bucket]
        add(
            f"| {_bucket_label(bucket)} | {_fmt_int(item['events'])} | "
            f"{_fmt_int(item['play_ms'])} | "
            f"{_fmt_int(item['artistPresent']['events'])} | "
            f"{_fmt_int(item['artistMissing']['events'])} | "
            f"{_fmt_int(item['genrePresent']['events'])} | "
            f"{_fmt_int(item['genreMissing']['events'])} |"
        )
    add(
        f"- High-confidence artist present: **{_fmt_int(prov['highConfidenceArtistPresent']['events'])}** "
        f"({_fmt_ms(prov['highConfidenceArtistPresent']['play_ms'])}); high-confidence "
        f"genre present: **{_fmt_int(prov['highConfidenceGenrePresent']['events'])}** "
        f"({_fmt_ms(prov['highConfidenceGenrePresent']['play_ms'])})."
    )
    obs = prov["observedTargetChecks"]
    add(
        f"- Observed target Song Name present: **{_fmt_int(obs['songNamePresent']['events'])}**; "
        f"Album Name present: **{_fmt_int(obs['albumNamePresent']['events'])}**. "
        "Observed cells and inferred candidate labels are kept separate in the overlay."
    )
    add("")
    add("## 4. Timing checks and supporting context")
    add("")
    add(
        "These checks apply to unique exact-duration candidates. Playlist and "
        "historical signals are supporting context only; no hard membership is assumed."
    )
    add("")
    for key, title in (
        ("catalogIdentifierProxy", "Catalog identifier proxy"),
        ("libraryAdditionTiming", "Library addition vs event"),
        ("icloudAdditionTiming", "iCloud addition vs event"),
        ("additionDatesDiffer", "Library vs iCloud addition dates"),
        ("lastPlayedStatus", "Last Played Date vs event"),
        ("trackPlayCount", "Track Play Count"),
        ("historicalActivityReferences", "Historical activity references"),
        ("playlistReference", "Playlist reference"),
        ("playlistOnlyFlag", "Playlist Only Track flag"),
    ):
        add(f"### {title}")
        add("")
        add("| Status | Events | Play ms |")
        add("|---|---:|---:|")
        for label, item in report["context"][key].items():
            add(
                f"| {label} | {_fmt_int(item['events'])} | {_fmt_int(item['play_ms'])} |"
            )
        add("")
    add("### Collision duration sizes")
    add("")
    add("| Tracks sharing exact duration | Events | Play ms |")
    add("|---|---:|---:|")
    for size, item in report["collisionDurationSizes"].items():
        add(
            f"| {size} | {_fmt_int(item['events'])} | {_fmt_int(item['play_ms'])} |"
        )
    if not report["collisionDurationSizes"]:
        add("| none | 0 | 0 |")
    add("")
    add("## 5. False-match controls and duration quantization")
    add("")
    controls = report["falseMatchControls"]
    add("### Tolerance sensitivity (exact match is tolerance 0)")
    add("")
    add("| Tolerance ms | Unique events | Unique play ms | Collision events | Collision play ms | Miss events | Miss play ms |")
    add("|---:|---:|---:|---:|---:|---:|---:|")
    for item in controls["toleranceSensitivity"]:
        add(
            f"| {item['toleranceMs']} | {_fmt_int(item['uniqueEvents'])} | "
            f"{_fmt_int(item['uniquePlayMs'])} | {_fmt_int(item['collisionEvents'])} | "
            f"{_fmt_int(item['collisionPlayMs'])} | {_fmt_int(item['missEvents'])} | "
            f"{_fmt_int(item['missPlayMs'])} |"
        )
    add("")
    add("### Deterministic shifted-duration controls")
    add("")
    add("| Media-duration shift ms | Unique events | Collision events | Miss events | Unique play ms |")
    add("|---:|---:|---:|---:|---:|")
    for item in controls["shiftControls"]:
        add(
            f"| {item['shiftMs']} | {_fmt_int(item['uniqueEvents'])} | "
            f"{_fmt_int(item['collisionEvents'])} | {_fmt_int(item['missEvents'])} | "
            f"{_fmt_int(item['uniquePlayMs'])} |"
        )
    add("")
    q = controls["quantizationAudit"]
    add(
        f"- Quantization audit: library tracks multiple of 1000 ms "
        f"**{_fmt_int(q['libraryTracksDurationMultipleOf1000Ms'])}** / "
        f"**{_fmt_int(q['libraryTracksWithPositiveDuration'])}**; multiple of 10 ms "
        f"**{_fmt_int(q['libraryTracksDurationMultipleOf10Ms'])}**. Target media "
        f"durations multiple of 1000 ms **{_fmt_int(q['targetMediaDurationMultipleOf1000MsEvents'])}** "
        f"/ **{_fmt_int(q['targetMediaDurationEvents'])}**; multiple of 10 ms "
        f"**{_fmt_int(q['targetMediaDurationMultipleOf10MsEvents'])}**; range "
        f"**{q['targetMediaDurationMinMs']}** to **{q['targetMediaDurationMaxMs']} ms**."
    )
    add(f"- {q['note']}")
    add("")
    add("## 6. Reasons and ranked review summary")
    add("")
    add(
        f"- Distinct candidate tracks in ranked review: **{_fmt_int(report['rankedTrackCount'])}**."
    )
    add("")
    add("| Reason code | Events | Play ms |")
    add("|---|---:|---:|")
    for code, item in sorted(
        report["reasons"].items(), key=lambda item: (-item[1]["play_ms"], item[0])
    ):
        add(f"| {code} | {_fmt_int(item['events'])} | {_fmt_int(item['play_ms'])} |")
    add("")
    add("## 7. Assumptions and limitations")
    add("")
    for assumption in report["assumptions"]:
        add(f"- {assumption}")
    add("")
    return "\n".join(lines)


def render_ranked_tracks_markdown(ranked: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    add = lines.append
    add("# Ranked candidate track review (private)")
    add("")
    add(
        "Private local review of candidate tracks grouped from unique exact-duration "
        "matches (ranked by play-duration exposure). Includes candidate labels from "
        "the local library snapshot; do not commit or paste this file."
    )
    add("")
    add(
        "| Rank | Track key | Title | Artist | Album | Genre | Duration ms | Events | Play ms | High-conf events | High-conf ms | Collision candidate events | Catalog ID | Playlist ref | Historical refs | Play count |"
    )
    add("|---:|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---|---|---:|---:|")
    for item in ranked:
        if item["uniqueCandidateEvents"] == 0 and item["collisionCandidateEvents"] == 0:
            continue
        title = item["title"] or ""
        artist = item["artist"] or ""
        album = item["album"] or ""
        genre = item["genre"] or ""
        add(
            f"| {item['rank']} | {item['trackKey']} | {title} | {artist} | {album} | "
            f"{genre} | {item['durationMs']} | {item['uniqueCandidateEvents']} | "
            f"{item['uniqueCandidatePlayMs']} | {item['highConfidenceEvents']} | "
            f"{item['highConfidencePlayMs']} | {item['collisionCandidateEvents']} | "
            f"{item['catalogIdentifierPresent']} | {item['playlistReferenced']} | "
            f"{item['historicalActivityReferences']} | {item['trackPlayCount']} |"
        )
    add("")
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# CLI


def run_recovery(
    input_path: str | os.PathLike[str] = DEFAULT_INPUT,
    output_dir: str | os.PathLike[str] = DEFAULT_OUTPUT_DIR,
) -> dict[str, Any]:
    bundle = load_inputs(input_path)
    overlay, report, ranked = build_recovery(bundle)
    out = Path(output_dir)
    overlay_path = out / "overlay.json"
    coverage_json_path = out / "coverage.json"
    coverage_md_path = out / "coverage.md"
    ranked_path = out / "ranked-tracks.md"
    write_json_atomic(overlay_path, overlay)
    write_json_atomic(coverage_json_path, report)
    write_text_atomic(coverage_md_path, render_coverage_markdown(report))
    write_text_atomic(ranked_path, render_ranked_tracks_markdown(ranked))
    return {
        "report": report,
        "overlayPath": overlay_path,
        "coverageJsonPath": coverage_json_path,
        "coverageMarkdownPath": coverage_md_path,
        "rankedPath": ranked_path,
    }


def format_cli_summary(result: dict[str, Any]) -> str:
    report = result["report"]
    cov = report["coverage"]
    rec = report["reconciliation"]
    return (
        "local_recovery: "
        f"target_events={rec['targetSegments']['actual']} "
        f"target_play_ms={rec['targetPlayMs']['actual']} "
        f"unique_no_catalog={cov['uniqueNoCatalogCandidates']['events']} "
        f"unique_catalog={cov['uniqueCatalogCandidates']['events']} "
        f"collisions={cov['ambiguousCollision']['events']} "
        f"misses={cov['noMatch']['events']} "
        f"high_confidence_events={cov['highConfidenceCoverage']['events']} "
        f"high_confidence_play_ms={cov['highConfidenceCoverage']['play_ms']} "
        f"candidate_only_events={cov['candidateOnlyTotal']['events']} "
        f"candidate_only_play_ms={cov['candidateOnlyTotal']['play_ms']} "
        f"conserved={rec['durationConservation']['conserved']} "
        f"reconciled={rec['targetSegments']['matches'] and rec['targetPlayMs']['matches'] and rec['buckets']['unique_no_catalog_id']['matches'] and rec['buckets']['unique_catalog_id']['matches'] and rec['buckets']['duration_collision']['matches'] and rec['buckets']['no_duration_match']['matches']} "
        f"overlay={result['overlayPath']} "
        f"coverage={result['coverageMarkdownPath']} "
        f"ranked={result['rankedPath']}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output-dir", default=DEFAULT_OUTPUT_DIR)
    args = parser.parse_args(argv)
    try:
        result = run_recovery(args.input, args.output_dir)
    except (LocalRecoveryError, OSError, csv.Error) as exc:
        print(f"local_recovery: error: {exc}", file=sys.stderr)
        return 2
    print(format_cli_summary(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
