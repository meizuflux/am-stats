#!/usr/bin/env python3
"""Aggregate library insights from an offline Apple Music export.

Reads the local export read-only and writes a private schemaVersion 1 JSON
summary (0600, atomic replace) under analysis/local/ by default. Uses standard
library plus local analysis helpers (library, private_io, dashboard). No network
access is used.
Stdout prints aggregate counts and diagnostics only; never titles, names, IDs,
or row values.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import os
import re
import sys
import zipfile
from collections import Counter, defaultdict
from collections.abc import Iterable, Mapping
from operator import itemgetter
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any

from amstats.reports import dashboard  # noqa: E402
from amstats.reports import library_extended  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.storage import private_io  # noqa: E402

SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/library_insights.json"

ALBUMS_ZIP = "Apple Music Library Albums.json.zip"
ARTISTS_ZIP = "Apple Music Library Artists.json.zip"
IMPORT_TRACKS_ZIP = "Apple Music Library Import Tracks.json.zip"
IMPORT_PLAYLISTS_ZIP = "Apple Music Library Import Playlists.json.zip"
ACTIVITY_ZIP = "Apple Music Library Activity.json.zip"
FAVORITES_CSV = "Apple Music - Favorites.csv"
PLAY_ACTIVITY_CSV = library.PLAY_ACTIVITY_CSV

KNOWN_FILES = (
    library.TRACKS_ZIP,
    ALBUMS_ZIP,
    ARTISTS_ZIP,
    library.PLAYLISTS_ZIP,
    IMPORT_TRACKS_ZIP,
    IMPORT_PLAYLISTS_ZIP,
    ACTIVITY_ZIP,
    FAVORITES_CSV,
    PLAY_ACTIVITY_CSV,
)

PLAY_ACTIVITY_REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Song Name",
    "Album Name",
)
PLAY_ACTIVITY_SUMMARY_VERSION = 1
POLARS_ACTIVITY_MIN_BYTES = 1 << 20
MISSING_PLAY_ACTIVITY_LIMITATION = (
    "Play Activity CSV file is missing; listening totals are zero."
)
EMPTY_PLAY_ACTIVITY_LIMITATION = (
    "Play Activity CSV file is empty; listening totals are zero."
)
MISSING_PLAY_ACTIVITY_COLUMNS_LIMITATION = (
    "Play Activity CSV file is missing required columns; listening totals are zero."
)
UNREADABLE_PLAY_ACTIVITY_LIMITATION = (
    "Play Activity CSV file is unreadable; listening totals are zero."
)
LISTENING_LIMITATION = (
    "Listening: only AUDIO PLAY_END rows with positive integer Play Duration "
    "Milliseconds and a valid local date are included; ambiguous exact "
    "title+album matches and unmatched rows are classified as notInLibraryMs."
)
TOP_LIST_LIMIT = 5
TOP_PLAYTIME_PLAYLIST_LIMIT = 10
DEFAULT_TOP_ARTISTS = 10
KNOWN_TRANSACTION_TYPES = frozenset(
    {
        "addItems",
        "deleteItems",
        "addContainer",
        "addContainers",
        "subscribeToPlaylist",
        "deleteContainer",
        "updateItems",
        "updateContainer",
        "updatePlaylist",
    }
)


class InsightsError(Exception):
    """Safe, aggregate-only CLI error."""


# ---------------------------------------------------------------------------
# Generic parsing helpers


def parse_datetime(value: Any) -> dt.datetime | None:
    """Parse common Apple export date formats into a UTC-aware datetime.

    Supports ISO-8601 strings with Z/offset (fractional seconds allowed),
    date-only strings, several space-separated forms, and numeric Unix epochs
    in seconds/milliseconds/microseconds. Naive datetimes are treated as UTC.
    Returns None for blanks, booleans, and invalid values.
    """
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float, Decimal)):
        return _from_epoch(value)

    text = str(value).strip()
    if not text:
        return None
    if re.fullmatch(r"-?\d+(?:\.\d+)?", text):
        if re.fullmatch(r"\d{8}", text):
            try:
                parsed_date = dt.datetime.strptime(text, "%Y%m%d")
                return parsed_date.replace(tzinfo=dt.timezone.utc)
            except ValueError:
                pass
        return _from_epoch(text)

    candidate = text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
    parsed = _parse_iso(candidate)
    if parsed is not None:
        return parsed

    fallback_formats = (
        "%Y-%m-%d %H:%M:%S %z",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%dT%H:%M:%S %z",
        "%Y/%m/%d %H:%M:%S",
        "%Y/%m/%d",
        "%m/%d/%Y %H:%M:%S",
        "%m/%d/%Y",
        "%Y-%m-%d",
    )
    for fmt in fallback_formats:
        try:
            parsed_date = dt.datetime.strptime(text, fmt)
        except ValueError:
            continue
        return _as_utc(parsed_date)
    return None


def _parse_iso(text: str) -> dt.datetime | None:
    try:
        parsed = dt.datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None
    return _as_utc(parsed)


def _as_utc(parsed: dt.datetime) -> dt.datetime:
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _from_epoch(value: Any) -> dt.datetime | None:
    try:
        number = Decimal(str(value).strip())
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite():
        return None
    magnitude = abs(number)
    if magnitude >= Decimal("1e17"):
        seconds = number / Decimal("1e9")
    elif magnitude >= Decimal("1e14"):
        seconds = number / Decimal("1e6")
    elif magnitude >= Decimal("1e11"):
        seconds = number / Decimal("1e3")
    else:
        seconds = number
    try:
        return dt.datetime.fromtimestamp(float(seconds), tz=dt.timezone.utc)
    except (OverflowError, OSError, ValueError):
        return None


def iso_utc(parsed: dt.datetime | None) -> str | None:
    if parsed is None:
        return None
    return parsed.astimezone(dt.timezone.utc).isoformat().replace("+00:00", "Z")


def date_utc(parsed: dt.datetime | None) -> str | None:
    if parsed is None:
        return None
    return parsed.astimezone(dt.timezone.utc).date().isoformat()


def normalize_bool(value: Any) -> bool:
    if value is True:
        return True
    if isinstance(value, (int, float, Decimal)) and not isinstance(value, bool):
        return value == 1
    if isinstance(value, str):
        return value.strip().casefold() in {"true", "1", "yes", "y"}
    return False


def clean_text(value: Any) -> str:
    return library.clean_display(value)


def sorted_counts(counter: Counter[str], key_name: str) -> list[dict[str, Any]]:
    return [
        {key_name: key, "count": count}
        for key, count in sorted(counter.items(), key=lambda item: (-item[1], item[0]))
    ]


def sorted_key_counts(counter: Counter[str], key_name: str) -> list[dict[str, Any]]:
    return [
        {key_name: key, "count": counter[key]}
        for key in sorted(counter)
    ]


def list_len(value: Any) -> int:
    if isinstance(value, (list, tuple)):
        return len(value)
    if isinstance(value, str):
        return len([part for part in value.split(",") if part.strip()])
    return 0


# ---------------------------------------------------------------------------
# Export discovery and safe readers


def locate_export(input_path: str | os.PathLike[str]) -> Path:
    """Locate an export directory tolerating partial or empty exports."""
    root = Path(input_path)
    if not root.exists():
        raise InsightsError("Input path does not exist")
    if root.is_file():
        root = root.parent

    def has_any_known_file(path: Path) -> bool:
        return any((path / name).is_file() for name in KNOWN_FILES)

    if has_any_known_file(root):
        return root
    matches: list[Path] = []
    for current, dirs, _files in os.walk(root):
        dirs.sort()
        candidate = Path(current)
        if has_any_known_file(candidate):
            matches.append(candidate)
            dirs[:] = []
    if not matches:
        return root
    named = [path for path in matches if path.name == "Apple Music Activity"]
    if len(named) == 1:
        return named[0]
    matches.sort(key=lambda path: str(path))
    return matches[0]


def load_json_zip_or_file(path: Path, label: str, limitations: list[str]) -> list[dict[str, Any]]:
    """Load a JSON array from a zip (or sibling .json); empty on failure."""
    try:
        if path.is_file():
            data = library.load_json_zip(path)
        else:
            sibling = path.with_name(path.name[:-4]) if path.name.endswith(".zip") else path
            if not sibling.is_file():
                limitations.append(f"{label} file is missing; related counts are zero.")
                return []
            with open(sibling, "r", encoding="utf-8") as handle:
                data = json.load(handle)
    except (OSError, ValueError, zipfile.BadZipFile, json.JSONDecodeError, UnicodeDecodeError):
        limitations.append(f"{label} file is unreadable; related counts are zero.")
        return []
    if not isinstance(data, list):
        limitations.append(f"{label} file is not a JSON array; related counts are zero.")
        return []
    return [row for row in data if isinstance(row, dict)]


def load_favorites(path: Path, limitations: list[str]) -> list[dict[str, Any]]:
    if not path.is_file():
        limitations.append("Favorites CSV file is missing; favorites counts are zero.")
        return []
    needed = ("Favorite Type", "Preference", "Last Modified")
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                limitations.append("Favorites CSV file is empty; favorites counts are zero.")
                return []
            column_index: dict[str, int] = {}
            for index, name in enumerate(header):
                column_index[name] = index
            selected = [
                (name, column_index[name]) for name in needed if name in column_index
            ]
            rows: list[dict[str, Any]] = []
            for raw in reader:
                if not raw:
                    continue
                row: dict[str, Any] = {}
                length = len(raw)
                for name, index in selected:
                    row[name] = raw[index] if index < length else None
                rows.append(row)
            return rows
    except (OSError, csv.Error, UnicodeDecodeError):
        limitations.append("Favorites CSV file is unreadable; favorites counts are zero.")
        return []


# ---------------------------------------------------------------------------
# Section builders


def build_additions(
    tracks: list[dict[str, Any]],
    albums: list[dict[str, Any]],
    artists: list[dict[str, Any]],
    playlists: list[dict[str, Any]],
    limitations: list[str],
) -> dict[str, Any]:
    def collect(
        rows: list[dict[str, Any]],
        field: str,
        label: str,
    ) -> dict[str, Any]:
        years: Counter[str] = Counter()
        months: Counter[str] = Counter()
        parsed_times: list[dt.datetime] = []
        missing = 0
        for row in rows:
            parsed = parse_datetime(row.get(field))
            if parsed is None:
                missing += 1
                continue
            parsed_times.append(parsed)
            years[f"{parsed.year:04d}"] += 1
            months[f"{parsed.year:04d}-{parsed.month:02d}"] += 1
        if missing:
            limitations.append(
                f"{label}: {missing} row(s) had a missing or unparseable date and were omitted from additions timelines."
            )
        return {
            "years": sorted_key_counts(years, "year"),
            "months": sorted_key_counts(months, "month"),
            "earliest": iso_utc(min(parsed_times)) if parsed_times else None,
            "latest": iso_utc(max(parsed_times)) if parsed_times else None,
        }

    track_info = collect(tracks, "Date Added To Library", "Tracks")
    album_info = collect(albums, "Date Created In Library", "Albums")
    artist_info = collect(artists, "Date Created In Library", "Artists")
    playlist_info = collect(playlists, "Added Date", "Playlists")

    return {
        "tracksByYear": track_info["years"],
        "tracksByMonth": track_info["months"],
        "albumsByYear": album_info["years"],
        "albumsByMonth": album_info["months"],
        "artistsByYear": artist_info["years"],
        "playlistsByYear": playlist_info["years"],
        "playlistsByMonth": playlist_info["months"],
        "earliestTrackAdded": track_info["earliest"],
        "latestTrackAdded": track_info["latest"],
        "earliestAlbumAdded": album_info["earliest"],
        "latestAlbumAdded": album_info["latest"],
    }


def build_playlists(
    playlists: list[dict[str, Any]],
    tracks: list[dict[str, Any]],
    limitations: list[str],
    matched_key_ms: dict[tuple[str, str], int] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    identifier_map: dict[str, set[int]] = defaultdict(set)
    for index, track in enumerate(tracks):
        for field in (
            "Track Identifier",
            "Apple Music Track Identifier",
            "Purchased Track Identifier",
        ):
            identifier = library.canonical_id(track.get(field))
            if identifier:
                identifier_map[identifier].add(index)

    play_ms_by_key = matched_key_ms or {}
    types: Counter[str] = Counter()
    with_items = 0
    total_items = 0
    referenced: set[int] = set()
    largest_candidates: list[dict[str, Any]] = []
    playtime_candidates: list[dict[str, Any]] = []
    recent_candidates: list[tuple[dt.datetime, str, int, str]] = []
    favorite_playlists = 0
    unresolved_refs = 0

    for playlist in playlists:
        container_type = clean_text(playlist.get("Container Type")) or "unknown"
        types[container_type] += 1
        items = library.playlist_items(playlist)
        if items:
            with_items += 1
        total_items += len(items)
        resolved_indices: list[int] = []
        seen_indices: set[int] = set()
        for item in items:
            hits = identifier_map.get(item)
            if hits:
                referenced.update(hits)
                for hit in sorted(hits):
                    if hit not in seen_indices:
                        seen_indices.add(hit)
                        resolved_indices.append(hit)
            else:
                unresolved_refs += 1
        added = parse_datetime(playlist.get("Added Date"))
        last_played = parse_datetime(playlist.get("Last Played Date"))
        title = clean_text(playlist.get("Title")) or "Untitled"
        is_favorite = normalize_bool(playlist.get("Favorite Status - Playlist"))
        is_shared = normalize_bool(playlist.get("Playlist Is Shared"))
        if is_favorite:
            favorite_playlists += 1
        largest_candidates.append(
            {
                "title": title,
                "trackCount": len(items),
                "addedDate": iso_utc(added),
                "lastPlayedDate": iso_utc(last_played),
                "isFavorite": is_favorite,
                "isShared": is_shared,
                "_titleSort": title.casefold(),
            }
        )
        if container_type.casefold() != "folder" and resolved_indices:
            seen_keys: set[tuple[str, str]] = set()
            listened_ms = 0
            rep_track: dict[str, Any] | None = None
            rep_score: tuple[int, int] = (-1, -1)
            for track_index in resolved_indices:
                track = tracks[track_index]
                title_key = library.normalize_text(track.get("Title"))
                album_key = library.normalize_text(track.get("Album"))
                key = (title_key, album_key)
                track_ms = play_ms_by_key.get(key, 0) if (title_key and album_key) else 0
                if title_key and album_key and key not in seen_keys:
                    seen_keys.add(key)
                    listened_ms += track_ms
                rep_id = library.canonical_id(track.get("Apple Music Track Identifier"))
                has_metadata = bool(
                    rep_id or clean_text(track.get("Title")) or clean_text(track.get("Artist"))
                )
                score = (track_ms, 1 if rep_id else 0)
                if has_metadata and score > rep_score:
                    rep_score = score
                    rep_track = track
            if listened_ms > 0:
                entry: dict[str, Any] = {
                    "title": title,
                    "trackCount": len(items),
                    "addedDate": iso_utc(added),
                    "lastPlayedDate": iso_utc(last_played),
                    "isFavorite": is_favorite,
                    "isShared": is_shared,
                    "listenedMs": listened_ms,
                    "_titleSort": title.casefold(),
                }
                if rep_track is not None:
                    rep_song_id = library.canonical_id(
                        rep_track.get("Apple Music Track Identifier")
                    )
                    rep_title = clean_text(rep_track.get("Title"))
                    rep_artist = clean_text(rep_track.get("Artist"))
                    if rep_song_id:
                        entry["representativeSongID"] = rep_song_id
                    if rep_title:
                        entry["representativeTitle"] = rep_title
                    if rep_artist:
                        entry["representativeArtist"] = rep_artist
                playtime_candidates.append(entry)
        if added is not None:
            recent_candidates.append((added, title.casefold(), len(items), title))

    largest_candidates.sort(
        key=lambda item: (
            -item["trackCount"],
            item["_titleSort"],
            item["addedDate"] or "",
        )
    )
    largest = [
        {key: value for key, value in item.items() if key != "_titleSort"}
        for item in largest_candidates[:TOP_LIST_LIMIT]
    ]
    playtime_candidates.sort(
        key=lambda item: (
            -item["listenedMs"],
            item["_titleSort"],
            item["addedDate"] or "",
        )
    )
    top_by_play_time = [
        {key: value for key, value in item.items() if key != "_titleSort"}
        for item in playtime_candidates[:TOP_PLAYTIME_PLAYLIST_LIMIT]
    ]
    recent_candidates.sort(key=lambda item: (-item[0].timestamp(), item[1], item[3]))
    recently_added = [
        {
            "title": title,
            "addedDate": iso_utc(added),
            "trackCount": count,
        }
        for added, _folded, count, title in recent_candidates[:TOP_LIST_LIMIT]
    ]

    total = len(playlists)
    if unresolved_refs:
        limitations.append(
            f"Playlists: {unresolved_refs} item reference(s) did not resolve to a current library track."
        )
    playlist_only = sum(
        1 for track in tracks if library.is_explicit_true(track.get("Playlist Only Track"))
    )
    summary = {
        "playlistOnlyTracks": playlist_only,
        "favoritePlaylists": favorite_playlists,
        "tracksInPlaylists": len(referenced),
        "tracksInNoPlaylist": max(0, len(tracks) - len(referenced)),
        "playlistsWithItems": with_items,
        "playlistItemReferences": total_items,
    }
    section = {
        "total": total,
        "withItems": with_items,
        "totalItems": total_items,
        "averageItems": round(total_items / total, 4) if total else 0.0,
        "byType": sorted_counts(types, "type"),
        "largest": largest,
        "recentlyAdded": recently_added,
        "topByPlayTime": top_by_play_time,
    }
    return section, summary


def build_favorites(
    rows: list[dict[str, Any]], limitations: list[str]
) -> dict[str, Any]:
    by_type: Counter[str] = Counter()
    by_year: Counter[str] = Counter()
    by_month: Counter[str] = Counter()
    by_preference: Counter[str] = Counter()
    undated = 0
    for row in rows:
        favorite_type = clean_text(row.get("Favorite Type")) or "Unknown"
        preference = clean_text(row.get("Preference")) or "unknown"
        by_type[favorite_type] += 1
        by_preference[preference.upper()] += 1
        parsed = parse_datetime(row.get("Last Modified"))
        if parsed is None:
            undated += 1
        else:
            by_year[f"{parsed.year:04d}"] += 1
            by_month[f"{parsed.year:04d}-{parsed.month:02d}"] += 1
    if undated:
        limitations.append(
            f"Favorites: {undated} row(s) had a missing or unparseable Last Modified date and were omitted from byYear and byMonth."
        )
    return {
        "total": len(rows),
        "byType": sorted_counts(by_type, "type"),
        "byYear": sorted_key_counts(by_year, "year"),
        "byMonth": sorted_key_counts(by_month, "month"),
        "byPreference": sorted_counts(by_preference, "preference"),
    }


def build_activity(
    rows: list[dict[str, Any]], limitations: list[str]
) -> tuple[dict[str, Any], str | None]:
    by_year: dict[str, dict[str, int]] = {}
    by_month: dict[str, dict[str, int]] = {}
    transaction_types: Counter[str] = Counter()
    parsed_dates: list[dt.datetime] = []
    undated = 0
    added_tracks = removed_tracks = added_playlists = removed_playlists = 0

    def empty_bucket() -> dict[str, int]:
        return {
            "activityEvents": 0,
            "addedTracks": 0,
            "removedTracks": 0,
            "addedPlaylists": 0,
            "removedPlaylists": 0,
        }

    for row in rows:
        transaction_type = clean_text(row.get("Transaction Type")) or "unknown"
        transaction_types[transaction_type] += 1
        parsed = parse_datetime(row.get("Transaction Date"))
        if parsed is None:
            undated += 1
            year_key = None
            month_key = None
        else:
            parsed_dates.append(parsed)
            year_key = f"{parsed.year:04d}"
            month_key = f"{parsed.year:04d}-{parsed.month:02d}"
        if year_key is not None:
            by_year.setdefault(year_key, empty_bucket())["activityEvents"] += 1
        if month_key is not None:
            by_month.setdefault(month_key, empty_bucket())["activityEvents"] += 1

        delta = {
            "addedTracks": 0,
            "removedTracks": 0,
            "addedPlaylists": 0,
            "removedPlaylists": 0,
        }
        if transaction_type == "addItems":
            delta["addedTracks"] = list_len(row.get("Tracks")) + list_len(
                row.get("Track Identifiers")
            )
        elif transaction_type == "deleteItems":
            delta["removedTracks"] = list_len(row.get("Track Identifiers")) + list_len(
                row.get("Tracks")
            )
        elif transaction_type == "addContainer":
            delta["addedPlaylists"] = 1
        elif transaction_type == "addContainers":
            delta["addedPlaylists"] = list_len(row.get("Playlists"))
        elif transaction_type == "subscribeToPlaylist":
            delta["addedPlaylists"] = 1
        elif transaction_type == "deleteContainer":
            delta["removedPlaylists"] = 1

        added_tracks += delta["addedTracks"]
        removed_tracks += delta["removedTracks"]
        added_playlists += delta["addedPlaylists"]
        removed_playlists += delta["removedPlaylists"]
        if year_key is not None:
            bucket = by_year[year_key]
            for key, value in delta.items():
                bucket[key] += value
        if month_key is not None:
            bucket = by_month[month_key]
            for key, value in delta.items():
                bucket[key] += value

    if undated:
        limitations.append(
            f"Activity: {undated} transaction(s) had a missing or unparseable date; they are counted in transactionTypes and top-level totals but omitted from byYear/byMonth."
        )
    if added_tracks == 0 and removed_tracks == 0 and rows:
        unrecognized = any(
            transaction_type not in KNOWN_TRANSACTION_TYPES
            for transaction_type in transaction_types
        )
        if unrecognized:
            limitations.append(
                "Activity: track add/remove deltas were not derivable from the observed Transaction Type values; track deltas are zero."
            )

    first_date = date_utc(min(parsed_dates)) if parsed_dates else None
    last_date = date_utc(max(parsed_dates)) if parsed_dates else None
    section = {
        "byYear": [
            {"year": year, **by_year[year]} for year in sorted(by_year)
        ],
        "byMonth": [
            {"month": month, **by_month[month]} for month in sorted(by_month)
        ],
        "firstDate": first_date,
        "lastDate": last_date,
        "transactionTypes": sorted_counts(transaction_types, "type"),
        "addedTracks": added_tracks,
        "removedTracks": removed_tracks,
        "addedPlaylists": added_playlists,
        "removedPlaylists": removed_playlists,
    }
    return section, last_date


def _parse_local_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> dt.datetime | None:
    """Match dashboard.py inclusion rules for local event timestamps."""
    local_dt, status = dashboard.parse_local_event_start(timestamp_raw, offset_raw)
    return local_dt if status == "ok" else None


_MISSING = object()


def _activity_text(value: Any) -> str:
    if value is None:
        return ""
    return value if isinstance(value, str) else str(value)


def _csv_activity_cells(
    reader: Any, column_index: dict[str, int]
) -> Iterable[tuple[str, ...]]:
    indices = [column_index.get(name) for name in PLAY_ACTIVITY_REQUIRED_COLUMNS]
    if all(index is not None for index in indices):
        get = itemgetter(*indices)
        max_index = max(indices)  # type: ignore[type-var]
        padding = [""] * (max_index + 1)
        for raw in reader:
            if not raw:
                continue
            if len(raw) <= max_index:
                raw = raw + padding[: max_index + 1 - len(raw)]
            yield get(raw)
        return
    for raw in reader:
        if not raw:
            continue
        length = len(raw)
        yield tuple(
            raw[index] if index is not None and index < length else ""
            for index in indices
        )


def _mapping_activity_cells(rows: Iterable[Mapping[str, Any]]) -> Iterable[tuple[str, ...]]:
    names = PLAY_ACTIVITY_REQUIRED_COLUMNS
    for raw in rows:
        if not isinstance(raw, Mapping):
            raise TypeError("Play Activity row is not a mapping")
        yield (
            _activity_text(raw.get(names[0])),
            _activity_text(raw.get(names[1])),
            _activity_text(raw.get(names[2])),
            _activity_text(raw.get(names[3])),
            _activity_text(raw.get(names[4])),
            _activity_text(raw.get(names[5])),
            _activity_text(raw.get(names[6])),
        )


def _sequence_activity_cells(
    raw_rows: Iterable[Any], column_index: dict[str, int]
) -> Iterable[tuple[str, ...]]:
    names = PLAY_ACTIVITY_REQUIRED_COLUMNS
    indices = [column_index.get(name) for name in names]
    for raw in raw_rows:
        if not raw:
            continue
        length = len(raw)
        yield tuple(
            _activity_text(raw[index])
            if index is not None and index < length
            else ""
            for index in indices
        )


def _chain_first_row(
    first: Mapping[str, Any], rest: Iterable[Mapping[str, Any]]
) -> Iterable[Mapping[str, Any]]:
    yield first
    yield from rest


def _empty_play_activity_summary(
    track_count: int,
    listening_limitations: list[str],
    listening_allowed: bool = False,
) -> dict[str, Any]:
    return {
        "schemaVersion": PLAY_ACTIVITY_SUMMARY_VERSION,
        "listening": {
            "inLibraryMs": 0,
            "notInLibraryMs": 0,
            "ambiguousMs": 0,
            "unmatchedMs": 0,
            "includedRows": 0,
            "libraryMatchingRows": 0,
            "ambiguousRows": 0,
            "unmatchedRows": 0,
            "latestDate": None,
            "playedTracks": 0,
            "matchedKeyMs": [],
            "artistMs": {},
            "artistDisplay": {},
            "limitations": listening_limitations,
            "completed": listening_allowed,
        },
        "engagement": {
            "trackCount": track_count,
            "playCounts": [0] * track_count,
            "playMs": [0] * track_count,
            "lastPlayed": [None] * track_count,
            "genreListenMs": {},
        },
    }


def _summarize_activity_frame_fast(
    rows: Any,
    *,
    track_count: int,
    track_genre_ids: list[int],
    genre_ids: list[str],
    classification_by_key: dict[tuple[str, str], tuple[int, str]],
    key_to_track_indices: dict[tuple[str, str], list[int]],
    artist_display_source: dict[str, str],
    listening_limitations: list[str],
) -> dict[str, Any] | None:
    """Vectorized Polars aggregation for already-loaded Play Activity rows.

    Returns None for any CSV shape outside the strict fast-path contract so
    the stdlib-compatible Python loop handles every edge case unchanged.
    """
    if not hasattr(rows, "columns") or not hasattr(rows, "filter"):
        return None
    try:
        import polars as pl
    except ImportError:
        return None
    columns = list(rows.columns)
    if any(name not in columns for name in PLAY_ACTIVITY_REQUIRED_COLUMNS):
        return None
    frame = rows.select(list(PLAY_ACTIVITY_REQUIRED_COLUMNS))
    schema = getattr(frame, "schema", {})
    if any(str(dtype) != "String" for dtype in schema.values()):
        return None
    if frame.height == 0:
        listening_limitations.append(LISTENING_LIMITATION)
        return _empty_play_activity_summary(track_count, listening_limitations, True)
    frame = frame.filter(
        (pl.col("Event Type").str.strip_chars() == "PLAY_END")
        & (pl.col("Media Type").str.strip_chars() == "AUDIO")
    )
    if frame.height == 0:
        listening_limitations.append(LISTENING_LIMITATION)
        return _empty_play_activity_summary(track_count, listening_limitations, True)
    try:
        duration_text = pl.col("Play Duration Milliseconds").str.strip_chars()
        offset_text = pl.col("UTC Offset In Seconds").str.strip_chars()
        timestamp_text = pl.col("Event Start Timestamp").str.strip_chars()
        duration_ok = frame.select(
            duration_text.str.contains(r"^[0-9]+$").all()
        ).item()
        offset_ok = frame.select(
            offset_text.str.contains(r"^[+-]?[0-9]+$").all()
        ).item()
        timestamp_ok = frame.select(
            timestamp_text.str.contains(
                r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"
            ).all()
        ).item()
    except Exception:
        return None
    if not (duration_ok and offset_ok and timestamp_ok):
        return None
    frame = frame.with_columns(
        duration_text.cast(pl.Int64, strict=False).alias("_duration"),
        offset_text.cast(pl.Int64, strict=False).alias("_offset"),
        timestamp_text.alias("_ts_text"),
    )
    if (
        frame["_duration"].null_count() > 0
        or frame["_offset"].null_count() > 0
    ):
        return None
    max_offset = dashboard.MAX_ABS_OFFSET_SECONDS
    frame = frame.with_columns(
        pl.col("_ts_text")
        .str.strptime(pl.Datetime, "%Y-%m-%dT%H:%M:%SZ", strict=False)
        .alias("_parsed")
    ).with_columns(
        pl.when(
            (pl.col("_duration") > 0)
            & (pl.col("_offset").abs() <= max_offset)
            & pl.col("_parsed").is_not_null()
        )
        .then(
            (
                pl.col("_parsed") + pl.duration(seconds=pl.col("_offset"))
            ).dt.strftime("%Y-%m-%d")
        )
        .otherwise(None)
        .alias("_local_date"),
        pl.col("_ts_text").str.slice(0, 10).alias("_ts_date"),
    )
    pairs = (
        frame.select(["Song Name", "Album Name"])
        .unique(maintain_order=True)
        .with_row_index("_pair_id")
    )
    frame = frame.join(pairs, on=["Song Name", "Album Name"], how="left")
    pair_info: dict[int, tuple[tuple[str, str], int, str, list[int] | None]] = {}
    for record in pairs.iter_rows(named=True):
        song_key = library.normalize_text(record["Song Name"])
        album_key = library.normalize_text(record["Album Name"])
        key = (song_key, album_key)
        classification = classification_by_key.get(key)
        if classification is None:
            pair_info[record["_pair_id"]] = (key, 0, "", None)
        else:
            pair_info[record["_pair_id"]] = (
                key,
                classification[0],
                classification[1],
                key_to_track_indices.get(key),
            )
    in_library_ms = 0
    not_in_library_ms = 0
    ambiguous_ms = 0
    unmatched_ms = 0
    included_rows = 0
    library_matching_rows = 0
    ambiguous_rows = 0
    unmatched_rows = 0
    played_track_indices: set[int] = set()
    matched_key_ms: dict[tuple[str, str], int] = defaultdict(int)
    artist_ms: dict[str, int] = defaultdict(int)
    artist_display: dict[str, str] = {}
    latest_local_date: str | None = None
    play_counts = [0] * track_count
    play_ms = [0] * track_count
    last_played: list[str | None] = [None] * track_count
    genre_listen_ms = [0] * len(genre_ids)
    included = frame.filter(pl.col("_local_date").is_not_null())
    if included.height:
        latest_local_date = included.select(pl.col("_local_date").max()).item()
        grouped = included.group_by("_pair_id").agg(
            pl.len().alias("rows"),
            pl.col("_duration").sum().alias("ms"),
        )
        for record in grouped.iter_rows(named=True):
            key, status_code, status_artist, matches = pair_info[
                record["_pair_id"]
            ]
            rows_count = int(record["rows"])
            listen_ms = int(record["ms"])
            included_rows += rows_count
            if status_code == 0:
                unmatched_rows += rows_count
                unmatched_ms += listen_ms
                not_in_library_ms += listen_ms
            elif status_code == 1:
                library_matching_rows += rows_count
                in_library_ms += listen_ms
                if key[0] and key[1]:
                    matched_key_ms[key] += listen_ms
                if matches:
                    played_track_indices.update(matches)
                if status_artist:
                    artist_ms[status_artist] += listen_ms
                    if status_artist not in artist_display:
                        display = library.clean_display(
                            artist_display_source.get(status_artist)
                        )
                        if display:
                            artist_display[status_artist] = display
            else:
                ambiguous_rows += rows_count
                ambiguous_ms += listen_ms
                not_in_library_ms += listen_ms
    engaged = frame.filter(pl.col("_duration") > 0)
    matched_ids = [
        pair_id for pair_id, info in pair_info.items() if info[3]
    ]
    if engaged.height and matched_ids:
        match_counts = {
            pair_id: len(pair_info[pair_id][3] or ())
            for pair_id in matched_ids
        }
        engaged = engaged.filter(pl.col("_pair_id").is_in(matched_ids))
        engaged = engaged.with_columns(
            pl.col("_pair_id")
            .replace_strict(match_counts, default=1, return_dtype=pl.Int64)
            .alias("_match_count")
        ).with_columns(
            (pl.col("_duration") // pl.col("_match_count")).alias("_share")
        )
        engaged_groups = engaged.group_by("_pair_id").agg(
            pl.len().alias("rows"),
            pl.col("_duration").sum().alias("ms"),
            pl.col("_share").sum().alias("share"),
            pl.col("_ts_date").max().alias("last_date"),
        )
        for record in engaged_groups.iter_rows(named=True):
            _key, _status, _artist, matches = pair_info[record["_pair_id"]]
            assert matches
            rows_count = int(record["rows"])
            engage_ms = int(record["ms"])
            share = int(record["share"])
            date_str = record["last_date"]
            if len(matches) == 1:
                track_index = matches[0]
                play_counts[track_index] += rows_count
                play_ms[track_index] += engage_ms
                if date_str and (
                    last_played[track_index] is None
                    or date_str > last_played[track_index]
                ):
                    last_played[track_index] = date_str
                genre_listen_ms[track_genre_ids[track_index]] += engage_ms
            else:
                genres = {track_genre_ids[ti] for ti in matches}
                if len(genres) == 1:
                    genre_listen_ms[next(iter(genres))] += engage_ms
                for track_index in matches:
                    play_counts[track_index] += rows_count
                    play_ms[track_index] += share
                    if date_str and (
                        last_played[track_index] is None
                        or date_str > last_played[track_index]
                    ):
                        last_played[track_index] = date_str
    listening_limitations.append(LISTENING_LIMITATION)
    return {
        "schemaVersion": PLAY_ACTIVITY_SUMMARY_VERSION,
        "listening": {
            "inLibraryMs": in_library_ms,
            "notInLibraryMs": not_in_library_ms,
            "ambiguousMs": ambiguous_ms,
            "unmatchedMs": unmatched_ms,
            "includedRows": included_rows,
            "libraryMatchingRows": library_matching_rows,
            "ambiguousRows": ambiguous_rows,
            "unmatchedRows": unmatched_rows,
            "latestDate": latest_local_date,
            "playedTracks": len(played_track_indices),
            "matchedKeyMs": [
                [title_key, album_key, value]
                for (title_key, album_key), value in sorted(matched_key_ms.items())
            ],
            "artistMs": dict(artist_ms),
            "artistDisplay": artist_display,
            "limitations": listening_limitations,
            "completed": True,
        },
        "engagement": {
            "trackCount": track_count,
            "playCounts": play_counts,
            "playMs": play_ms,
            "lastPlayed": last_played,
            "genreListenMs": {
                genre_ids[index]: value
                for index, value in enumerate(genre_listen_ms)
                if value
            },
        },
    }


def summarize_play_activity(
    csv_path: str | os.PathLike[str] | None,
    tracks: list[dict[str, Any]],
    *,
    rows: Any | None = None,
) -> dict[str, Any]:
    """Aggregate Play Activity once for both listening totals and engagement.

    ``rows`` may be supplied instead of reading ``csv_path`` (mappings, a
    dataframe-like object with ``columns``, or a ``(header, row_sequences)``
    tuple), letting callers share already parsed rows without reopening the
    CSV.  The returned JSON-friendly summary is accepted by
    ``build_insights(play_activity=...)``: it contains ``listening`` (ms/row
    totals, latest local date, matched keys, artist totals, parse limitations)
    and ``engagement`` (per-track play counts/listened ms/last-played date and
    genre listen ms), both indexed against ``tracks``.
    """
    track_count = len(tracks)
    missing = _MISSING
    normalize_text = library.normalize_text
    clean_display = library.clean_display
    int_or_zero = library_extended._int_or_zero
    max_ms = library.MAX_STORABLE_DURATION_MS
    max_offset = dashboard.MAX_ABS_OFFSET_SECONDS

    norm_cache: dict[Any, str] = {}
    clean_cache: dict[Any, str] = {}

    def clean(value: Any) -> str:
        cached = clean_cache.get(value, missing)
        if cached is missing:
            cached = clean_display(value)
            clean_cache[value] = cached
        return cached

    track_genre_ids: list[int] = []
    genre_ids: list[str] = []
    genre_id_by_name: dict[str, int] = {}
    track_durations: list[int] = []
    key_to_track_indices: dict[tuple[str, str], list[int]] = defaultdict(list)
    by_key_candidates: dict[tuple[str, str], list[tuple[str, str]]] = defaultdict(list)
    artist_displays: dict[str, Counter[str]] = defaultdict(Counter)

    for idx, track in enumerate(tracks):
        title_raw = track.get("Title")
        album_raw = track.get("Album")
        genre_raw = track.get("Genre")
        artist_raw = track.get("Artist")
        genre = clean(genre_raw) or "Unknown"
        genre_id = genre_id_by_name.get(genre)
        if genre_id is None:
            genre_id = len(genre_ids)
            genre_id_by_name[genre] = genre_id
            genre_ids.append(genre)
        track_genre_ids.append(genre_id)
        track_durations.append(int_or_zero(track.get("Track Duration")))
        title_key = norm_cache.get(title_raw, missing)
        if title_key is missing:
            title_key = normalize_text(title_raw)
            norm_cache[title_raw] = title_key
        album_key = norm_cache.get(album_raw, missing)
        if album_key is missing:
            album_key = normalize_text(album_raw)
            norm_cache[album_raw] = album_key
        if title_key and album_key:
            key = (title_key, album_key)
            key_to_track_indices[key].append(idx)
            artist_key = norm_cache.get(artist_raw, missing)
            if artist_key is missing:
                artist_key = normalize_text(artist_raw)
                norm_cache[artist_raw] = artist_key
            genre_key = norm_cache.get(genre_raw, missing)
            if genre_key is missing:
                genre_key = normalize_text(genre_raw)
                norm_cache[genre_raw] = genre_key
            by_key_candidates[key].append((artist_key, genre_key))
            if artist_key:
                display = clean(artist_raw)
                if display:
                    artist_displays[artist_key][display] += 1

    classification_by_key: dict[tuple[str, str], tuple[int, str]] = {}
    for key, candidates in by_key_candidates.items():
        pairs = set(candidates)
        if len(pairs) == 1:
            artist_key, _genre_key = next(iter(pairs))
            classification_by_key[key] = (1, artist_key)
        else:
            classification_by_key[key] = (2, "")
    artist_display_source = {
        key: sorted(counts.items(), key=lambda item: (-item[1], item[0]))[0][0]
        for key, counts in artist_displays.items()
    }

    in_library_ms = 0
    not_in_library_ms = 0
    ambiguous_ms = 0
    unmatched_ms = 0
    included_rows = 0
    library_matching_rows = 0
    ambiguous_rows = 0
    unmatched_rows = 0
    played_track_indices: set[int] = set()
    matched_key_ms: dict[tuple[str, str], int] = defaultdict(int)
    artist_ms: dict[str, int] = defaultdict(int)
    artist_display: dict[str, str] = {}
    latest_local_date: str | None = None
    play_counts = [0] * track_count
    play_ms = [0] * track_count
    last_played: list[str | None] = [None] * track_count
    genre_listen_ms = [0] * len(genre_ids)
    row_key_cache: dict[
        tuple[str, str],
        tuple[tuple[str, str], int, str, list[int] | None],
    ] = {}
    date_iso_cache: dict[dt.date, str] = {}

    listening_limitations: list[str] = []
    listening_allowed = True
    completed = False
    handle = None
    cell_iter: Iterable[tuple[str, ...]]

    if rows is not None:
        fast_summary = _summarize_activity_frame_fast(
            rows,
            track_count=track_count,
            track_genre_ids=track_genre_ids,
            genre_ids=genre_ids,
            classification_by_key=classification_by_key,
            key_to_track_indices=key_to_track_indices,
            artist_display_source=artist_display_source,
            listening_limitations=listening_limitations,
        )
        if fast_summary is not None:
            return fast_summary

    if rows is None:
        path = Path(csv_path) if csv_path is not None else None
        if path is None or not path.is_file():
            listening_limitations.append(MISSING_PLAY_ACTIVITY_LIMITATION)
            return _empty_play_activity_summary(track_count, listening_limitations)
        with path.open("r", encoding="utf-8-sig", newline="") as header_handle:
            header_reader = csv.reader(header_handle)
            try:
                header = next(header_reader)
            except StopIteration:
                header = None
        if header is None:
            listening_limitations.append(EMPTY_PLAY_ACTIVITY_LIMITATION)
            return _empty_play_activity_summary(track_count, listening_limitations)
        column_index: dict[str, int] = {}
        for index, name in enumerate(header):
            column_index[name] = index
        if any(name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS):
            listening_allowed = False
            listening_limitations.append(MISSING_PLAY_ACTIVITY_COLUMNS_LIMITATION)
        use_polars = (
            listening_allowed
            and len(set(header)) == len(header)
            and path.stat().st_size >= POLARS_ACTIVITY_MIN_BYTES
        )
        polars_used = False
        if use_polars:
            try:
                import polars as pl

                frame = pl.read_csv(
                    path,
                    columns=list(PLAY_ACTIVITY_REQUIRED_COLUMNS),
                    infer_schema=False,
                ).fill_null("")
                # A superset filter is safe: Python still validates exact
                # stripped values while obviously unrelated events are skipped
                # before converting columns to Python lists.
                frame = frame.filter(
                    pl.col("Event Type").str.contains("PLAY_END", literal=True)
                    & pl.col("Media Type").str.contains("AUDIO", literal=True)
                )
                column_lists = [
                    frame[name].to_list() for name in PLAY_ACTIVITY_REQUIRED_COLUMNS
                ]
                cell_iter = zip(*column_lists)
                polars_used = True
            except Exception:
                polars_used = False
        if not polars_used:
            handle = path.open("r", encoding="utf-8-sig", newline="")
            try:
                reader = csv.reader(handle)
                try:
                    next(reader)
                except StopIteration:
                    pass
                cell_iter = _csv_activity_cells(reader, column_index)
            except BaseException:
                if handle is not None:
                    handle.close()
                raise
    else:
        source = rows.collect() if hasattr(rows, "collect") else rows
        if hasattr(source, "columns") and not isinstance(source, Mapping):
            columns = list(source.columns)
            column_index = {name: index for index, name in enumerate(columns)}
            if any(
                name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS
            ):
                listening_allowed = False
                listening_limitations.append(
                    MISSING_PLAY_ACTIVITY_COLUMNS_LIMITATION
                )
            frame_source = source
            if all(
                name in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS
            ) and hasattr(source, "filter"):
                try:
                    import polars as _pl

                    frame_source = source.filter(
                        _pl.col("Event Type").str.contains("PLAY_END", literal=True)
                        & _pl.col("Media Type").str.contains("AUDIO", literal=True)
                    )
                except Exception:
                    frame_source = source
            series_lists: list[list[Any] | None] = []
            for name in PLAY_ACTIVITY_REQUIRED_COLUMNS:
                if name in column_index:
                    series = frame_source[name]
                    series_lists.append(
                        series.to_list() if hasattr(series, "to_list") else list(series)
                    )
                else:
                    series_lists.append(None)
            row_count = getattr(frame_source, "height", None)
            if row_count is None:
                row_count = len(
                    next(
                        (values for values in series_lists if values is not None),
                        [],
                    )
                )
            lists = series_lists
            schema = getattr(frame_source, "schema", None)
            fast_strings = False
            if schema is not None and all(values is not None for values in lists):
                try:
                    fast_strings = all(str(dtype) == "String" for dtype in schema.values())
                except Exception:
                    fast_strings = False
            if fast_strings:
                cell_iter = zip(*lists)  # every cell is already a string
            else:
                def dataframe_cells(
                    column_lists: list[list[Any] | None] = lists,
                    count: int = int(row_count),
                ) -> Iterable[tuple[str, ...]]:
                    for i in range(count):
                        yield (
                            _activity_text(column_lists[0][i])
                            if column_lists[0] is not None
                            else "",
                            _activity_text(column_lists[1][i])
                            if column_lists[1] is not None
                            else "",
                            _activity_text(column_lists[2][i])
                            if column_lists[2] is not None
                            else "",
                            _activity_text(column_lists[3][i])
                            if column_lists[3] is not None
                            else "",
                            _activity_text(column_lists[4][i])
                            if column_lists[4] is not None
                            else "",
                            _activity_text(column_lists[5][i])
                            if column_lists[5] is not None
                            else "",
                            _activity_text(column_lists[6][i])
                            if column_lists[6] is not None
                            else "",
                        )

                cell_iter = dataframe_cells()
        elif (
            isinstance(source, tuple)
            and len(source) == 2
            and isinstance(source[0], (list, tuple))
            and all(isinstance(name, str) for name in source[0])
        ):
            header_list = [str(name) for name in source[0]]
            column_index = {
                name: index for index, name in enumerate(header_list)
            }
            if any(
                name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS
            ):
                listening_allowed = False
                listening_limitations.append(
                    MISSING_PLAY_ACTIVITY_COLUMNS_LIMITATION
                )
            cell_iter = _sequence_activity_cells(source[1], column_index)
        else:
            iterator = iter(source)
            try:
                first = next(iterator)
            except StopIteration:
                cell_iter = ()
            else:
                if not isinstance(first, Mapping):
                    raise TypeError("Play Activity rows must be mappings")
                column_index = {name: index for index, name in enumerate(first.keys())}
                if any(
                    name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS
                ):
                    listening_allowed = False
                    listening_limitations.append(
                        MISSING_PLAY_ACTIVITY_COLUMNS_LIMITATION
                    )
                cell_iter = _mapping_activity_cells(_chain_first_row(first, iterator))

    dur_cache: dict[str, tuple[int | None, int | None]] = {}
    offset_cache: dict[str, dt.timedelta | None] = {}
    parse_utc_offset = library.parse_utc_offset_seconds
    fromisoformat = dt.datetime.fromisoformat
    timezone_utc = dt.timezone.utc
    timedelta = dt.timedelta
    dur_get = dur_cache.get
    offset_get = offset_cache.get
    row_key_get = row_key_cache.get
    norm_get = norm_cache.get
    date_get = date_iso_cache.get
    classification_get = classification_by_key.get
    track_indices_get = key_to_track_indices.get
    normalize = normalize_text
    parse_duration_ms = library.parse_duration_ms
    clean_display_local = clean_display
    artist_display_source_get = artist_display_source.get

    try:
        for (
            event_raw,
            media_raw,
            ts_raw,
            offset_raw,
            dur_raw,
            song_raw,
            album_raw,
        ) in cell_iter:
            if event_raw != "PLAY_END" and event_raw.strip() != "PLAY_END":
                continue
            if media_raw != "AUDIO" and media_raw.strip() != "AUDIO":
                continue
            duration_info = dur_get(dur_raw, missing)
            if duration_info is missing:
                dur_text = dur_raw.strip()
                if dur_text.isascii() and dur_text.isdigit():
                    value = int(dur_text)
                    listen_ms = value if 0 < value <= max_ms else None
                    engage_ms = value if value > 0 else None
                else:
                    parsed_ms, parsed_category = parse_duration_ms(dur_text)
                    listen_ms = (
                        parsed_ms if parsed_category == "positive_integer" else None
                    )
                    if dur_text.isdigit():
                        value = int(dur_text)
                        engage_ms = value if value > 0 else None
                    else:
                        engage_ms = None
                duration_info = (listen_ms, engage_ms)
                dur_cache[dur_raw] = duration_info
            listen_ms, engage_ms = duration_info
            if listen_ms is None and engage_ms is None:
                continue

            ts_text = ts_raw.strip()
            local_dt: dt.datetime | None = None
            if listening_allowed and listen_ms is not None:
                offset_delta = offset_get(offset_raw, missing)
                if offset_delta is missing:
                    off_text = offset_raw.strip()
                    offset_value = parse_utc_offset(off_text)
                    if offset_value is None or abs(offset_value) > max_offset:
                        offset_delta = None
                    else:
                        offset_delta = timedelta(seconds=offset_value)
                    offset_cache[offset_raw] = offset_delta
                if ts_text and offset_delta is not None:
                    parsed = None
                    if (
                        len(ts_text) >= 20
                        and ts_text.endswith(("Z", "z"))
                        and ts_text[10] in ("T", "t", " ")
                    ):
                        try:
                            naive = fromisoformat(ts_text[:-1])
                        except (TypeError, ValueError):
                            naive = None
                        if naive is not None and naive.tzinfo is None:
                            local_dt = naive + offset_delta
                    if local_dt is None:
                        normalized = (
                            ts_text[:-1] + "+00:00"
                            if ts_text.endswith(("Z", "z"))
                            else ts_text
                        )
                        try:
                            parsed = fromisoformat(normalized)
                        except (TypeError, ValueError):
                            parsed = None
                        if parsed is not None and parsed.tzinfo is not None:
                            local_dt = (
                                parsed.astimezone(timezone_utc).replace(tzinfo=None)
                                + offset_delta
                            )
            included = local_dt is not None
            if not included and engage_ms is None:
                continue

            pair = (song_raw, album_raw)
            key_record = row_key_get(pair, missing)
            if key_record is missing:
                song_key = norm_get(song_raw, missing)
                if song_key is missing:
                    song_key = normalize(song_raw)
                    norm_cache[song_raw] = song_key
                album_key = norm_get(album_raw, missing)
                if album_key is missing:
                    album_key = normalize(album_raw)
                    norm_cache[album_raw] = album_key
                key = (song_key, album_key)
                classification = classification_get(key)
                if classification is None:
                    key_record = (key, 0, "", None)
                else:
                    key_record = (
                        key,
                        classification[0],
                        classification[1],
                        track_indices_get(key),
                    )
                row_key_cache[pair] = key_record
            key, status_code, status_artist, matches = key_record

            if included:
                included_rows += 1
                local_date_obj = local_dt.date()
                local_date = date_get(local_date_obj)
                if local_date is None:
                    local_date = local_date_obj.isoformat()
                    date_iso_cache[local_date_obj] = local_date
                if latest_local_date is None or local_date > latest_local_date:
                    latest_local_date = local_date
                if status_code == 0:
                    unmatched_rows += 1
                    unmatched_ms += listen_ms
                    not_in_library_ms += listen_ms
                elif status_code == 1:
                    library_matching_rows += 1
                    in_library_ms += listen_ms
                    if key[0] and key[1]:
                        matched_key_ms[key] += listen_ms
                    if matches:
                        played_track_indices.update(matches)
                    if status_artist:
                        artist_ms[status_artist] += listen_ms
                        if status_artist not in artist_display:
                            display = clean_display_local(
                                artist_display_source_get(status_artist)
                            )
                            if display:
                                artist_display[status_artist] = display
                else:
                    ambiguous_rows += 1
                    ambiguous_ms += listen_ms
                    not_in_library_ms += listen_ms

            if engage_ms is not None and matches:
                date_str = ts_text[:10]
                if len(matches) == 1:
                    ti = matches[0]
                    play_counts[ti] += 1
                    play_ms[ti] += engage_ms
                    if date_str and (
                        last_played[ti] is None or date_str > last_played[ti]
                    ):
                        last_played[ti] = date_str
                    genre_listen_ms[track_genre_ids[ti]] += engage_ms
                else:
                    genres = {track_genre_ids[ti] for ti in matches}
                    if len(genres) == 1:
                        genre_listen_ms[next(iter(genres))] += engage_ms
                    share = engage_ms // len(matches)
                    for ti in matches:
                        play_counts[ti] += 1
                        play_ms[ti] += share
                        if date_str and (
                            last_played[ti] is None or date_str > last_played[ti]
                        ):
                            last_played[ti] = date_str
    finally:
        if handle is not None:
            handle.close()

    if listening_allowed:
        completed = True
        listening_limitations.append(LISTENING_LIMITATION)

    return {
        "schemaVersion": PLAY_ACTIVITY_SUMMARY_VERSION,
        "listening": {
            "inLibraryMs": in_library_ms,
            "notInLibraryMs": not_in_library_ms,
            "ambiguousMs": ambiguous_ms,
            "unmatchedMs": unmatched_ms,
            "includedRows": included_rows,
            "libraryMatchingRows": library_matching_rows,
            "ambiguousRows": ambiguous_rows,
            "unmatchedRows": unmatched_rows,
            "latestDate": latest_local_date,
            "playedTracks": len(played_track_indices),
            "matchedKeyMs": [
                [title_key, album_key, value]
                for (title_key, album_key), value in sorted(matched_key_ms.items())
            ],
            "artistMs": dict(artist_ms),
            "artistDisplay": artist_display,
            "limitations": listening_limitations,
            "completed": completed,
        },
        "engagement": {
            "trackCount": track_count,
            "playCounts": play_counts,
            "playMs": play_ms,
            "lastPlayed": last_played,
            "genreListenMs": {
                genre_ids[index]: value
                for index, value in enumerate(genre_listen_ms)
                if value
            },
        },
    }


def build_listening(
    csv_path: Path,
    tracks: list[dict[str, Any]],
    top_n: int,
    limitations: list[str],
    *,
    summary: Mapping[str, Any] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build listening totals from a (shared) single-pass Play Activity summary."""
    empty_listening = {
        "inLibraryMs": 0,
        "notInLibraryMs": 0,
        "inLibraryShare": 0.0,
        "topArtists": [],
        "libraryTracksPlayed": 0,
        "libraryTracksUnplayed": 0,
        "includedMs": 0,
        "ambiguousMs": 0,
        "unmatchedMs": 0,
        "includedRows": 0,
        "libraryMatchingRows": 0,
        "ambiguousRows": 0,
        "unmatchedRows": 0,
    }
    if summary is None:
        try:
            summary = summarize_play_activity(csv_path, tracks)
        except (OSError, csv.Error, UnicodeDecodeError):
            limitations.append(UNREADABLE_PLAY_ACTIVITY_LIMITATION)
            return empty_listening, {"latestDate": None}
    listening_data = summary.get("listening")
    if not isinstance(listening_data, Mapping):
        raise InsightsError("Invalid Play Activity summary")
    summary_limitations = listening_data.get("limitations") or []
    for item in summary_limitations:
        limitations.append(item)
    in_library_ms = int(listening_data.get("inLibraryMs") or 0)
    not_in_library_ms = int(listening_data.get("notInLibraryMs") or 0)
    ambiguous_ms = int(listening_data.get("ambiguousMs") or 0)
    unmatched_ms = int(listening_data.get("unmatchedMs") or 0)
    included_rows = int(listening_data.get("includedRows") or 0)
    library_matching_rows = int(listening_data.get("libraryMatchingRows") or 0)
    ambiguous_rows = int(listening_data.get("ambiguousRows") or 0)
    unmatched_rows = int(listening_data.get("unmatchedRows") or 0)
    latest_local_date = listening_data.get("latestDate")
    played = int(listening_data.get("playedTracks") or 0)

    raw_matched = listening_data.get("matchedKeyMs") or []
    matched_key_ms: dict[tuple[str, str], int] = {}
    if isinstance(raw_matched, Mapping):
        for key, value in raw_matched.items():
            if isinstance(key, (tuple, list)) and len(key) == 2:
                matched_key_ms[(str(key[0]), str(key[1]))] = int(value)
            elif isinstance(key, str):
                matched_key_ms[(key, "")] = int(value)
    else:
        for item in raw_matched:
            if isinstance(item, Mapping):
                matched_key_ms[
                    (str(item.get("titleKey", "")), str(item.get("albumKey", "")))
                ] = int(item.get("ms") or 0)
            else:
                matched_key_ms[(str(item[0]), str(item[1]))] = int(item[2])

    raw_artist_ms = listening_data.get("artistMs") or {}
    raw_artist_display = listening_data.get("artistDisplay") or {}
    artist_ms = {str(key): int(value) for key, value in raw_artist_ms.items()}
    artist_display = {
        str(key): str(value) for key, value in raw_artist_display.items()
    }

    included_ms = in_library_ms + not_in_library_ms
    if not_in_library_ms != ambiguous_ms + unmatched_ms:  # pragma: no cover - invariant
        raise AssertionError("Listening totals did not conserve")
    if included_rows != library_matching_rows + ambiguous_rows + unmatched_rows:  # pragma: no cover - invariant
        raise AssertionError("Listening row counts did not conserve")
    top_artists = [
        {"name": artist_display.get(key, "Unknown"), "listenedMs": value}
        for key, value in sorted(
            artist_ms.items(),
            key=lambda item: (
                -item[1],
                artist_display.get(item[0], "Unknown").casefold(),
            ),
        )
    ][: max(0, top_n)]
    unplayed = max(0, len(tracks) - played)
    listening = {
        "inLibraryMs": in_library_ms,
        "notInLibraryMs": not_in_library_ms,
        "inLibraryShare": round(in_library_ms / included_ms, 4)
        if included_ms
        else 0.0,
        "topArtists": top_artists,
        "libraryTracksPlayed": played,
        "libraryTracksUnplayed": unplayed,
        "includedMs": included_ms,
        "ambiguousMs": ambiguous_ms,
        "unmatchedMs": unmatched_ms,
        "includedRows": included_rows,
        "libraryMatchingRows": library_matching_rows,
        "ambiguousRows": ambiguous_rows,
        "unmatchedRows": unmatched_rows,
    }
    meta: dict[str, Any] = {"latestDate": latest_local_date}
    if listening_data.get("completed", True):
        meta["matchedKeyMs"] = matched_key_ms
    return listening, meta


# ---------------------------------------------------------------------------
# Main analysis assembly


def build_insights(
    input_path: str | os.PathLike[str],
    top_artists: int = DEFAULT_TOP_ARTISTS,
    *,
    tracks: Any | None = None,
    play_activity: Any | None = None,
    play_activity_summary: Mapping[str, Any] | None = None,
    play_activity_rows: Any | None = None,
) -> dict[str, Any]:
    """Build the library insights payload.

    ``tracks``, ``play_activity`` (a summary from
    :func:`summarize_play_activity`, or pre-loaded rows), and
    ``play_activity_summary`` / ``play_activity_rows`` let a caller share an
    already parsed Library Tracks archive and Play Activity stream instead of
    reopening either source.
    """
    export_dir = locate_export(input_path)
    limitations: list[str] = []

    if tracks is None:
        tracks = load_json_zip_or_file(
            export_dir / library.TRACKS_ZIP, "Library Tracks archive", limitations
        )
    else:
        if hasattr(tracks, "collect"):
            tracks = tracks.collect()
        if hasattr(tracks, "to_dicts"):
            tracks = tracks.to_dicts()
        tracks = [row for row in tracks if isinstance(row, dict)]
    albums = load_json_zip_or_file(
        export_dir / ALBUMS_ZIP, "Library Albums archive", limitations
    )
    artists = load_json_zip_or_file(
        export_dir / ARTISTS_ZIP, "Library Artists archive", limitations
    )
    playlists = load_json_zip_or_file(
        export_dir / library.PLAYLISTS_ZIP, "Library Playlists archive", limitations
    )
    imported_tracks = load_json_zip_or_file(
        export_dir / IMPORT_TRACKS_ZIP, "Library Import Tracks archive", limitations
    )
    activity_rows = load_json_zip_or_file(
        export_dir / ACTIVITY_ZIP, "Library Activity archive", limitations
    )
    # Optional import playlists archive: read to note absence/errors but not a
    # required summary field.
    load_json_zip_or_file(
        export_dir / IMPORT_PLAYLISTS_ZIP,
        "Library Import Playlists archive",
        limitations,
    )
    favorites_rows = load_favorites(export_dir / FAVORITES_CSV, limitations)

    additions = build_additions(
        tracks, albums, artists, playlists, limitations
    )
    favorites = build_favorites(favorites_rows, limitations)
    activity, activity_last_date = build_activity(activity_rows, limitations)

    play_summary: Mapping[str, Any] | None = None
    if play_activity_summary is not None:
        play_summary = play_activity_summary
    elif isinstance(play_activity, Mapping) and isinstance(
        play_activity.get("listening"), Mapping
    ) and isinstance(play_activity.get("engagement"), Mapping):
        play_summary = play_activity
    rows_source = play_activity_rows
    if rows_source is None and play_activity is not None and play_summary is None:
        rows_source = play_activity
    if play_summary is None:
        if rows_source is None:
            play_summary = summarize_play_activity(
                export_dir / PLAY_ACTIVITY_CSV, tracks
            )
        else:
            play_summary = summarize_play_activity(
                None, tracks, rows=rows_source
            )

    listening, listening_meta = build_listening(
        export_dir / PLAY_ACTIVITY_CSV,
        tracks,
        top_artists,
        limitations,
        summary=play_summary,
    )
    playlists_section, playlist_summary = build_playlists(
        playlists,
        tracks,
        limitations,
        matched_key_ms=listening_meta.get("matchedKeyMs"),
    )

    through_candidates = [
        value
        for value in (listening_meta.get("latestDate"), activity_last_date)
        if value
    ]
    through_date = max(through_candidates) if through_candidates else None

    limitations.append(
        "throughDate is the maximum of included listening local dates and library activity UTC transaction dates."
    )
    limitations.append(
        "Additions use Date Added To Library for tracks, Date Created In Library for albums/artists, and Added Date for playlists, bucketed by UTC year and month; missing dates are omitted. Playlist timelines count the same all-container population as summary.playlists (including folders), with only valid dated containers counted."
    )
    limitations.append(
        "Playlist item references are resolved against current Track Identifier, Apple Music Track Identifier, or Purchased Track Identifier; raw references include duplicates and unresolved entries."
    )
    limitations.append(
        "playlists.topByPlayTime sums unique-matched Play Activity duration for deduplicated tracks currently in each non-folder playlist; Play Activity does not record which playlist initiated playback."
    )
    limitations.append(
        "playlistOnlyTracks counts the Playlist Only Track flag independently of current playlist membership; favoritePlaylists counts playlists with Favorite Status - Playlist true."
    )
    limitations.append(
        "Activity maps addItems Tracks entries to addedTracks, deleteItems Track Identifiers to removedTracks, addContainer/addContainers/subscribeToPlaylist to addedPlaylists, and deleteContainer to removedPlaylists; other transaction types contribute only to activityEvents and transactionTypes."
    )
    limitations.append(
        "Album and artist counts are current snapshot rows including items marked not Visible; importedTracks counts rows in the Import Tracks archive."
    )

    summary = {
        "tracks": len(tracks),
        "albums": len(albums),
        "artists": len(artists),
        "playlists": len(playlists),
        "importedTracks": len(imported_tracks),
        "favoritePlaylists": playlist_summary["favoritePlaylists"],
        "favorites": favorites["total"],
        "tracksInPlaylists": playlist_summary["tracksInPlaylists"],
        "tracksInNoPlaylist": playlist_summary["tracksInNoPlaylist"],
        "playlistOnlyTracks": playlist_summary["playlistOnlyTracks"],
        "playlistItemReferences": playlist_summary["playlistItemReferences"],
        "playlistsWithItems": playlist_summary["playlistsWithItems"],
    }
    extended = library_extended.build_extended_insights(
        tracks=tracks,
        playlists=playlists,
        activity_rows=activity_rows,
        favorites_section=favorites,
        play_activity_path=export_dir / PLAY_ACTIVITY_CSV,
        parse_dt=parse_datetime,
        through_date_str=through_date,
        play_activity_summary=play_summary,
    )
    return {
        "schemaVersion": SCHEMA_VERSION,
        "throughDate": through_date,
        "summary": summary,
        "additions": additions,
        "playlists": playlists_section,
        "favorites": favorites,
        "activity": activity,
        "listening": listening,
        "extended": extended,
        "limitations": limitations,
    }


# ---------------------------------------------------------------------------
# Output and CLI


write_json_atomic = private_io.write_json_atomic


def format_summary(payload: dict[str, Any], output_path: str | os.PathLike[str]) -> str:
    summary = payload["summary"]
    listening = payload["listening"]
    additions = payload["additions"]
    favorites = payload["favorites"]
    activity = payload["activity"]
    return "\n".join(
        [
            f"Library insights written to {output_path} (schemaVersion {payload['schemaVersion']})",
            (
                "Summary: tracks={tracks} albums={albums} artists={artists} playlists={playlists} "
                "importedTracks={importedTracks} favoritePlaylists={favoritePlaylists} "
                "favorites={favorites} tracksInPlaylists={tracksInPlaylists} "
                "tracksInNoPlaylist={tracksInNoPlaylist} playlistOnlyTracks={playlistOnlyTracks} "
                "playlistItemReferences={playlistItemReferences} playlistsWithItems={playlistsWithItems}"
            ).format(**summary),
            (
                "Timelines: playlistYears={py} playlistMonths={pm} "
                "favoriteYears={fy} favoriteMonths={fm} activityYears={ay} activityMonths={am}"
            ).format(
                py=len(additions["playlistsByYear"]),
                pm=len(additions["playlistsByMonth"]),
                fy=len(favorites["byYear"]),
                fm=len(favorites["byMonth"]),
                ay=len(activity["byYear"]),
                am=len(activity["byMonth"]),
            ),
            (
                "Activity: events={events} addedTracks={addedTracks} removedTracks={removedTracks} "
                "addedPlaylists={addedPlaylists} removedPlaylists={removedPlaylists}"
            ).format(
                events=sum(row["activityEvents"] for row in activity["byYear"]),
                addedTracks=activity["addedTracks"],
                removedTracks=activity["removedTracks"],
                addedPlaylists=activity["addedPlaylists"],
                removedPlaylists=activity["removedPlaylists"],
            ),
            (
                "Listening: includedMs={includedMs} inLibraryMs={inLibraryMs} "
                "notInLibraryMs={notInLibraryMs} inLibraryShare={inLibraryShare} "
                "libraryTracksPlayed={libraryTracksPlayed} libraryTracksUnplayed={libraryTracksUnplayed} "
                "ambiguousRows={ambiguousRows} unmatchedRows={unmatchedRows}"
            ).format(**listening),
            f"throughDate={payload['throughDate']} limitations={len(payload['limitations'])}",
        ]
    )


def _cache_input_path(export_dir: Path, name: str) -> Path:
    """Return the file build_insights actually reads for a known export name."""
    path = export_dir / name
    if name.endswith(".zip") and not path.is_file():
        sibling = path.with_name(path.name[:-4])
        if sibling.is_file():
            return sibling
    return path


def _stage_library(database: Path | None, payload: dict[str, Any]) -> None:
    if database is None:
        return
    from amstats.storage.duckdb_library import write_library
    from amstats.storage.staged_reports import insert_report

    def write(connection, report):
        if report["schemaVersion"] != SCHEMA_VERSION:
            raise ValueError("Unsupported Library schema")
        write_library(connection, report)
        # Empty rankings and absent playback coverage have different meanings.
        connection.execute(
            "INSERT OR REPLACE INTO metadata VALUES ('library_playback_available', ?)",
            ["1" if report["playlists"].get("topByPlayTime") is not None else "0"],
        )
        # An empty counts map produces no genre facts but still represents a month.
        connection.execute(
            "CREATE OR REPLACE TABLE library_stream_months "
            "(position INTEGER PRIMARY KEY, month VARCHAR NOT NULL)"
        )
        growth = (report.get("extended") or {}).get("growth") or {}
        months = (growth.get("genreStreamgraph") or {}).get("months") or []
        if months:
            connection.executemany(
                "INSERT INTO library_stream_months VALUES (?, ?)",
                [(i, point["month"]) for i, point in enumerate(months)],
            )

    try:
        insert_report(database, payload, write)
    except Exception:
        raise InsightsError("Could not store library insights in staged snapshot") from None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Build aggregate offline library insights JSON from an Apple Music export. "
            "Writes a private JSON file and prints aggregate counts only."
        )
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or activity folder")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private output JSON path")
    parser.add_argument("--staged-database", type=Path, help="Unpublished listening.duckdb to enrich")
    parser.add_argument(
        "--top-artists",
        type=int,
        default=DEFAULT_TOP_ARTISTS,
        help="Maximum artists in listening.topArtists (default 10)",
    )
    args = parser.parse_args(argv)
    top_artists = max(0, args.top_artists)
    try:
        from amstats.storage import export_cache

        key = None
        destination = Path(args.output)
        try:
            export_dir = locate_export(args.input)
            key = _stage_cache_key(export_dir, top_artists)
            cached = export_cache.load_cached("library_insights", 1, key, ["json"])
            if cached is not None:
                cached_payload = json.loads(cached["json"].decode("utf-8"))
                summary_text = format_summary(cached_payload, args.output)
                export_cache.write_atomic_bytes(destination, cached["json"])
                _stage_library(args.staged_database, cached_payload)
                print(summary_text)
                return 0
        except (
            export_cache.CacheError,
            UnicodeDecodeError,
            json.JSONDecodeError,
            KeyError,
            TypeError,
        ):
            key = None
        payload = build_insights(args.input, top_artists=top_artists)
        write_json_atomic(args.output, payload)
        print(format_summary(payload, args.output))
        if key is not None:
            try:
                export_cache.store_cached(
                    "library_insights",
                    1,
                    key,
                    {"json": Path(destination).read_bytes()},
                )
            except OSError:
                pass
        _stage_library(args.staged_database, payload)
    except InsightsError as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    except OSError:
        print("Error: unable to read export or write output", file=sys.stderr)
        return 1
    return 0


def _stage_cache_key(
    export_dir: Path,
    top_artists: int,
    *,
    precomputed_digests: Any | None = None,
) -> str:
    from amstats.storage import export_cache

    return export_cache.compute_key(
        "library_insights",
        1,
        inputs=[
            ("tracks", _cache_input_path(export_dir, library.TRACKS_ZIP)),
            ("albums", _cache_input_path(export_dir, ALBUMS_ZIP)),
            ("artists", _cache_input_path(export_dir, ARTISTS_ZIP)),
            ("playlists", _cache_input_path(export_dir, library.PLAYLISTS_ZIP)),
            ("import_tracks", _cache_input_path(export_dir, IMPORT_TRACKS_ZIP)),
            (
                "import_playlists",
                _cache_input_path(export_dir, IMPORT_PLAYLISTS_ZIP),
            ),
            ("activity", _cache_input_path(export_dir, ACTIVITY_ZIP)),
            ("favorites", _cache_input_path(export_dir, FAVORITES_CSV)),
            (
                "play_activity",
                _cache_input_path(export_dir, PLAY_ACTIVITY_CSV),
            ),
        ],
        options={"top_artists": top_artists},
        modules=[
            sys.modules[__name__],
            library_extended,
            library,
            dashboard,
            private_io,
        ],
        precomputed_digests=precomputed_digests,
    )


def run_pipeline_stage(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str],
    *,
    tracks: Any | None = None,
    play_activity_rows: Any | None = None,
    tracks_provider: Any | None = None,
    play_activity_provider: Any | None = None,
    precomputed_digests: Any | None = None,
    write_json: bool = True,
) -> dict[str, Any]:
    """Run the Library insights stage with shared rows and cache reuse."""
    from amstats.storage import export_cache

    destination = Path(output_path)
    export_dir = locate_export(input_path)
    key: str | None = None
    try:
        key = _stage_cache_key(
            export_dir, DEFAULT_TOP_ARTISTS, precomputed_digests=precomputed_digests
        )
        cached = export_cache.load_cached("library_insights", 1, key, ["json"])
        if cached is not None:
            payload = json.loads(cached["json"].decode("utf-8"))
            if write_json:
                export_cache.write_atomic_bytes(destination, cached["json"])
            return {
                "exit_code": 0,
                "stdout": format_summary(payload, output_path) + "\n",
                "stderr": "",
                "payload": payload,
                "cached": True,
            }
    except (
        export_cache.CacheError,
        UnicodeDecodeError,
        json.JSONDecodeError,
        KeyError,
        TypeError,
        ValueError,
    ):
        key = None
    if tracks is None and tracks_provider is not None:
        tracks = tracks_provider()
    if play_activity_rows is None and play_activity_provider is not None:
        play_activity_rows = play_activity_provider()
    payload = build_insights(
        input_path,
        top_artists=DEFAULT_TOP_ARTISTS,
        tracks=tracks,
        play_activity_rows=play_activity_rows,
    )
    stdout = format_summary(payload, output_path) + "\n"
    if write_json:
        write_json_atomic(output_path, payload)
        json_bytes = Path(destination).read_bytes()
    else:
        json_bytes = (
            json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
        ).encode("utf-8")
    if key is not None:
        try:
            export_cache.store_cached(
                "library_insights",
                1,
                key,
                {"json": json_bytes},
            )
        except OSError:
            pass
    return {
        "exit_code": 0,
        "stdout": stdout,
        "stderr": "",
        "payload": payload,
        "cached": False,
    }


if __name__ == "__main__":
    raise SystemExit(main())
