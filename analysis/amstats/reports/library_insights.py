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
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            if reader.fieldnames is None:
                limitations.append("Favorites CSV file is empty; favorites counts are zero.")
                return []
            return [row for row in reader]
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


def build_listening(
    csv_path: Path,
    tracks: list[dict[str, Any]],
    top_n: int,
    limitations: list[str],
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Stream Play Activity CSV and attribute AUDIO PLAY_END time conservatively."""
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
    if not csv_path.is_file():
        limitations.append(
            "Play Activity CSV file is missing; listening totals are zero."
        )
        return empty_listening, {"latestDate": None}

    index = library.build_track_index(tracks)
    key_to_track_indices: dict[tuple[str, str], list[int]] = defaultdict(list)
    for track_index, track in enumerate(tracks):
        title_key = library.normalize_text(track.get("Title"))
        album_key = library.normalize_text(track.get("Album"))
        if title_key and album_key:
            key_to_track_indices[(title_key, album_key)].append(track_index)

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

    try:
        with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.reader(handle)
            try:
                header = next(reader)
            except StopIteration:
                limitations.append(
                    "Play Activity CSV file is empty; listening totals are zero."
                )
                return empty_listening, {"latestDate": None}
            column_index = {name: idx for idx, name in enumerate(header)}
            if any(name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS):
                limitations.append(
                    "Play Activity CSV file is missing required columns; listening totals are zero."
                )
                return empty_listening, {"latestDate": None}
            idx_event = column_index["Event Type"]
            idx_media = column_index["Media Type"]
            idx_timestamp = column_index["Event Start Timestamp"]
            idx_offset = column_index["UTC Offset In Seconds"]
            idx_duration = column_index["Play Duration Milliseconds"]
            idx_song = column_index["Song Name"]
            idx_album = column_index["Album Name"]
            width = len(header)
            for row in reader:
                row_len = len(row)
                if row_len <= max(
                    idx_event,
                    idx_media,
                    idx_timestamp,
                    idx_offset,
                    idx_duration,
                    idx_song,
                    idx_album,
                ):
                    row = row + [""] * (width - row_len) if row_len < width else row
                if row[idx_event].strip() != "PLAY_END":
                    continue
                if row[idx_media].strip() != "AUDIO":
                    continue
                duration_ms, duration_category = library.parse_duration_ms(
                    row[idx_duration]
                )
                if duration_ms is None or duration_category != "positive_integer":
                    continue
                local_dt = _parse_local_event_start(
                    row[idx_timestamp], row[idx_offset]
                )
                if local_dt is None:
                    continue
                included_rows += 1
                local_date = local_dt.date().isoformat()
                if latest_local_date is None or local_date > latest_local_date:
                    latest_local_date = local_date
                song = row[idx_song]
                album = row[idx_album]
                status, _reason, artist_key, _genre_key = library.classify_match(
                    song, album, index
                )
                if status == "unique":
                    library_matching_rows += 1
                    in_library_ms += duration_ms
                    key = (library.normalize_text(song), library.normalize_text(album))
                    if key[0] and key[1]:
                        matched_key_ms[key] += duration_ms
                    for track_index in key_to_track_indices.get(key, ()):
                        played_track_indices.add(track_index)
                    if artist_key:
                        artist_ms[artist_key] += duration_ms
                        if artist_key not in artist_display:
                            display = clean_text(
                                index["artist_display"].get(artist_key)
                            )
                            if display:
                                artist_display[artist_key] = display
                elif status == "ambiguous":
                    ambiguous_rows += 1
                    ambiguous_ms += duration_ms
                    not_in_library_ms += duration_ms
                else:
                    unmatched_rows += 1
                    unmatched_ms += duration_ms
                    not_in_library_ms += duration_ms
    except (OSError, csv.Error, UnicodeDecodeError):
        limitations.append(
            "Play Activity CSV file is unreadable; listening totals are zero."
        )
        return empty_listening, {"latestDate": None}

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
    played = len(played_track_indices)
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
    limitations.append(
        "Listening: only AUDIO PLAY_END rows with positive integer Play Duration Milliseconds and a valid local date are included; ambiguous exact title+album matches and unmatched rows are classified as notInLibraryMs."
    )
    return listening, {"latestDate": latest_local_date, "matchedKeyMs": matched_key_ms}


# ---------------------------------------------------------------------------
# Main analysis assembly


def build_insights(
    input_path: str | os.PathLike[str], top_artists: int = DEFAULT_TOP_ARTISTS
) -> dict[str, Any]:
    export_dir = locate_export(input_path)
    limitations: list[str] = []

    tracks = load_json_zip_or_file(
        export_dir / library.TRACKS_ZIP, "Library Tracks archive", limitations
    )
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
    listening, listening_meta = build_listening(
        export_dir / PLAY_ACTIVITY_CSV, tracks, top_artists, limitations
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
            key = export_cache.compute_key(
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
                options={
                    "input": str(args.input),
                    "top_artists": top_artists,
                },
                modules=[
                    sys.modules[__name__],
                    library_extended,
                    library,
                    dashboard,
                    private_io,
                ],
            )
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
            export_cache.store_cached(
                "library_insights",
                1,
                key,
                {"json": Path(destination).read_bytes()},
            )
        _stage_library(args.staged_database, payload)
    except InsightsError as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1
    except OSError:
        print("Error: unable to read export or write output", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
