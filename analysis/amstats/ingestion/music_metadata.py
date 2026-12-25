#!/usr/bin/env python3
"""Conservative local metadata recovery from a versioned snapshot.

The optional snapshot is read-only JSON:
    {"schemaVersion": 1, "tracks": [
      {"title": "..." , "album": null, "artist": null, "genre": null,
       "durationMs": null, "isCloud": null, "hasLocalFile": null}
    ]}

Matching requires exact normalized title+album keys, rejects collisions and
contradictions, checks artist agreement, and uses duration only as a
consistency check (never a duration-only guess). isCloud and hasLocalFile are
carried independently and never imply ownership.
"""

from __future__ import annotations

import json
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import sys
_ANALYSIS_DIR = Path(__file__).resolve().parents[2]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.ingestion import library

SCHEMA_VERSION = 1
FIELDS = (
    "title",
    "album",
    "artist",
    "genre",
    "durationMs",
    "isCloud",
    "hasLocalFile",
)


class MusicMetadataError(ValueError):
    """Invalid snapshot input; messages contain no snapshot values."""


@dataclass(frozen=True)
class SnapshotTrack:
    title: str
    album: str
    artist: str | None
    genre: str | None
    duration_ms: int | None
    is_cloud: bool | None
    has_local_file: bool | None

    def signature(self) -> tuple[Any, ...]:
        return (
            library.normalize_text(self.artist),
            library.normalize_text(self.genre),
            self.duration_ms,
            self.is_cloud,
            self.has_local_file,
        )


class MusicLibraryIndex:
    """Immutable lookup table with aggregate-only diagnostics."""

    def __init__(
        self,
        by_key: dict[tuple[str, str], SnapshotTrack],
        collisions: set[tuple[str, str]],
        stats: dict[str, Any],
        duration_tolerance_ms: int = 0,
    ) -> None:
        self.by_key = by_key
        self.collisions = collisions
        self.stats = stats
        self.duration_tolerance_ms = duration_tolerance_ms

    @property
    def available(self) -> bool:
        return bool(self.stats.get("available"))

    def resolve(
        self,
        title: str | None,
        album: str | None,
        *,
        known_artist: str | None,
        known_genre: str | None,
        play_duration_ms: int | None = None,
        media_duration_ms: int | None = None,
    ) -> tuple[str | None, str | None, str]:
        """Return (artist, genre, outcome), never overwriting known fields."""
        artist = known_artist if library.clean_display(known_artist) else None
        genre = known_genre if library.clean_display(known_genre) else None
        if not self.available:
            return artist, genre, "unavailable"

        title_key = library.normalize_text(title)
        album_key = library.normalize_text(album)
        if not title_key or not album_key:
            return artist, genre, "missing_key"
        key = (title_key, album_key)
        if key in self.collisions:
            return artist, genre, "collision"
        candidate = self.by_key.get(key)
        if candidate is None:
            return artist, genre, "no_match"

        candidate_artist = candidate.artist
        candidate_artist_key = library.normalize_text(candidate_artist)
        if artist is not None:
            if not candidate_artist_key:
                return artist, genre, "artist_conflict"
            if candidate_artist_key != library.normalize_text(artist):
                return artist, genre, "artist_conflict"

        candidate_genre_key = library.normalize_text(candidate.genre)
        if (
            genre is not None
            and candidate_genre_key
            and candidate_genre_key != library.normalize_text(genre)
        ):
            return artist, genre, "genre_conflict"

        if candidate.duration_ms is not None:
            event_duration = (
                media_duration_ms
                if media_duration_ms is not None
                else play_duration_ms
            )
            # A partial play is not evidence of the recording's full length.
            tolerance = self.duration_tolerance_ms if media_duration_ms else 0
            if event_duration is not None and abs(event_duration - candidate.duration_ms) > tolerance:
                return artist, genre, "duration_conflict"

        filled = False
        if artist is None and candidate_artist is not None:
            artist = candidate_artist
            filled = True
        if genre is None and candidate.genre is not None:
            genre = candidate.genre
            filled = True
        return artist, genre, "matched" if filled else "no_new_fields"


def _empty_stats(rows_scanned: int = 0) -> dict[str, Any]:
    return {
        "schemaVersion": SCHEMA_VERSION,
        "available": False,
        "rowsScanned": rows_scanned,
        "tracksLoaded": 0,
        "skippedTracks": 0,
        "duplicateRows": 0,
        "uniqueKeys": 0,
        "collisionKeys": 0,
        "isCloudTrue": 0,
        "isCloudFalse": 0,
        "isCloudNull": 0,
        "hasLocalFileTrue": 0,
        "hasLocalFileFalse": 0,
        "hasLocalFileNull": 0,
    }


def _validate_string(value: Any, field: str) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise MusicMetadataError(f"Snapshot field {field} must be a string or null")
    cleaned = library.clean_display(value)
    return cleaned or None


def _validate_bool(value: Any, field: str) -> bool | None:
    if value is None:
        return None
    if not isinstance(value, bool):
        raise MusicMetadataError(f"Snapshot field {field} must be a boolean or null")
    return value


def _validate_duration(value: Any) -> int | None:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise MusicMetadataError(
            "Snapshot field durationMs must be a non-negative integer or null"
        )
    return value


def load(path: str | Path, *, duration_tolerance_ms: int = 0) -> MusicLibraryIndex:
    """Load and validate a local music-library snapshot v1."""
    if type(duration_tolerance_ms) is not int or not 0 <= duration_tolerance_ms <= 1000:
        raise MusicMetadataError("Duration tolerance must be 0 to 1000 milliseconds")
    source = Path(path)
    try:
        with open(source, "r", encoding="utf-8") as handle:
            payload = json.load(handle)
    except OSError:
        raise MusicMetadataError("Could not read music library snapshot") from None
    except (json.JSONDecodeError, UnicodeDecodeError):
        raise MusicMetadataError("Music library snapshot is not valid JSON") from None

    if not isinstance(payload, dict):
        raise MusicMetadataError("Music library snapshot must be a JSON object")
    version = payload.get("schemaVersion")
    if isinstance(version, bool) or version != SCHEMA_VERSION:
        raise MusicMetadataError(
            f"Unsupported music library schemaVersion (expected {SCHEMA_VERSION})"
        )
    tracks = payload.get("tracks")
    if not isinstance(tracks, list):
        raise MusicMetadataError("Music library snapshot tracks must be a list")

    stats = _empty_stats(rows_scanned=len(tracks))
    stats["durationToleranceMs"] = duration_tolerance_ms
    grouped: dict[tuple[str, str], list[SnapshotTrack]] = defaultdict(list)
    for raw in tracks:
        if not isinstance(raw, dict):
            raise MusicMetadataError("Each snapshot track must be an object")
        if any(field not in raw for field in FIELDS):
            raise MusicMetadataError("Snapshot track is missing a required field")
        raw_title = raw["title"]
        if not isinstance(raw_title, str) or not library.clean_display(raw_title):
            raise MusicMetadataError(
                "Snapshot field title must be a non-empty string"
            )
        title = library.clean_display(raw_title)
        album = _validate_string(raw["album"], "album")
        artist = _validate_string(raw["artist"], "artist")
        genre = _validate_string(raw["genre"], "genre")
        duration_ms = _validate_duration(raw["durationMs"])
        is_cloud = _validate_bool(raw["isCloud"], "isCloud")
        has_local_file = _validate_bool(raw["hasLocalFile"], "hasLocalFile")

        if is_cloud is True:
            stats["isCloudTrue"] += 1
        elif is_cloud is False:
            stats["isCloudFalse"] += 1
        else:
            stats["isCloudNull"] += 1
        if has_local_file is True:
            stats["hasLocalFileTrue"] += 1
        elif has_local_file is False:
            stats["hasLocalFileFalse"] += 1
        else:
            stats["hasLocalFileNull"] += 1

        if not title or not album:
            stats["skippedTracks"] += 1
            continue
        stats["tracksLoaded"] += 1
        grouped[
            (library.normalize_text(title), library.normalize_text(album))
        ].append(
            SnapshotTrack(
                title=title,
                album=album,
                artist=artist,
                genre=genre,
                duration_ms=duration_ms,
                is_cloud=is_cloud,
                has_local_file=has_local_file,
            )
        )

    by_key: dict[tuple[str, str], SnapshotTrack] = {}
    collisions: set[tuple[str, str]] = set()
    for key, candidates in grouped.items():
        signatures = {candidate.signature() for candidate in candidates}
        if len(signatures) != 1:
            collisions.add(key)
            continue
        if len(candidates) > 1:
            stats["duplicateRows"] += len(candidates) - 1
        by_key[key] = candidates[0]

    stats["uniqueKeys"] = len(by_key)
    stats["collisionKeys"] = len(collisions)
    stats["available"] = True
    return MusicLibraryIndex(by_key, collisions, stats, duration_tolerance_ms)
