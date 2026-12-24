#!/usr/bin/env python3
"""Read trusted recording candidates from a local Apple export and supplements.

Every candidate is a plain ``dict`` with the shared recording-identity keys::

    title, artist, album, genre, duration_ms, isrc, catalog_id, source

Missing metadata is ``None``. Present identifiers are strings and present
durations are non-negative integers. This module only extracts source facts;
it never merges records, resolves identities, guesses missing values, or makes
preference claims from library membership.

Extraction sources:
  * Apple Music Library Tracks.json.zip (library metadata and catalog IDs)
  * Apple Music Library Import Tracks.json.zip (Spotify-imported ISRCs)
  * Apple Music Play Activity.csv (reliable title/album/full duration history)
  * Optional Music library snapshot JSON (music_metadata schema v1)
  * Optional US iTunes Lookup cache JSON (itunes_lookup schema v1)

The export is read-only. No network access is performed and malformed inputs
raise a value-free error rather than guessing.
"""

from __future__ import annotations

import csv
import json
import os
import re
import unicodedata
import zipfile
from pathlib import Path
from typing import Any

TRACKS_ZIP = "Apple Music Library Tracks.json.zip"
IMPORT_TRACKS_ZIP = "Apple Music Library Import Tracks.json.zip"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"
DAILY_TRACKS_CSV = "Apple Music - Play History Daily Tracks.csv"
TRACK_PLAY_HISTORY_CSV = "Apple Music - Track Play History.csv"
RECENTLY_PLAYED_TRACKS_CSV = "Apple Music - Recently Played Tracks.csv"
FAVORITES_CSV = "Apple Music - Favorites.csv"
CONTAINER_DETAILS_CSV = "Apple Music - Container Details.csv"

SOURCE_LIBRARY_TRACKS = "library_tracks"
SOURCE_IMPORT_TRACKS = "library_import_tracks"
SOURCE_PLAY_ACTIVITY = "play_activity"
SOURCE_MUSIC_LIBRARY = "music_library"
SOURCE_ITUNES_LOOKUP_US = "itunes_lookup_us"
SOURCE_DAILY_TRACKS_HISTORY = "daily_tracks_history"
SOURCE_TRACK_PLAY_HISTORY = "track_play_history"
SOURCE_RECENTLY_PLAYED_TRACKS = "recently_played_tracks"
SOURCE_FAVORITES_HISTORY = "favorites_history"
SOURCE_CONTAINER_DETAILS_ALBUM = "container_details_album"

CANDIDATE_KEYS = (
    "title",
    "artist",
    "album",
    "genre",
    "duration_ms",
    "isrc",
    "catalog_id",
    "source",
)

ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
UNTRUSTED_GENRES = frozenset(
    {"", "music", "other", "unknown", "unknown genre", "unclassified"}
)
PLAY_REQUIRED_COLUMNS = (
    "Item Type",
    "Media Type",
    "Song Name",
    "Album Name",
    "Media Duration In Milliseconds",
)
MUSIC_SNAPSHOT_VERSION = 1
ITUNES_CACHE_VERSION = 1
ITUNES_PROVIDER = "itunes-lookup"


class RecordingSourcesError(ValueError):
    """Invalid or ambiguous source input; messages never contain metadata values."""


def _clean_text(value: Any) -> str | None:
    if value is None or isinstance(value, bool):
        return None
    if not isinstance(value, str):
        return None
    text = unicodedata.normalize("NFC", value)
    text = re.sub(r"\s+", " ", text).strip()
    return text or None


def _trusted_genre(value: Any) -> str | None:
    text = _clean_text(value)
    if text is None or text.casefold() in UNTRUSTED_GENRES:
        return None
    return text


def _positive_int(value: Any) -> int | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, int):
        return value if value > 0 else None
    if isinstance(value, str):
        text = value.strip()
        if text.isascii() and text.isdigit():
            number = int(text)
            return number if number > 0 else None
    return None


def _nonnegative_int(value: Any) -> int | None:
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, int):
        return value if value >= 0 else None
    if isinstance(value, str):
        text = value.strip()
        if text.isascii() and text.isdigit():
            return int(text)
    return None


def _catalog_id(value: Any) -> str | None:
    number = _positive_int(value)
    return str(number) if number is not None else None


def _canonical_isrc(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    text = unicodedata.normalize("NFC", value).strip().upper()
    return text if ISRC_RE.fullmatch(text) else None


def _candidate(
    *,
    title: Any,
    artist: Any = None,
    album: Any = None,
    genre: Any = None,
    duration_ms: Any = None,
    isrc: Any = None,
    catalog_id: Any = None,
    source: str,
) -> dict[str, Any] | None:
    clean_title = _clean_text(title)
    if clean_title is None:
        return None
    duration = _nonnegative_int(duration_ms)
    return {
        "title": clean_title,
        "artist": _clean_text(artist),
        "album": _clean_text(album),
        "genre": _trusted_genre(genre),
        "duration_ms": duration,
        "isrc": _canonical_isrc(isrc),
        "catalog_id": _catalog_id(catalog_id),
        "source": source,
    }


def _find_single(root: Path, filename: str) -> Path | None:
    matches: list[Path] = []
    for current, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files):
            if name == filename:
                matches.append(Path(current) / name)
    if len(matches) > 1:
        raise RecordingSourcesError(f"Ambiguous input: multiple {filename} files")
    return matches[0] if matches else None


def _load_json_zip(path: Path) -> list[Any]:
    try:
        with zipfile.ZipFile(path) as archive:
            members = [
                item
                for item in archive.infolist()
                if not item.is_dir() and item.filename.lower().endswith(".json")
            ]
            if not members:
                raise RecordingSourcesError("Archive contains no JSON member")
            members.sort(
                key=lambda item: (
                    item.filename.startswith("__MACOSX"),
                    -item.file_size,
                    item.filename,
                )
            )
            with archive.open(members[0]) as handle:
                payload = json.load(handle)
    except RecordingSourcesError:
        raise
    except (OSError, zipfile.BadZipFile, ValueError, UnicodeDecodeError):
        raise RecordingSourcesError("Invalid or unreadable JSON archive") from None
    if not isinstance(payload, list):
        raise RecordingSourcesError("Archive JSON must be a top-level list")
    return payload


def _load_json_file(path: Path) -> Any:
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError, UnicodeDecodeError):
        raise RecordingSourcesError("Invalid or unreadable JSON file") from None


def _library_tracks(rows: list[Any]) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    for raw in rows:
        if not isinstance(raw, dict):
            raise RecordingSourcesError("Library tracks JSON entries must be objects")
        base = dict(
            title=raw.get("Title"),
            artist=raw.get("Artist"),
            album=raw.get("Album"),
            genre=raw.get("Genre"),
            duration_ms=raw.get("Track Duration"),
        )
        if _clean_text(base["title"]) is None:
            continue
        apple_id = _catalog_id(raw.get("Apple Music Track Identifier"))
        purchased_id = _catalog_id(raw.get("Purchased Track Identifier"))
        ids = [identifier for identifier in (apple_id, purchased_id) if identifier]
        unique_ids = list(dict.fromkeys(ids))
        if not unique_ids:
            unique_ids = [None]
        # Conflicting Apple Music and purchased namespaces are kept as separate
        # provenance candidates instead of silently choosing one identifier.
        for identifier in unique_ids:
            entry = _candidate(
                **base, catalog_id=identifier, source=SOURCE_LIBRARY_TRACKS
            )
            if entry is not None:
                candidates.append(entry)
    return candidates


def _import_tracks(rows: list[Any]) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    for raw in rows:
        if not isinstance(raw, dict):
            raise RecordingSourcesError("Import tracks JSON entries must be objects")
        if _clean_text(raw.get("Track Name")) is None:
            continue
        matched_ids = raw.get("Matched IDs")
        catalog_id = None
        if (
            raw.get("Match State") == "MATCHED_BY_SERVICE"
            and raw.get("Library State") == "ADDED"
            and isinstance(matched_ids, list)
            and len(matched_ids) == 1
        ):
            catalog_id = _catalog_id(matched_ids[0])
        entry = _candidate(
            title=raw.get("Track Name"),
            artist=raw.get("Track Artist Name"),
            album=raw.get("Album Name"),
            genre=None,
            duration_ms=raw.get("Track Duration"),
            isrc=raw.get("ISRC ID"),
            catalog_id=catalog_id,
            source=SOURCE_IMPORT_TRACKS,
        )
        if entry is not None:
            candidates.append(entry)
    return candidates


def _play_activity(path: Path) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                raise RecordingSourcesError("Play Activity CSV is empty") from None
            if len(set(header)) != len(header):
                raise RecordingSourcesError("Play Activity CSV has duplicate columns")
            index = {name: i for i, name in enumerate(header)}
            missing = [name for name in PLAY_REQUIRED_COLUMNS if name not in index]
            if missing:
                raise RecordingSourcesError(
                    "Play Activity CSV missing required columns: " + ", ".join(missing)
                )
            width = len(header)
            i_event = index.get("Event Type")
            i_item = index["Item Type"]
            i_media = index["Media Type"]
            i_title = index["Song Name"]
            i_album = index["Album Name"]
            i_duration = index["Media Duration In Milliseconds"]
            for row in reader:
                if len(row) != width:
                    raise RecordingSourcesError(
                        f"Malformed Play Activity CSV row {reader.line_num}"
                    )
                if i_event is not None and row[i_event].strip() != "PLAY_END":
                    continue
                if row[i_item].strip() != "ITUNES_STORE_CONTENT":
                    continue
                if row[i_media].strip() != "AUDIO":
                    continue
                entry = _candidate(
                    title=row[i_title],
                    artist=None,
                    album=row[i_album],
                    genre=None,
                    duration_ms=row[i_duration],
                    source=SOURCE_PLAY_ACTIVITY,
                )
                if entry is not None and entry["duration_ms"]:
                    candidates.append(entry)
    except RecordingSourcesError:
        raise
    except (OSError, csv.Error, UnicodeDecodeError):
        raise RecordingSourcesError("Unreadable Play Activity CSV") from None
    return candidates


def _find_optional_single(root: Path, filename: str) -> Path | None:
    matches: list[Path] = []
    for current, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files):
            if name == filename:
                matches.append(Path(current) / name)
    return matches[0] if len(matches) == 1 else None


def _split_history_description(value: Any) -> tuple[str, str] | None:
    text = _clean_text(value)
    if not text or text.count(" - ") != 1:
        return None
    artist_raw, title_raw = text.split(" - ", 1)
    artist = _clean_text(artist_raw)
    title = _clean_text(title_raw)
    if not artist or not title:
        return None
    return artist, title


def _history_candidates(
    path: Path, description_column: str, source: str
) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            fields = reader.fieldnames or []
            if description_column not in fields:
                return []
            for row in reader:
                parts = _split_history_description(row.get(description_column))
                if parts is None:
                    continue
                artist, title = parts
                entry = _candidate(title=title, artist=artist, source=source)
                if entry is not None:
                    candidates.append(entry)
    except (OSError, csv.Error, UnicodeDecodeError):
        return candidates
    return candidates


def _dedupe(candidates: list[dict[str, Any]]) -> list[dict[str, Any]]:
    seen: set[tuple[Any, ...]] = set()
    result: list[dict[str, Any]] = []
    for entry in candidates:
        key = tuple(entry[name] for name in CANDIDATE_KEYS)
        if key in seen:
            continue
        seen.add(key)
        result.append(entry)
    return result


def load_candidates(root: str | os.PathLike[str]) -> list[dict[str, Any]]:
    """Extract candidates from an extracted Apple export root (read-only)."""
    root_path = Path(root)
    if not root_path.is_dir():
        raise RecordingSourcesError("Export root is not a readable directory")

    candidates: list[dict[str, Any]] = []
    tracks_path = _find_single(root_path, TRACKS_ZIP)
    if tracks_path is not None:
        candidates.extend(_library_tracks(_load_json_zip(tracks_path)))
    import_path = _find_single(root_path, IMPORT_TRACKS_ZIP)
    if import_path is not None:
        candidates.extend(_import_tracks(_load_json_zip(import_path)))
    activity_path = _find_single(root_path, PLAY_ACTIVITY_CSV)
    if activity_path is not None:
        candidates.extend(_play_activity(activity_path))
    for filename, column, source in (
        (
            DAILY_TRACKS_CSV,
            "Track Description",
            SOURCE_DAILY_TRACKS_HISTORY,
        ),
        (
            TRACK_PLAY_HISTORY_CSV,
            "Track Name",
            SOURCE_TRACK_PLAY_HISTORY,
        ),
        (
            RECENTLY_PLAYED_TRACKS_CSV,
            "Track Description",
            SOURCE_RECENTLY_PLAYED_TRACKS,
        ),
        (FAVORITES_CSV, "Item Description", SOURCE_FAVORITES_HISTORY),
    ):
        history_path = _find_optional_single(root_path, filename)
        if history_path is not None:
            candidates.extend(
                _history_candidates(history_path, column, source)
            )
    return _dedupe(candidates)


def load_album_metadata(root: str | os.PathLike[str]) -> list[dict[str, Any]]:
    """Extract optional album-container artist metadata (read-only).

    Only ``ALBUM`` containers with a single ``Artist - Album`` description
    delimiter are extracted; the raw ``Artists`` field is retained so the
    resolver can reject multi-artist/compilation-shaped containers. All fields
    are cleaned, deduplicated, and malformed optional input degrades to ``[]``.
    """
    root_path = Path(root)
    if not root_path.is_dir():
        raise RecordingSourcesError("Export root is not a readable directory")
    path = _find_optional_single(root_path, CONTAINER_DETAILS_CSV)
    if path is None:
        return []
    records: list[dict[str, Any]] = []
    seen: set[tuple[str, str, str | None]] = set()
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            fields = reader.fieldnames or []
            if (
                "Container Type" not in fields
                or "Container Description" not in fields
            ):
                return []
            for row in reader:
                container_type = _clean_text(row.get("Container Type"))
                if container_type is None or container_type.upper() != "ALBUM":
                    continue
                description = _clean_text(row.get("Container Description"))
                if not description or " - " not in description:
                    continue
                artist_raw, album_raw = description.split(" - ", 1)
                artist = _clean_text(artist_raw)
                album = _clean_text(album_raw)
                if not artist or not album:
                    continue
                artists = _clean_text(row.get("Artists"))
                key = (album, artist, artists)
                if key in seen:
                    continue
                seen.add(key)
                records.append(
                    {
                        "album": album,
                        "artist": artist,
                        "artists": artists,
                        "source": SOURCE_CONTAINER_DETAILS_ALBUM,
                    }
                )
    except (OSError, csv.Error, UnicodeDecodeError):
        return []
    return records


def _load_music_snapshot(path: Path) -> list[dict[str, Any]]:
    payload = _load_json_file(path)
    if not isinstance(payload, dict):
        raise RecordingSourcesError("Music snapshot must be a JSON object")
    if (
        isinstance(payload.get("schemaVersion"), bool)
        or payload.get("schemaVersion") != MUSIC_SNAPSHOT_VERSION
    ):
        raise RecordingSourcesError("Unsupported Music snapshot schemaVersion")
    tracks = payload.get("tracks")
    if not isinstance(tracks, list):
        raise RecordingSourcesError("Music snapshot tracks must be a list")
    candidates: list[dict[str, Any]] = []
    for raw in tracks:
        if not isinstance(raw, dict):
            raise RecordingSourcesError("Music snapshot tracks must be objects")
        title = raw.get("title")
        if title is not None and not isinstance(title, str):
            raise RecordingSourcesError("Invalid Music snapshot track field")
        if _clean_text(title) is None:
            continue
        for field in ("artist", "album", "genre"):
            value = raw.get(field)
            if value is not None and not isinstance(value, str):
                raise RecordingSourcesError("Invalid Music snapshot track field")
        duration = raw.get("durationMs")
        if (
            duration is not None
            and (
                isinstance(duration, bool)
                or not isinstance(duration, int)
                or duration < 0
            )
        ):
            raise RecordingSourcesError("Invalid Music snapshot track field")
        entry = _candidate(
            title=title,
            artist=raw.get("artist"),
            album=raw.get("album"),
            genre=raw.get("genre"),
            duration_ms=duration,
            source=SOURCE_MUSIC_LIBRARY,
        )
        if entry is not None:
            candidates.append(entry)
    return candidates


def _load_itunes_cache(path: Path) -> list[dict[str, Any]]:
    payload = _load_json_file(path)
    if not isinstance(payload, dict):
        raise RecordingSourcesError("iTunes cache must be a JSON object")
    if (
        isinstance(payload.get("schemaVersion"), bool)
        or payload.get("schemaVersion") != ITUNES_CACHE_VERSION
        or payload.get("provider") != ITUNES_PROVIDER
        or not isinstance(payload.get("entries"), dict)
    ):
        raise RecordingSourcesError("Unsupported iTunes cache schema or payload")

    candidates: list[dict[str, Any]] = []
    for key, raw in payload["entries"].items():
        if not isinstance(key, str) or not isinstance(raw, dict):
            continue
        if (
            raw.get("provider") != ITUNES_PROVIDER
            or not isinstance(raw.get("scope"), str)
            or raw["scope"].strip().lower() != "us"
        ):
            continue
        if raw.get("status") != "ok":
            continue
        cid = _catalog_id(raw.get("catalogId"))
        if cid is None or key != f"{ITUNES_PROVIDER}:us:{cid}":
            continue
        attributes = raw.get("attributes")
        if not isinstance(attributes, dict):
            continue
        if (
            _catalog_id(attributes.get("trackId")) != cid
            or attributes.get("kind") != "song"
            or attributes.get("country") != "USA"
        ):
            continue
        if (
            _clean_text(attributes.get("trackName")) is None
            or _clean_text(attributes.get("artistName")) is None
        ):
            continue
        duration = attributes.get("trackTimeMillis")
        if isinstance(duration, bool) or not isinstance(duration, int) or duration <= 0:
            continue
        entry = _candidate(
            title=attributes.get("trackName"),
            artist=attributes.get("artistName"),
            album=attributes.get("collectionName"),
            genre=attributes.get("primaryGenreName"),
            duration_ms=duration,
            isrc=attributes.get("isrc"),
            catalog_id=cid,
            source=SOURCE_ITUNES_LOOKUP_US,
        )
        if entry is not None:
            candidates.append(entry)
    return candidates


def load_supplemental(
    music_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
) -> list[dict[str, Any]]:
    """Extract candidates from optional trusted local supplemental metadata."""
    candidates: list[dict[str, Any]] = []
    if music_path is not None:
        candidates.extend(_load_music_snapshot(Path(music_path)))
    if itunes_cache is not None:
        candidates.extend(_load_itunes_cache(Path(itunes_cache)))
    return _dedupe(candidates)


__all__ = [
    "CANDIDATE_KEYS",
    "CONTAINER_DETAILS_CSV",
    "DAILY_TRACKS_CSV",
    "FAVORITES_CSV",
    "RECENTLY_PLAYED_TRACKS_CSV",
    "SOURCE_CONTAINER_DETAILS_ALBUM",
    "SOURCE_DAILY_TRACKS_HISTORY",
    "SOURCE_FAVORITES_HISTORY",
    "SOURCE_IMPORT_TRACKS",
    "SOURCE_ITUNES_LOOKUP_US",
    "SOURCE_LIBRARY_TRACKS",
    "SOURCE_MUSIC_LIBRARY",
    "SOURCE_PLAY_ACTIVITY",
    "SOURCE_RECENTLY_PLAYED_TRACKS",
    "SOURCE_TRACK_PLAY_HISTORY",
    "TRACK_PLAY_HISTORY_CSV",
    "RecordingSourcesError",
    "load_album_metadata",
    "load_candidates",
    "load_supplemental",
]
