"""Shared Apple Music export constants, normalization, parsing, and ZIP/index helpers."""

from __future__ import annotations

import json
import unicodedata
import zipfile
import zlib
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from functools import lru_cache

from amstats import common

TRACKS_ZIP = "Apple Music Library Tracks.json.zip"
PLAYLISTS_ZIP = "Apple Music Library Playlists.json.zip"
ALBUMS_ZIP = "Apple Music Library Albums.json.zip"
ARTISTS_ZIP = "Apple Music Library Artists.json.zip"
IMPORT_TRACKS_ZIP = "Apple Music Library Import Tracks.json.zip"
IMPORT_PLAYLISTS_ZIP = "Apple Music Library Import Playlists.json.zip"
ACTIVITY_ZIP = "Apple Music Library Activity.json.zip"
FAVORITES_CSV = "Apple Music - Favorites.csv"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"
DAILY_TRACKS_CSV = "Apple Music - Play History Daily Tracks.csv"
REQUIRED_FILES = (TRACKS_ZIP, PLAYLISTS_ZIP, PLAY_ACTIVITY_CSV, DAILY_TRACKS_CSV)
MAX_STORABLE_DURATION_MS = (1 << 63) - 1

MS_PER_DAY = 86_400_000

_TEXT_CACHE_MAXSIZE = 65536


@lru_cache(maxsize=_TEXT_CACHE_MAXSIZE)
def _normalize_text_cached(text: str) -> str:
    if not text:
        return ""
    if text.isascii():
        text = text.lower()
    else:
        text = unicodedata.normalize("NFC", text).casefold()
    return " ".join(text.split())


@lru_cache(maxsize=_TEXT_CACHE_MAXSIZE)
def _clean_display_cached(text: str) -> str:
    if not text:
        return ""
    return " ".join(text.split())


def normalize_text(value):
    """Normalize metadata for conservative exact matching.

    NFC normalization, Unicode casefolding, whitespace collapse, and trimming
    only. Punctuation and wording are never altered, so there is no fuzzy match.
    """
    if value is None:
        return ""
    text = str(value)
    if not text:
        return ""
    return _normalize_text_cached(text)


def clean_display(value):
    if value is None:
        return ""
    text = str(value)
    if not text:
        return ""
    return _clean_display_cached(text)


def canonical_id(value):
    """Canonicalize an identifier for set comparison without exposing it."""
    if value is None or isinstance(value, bool):
        return ""
    if isinstance(value, int):
        return str(value)
    text = str(value).strip()
    return text


def is_explicit_true(value):
    if value is True:
        return True
    if isinstance(value, str) and value.strip().casefold() == "true":
        return True
    return False

def normalize_bool(value):
    if value is True:
        return True
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return value == 1
    if isinstance(value, str):
        return value.strip().casefold() in {"true", "1", "yes", "y"}
    return False



def locate_activity_dir(input_path):
    """Locate the extracted Apple Music Activity folder recursively."""
    return common.locate_activity_dir(
        input_path,
        REQUIRED_FILES,
        error_cls=FileNotFoundError,
        missing_message=(
            "Could not locate an Apple Music Activity folder containing the "
            "required tracks/playlists zips, play activity CSV, and daily tracks CSV"
        ),
    )


def load_json_zip(path):
    with zipfile.ZipFile(path) as archive:
        members = [
            item
            for item in archive.infolist()
            if not item.is_dir() and item.filename.lower().endswith(".json")
        ]
        if not members:
            raise ValueError("No JSON member found in archive")
        members.sort(key=lambda item: (item.filename.startswith("__MACOSX"), -item.file_size))
        try:
            with archive.open(members[0]) as handle:
                data = json.load(handle)
        except (EOFError, RuntimeError, zlib.error) as exc:
            # A damaged or encrypted member can fail after the ZIP directory was read.
            raise zipfile.BadZipFile("Could not read JSON member") from exc
    if not isinstance(data, list):
        raise ValueError("Expected a top-level JSON array")
    return data


def nonempty(value):
    if value is None:
        return False
    if isinstance(value, str):
        return bool(value.strip())
    return True


@lru_cache(maxsize=16384)
def _parse_duration_text(text: str):
    if text.isascii() and text.isdigit():
        value = int(text)
        if value == 0:
            return None, "zero"
        if value > MAX_STORABLE_DURATION_MS:
            return None, "non_finite"
        return value, "positive_integer"
    if text.isascii() and len(text) > 1 and text[0] == "-" and text[1:].isdigit():
        return None, "negative"
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None, "non_numeric"
    if not number.is_finite():
        return None, "non_finite"
    if number < 0:
        return None, "negative"
    if number == 0:
        return None, "zero"
    if number != number.to_integral_value():
        return None, "non_integer"
    if number > MAX_STORABLE_DURATION_MS:
        return None, "non_finite"
    return int(number), "positive_integer"


def parse_duration_ms(raw):
    if raw is None:
        return None, "blank"
    text = str(raw).strip()
    if not text:
        return None, "blank"
    return _parse_duration_text(text)


@lru_cache(maxsize=4096)
def _parse_utc_offset_text(text: str):
    if text.isascii():
        digits = text[1:] if text[0] in "+-" else text
        if digits.isdigit():
            return int(text)
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite() or number != number.to_integral_value():
        return None
    return int(number)


def parse_utc_offset_seconds(raw):
    if raw is None:
        return None
    text = str(raw).strip()
    if not text:
        return None
    return _parse_utc_offset_text(text)



def build_track_index(tracks):
    by_key = defaultdict(list)
    artist_displays = defaultdict(Counter)
    genre_displays = defaultdict(Counter)

    for track in tracks:
        if not isinstance(track, dict):
            continue
        title_key = normalize_text(track.get("Title"))
        album_key = normalize_text(track.get("Album"))
        if not title_key or not album_key:
            continue
        artist_key = normalize_text(track.get("Artist"))
        genre_key = normalize_text(track.get("Genre"))
        by_key[(title_key, album_key)].append((artist_key, genre_key))
        if artist_key:
            display = clean_display(track.get("Artist"))
            if display:
                artist_displays[artist_key][display] += 1
        if genre_key:
            display = clean_display(track.get("Genre"))
            if display:
                genre_displays[genre_key][display] += 1

    def choose_display(counter_map):
        chosen = {}
        for key, counts in counter_map.items():
            chosen[key] = sorted(counts.items(), key=lambda item: (-item[1], item[0]))[0][0]
        return chosen

    return {
        "by_key": dict(by_key),
        "artist_display": choose_display(artist_displays),
        "genre_display": choose_display(genre_displays),
    }


def classify_match(song_name, album_name, index):
    """Classify an event against the library index.

    Returns (status, reason, artist_key, genre_key). Status is unique,
    ambiguous, or unmatched. Only unique matches may be attributed.
    """
    title_key = normalize_text(song_name)
    album_key = normalize_text(album_name)
    if not title_key or not album_key:
        return "unmatched", "missing_title_or_album", "", ""
    candidates = index["by_key"].get((title_key, album_key))
    if not candidates:
        return "unmatched", "not_in_library", "", ""
    first = candidates[0]
    for candidate in candidates[1:]:
        if candidate != first:
            return "ambiguous", "conflicting_metadata", "", ""
    return "unique", "unique_match", first[0], first[1]



def playlist_items(playlist):
    value = playlist.get("Playlist Item Identifiers")
    if value is None or value == "":
        return []
    if isinstance(value, (list, tuple, set)):
        return [canonical_id(item) for item in value if canonical_id(item)]
    if isinstance(value, str):
        return [item.strip() for item in value.split(",") if item.strip()]
    return []


