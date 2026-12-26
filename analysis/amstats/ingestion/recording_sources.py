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
import sys
import unicodedata
import zipfile
from collections.abc import Iterable, Mapping
from functools import lru_cache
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


@lru_cache(maxsize=65536)
def _clean_text_cached(value: str) -> str | None:
    if not value:
        return None
    if not value.isascii():
        value = unicodedata.normalize("NFC", value)
    text = " ".join(value.split())
    return text or None


def _clean_text(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    return _clean_text_cached(value)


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
    return {
        "title": clean_title,
        "artist": _clean_text(artist),
        "album": _clean_text(album),
        "genre": _trusted_genre(genre),
        "duration_ms": _nonnegative_int(duration_ms),
        "isrc": _canonical_isrc(isrc),
        "catalog_id": _catalog_id(catalog_id),
        "source": source,
    }


def _find_matches(root: Path, filename: str) -> list[Path]:
    matches: list[Path] = []
    for current, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files):
            if name == filename:
                matches.append(Path(current) / name)
    return matches


def _find_single(root: Path, filename: str) -> Path | None:
    matches = _find_matches(root, filename)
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


_MISSING = object()


def _prepare_provided_activity_rows(
    rows: Any,
) -> tuple[list[str], Iterable[Any]]:
    """Accept pre-parsed rows as header+rows, dict rows, or a header/rows mapping."""
    if isinstance(rows, Mapping):
        header_raw = rows.get("header")
        if header_raw is None:
            header_raw = rows.get("columns")
        if header_raw is None:
            header_raw = rows.get("fieldnames")
        data = rows.get("rows")
        if header_raw is None or data is None:
            raise RecordingSourcesError("Invalid pre-parsed Play Activity rows")
        return [str(name) for name in header_raw], iter(data)
    if (
        not isinstance(rows, (list, tuple))
        and hasattr(rows, "columns")
        and hasattr(rows, "iter_rows")
    ):
        return [str(name) for name in rows.columns], rows.iter_rows()
    iterator = iter(rows)
    try:
        first = next(iterator)
    except StopIteration:
        return [], iter(())
    if isinstance(first, Mapping):
        header = [str(name) for name in first.keys()]
        from itertools import chain

        return header, chain((first,), iterator)
    return [str(name) for name in first], iterator


def _normalized_activity_rows(header: list[str], rows: Iterable[Any]) -> Iterable[list[Any]]:
    width = len(header)
    for row_number, row in enumerate(rows, start=2):
        if isinstance(row, Mapping):
            yield [
                "" if row.get(name) is None else str(row.get(name))
                for name in header
            ]
            continue
        if type(row) is list and len(row) == width:
            if set(map(type, row)) <= {str}:
                yield row
                continue
        elif not isinstance(row, (list, tuple)):
            row = list(row)
        if len(row) != width:
            raise RecordingSourcesError(
                f"Malformed Play Activity CSV row {row_number}"
            )
        yield [value if isinstance(value, str) else ("" if value is None else str(value)) for value in row]


def _play_activity(
    path: Path | None, activity_rows: Any = None
) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    provided = activity_rows is not None
    dataframe_rows = (
        provided
        and not isinstance(activity_rows, Mapping)
        and not isinstance(activity_rows, (list, tuple))
        and hasattr(activity_rows, "columns")
        and hasattr(activity_rows, "iter_rows")
    )
    handle = None
    try:
        if activity_rows is None:
            if path is None:
                raise RecordingSourcesError("Play Activity CSV path is missing")
            handle = open(path, "r", encoding="utf-8-sig", newline="")
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                raise RecordingSourcesError("Play Activity CSV is empty") from None
            if len(set(header)) != len(header):
                raise RecordingSourcesError("Play Activity CSV has duplicate columns")
            row_source: Iterable[Any] = reader
        else:
            header, row_source = _prepare_provided_activity_rows(activity_rows)
            if not header:
                raise RecordingSourcesError("Play Activity CSV is empty")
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
        candidate_cache: dict[tuple[str, str, str], dict[str, Any] | None] = {}
        seen: set[tuple[Any, ...]] = set()

        def consume_rows(rows: Iterable[Any]) -> None:
            for row_number, row in enumerate(rows, start=2):
                if not provided and len(row) != width:
                    raise RecordingSourcesError(
                        f"Malformed Play Activity CSV row {reader.line_num}"
                    )
                if i_event is not None and row[i_event].strip() != "PLAY_END":
                    continue
                if row[i_item].strip() != "ITUNES_STORE_CONTENT":
                    continue
                if row[i_media].strip() != "AUDIO":
                    continue
                title_raw = row[i_title]
                album_raw = row[i_album]
                duration_raw = row[i_duration]
                cache_key = (title_raw, album_raw, duration_raw)
                entry = candidate_cache.get(cache_key, _MISSING)
                if entry is _MISSING:
                    entry = _candidate(
                        title=title_raw,
                        artist=None,
                        album=album_raw,
                        genre=None,
                        duration_ms=duration_raw,
                        source=SOURCE_PLAY_ACTIVITY,
                    )
                    if entry is not None and not entry["duration_ms"]:
                        entry = None
                    candidate_cache[cache_key] = entry
                if entry is None:
                    continue
                dedupe_key = (
                    entry["title"],
                    entry["album"],
                    entry["duration_ms"],
                )
                if dedupe_key in seen:
                    continue
                seen.add(dedupe_key)
                candidates.append(entry)

        if dataframe_rows:
            pl = sys.modules.get("polars")
            frame_columns = set(getattr(activity_rows, "columns", ()))
            if (
                pl is not None
                and hasattr(activity_rows, "filter")
                and "Event Type" in frame_columns
            ):
                try:
                    frame = activity_rows
                    title_col = "Song Name"
                    album_col = "Album Name"
                    duration_col = "Media Duration In Milliseconds"
                    selected = frame.select(
                        [
                            "Event Type",
                            "Item Type",
                            "Media Type",
                            title_col,
                            album_col,
                            duration_col,
                        ]
                    ).filter(
                        (pl.col("Event Type").str.strip_chars() == "PLAY_END")
                        & (
                            pl.col("Item Type").str.strip_chars()
                            == "ITUNES_STORE_CONTENT"
                        )
                        & (pl.col("Media Type").str.strip_chars() == "AUDIO")
                    )
                    for title_raw, album_raw, duration_raw in selected.select(
                        [title_col, album_col, duration_col]
                    ).unique(maintain_order=True).iter_rows():
                        row = (title_raw, album_raw, duration_raw)
                        cache_key = row
                        entry = candidate_cache.get(cache_key, _MISSING)
                        if entry is _MISSING:
                            entry = _candidate(
                                title=title_raw,
                                artist=None,
                                album=album_raw,
                                genre=None,
                                duration_ms=duration_raw,
                                source=SOURCE_PLAY_ACTIVITY,
                            )
                            if entry is not None and not entry["duration_ms"]:
                                entry = None
                            candidate_cache[cache_key] = entry
                        if entry is None:
                            continue
                        dedupe_key = (
                            entry["title"],
                            entry["album"],
                            entry["duration_ms"],
                        )
                        if dedupe_key in seen:
                            continue
                        seen.add(dedupe_key)
                        candidates.append(entry)
                    return candidates
                except Exception:
                    pass
            consume_rows(activity_rows.iter_rows())
            return candidates

        if provided:
            row_source = _normalized_activity_rows(header, row_source)
        consume_rows(row_source)
    except RecordingSourcesError:
        raise
    except (OSError, csv.Error, UnicodeDecodeError):
        raise RecordingSourcesError("Unreadable Play Activity CSV") from None
    finally:
        if handle is not None:
            handle.close()
    return candidates


def _find_optional_single(root: Path, filename: str) -> Path | None:
    matches = _find_matches(root, filename)
    return matches[0] if len(matches) == 1 else None


def _split_history_description(value: Any) -> tuple[str, str] | None:
    text = _clean_text(value)
    if not text or text.count(" - ") != 1:
        return None
    artist_raw, title_raw = text.split(" - ", 1)
    artist = artist_raw.strip()
    title = title_raw.strip()
    if not artist or not title:
        return None
    return artist, title


def _load_history_rows_polars(path: Path, description_column: str) -> Any | None:
    pl = sys.modules.get("polars")
    if pl is None:
        return None
    try:
        with open(path, "rb") as raw_handle:
            while True:
                chunk = raw_handle.read(1 << 20)
                if not chunk:
                    break
                if b"\r" in chunk:
                    return None
    except OSError:
        return None
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except (StopIteration, csv.Error, UnicodeDecodeError):
                return None
    except (OSError, UnicodeError):
        return None
    if len(set(header)) != len(header) or description_column not in header:
        return None
    try:
        frame = pl.read_csv(
            path,
            columns=[description_column],
            schema_overrides={description_column: pl.String},
            infer_schema=False,
            empty_string_is_null=False,
            encoding="utf8",
        )
    except Exception:
        return None
    if list(frame.columns) != [description_column]:
        return None
    return frame


def _history_candidates(
    path: Path,
    description_column: str,
    source: str,
    *,
    frame: Any | None = None,
) -> list[dict[str, Any]]:
    candidates: list[dict[str, Any]] = []
    seen: set[tuple[str, str, str]] = set()
    if frame is not None and description_column in getattr(frame, "columns", ()):
        try:
            values = frame.get_column(description_column).unique(maintain_order=True).to_list()
        except Exception:
            values = None
        if values is not None:
            for value in values:
                parts = _split_history_description(value)
                if parts is None:
                    continue
                artist, title = parts
                key = (title, artist, source)
                if key in seen:
                    continue
                seen.add(key)
                entry = _candidate(title=title, artist=artist, source=source)
                if entry is not None:
                    candidates.append(entry)
            return candidates
    polars_frame = _load_history_rows_polars(path, description_column)
    if polars_frame is not None:
        values = polars_frame.get_column(description_column).to_list()
        for value in values:
            parts = _split_history_description(value)
            if parts is None:
                continue
            artist, title = parts
            key = (title, artist, source)
            if key in seen:
                continue
            seen.add(key)
            entry = _candidate(title=title, artist=artist, source=source)
            if entry is not None:
                candidates.append(entry)
        return candidates
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                return []
            index: dict[str, int] = {}
            for position, name in enumerate(header):
                index[name] = position
            idx = index.get(description_column)
            if idx is None:
                return []
            for row in reader:
                if idx >= len(row):
                    continue
                parts = _split_history_description(row[idx])
                if parts is None:
                    continue
                artist, title = parts
                key = (title, artist, source)
                if key in seen:
                    continue
                seen.add(key)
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
        key = (
            entry["title"],
            entry["artist"],
            entry["album"],
            entry["genre"],
            entry["duration_ms"],
            entry["isrc"],
            entry["catalog_id"],
            entry["source"],
        )
        if key in seen:
            continue
        seen.add(key)
        result.append(entry)
    return result


def load_candidates(
    root: str | os.PathLike[str],
    *,
    tracks: list[Any] | None = None,
    activity_rows: Any = None,
    file_hashes: Any = None,
    daily_tracks_df: Any | None = None,
) -> list[dict[str, Any]]:
    """Extract candidates from an extracted Apple export root (read-only).

    Optional pre-parsed ``tracks`` (Library Tracks JSON list),
    ``activity_rows`` (Play Activity rows or dataframe), and
    ``daily_tracks_df`` skip re-reading those source files.
    ``file_hashes`` is accepted for shared-pipeline callers and does not alter
    extracted facts.
    """
    root_path = Path(root)
    if not root_path.is_dir():
        raise RecordingSourcesError("Export root is not a readable directory")

    candidates: list[dict[str, Any]] = []
    if tracks is None:
        tracks_path = _find_single(root_path, TRACKS_ZIP)
        if tracks_path is not None:
            candidates.extend(_library_tracks(_load_json_zip(tracks_path)))
    else:
        if not isinstance(tracks, (list, tuple)):
            raise RecordingSourcesError("Library tracks JSON must be a top-level list")
        candidates.extend(_library_tracks(list(tracks)))
    import_path = _find_single(root_path, IMPORT_TRACKS_ZIP)
    if import_path is not None:
        candidates.extend(_import_tracks(_load_json_zip(import_path)))
    if activity_rows is not None:
        candidates.extend(_play_activity(None, activity_rows=activity_rows))
    else:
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
            history_frame = (
                daily_tracks_df
                if filename == DAILY_TRACKS_CSV and daily_tracks_df is not None
                else None
            )
            candidates.extend(
                _history_candidates(
                    history_path, column, source, frame=history_frame
                )
            )
    return _dedupe(candidates)


def load_album_metadata(
    root: str | os.PathLike[str],
    *,
    tracks: list[Any] | None = None,
    activity_rows: Any = None,
    file_hashes: Any = None,
) -> list[dict[str, Any]]:
    """Extract optional album-container artist metadata (read-only).

    Only ``ALBUM`` containers with a single ``Artist - Album`` description
    delimiter are extracted; the raw ``Artists`` field is retained so the
    resolver can reject multi-artist/compilation-shaped containers. All fields
    are cleaned, deduplicated, and malformed optional input degrades to ``[]``.
    Optional pre-parsed ``tracks``/``activity_rows``/``file_hashes`` are
    accepted for shared-pipeline callers.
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
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                return []
            index: dict[str, int] = {}
            for position, name in enumerate(header):
                index[name] = position
            i_type = index.get("Container Type")
            i_desc = index.get("Container Description")
            if i_type is None or i_desc is None:
                return []
            i_artists = index.get("Artists")
            for row in reader:
                row_len = len(row)
                container_type = _clean_text(
                    row[i_type] if i_type < row_len else None
                )
                if container_type is None or container_type.upper() != "ALBUM":
                    continue
                description = _clean_text(
                    row[i_desc] if i_desc < row_len else None
                )
                if not description or " - " not in description:
                    continue
                artist_raw, album_raw = description.split(" - ", 1)
                artist = artist_raw.strip()
                album = album_raw.strip()
                if not artist or not album:
                    continue
                artists = (
                    _clean_text(row[i_artists] if i_artists < row_len else None)
                    if i_artists is not None
                    else None
                )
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
