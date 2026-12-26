#!/usr/bin/env python3
"""Provisional descriptive profile of an Apple Music library export.

This script reads the exported Apple Music Activity files locally (read-only),
profiles the zipped Library Tracks and Playlists JSON plus the daily tracks CSV,
and conservatively matches AUDIO PLAY_END events to library tracks by exact
normalized title + album. It writes a private Markdown report and JSON file to
analysis/local/library.* by default. No network access is used and stdout only
contains safe aggregate counts (never names, identifiers, or rows).
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import os
import sys
from pathlib import Path

from amstats import common
from amstats.storage import private_io
import re
import sys
import unicodedata
import zipfile
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from functools import lru_cache
from pathlib import Path

TRACKS_ZIP = "Apple Music Library Tracks.json.zip"
PLAYLISTS_ZIP = "Apple Music Library Playlists.json.zip"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"
DAILY_TRACKS_CSV = "Apple Music - Play History Daily Tracks.csv"
REQUIRED_FILES = (TRACKS_ZIP, PLAYLISTS_ZIP, PLAY_ACTIVITY_CSV, DAILY_TRACKS_CSV)
MAX_STORABLE_DURATION_MS = (1 << 63) - 1

DAYPART_BUCKETS = (
    ("night_00_05", "Night (00:00-05:59)", range(0, 6)),
    ("morning_06_11", "Morning (06:00-11:59)", range(6, 12)),
    ("afternoon_12_17", "Afternoon (12:00-17:59)", range(12, 18)),
    ("evening_18_23", "Evening (18:00-23:59)", range(18, 24)),
)
MS_PER_DAY = 86_400_000

TRACK_COVERAGE_FIELDS = (
    "Title",
    "Artist",
    "Album",
    "Album Artist",
    "Genre",
    "Track Duration",
    "Track Year",
    "Apple Music Track Identifier",
    "Purchased Track Identifier",
    "Playlist Only Track",
    "Last Played Date",
)

HISTORY_MS_PER_HOUR = 3_600_000
CATALOG_NAMESPACE_GROUPS = (
    "both_namespaces",
    "apple_music_only",
    "purchased_only",
    "unmatched",
)
CARDINALITY_GROUPS = (
    "single_library_track",
    "duplicate_catalog_id",
    "unmatched",
)
PLAYLIST_ONLY_FIELD_STATES = (
    "all_true",
    "all_false",
    "all_absent",
    "true_false_conflict",
    "true_and_absent_mixed",
    "false_and_absent_mixed",
)
PLAYLIST_REFERENCE_STATES = (
    "all_referenced",
    "all_not_referenced",
    "mixed_reference",
)
REPEAT_BUCKETS = ("1", "2-4", "5-9", "10-24", "25+")


_WHITESPACE_RE = re.compile(r"\s+")
_TEXT_CACHE_MAXSIZE = 65536


@lru_cache(maxsize=_TEXT_CACHE_MAXSIZE)
def _normalize_text_cached(text: str) -> str:
    if not text:
        return ""
    if text.isascii():
        text = text.lower()
    else:
        text = unicodedata.normalize("NFC", text).casefold()
    # str.split() has the same Unicode whitespace definition as \s+, so
    # joining with one ASCII space matches collapse-and-trim exactly.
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
    """Return a display-safe, single-line string without changing wording."""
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


def pct(part, whole):
    return round((100.0 * part / whole), 2) if whole else 0.0


def classify_membership_flag(value):
    """Classify Playlist Only Track into playlist-only / saved / unknown."""
    if value is True:
        return "playlist_only"
    if value is False:
        return "saved"
    if isinstance(value, str):
        lowered = value.strip().casefold()
        if lowered == "true":
            return "playlist_only"
        if lowered == "false":
            return "saved"
    return "unknown_membership"


def is_explicit_true(value):
    if value is True:
        return True
    if isinstance(value, str) and value.strip().casefold() == "true":
        return True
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
    """Load the JSON array from a zip archive without extracting it to disk."""
    with zipfile.ZipFile(path) as archive:
        members = [
            item
            for item in archive.infolist()
            if not item.is_dir() and item.filename.lower().endswith(".json")
        ]
        if not members:
            raise ValueError("No JSON member found in archive")
        members.sort(key=lambda item: (item.filename.startswith("__MACOSX"), -item.file_size))
        with archive.open(members[0]) as handle:
            data = json.load(handle)
    if not isinstance(data, list):
        raise ValueError("Expected a top-level JSON array")
    return data


def read_csv_rows(path):
    with open(path, newline="", encoding="utf-8-sig") as handle:
        return list(csv.DictReader(handle))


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
    """Return (integer_ms_or_None, category) for Play Duration Milliseconds.

    Only finite positive integers are returned as comparable time. Every other
    value receives a separate anomaly category; no value is capped or deduped.
    """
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


@lru_cache(maxsize=4096)
def _parse_event_utc_datetime(text: str):
    try:
        parsed = dt.datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is not None:
        parsed = parsed.astimezone(dt.timezone.utc).replace(tzinfo=None)
    return parsed


def local_from_event(end_timestamp, utc_offset_seconds):
    """Convert Event End Timestamp (UTC) to local time using UTC offset."""
    if end_timestamp is None:
        return None
    text = str(end_timestamp).strip()
    if not text:
        return None
    offset = parse_utc_offset_seconds(utc_offset_seconds)
    if offset is None:
        return None
    parsed = _parse_event_utc_datetime(text)
    if parsed is None:
        return None
    return parsed + dt.timedelta(seconds=offset)


def daypart_key_for_hour(hour):
    for key, _label, hours in DAYPART_BUCKETS:
        if hour in hours:
            return key
    raise ValueError("Hour outside 0-23")


def build_track_index(tracks):
    """Create exact normalized (title, album) -> metadata candidates index."""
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


def index_summary(index):
    by_key = index["by_key"]
    multiplicity = Counter(len(candidates) for candidates in by_key.values())
    duplicate_keys = 0
    consistent_keys = 0
    conflicting_keys = 0
    artist_conflict_keys = 0
    genre_conflict_keys = 0
    missing_vs_known_conflict_keys = 0
    for candidates in by_key.values():
        if len(candidates) < 2:
            continue
        duplicate_keys += 1
        metadata_pairs = set(candidates)
        if len(metadata_pairs) == 1:
            consistent_keys += 1
            continue
        conflicting_keys += 1
        artists = {pair[0] for pair in metadata_pairs}
        genres = {pair[1] for pair in metadata_pairs}
        if len(artists) > 1:
            artist_conflict_keys += 1
        if len(genres) > 1:
            genre_conflict_keys += 1
        if ("" in artists and len(artists) > 1) or ("" in genres and len(genres) > 1):
            missing_vs_known_conflict_keys += 1
    return {
        "indexable_tracks": sum(len(candidates) for candidates in by_key.values()),
        "unique_title_album_keys": len(by_key),
        "key_multiplicity_distribution": {str(k): v for k, v in sorted(multiplicity.items())},
        "duplicate_keys": duplicate_keys,
        "consistent_duplicate_keys": consistent_keys,
        "conflicting_duplicate_keys": conflicting_keys,
        "conflicting_duplicate_keys_by_field": {
            "artist_conflict": artist_conflict_keys,
            "genre_conflict": genre_conflict_keys,
            "missing_vs_known_conflict": missing_vs_known_conflict_keys,
        },
    }


def profile_tracks(tracks):
    total = len(tracks)
    coverage = {}
    for field in TRACK_COVERAGE_FIELDS:
        count = sum(1 for track in tracks if nonempty(track.get(field)))
        coverage[field] = {"nonempty": count, "pct": pct(count, total)}

    content_types = Counter(clean_display(t.get("Content Type")) or "unknown" for t in tracks)
    membership_flags = Counter(classify_membership_flag(t.get("Playlist Only Track")) for t in tracks)
    duration_positive = 0
    duration_missing = 0
    for track in tracks:
        raw = track.get("Track Duration")
        value, category = parse_duration_ms(raw)
        if value is not None and category == "positive_integer":
            duration_positive += 1
        else:
            duration_missing += 1

    favorites_coverage = {
        "track_favorite_field_nonempty_rows": sum(
            1 for t in tracks if nonempty(t.get("Favorite Status - Track"))
        ),
        "track_favorite_true_rows": sum(
            1 for t in tracks if is_explicit_true(t.get("Favorite Status - Track"))
        ),
        "album_favorite_field_nonempty_rows": sum(
            1 for t in tracks if nonempty(t.get("Favorite Status - Album"))
        ),
        "album_favorite_true_rows": sum(
            1 for t in tracks if is_explicit_true(t.get("Favorite Status - Album"))
        ),
        "note": (
            "Favorites are reported independently of listening, playlist references, "
            "and membership flags; absent fields are unknown, not false."
        ),
    }

    return {
        "total_tracks": total,
        "content_type_counts": dict(sorted(content_types.items())),
        "membership_flag_counts": {
            "playlist_only": membership_flags.get("playlist_only", 0),
            "saved": membership_flags.get("saved", 0),
            "unknown_membership": membership_flags.get("unknown_membership", 0),
        },
        "metadata_coverage": coverage,
        "favorites_coverage": favorites_coverage,
        "track_duration_positive": duration_positive,
        "track_duration_missing_or_invalid": duration_missing,
        "tracks_with_nonzero_play_count": sum(
            1
            for t in tracks
            if nonempty(t.get("Track Play Count"))
            and str(t.get("Track Play Count")).strip() not in ("0", "0.0")
        ),
        "tracks_with_last_played_date": sum(1 for t in tracks if nonempty(t.get("Last Played Date"))),
    }


def playlist_items(playlist):
    value = playlist.get("Playlist Item Identifiers")
    if value is None or value == "":
        return []
    if isinstance(value, (list, tuple, set)):
        return [canonical_id(item) for item in value if canonical_id(item)]
    if isinstance(value, str):
        return [item.strip() for item in value.split(",") if item.strip()]
    return []


def overlap_bucket(size):
    if size == 0:
        return "0"
    if size <= 5:
        return "1-5"
    if size <= 20:
        return "6-20"
    if size <= 100:
        return "21-100"
    return ">100"


def profile_playlists(playlists, tracks):
    by_id = {}
    for track in tracks:
        track_id = canonical_id(track.get("Track Identifier"))
        if track_id:
            by_id[track_id] = track

    apple_ids = {
        canonical_id(t.get("Apple Music Track Identifier"))
        for t in tracks
        if canonical_id(t.get("Apple Music Track Identifier"))
    }
    purchased_ids = {
        canonical_id(t.get("Purchased Track Identifier"))
        for t in tracks
        if canonical_id(t.get("Purchased Track Identifier"))
    }

    container_type_counts = Counter()
    has_items_by_type = defaultdict(lambda: {"with_items": 0, "without_items": 0})
    total_refs = 0
    total_duplicate_refs = 0
    unresolved_refs = 0
    playlist_sets = []
    all_referenced = set()
    container_ids = set()

    for playlist in playlists:
        container_type = clean_display(playlist.get("Container Type")) or "unknown"
        container_type_counts[container_type] += 1
        container_id = canonical_id(playlist.get("Container Identifier"))
        if container_id:
            container_ids.add(container_id)
        items = playlist_items(playlist)
        if items:
            has_items_by_type[container_type]["with_items"] += 1
        else:
            has_items_by_type[container_type]["without_items"] += 1
        unique_items = set(items)
        total_refs += len(items)
        total_duplicate_refs += len(items) - len(unique_items)
        unresolved_refs += sum(1 for item in items if item not in by_id)
        resolved_items = {item for item in unique_items if item in by_id}
        if resolved_items:
            playlist_sets.append(resolved_items)
            all_referenced.update(resolved_items)

    membership_counts = Counter()
    for item_set in playlist_sets:
        for item in item_set:
            membership_counts[item] += 1

    flag_counts = Counter()
    referenced_by_flag = {
        "playlist_only": {"referenced": 0, "not_referenced": 0},
        "saved": {"referenced": 0, "not_referenced": 0},
        "unknown_membership": {"referenced": 0, "not_referenced": 0},
    }
    for track in tracks:
        track_id = canonical_id(track.get("Track Identifier"))
        flag = classify_membership_flag(track.get("Playlist Only Track"))
        flag_counts[flag] += 1
        referenced = track_id in all_referenced
        referenced_by_flag[flag]["referenced" if referenced else "not_referenced"] += 1

    membership_distribution = Counter()
    for track in tracks:
        track_id = canonical_id(track.get("Track Identifier"))
        membership_distribution[membership_counts.get(track_id, 0)] += 1

    pair_sizes = []
    for i, first in enumerate(playlist_sets):
        for second in playlist_sets[i + 1 :]:
            pair_sizes.append(len(first & second))
    nonzero_pairs = sorted(size for size in pair_sizes if size > 0)
    overlap_distribution = Counter(overlap_bucket(size) for size in pair_sizes)

    return {
        "total_playlist_containers": len(playlists),
        "container_type_counts": dict(sorted(container_type_counts.items())),
        "items_by_container_type": dict(sorted(has_items_by_type.items())),
        "containers_with_item_lists": sum(1 for p in playlists if playlist_items(p)),
        "total_item_references": total_refs,
        "unique_referenced_tracks": len(all_referenced),
        "duplicate_references_within_same_playlist": total_duplicate_refs,
        "unresolved_item_references": unresolved_refs,
        "membership_flag_counts": {
            "playlist_only": flag_counts.get("playlist_only", 0),
            "saved": flag_counts.get("saved", 0),
            "unknown_membership": flag_counts.get("unknown_membership", 0),
        },
        "membership_by_playlist_reference": referenced_by_flag,
        "tracks_in_any_playlist": sum(1 for t in tracks if canonical_id(t.get("Track Identifier")) in all_referenced),
        "tracks_in_no_playlist": sum(1 for t in tracks if canonical_id(t.get("Track Identifier")) not in all_referenced),
        "playlist_count_per_track_distribution": {
            str(k): v for k, v in sorted(membership_distribution.items())
        },
        "playlist_overlap": {
            "playlists_with_resolved_items": len(playlist_sets),
            "playlist_pairs": len(pair_sizes),
            "pairs_with_any_overlap": len(nonzero_pairs),
            "pairs_without_overlap": len(pair_sizes) - len(nonzero_pairs),
            "max_pairwise_intersection": max(pair_sizes) if pair_sizes else 0,
            "median_nonzero_intersection": (
                nonzero_pairs[len(nonzero_pairs) // 2] if nonzero_pairs else 0
            ),
            "pair_intersection_distribution": {
                bucket: overlap_distribution.get(bucket, 0)
                for bucket in ("0", "1-5", "6-20", "21-100", ">100")
            },
        },
        "playlist_id_compatibility": {
            "unique_playlist_item_ids_matching_track_identifier": len(
                {item for item_set in playlist_sets for item in item_set}
            ),
            "unique_playlist_item_ids_matching_apple_music_track_identifier": len(
                all_referenced & apple_ids
            ),
            "unique_playlist_item_ids_matching_purchased_track_identifier": len(
                all_referenced & purchased_ids
            ),
            "container_identifiers_overlapping_track_identifier": len(container_ids & set(by_id)),
            "unresolved_item_references": unresolved_refs,
        },
    }


def profile_library_ids(tracks):
    fields = ["Track Identifier", "Apple Music Track Identifier", "Purchased Track Identifier"]
    result = {"fields": {}, "catalog_namespace_cross_tab": {}}
    value_sets = {}
    for field in fields:
        values = [
            canonical_id(track.get(field))
            for track in tracks
            if canonical_id(track.get(field))
        ]
        counts = Counter(values)
        value_sets[field] = set(values)
        result["fields"][field] = {
            "nonempty_rows": len(values),
            "unique_values": len(counts),
            "duplicate_values": sum(1 for count in counts.values() if count > 1),
            "rows_with_duplicate_value": sum(count for count in counts.values() if count > 1),
        }
    apple = value_sets["Apple Music Track Identifier"]
    purchased = value_sets["Purchased Track Identifier"]
    result["catalog_namespace_cross_tab"] = {
        "both": len(apple & purchased),
        "apple_music_only": len(apple - purchased),
        "purchased_only": len(purchased - apple),
        "either": len(apple | purchased),
    }
    return result


def profile_play_activity(rows, tracks, top_n=15):
    event_type_counts = Counter(clean_display(row.get("Event Type")) or "unknown" for row in rows)
    media_type_counts = Counter(clean_display(row.get("Media Type")) or "unknown" for row in rows)
    selected = [
        row
        for row in rows
        if clean_display(row.get("Media Type")) == "AUDIO"
        and clean_display(row.get("Event Type")) == "PLAY_END"
    ]

    index = build_track_index(tracks)
    idx_summary = index_summary(index)

    status_counts = Counter()
    status_ms = Counter()
    status_bad_duration = defaultdict(Counter)
    unmatched_reason_counts = Counter()
    unmatched_reason_ms = Counter()
    duration_categories = Counter()
    over_24h = {"events": 0, "ms": 0}

    hourly = {
        hour: {
            "matched_events": 0,
            "ambiguous_events": 0,
            "unmatched_events": 0,
            "matched_ms": 0,
            "ambiguous_ms": 0,
            "unmatched_ms": 0,
        }
        for hour in range(24)
    }
    dayparts = {
        key: {
            "matched_events": 0,
            "ambiguous_events": 0,
            "unmatched_events": 0,
            "matched_ms": 0,
            "ambiguous_ms": 0,
            "unmatched_ms": 0,
        }
        for key, _label, _hours in DAYPART_BUCKETS
    }
    time_parse_failures = 0

    artist_events = Counter()
    artist_ms = Counter()
    genre_events = Counter()
    genre_ms = Counter()
    unknown_artist = {"events": 0, "ms": 0}
    unknown_genre = {"events": 0, "ms": 0}

    metadata = Counter()
    for row in selected:
        song = clean_display(row.get("Song Name"))
        album = clean_display(row.get("Album Name"))
        if song:
            metadata["song_name_nonempty"] += 1
        if album:
            metadata["album_name_nonempty"] += 1
        if song and album:
            metadata["both_song_and_album_nonempty"] += 1
        elif song or album:
            metadata["one_of_song_or_album_blank"] += 1
        else:
            metadata["both_song_and_album_blank"] += 1

        status, reason, artist_key, genre_key = classify_match(song, album, index)
        status_counts[status] += 1
        if status == "unmatched":
            unmatched_reason_counts[reason] += 1

        value, duration_category = parse_duration_ms(row.get("Play Duration Milliseconds"))
        duration_categories[duration_category] += 1
        if value is None:
            status_bad_duration[status][duration_category] += 1
        else:
            status_ms[status] += value
            if status == "unmatched":
                unmatched_reason_ms[reason] += value
            if value > MS_PER_DAY:
                over_24h["events"] += 1
                over_24h["ms"] += value
            if status == "unique":
                if artist_key:
                    artist_events[artist_key] += 1
                    artist_ms[artist_key] += value
                else:
                    unknown_artist["events"] += 1
                    unknown_artist["ms"] += value
                if genre_key:
                    genre_events[genre_key] += 1
                    genre_ms[genre_key] += value
                else:
                    unknown_genre["events"] += 1
                    unknown_genre["ms"] += value

        local_dt = local_from_event(
            row.get("Event End Timestamp"), row.get("UTC Offset In Seconds")
        )
        if local_dt is None:
            time_parse_failures += 1
            continue
        hour_bucket = hourly[local_dt.hour]
        daypart_bucket = dayparts[daypart_key_for_hour(local_dt.hour)]
        for bucket in (hour_bucket, daypart_bucket):
            if status == "unique":
                bucket["matched_events"] += 1
                if value is not None:
                    bucket["matched_ms"] += value
            elif status == "ambiguous":
                bucket["ambiguous_events"] += 1
                if value is not None:
                    bucket["ambiguous_ms"] += value
            else:
                bucket["unmatched_events"] += 1
                if value is not None:
                    bucket["unmatched_ms"] += value

    total_selected = len(selected)
    comparable_events = duration_categories.get("positive_integer", 0)
    comparable_ms_total = sum(status_ms.values())
    anomalies = {
        "excluded_from_time_sums": {
            "total_events": total_selected - comparable_events,
            "zero_ms": duration_categories.get("zero", 0),
            "negative_ms": duration_categories.get("negative", 0),
            "non_integer_ms": duration_categories.get("non_integer", 0),
            "non_numeric_ms": duration_categories.get("non_numeric", 0),
            "non_finite_ms": duration_categories.get("non_finite", 0),
            "blank_ms": duration_categories.get("blank", 0),
        },
        "included_but_flagged": {
            "over_24h_ms_events": over_24h["events"],
            "over_24h_ms": over_24h["ms"],
        },
        "excluded_by_status": {
            status: dict(sorted(status_bad_duration.get(status, {}).items()))
            for status in ("unique", "ambiguous", "unmatched")
        },
    }

    def status_block(status):
        events = status_counts.get(status, 0)
        ms_value = status_ms.get(status, 0)
        return {
            "events": events,
            "event_share_pct": pct(events, total_selected),
            "ms": ms_value,
            "ms_share_pct": pct(ms_value, comparable_ms_total),
        }

    unmatched_events = unmatched_reason_counts.get("missing_title_or_album", 0) + unmatched_reason_counts.get(
        "not_in_library", 0
    )
    unmatched_ms_value = unmatched_reason_ms.get("missing_title_or_album", 0) + unmatched_reason_ms.get(
        "not_in_library", 0
    )

    def finalize_bucket(bucket):
        unknown_events = bucket["ambiguous_events"] + bucket["unmatched_events"]
        unknown_ms = bucket["ambiguous_ms"] + bucket["unmatched_ms"]
        total_events = bucket["matched_events"] + unknown_events
        total_ms = bucket["matched_ms"] + unknown_ms
        return {
            "matched_events": bucket["matched_events"],
            "ambiguous_events": bucket["ambiguous_events"],
            "unmatched_events": bucket["unmatched_events"],
            "unknown_events": unknown_events,
            "total_events": total_events,
            "matched_ms": bucket["matched_ms"],
            "ambiguous_ms": bucket["ambiguous_ms"],
            "unmatched_ms": bucket["unmatched_ms"],
            "unknown_ms": unknown_ms,
            "total_ms": total_ms,
            "matched_event_share_pct": pct(bucket["matched_events"], total_events),
            "matched_ms_share_pct": pct(bucket["matched_ms"], total_ms),
        }

    def top_list(event_counter, ms_counter, display_map, matched_ms_total):
        ordered = sorted(
            ms_counter,
            key=lambda key: (-ms_counter[key], -event_counter[key], key),
        )
        entries = []
        for rank, key in enumerate(ordered[:top_n], start=1):
            entries.append(
                {
                    "rank": rank,
                    "name": display_map.get(key, key),
                    "events": event_counter[key],
                    "ms": ms_counter[key],
                    "share_of_matched_events_pct": pct(event_counter[key], status_counts.get("unique", 0)),
                    "share_of_matched_ms_pct": pct(ms_counter[key], matched_ms_total),
                }
            )
        return entries

    matched_unique_events = status_counts.get("unique", 0)
    matched_unique_ms = status_ms.get("unique", 0)

    hourly_rows = []
    for hour in range(24):
        row = {"hour": hour}
        row.update(finalize_bucket(hourly[hour]))
        hourly_rows.append(row)

    daypart_rows = []
    for key, label, _hours in DAYPART_BUCKETS:
        row = {"key": key, "label": label}
        row.update(finalize_bucket(dayparts[key]))
        daypart_rows.append(row)

    return {
        "total_play_activity_rows": len(rows),
        "event_type_counts": dict(sorted(event_type_counts.items())),
        "media_type_counts": dict(sorted(media_type_counts.items())),
        "event_filter": "Media Type == AUDIO and Event Type == PLAY_END",
        "audio_play_end_rows": total_selected,
        "metadata_coverage": {
            "song_name_nonempty": metadata.get("song_name_nonempty", 0),
            "album_name_nonempty": metadata.get("album_name_nonempty", 0),
            "both_song_and_album_nonempty": metadata.get("both_song_and_album_nonempty", 0),
            "one_of_song_or_album_blank": metadata.get("one_of_song_or_album_blank", 0),
            "both_song_and_album_blank": metadata.get("both_song_and_album_blank", 0),
            "container_artist_name_nonempty": sum(
                1 for row in selected if clean_display(row.get("Container Artist Name"))
            ),
        },
        "matching_index": idx_summary,
        "duration_parsing": {
            "positive_integer_events_included": comparable_events,
            "comparable_ms_total": comparable_ms_total,
            "comparable_hours_total": round(comparable_ms_total / 3_600_000.0, 2),
            "anomalies": anomalies,
        },
        "match_summary": {
            "total_events": total_selected,
            "comparable_ms_total": comparable_ms_total,
            "by_status": {
                "unique": status_block("unique"),
                "ambiguous": status_block("ambiguous"),
                "unmatched": {
                    "events": unmatched_events,
                    "event_share_pct": pct(unmatched_events, total_selected),
                    "ms": unmatched_ms_value,
                    "ms_share_pct": pct(unmatched_ms_value, comparable_ms_total),
                    "by_reason": {
                        "missing_title_or_album": {
                            "events": unmatched_reason_counts.get("missing_title_or_album", 0),
                            "ms": unmatched_reason_ms.get("missing_title_or_album", 0),
                        },
                        "not_in_library": {
                            "events": unmatched_reason_counts.get("not_in_library", 0),
                            "ms": unmatched_reason_ms.get("not_in_library", 0),
                        },
                    },
                },
            },
        },
        "local_time": {
            "rule": "UTC Event End Timestamp converted with UTC Offset In Seconds",
            "time_parse_failures": time_parse_failures,
            "hourly": hourly_rows,
            "daypart": daypart_rows,
        },
        "top_artists": top_list(
            artist_events, artist_ms, index["artist_display"], matched_unique_ms
        ),
        "top_genres": top_list(
            genre_events, genre_ms, index["genre_display"], matched_unique_ms
        ),
        "top_lists_limit": top_n,
        "unknown_artist_bucket": {
            "events": unknown_artist["events"],
            "ms": unknown_artist["ms"],
            "share_of_matched_events_pct": pct(unknown_artist["events"], matched_unique_events),
            "share_of_matched_ms_pct": pct(unknown_artist["ms"], matched_unique_ms),
        },
        "unknown_genre_bucket": {
            "events": unknown_genre["events"],
            "ms": unknown_genre["ms"],
            "share_of_matched_events_pct": pct(unknown_genre["events"], matched_unique_events),
            "share_of_matched_ms_pct": pct(unknown_genre["ms"], matched_unique_ms),
        },
    }


def profile_daily_tracks(rows, tracks):
    total = len(rows)
    track_ids = [canonical_id(row.get("Track Identifier")) for row in rows]
    distinct_ids = {value for value in track_ids if value}

    track_id_set = {
        canonical_id(t.get("Track Identifier"))
        for t in tracks
        if canonical_id(t.get("Track Identifier"))
    }
    apple_ids = {
        canonical_id(t.get("Apple Music Track Identifier"))
        for t in tracks
        if canonical_id(t.get("Apple Music Track Identifier"))
    }
    purchased_ids = {
        canonical_id(t.get("Purchased Track Identifier"))
        for t in tracks
        if canonical_id(t.get("Purchased Track Identifier"))
    }

    dates = []
    bad_dates = 0
    for row in rows:
        raw = clean_display(row.get("Date Played"))
        if len(raw) == 8 and raw.isascii() and raw.isdigit():
            try:
                dates.append(dt.date(int(raw[:4]), int(raw[4:6]), int(raw[6:8])))
                continue
            except ValueError:
                pass
        bad_dates += 1

    duration_categories = Counter()
    positive_duration_ms = 0
    for row in rows:
        value, category = parse_duration_ms(row.get("Play Duration Milliseconds"))
        duration_categories[category] += 1
        if value is not None:
            positive_duration_ms += value

    hours_lengths = Counter()
    valid_hours_rows = 0
    for row in rows:
        raw = clean_display(row.get("Hours"))
        if not raw:
            continue
        parts = [part.strip() for part in raw.split(",")]
        if parts and all(part.isdigit() and 0 <= int(part) <= 23 for part in parts):
            valid_hours_rows += 1
            hours_lengths[len(parts)] += 1

    media_types = Counter(clean_display(row.get("Media type")) or "unknown" for row in rows)
    source_types = Counter(clean_display(row.get("Source Type")) or "unknown" for row in rows)
    end_reasons = Counter(clean_display(row.get("End Reason Type")) or "unknown" for row in rows)

    id_cross_tab = Counter()
    for value in distinct_ids:
        in_apple = value in apple_ids
        in_purchased = value in purchased_ids
        if in_apple and in_purchased:
            id_cross_tab["both"] += 1
        elif in_apple:
            id_cross_tab["apple_music_only"] += 1
        elif in_purchased:
            id_cross_tab["purchased_only"] += 1
        else:
            id_cross_tab["neither"] += 1

    row_match_apple = sum(1 for value in track_ids if value in apple_ids)
    row_match_purchased = sum(1 for value in track_ids if value in purchased_ids)
    row_match_either = sum(
        1 for value in track_ids if value in apple_ids or value in purchased_ids
    )

    track_reference_na = sum(
        1 for row in rows if clean_display(row.get("Track Reference")) == "N/A"
    )
    descriptions_with_separator = sum(
        1 for row in rows if " - " in clean_display(row.get("Track Description"))
    )

    return {
        "total_rows": total,
        "distinct_track_identifiers": len(distinct_ids),
        "date_range": {
            "min": min(dates).isoformat() if dates else None,
            "max": max(dates).isoformat() if dates else None,
            "distinct_days": len(set(dates)),
            "span_days_inclusive": ((max(dates) - min(dates)).days + 1) if dates else 0,
            "unparsed_dates": bad_dates,
        },
        "media_type_counts": dict(sorted(media_types.items())),
        "source_type_counts": dict(sorted(source_types.items())),
        "end_reason_counts": dict(sorted(end_reasons.items())),
        "duration_categories": {
            "positive_integer": duration_categories.get("positive_integer", 0),
            "zero": duration_categories.get("zero", 0),
            "negative": duration_categories.get("negative", 0),
            "non_integer": duration_categories.get("non_integer", 0),
            "non_numeric": duration_categories.get("non_numeric", 0),
            "non_finite": duration_categories.get("non_finite", 0),
            "blank": duration_categories.get("blank", 0),
        },
        "positive_duration_ms_total": positive_duration_ms,
        "rows_with_nonzero_play_count": sum(
            1
            for row in rows
            if clean_display(row.get("Play Count")) not in ("", "0", "0.0")
        ),
        "rows_with_nonzero_skip_count": sum(
            1
            for row in rows
            if clean_display(row.get("Skip Count")) not in ("", "0", "0.0")
        ),
        "hours_field": {
            "rows_with_valid_hour_lists": valid_hours_rows,
            "hour_list_length_distribution": {
                str(k): v for k, v in sorted(hours_lengths.items())
            },
        },
        "metadata_coverage": {
            "track_identifier_nonempty": sum(1 for v in track_ids if v),
            "track_description_nonempty": sum(
                1 for row in rows if clean_display(row.get("Track Description"))
            ),
            "track_description_with_hyphen_separator": descriptions_with_separator,
            "track_reference_nonempty": sum(
                1 for row in rows if clean_display(row.get("Track Reference"))
            ),
            "track_reference_na": track_reference_na,
        },
        "id_compatibility": {
            "distinct_daily_ids_matching_track_identifier": len(distinct_ids & track_id_set),
            "distinct_daily_ids_matching_apple_music_track_identifier": len(distinct_ids & apple_ids),
            "distinct_daily_ids_matching_purchased_track_identifier": len(distinct_ids & purchased_ids),
            "distinct_daily_id_cross_tab": {
                "both": id_cross_tab.get("both", 0),
                "apple_music_only": id_cross_tab.get("apple_music_only", 0),
                "purchased_only": id_cross_tab.get("purchased_only", 0),
                "neither": id_cross_tab.get("neither", 0),
            },
            "rows_matching_apple_music_track_identifier": row_match_apple,
            "rows_matching_purchased_track_identifier": row_match_purchased,
            "rows_matching_either_catalog_identifier": row_match_either,
            "rows_matching_track_identifier": sum(1 for value in track_ids if value in track_id_set),
        },
    }


def repeat_bucket_label(count):
    if count <= 1:
        return "1"
    if count <= 4:
        return "2-4"
    if count <= 9:
        return "5-9"
    if count <= 24:
        return "10-24"
    return "25+"


def _daily_id_stats(daily_id, by_id):
    group_rows = by_id.get(daily_id, [])
    row_count = len(group_rows)
    group_dates = set()
    group_ms = 0
    group_positive = 0
    for row in group_rows:
        value, _category = parse_duration_ms(row.get("Play Duration Milliseconds"))
        if value is not None:
            group_positive += 1
            group_ms += value
        group_dates.add(clean_display(row.get("Date Played")))
    return row_count, group_positive, group_ms, len(group_dates)


def summarize_daily_id_group(ids, by_id, stats_by_id=None):
    """Aggregate daily-history rows for a set of distinct daily track IDs."""
    ids = list(ids)
    distinct_ids = len(ids)
    rows = 0
    positive_rows = 0
    duration_ms = 0
    row_counts = []
    date_counts = []
    repeat_row_ids = 0
    rows_from_repeat = 0
    ms_from_repeat = 0
    repeat_date_ids = 0

    for daily_id in ids:
        stats = stats_by_id.get(daily_id) if stats_by_id is not None else None
        if stats is None:
            row_count, group_positive, group_ms, date_count = _daily_id_stats(
                daily_id, by_id
            )
        else:
            row_count, group_positive, group_ms, date_count = stats
        row_counts.append(row_count)
        rows += row_count
        positive_rows += group_positive
        duration_ms += group_ms
        if row_count >= 2:
            repeat_row_ids += 1
            rows_from_repeat += row_count
            ms_from_repeat += group_ms
        date_counts.append(date_count)
        if date_count >= 2:
            repeat_date_ids += 1

    row_distribution = Counter(repeat_bucket_label(count) for count in row_counts)
    date_distribution = Counter(repeat_bucket_label(count) for count in date_counts)
    return {
        "distinct_ids": distinct_ids,
        "rows": rows,
        "positive_duration_rows": positive_rows,
        "zero_duration_rows": rows - positive_rows,
        "duration_ms": duration_ms,
        "hours": round(duration_ms / HISTORY_MS_PER_HOUR, 4),
        "repeat": {
            "single_row_ids": distinct_ids - repeat_row_ids,
            "repeat_row_ids": repeat_row_ids,
            "repeat_row_id_share_pct": pct(repeat_row_ids, distinct_ids),
            "rows_from_repeat_row_ids": rows_from_repeat,
            "rows_from_repeat_row_ids_share_pct": pct(rows_from_repeat, rows),
            "ms_from_repeat_row_ids": ms_from_repeat,
            "ms_from_repeat_row_ids_share_pct": pct(ms_from_repeat, duration_ms),
            "repeat_date_ids": repeat_date_ids,
            "repeat_date_id_share_pct": pct(repeat_date_ids, distinct_ids),
            "rows_per_id_distribution": {
                bucket: row_distribution.get(bucket, 0) for bucket in REPEAT_BUCKETS
            },
            "dates_per_id_distribution": {
                bucket: date_distribution.get(bucket, 0) for bucket in REPEAT_BUCKETS
            },
            "max_rows_per_id": max(row_counts) if row_counts else 0,
            "max_distinct_dates_per_id": max(date_counts) if date_counts else 0,
        },
    }


def denominator_values(summary):
    return {
        "distinct_ids": summary["distinct_ids"],
        "rows": summary["rows"],
        "positive_duration_rows": summary["positive_duration_rows"],
        "duration_ms": summary["duration_ms"],
        "hours": summary["hours"],
    }


def add_history_shares(summary, bases):
    """Return summary with explicit shares against each supplied denominator."""
    result = dict(summary)
    for label, denom in bases.items():
        result[f"distinct_id_share_pct_{label}"] = pct(
            summary["distinct_ids"], denom["distinct_ids"]
        )
        result[f"rows_share_pct_{label}"] = pct(summary["rows"], denom["rows"])
        result[f"ms_share_pct_{label}"] = pct(summary["duration_ms"], denom["duration_ms"])
    return result


def playlist_only_field_state(track):
    classification = classify_membership_flag(track.get("Playlist Only Track"))
    return {
        "playlist_only": "true",
        "saved": "false",
        "unknown_membership": "absent",
    }[classification]


def playlist_only_group_state(states):
    state_set = set(states)
    if state_set == {"true"}:
        return "all_true"
    if state_set == {"false"}:
        return "all_false"
    if state_set == {"absent"}:
        return "all_absent"
    if "true" in state_set and "false" in state_set:
        return "true_false_conflict"
    if state_set == {"true", "absent"}:
        return "true_and_absent_mixed"
    if state_set == {"false", "absent"}:
        return "false_and_absent_mixed"
    return "other"


def playlist_reference_group_state(reference_flags):
    state_set = set(reference_flags)
    if state_set == {True}:
        return "all_referenced"
    if state_set == {False}:
        return "all_not_referenced"
    return "mixed_reference"


def categorized_daily_summaries(ids_by_category, category_order, by_id, bases, stats_by_id=None):
    return {
        category: add_history_shares(
            summarize_daily_id_group(
                ids_by_category.get(category, []), by_id, stats_by_id
            ),
            bases,
        )
        for category in category_order
    }


def audit_daily_catalog_ids(daily_rows, tracks, playlists):
    """Audit daily history IDs against catalog/link namespaces and library flags.

    Every daily-history row is included regardless of library or playlist
    membership. The audit reports descriptive overlaps and conflicts only; it
    never infers abandonment, dislike, ownership, or manual intent.
    """
    by_id = defaultdict(list)
    for row in daily_rows:
        daily_id = canonical_id(row.get("Track Identifier"))
        if daily_id:
            by_id[daily_id].append(row)

    referenced_track_ids = set()
    for playlist in playlists:
        referenced_track_ids.update(playlist_items(playlist))

    tracks_by_catalog_id = defaultdict(dict)
    apple_ids = set()
    purchased_ids = set()
    for index, track in enumerate(tracks):
        track_key = canonical_id(track.get("Track Identifier")) or f"__row_{index}"
        apple_id = canonical_id(track.get("Apple Music Track Identifier"))
        purchased_id = canonical_id(track.get("Purchased Track Identifier"))
        if apple_id:
            apple_ids.add(apple_id)
            tracks_by_catalog_id[apple_id][track_key] = track
        if purchased_id:
            purchased_ids.add(purchased_id)
            tracks_by_catalog_id[purchased_id][track_key] = track

    id_info = {}
    for daily_id, group_rows in by_id.items():
        in_apple = daily_id in apple_ids
        in_purchased = daily_id in purchased_ids
        if in_apple and in_purchased:
            namespace = "both_namespaces"
        elif in_apple:
            namespace = "apple_music_only"
        elif in_purchased:
            namespace = "purchased_only"
        else:
            namespace = "unmatched"
        matched_tracks = list(tracks_by_catalog_id.get(daily_id, {}).values())
        if not matched_tracks:
            cardinality = "unmatched"
            field_state = None
            reference_state = None
        else:
            cardinality = (
                "single_library_track"
                if len(matched_tracks) == 1
                else "duplicate_catalog_id"
            )
            field_state = playlist_only_group_state(
                [playlist_only_field_state(track) for track in matched_tracks]
            )
            reference_state = playlist_reference_group_state(
                [
                    canonical_id(track.get("Track Identifier")) in referenced_track_ids
                    for track in matched_tracks
                ]
            )
        id_info[daily_id] = {
            "namespace": namespace,
            "cardinality": cardinality,
            "field_state": field_state,
            "reference_state": reference_state,
            "matched_track_count": len(matched_tracks),
        }

    all_ids = list(by_id.keys())
    stats_by_id = {
        daily_id: _daily_id_stats(daily_id, by_id) for daily_id in all_ids
    }
    namespace_ids = {group: [] for group in CATALOG_NAMESPACE_GROUPS}
    cardinality_ids = {group: [] for group in CARDINALITY_GROUPS}
    matched_ids = []
    duplicate_ids = []
    field_state_ids = {state: [] for state in PLAYLIST_ONLY_FIELD_STATES}
    reference_state_ids = {state: [] for state in PLAYLIST_REFERENCE_STATES}
    cross_ids = {
        field_state: {ref_state: [] for ref_state in PLAYLIST_REFERENCE_STATES}
        for field_state in PLAYLIST_ONLY_FIELD_STATES
    }
    for daily_id in all_ids:
        info = id_info[daily_id]
        namespace_ids[info["namespace"]].append(daily_id)
        cardinality_ids[info["cardinality"]].append(daily_id)
        if info["namespace"] != "unmatched":
            matched_ids.append(daily_id)
            field_state_ids[info["field_state"]].append(daily_id)
            reference_state_ids[info["reference_state"]].append(daily_id)
            cross_ids[info["field_state"]][info["reference_state"]].append(daily_id)
        if info["cardinality"] == "duplicate_catalog_id":
            duplicate_ids.append(daily_id)

    all_summary_base = summarize_daily_id_group(all_ids, by_id, stats_by_id)
    matched_summary_base = summarize_daily_id_group(matched_ids, by_id, stats_by_id)
    unmatched_summary_base = summarize_daily_id_group(namespace_ids["unmatched"], by_id, stats_by_id)
    single_summary_base = summarize_daily_id_group(
        cardinality_ids["single_library_track"], by_id, stats_by_id
    )
    duplicate_summary_base = summarize_daily_id_group(
        duplicate_ids, by_id, stats_by_id
    )

    denom_all = denominator_values(all_summary_base)
    denom_matched = denominator_values(matched_summary_base)
    denom_single = denominator_values(single_summary_base)
    denom_duplicate = denominator_values(duplicate_summary_base)
    denom_unmatched = denominator_values(unmatched_summary_base)

    bases_all = {"of_all_history": denom_all}
    bases_matched_and_all = {
        "of_all_history": denom_all,
        "of_matched_history": denom_matched,
    }

    namespace_groups = {}
    for group in CATALOG_NAMESPACE_GROUPS:
        summary = summarize_daily_id_group(namespace_ids[group], by_id, stats_by_id)
        bases = bases_all if group == "unmatched" else bases_matched_and_all
        namespace_groups[group] = add_history_shares(summary, bases)

    cardinality_groups = {}
    for group in CARDINALITY_GROUPS:
        summary = summarize_daily_id_group(cardinality_ids[group], by_id, stats_by_id)
        bases = bases_all if group == "unmatched" else bases_matched_and_all
        cardinality_groups[group] = add_history_shares(summary, bases)

    field_state_groups = categorized_daily_summaries(
        field_state_ids, PLAYLIST_ONLY_FIELD_STATES, by_id, bases_matched_and_all,
        stats_by_id,
    )
    reference_state_groups = categorized_daily_summaries(
        reference_state_ids, PLAYLIST_REFERENCE_STATES, by_id, bases_matched_and_all,
        stats_by_id,
    )
    cross_tab = {}
    for field_state in PLAYLIST_ONLY_FIELD_STATES:
        cross_tab[field_state] = {}
        for reference_state in PLAYLIST_REFERENCE_STATES:
            summary = summarize_daily_id_group(
                cross_ids[field_state][reference_state], by_id, stats_by_id
            )
            cross_tab[field_state][reference_state] = add_history_shares(
                summary, bases_matched_and_all
            )

    duplicate_field_states = categorized_daily_summaries(
        {
            state: [
                daily_id
                for daily_id in duplicate_ids
                if id_info[daily_id]["field_state"] == state
            ]
            for state in PLAYLIST_ONLY_FIELD_STATES
        },
        PLAYLIST_ONLY_FIELD_STATES,
        by_id,
        bases_matched_and_all,
        stats_by_id,
    )
    duplicate_reference_states = categorized_daily_summaries(
        {
            state: [
                daily_id
                for daily_id in duplicate_ids
                if id_info[daily_id]["reference_state"] == state
            ]
            for state in PLAYLIST_REFERENCE_STATES
        },
        PLAYLIST_REFERENCE_STATES,
        by_id,
        bases_matched_and_all,
        stats_by_id,
    )
    multiplicity_distribution = Counter(
        id_info[daily_id]["matched_track_count"] for daily_id in duplicate_ids
    )

    id_date_counts = Counter()
    for daily_id, group_rows in by_id.items():
        for row in group_rows:
            id_date_counts[(daily_id, clean_display(row.get("Date Played")))] += 1
    same_day_pairs = sum(1 for count in id_date_counts.values() if count > 1)

    return {
        "definitions": {
            "row_inclusion": (
                "All daily-history rows and distinct IDs are included regardless of "
                "library match, playlist references, flags, or favorites."
            ),
            "hours": (
                "Hours are positive integer Play Duration Milliseconds / 3,600,000. "
                "Zero-duration rows remain in row and distinct-ID denominators and add zero hours."
            ),
            "namespace_groups": (
                "Partition of daily IDs by exact membership in Apple Music and Purchased "
                "catalog identifier sets; unmatched means neither namespace."
            ),
            "cardinality_groups": (
                "Matched daily IDs grouped by number of library track rows sharing the catalog ID: "
                "one track versus duplicate catalog ID (two or more tracks)."
            ),
            "playlist_only_field_states": {
                "all_true": "Every matched library track has Playlist Only Track true.",
                "all_false": "Every matched library track has Playlist Only Track false.",
                "all_absent": "Every matched library track lacks the Playlist Only Track field.",
                "true_false_conflict": "Matched tracks disagree between true and false.",
                "true_and_absent_mixed": "Matched tracks mix true and absent field states.",
                "false_and_absent_mixed": "Matched tracks mix false and absent field states.",
            },
            "playlist_reference_states": {
                "all_referenced": "Every matched library track is referenced by at least one playlist.",
                "all_not_referenced": "No matched library track is referenced by a playlist.",
                "mixed_reference": "Matched tracks disagree on playlist references.",
            },
            "independence_guardrail": (
                "Listening, playlist-only flags, playlist references, and favorites are separate "
                "observations; absence or any flag never establishes abandonment, dislike, "
                "ownership, or manual intent, and no membership filter is applied."
            ),
        },
        "denominators": {
            "all_history": denom_all,
            "matched_catalog_ids": denom_matched,
            "single_library_track_ids": denom_single,
            "duplicate_catalog_id_ids": denom_duplicate,
            "unmatched_ids": denom_unmatched,
            "share_rule": "All percentage shares use the named whole-history or matched-history denominator.",
        },
        "all_history": add_history_shares(all_summary_base, bases_all),
        "matched_catalog_ids": add_history_shares(matched_summary_base, bases_matched_and_all),
        "catalog_namespace_groups": namespace_groups,
        "library_track_cardinality_groups": cardinality_groups,
        "matched_attribute_audit": {
            "playlist_only_field_state_groups": field_state_groups,
            "playlist_reference_state_groups": reference_state_groups,
            "playlist_only_by_reference_cross_tab": cross_tab,
        },
        "duplicate_catalog_id_audit": {
            "summary": add_history_shares(duplicate_summary_base, bases_matched_and_all),
            "library_track_multiplicity_distribution": {
                str(k): v for k, v in sorted(multiplicity_distribution.items())
            },
            "playlist_only_field_state_groups": duplicate_field_states,
            "playlist_reference_state_groups": duplicate_reference_states,
            "true_false_flag_conflict_distinct_ids": duplicate_field_states[
                "true_false_conflict"
            ]["distinct_ids"],
            "present_flag_with_absent_mixed_distinct_ids": (
                duplicate_field_states["true_and_absent_mixed"]["distinct_ids"]
                + duplicate_field_states["false_and_absent_mixed"]["distinct_ids"]
            ),
            "any_nonuniform_flag_state_distinct_ids": sum(
                duplicate_field_states[state]["distinct_ids"]
                for state in (
                    "true_false_conflict",
                    "true_and_absent_mixed",
                    "false_and_absent_mixed",
                )
            ),
            "mixed_playlist_reference_distinct_ids": duplicate_reference_states[
                "mixed_reference"
            ]["distinct_ids"],
        },
        "unmatched_audit": {
            "summary": add_history_shares(unmatched_summary_base, bases_all),
            "included_in_all_history_totals": True,
        },
        "repeat_behavior": {
            "overall": all_summary_base["repeat"],
            "same_id_date_repeats": {
                "distinct_id_date_pairs": len(id_date_counts),
                "pairs_with_multiple_rows": same_day_pairs,
                "extra_rows_from_same_id_date_repeats": sum(
                    count - 1 for count in id_date_counts.values() if count > 1
                ),
                "max_rows_per_id_date": max(id_date_counts.values()) if id_date_counts else 0,
            },
        },
    }


def analyze_all(tracks, playlists, activity_rows, daily_rows, top_n=15):
    tracks_profile = profile_tracks(tracks)
    playlists_profile = profile_playlists(playlists, tracks)
    library_ids = profile_library_ids(tracks)
    play_activity = profile_play_activity(activity_rows, tracks, top_n=top_n)
    daily_profile = profile_daily_tracks(daily_rows, tracks)
    daily_profile["catalog_id_audit"] = audit_daily_catalog_ids(daily_rows, tracks, playlists)

    limitations = [
        "Provisional descriptive analysis only; no modeling, forecasting, or causal claims.",
        "Event matching uses exact normalized Title + Album (NFC, casefold, whitespace collapse) with no fuzzy or punctuation-normalized guesses; remixes, edits, renamed metadata, and missing album metadata are unmatched.",
        "Title + album keys with conflicting artist or genre metadata are ambiguous and excluded from named attribution; duplicate entries with identical artist and genre metadata are treated as one unique match.",
        "Artist and genre attribution comes from library track metadata, not event fields; the play activity container artist field is sparse and is not used for attribution.",
        "Time sums include every finite positive integer Play Duration Milliseconds from AUDIO PLAY_END rows without deduplication or caps; zero, negative, non-integer, non-finite, and blank values are excluded and counted as anomalies. Durations over 24 hours are included but flagged separately.",
        "Local hour and daypart use Event End Timestamp converted from UTC with UTC Offset In Seconds; rows with unparsable time or offset are counted separately.",
        "Playlist membership categories rely only on the Playlist Only Track field: true is playlist-only, false is saved, and absent/other is unknown membership rather than confirmed non-library status.",
        "Playlist item identifiers are compatible with the library Track Identifier namespace; daily tracks identifiers are only partially compatible with catalog identifier namespaces, so unmatched IDs are joins that cannot be made rather than confirmed absent history.",
        "Library metadata coverage and identifier multiplicity limit joins; catalog identifiers repeat across some library rows and are not unique keys.",
        "Daily-history catalog ID audit includes every daily-history row regardless of membership; unmatched and duplicated catalog IDs stay in all-history denominators and are never excluded from listening totals.",
        "Daily hours use only positive integer Play Duration Milliseconds; zero-duration rows remain in row and distinct-ID denominators but contribute zero hours. Daily rows are aggregated by date/hour list rather than event stream, so repeat behavior describes rows and dates, not sessions.",
        "A catalog ID shared by multiple library track rows has group-level flag/reference conflicts and is never attributed uniquely to one track; flags, playlist references, favorites, and listening are independent observations and never imply abandonment, dislike, ownership, or manual intent.",
        "Favorites fields are sparse and absence is treated as unknown rather than false; favorites are not used to include, exclude, or attribute listening.",
        "Only the requested Library Tracks and Playlists JSON archives, Play Activity CSV, and Daily Tracks CSV are profiled; no other export files are used.",
    ]

    return {
        "schema_version": 1,
        "label": "provisional descriptive analysis",
        "methodology": {
            "event_filter": "Media Type == AUDIO and Event Type == PLAY_END",
            "match_key": "NFC casefolded, whitespace-collapsed exact Title + Album; no fuzzy matching",
            "attribution": "Library track Artist and Genre; unique matches only, with explicit unknown buckets for missing metadata",
            "time_sum_rule": "All finite positive integer Play Duration Milliseconds from AUDIO PLAY_END rows, no dedup or caps; anomalies flagged separately",
            "local_time_rule": "Event End Timestamp (UTC) + UTC Offset In Seconds",
            "dayparts": {
                key: {"label": label, "hours": list(hours)}
                for key, label, hours in DAYPART_BUCKETS
            },
            "buckets": {
                "matched": "unique title+album match",
                "unknown": "ambiguous + unmatched (including missing title/album metadata)",
            },
            "daily_catalog_audit": {
                "id_rule": "Exact daily Track Identifier against Apple Music and Purchased library catalog identifier sets; unmatched kept in all-history totals.",
                "hours_rule": "Positive integer daily Play Duration Milliseconds / 3,600,000; zero-duration rows add zero hours but remain in row/ID denominators.",
                "flag_rule": "Playlist Only Track true/false/absent evaluated independently per matched library row; conflicting or mixed states are reported without resolution.",
                "share_rule": "Explicit whole-history and matched-history denominators; unmatched is included in whole-history shares.",
                "independence": "Listening, library flags, playlist references, and favorites are never treated as proxies for abandonment, dislike, ownership, or manual intent.",
            },
        },
        "library": {
            "tracks": tracks_profile,
            "playlists": playlists_profile,
            "id_compatibility": library_ids,
        },
        "play_activity": play_activity,
        "daily_tracks": daily_profile,
        "limitations": limitations,
    }


def format_int(value):
    return f"{int(value):,}"


def format_ms(value):
    return f"{int(value):,}"


def md_escape(value):
    return str(value).replace("|", "\\|").replace("\n", " ").replace("\r", " ")


def history_distribution_row(label, summary, basis="of_all_history"):
    return (
        f"| {md_escape(label)} | {format_int(summary['distinct_ids'])} | "
        f"{summary[f'distinct_id_share_pct_{basis}']:.2f}% | "
        f"{format_int(summary['rows'])} | {summary[f'rows_share_pct_{basis}']:.2f}% | "
        f"{format_int(summary['positive_duration_rows'])} | "
        f"{summary['hours']:,.2f} | {summary[f'ms_share_pct_{basis}']:.2f}% |"
    )


def history_repeat_row(label, summary):
    repeat = summary["repeat"]
    return (
        f"| {md_escape(label)} | {format_int(repeat['repeat_row_ids'])} | "
        f"{repeat['repeat_row_id_share_pct']:.2f}% | "
        f"{format_int(repeat['rows_from_repeat_row_ids'])} | "
        f"{repeat['rows_from_repeat_row_ids_share_pct']:.2f}% | "
        f"{format_int(repeat['ms_from_repeat_row_ids'])} | "
        f"{repeat['ms_from_repeat_row_ids_share_pct']:.2f}% |"
    )


def state_label(state):
    labels = {
        "all_true": "All true",
        "all_false": "All false",
        "all_absent": "All absent",
        "true_false_conflict": "Conflict: true and false",
        "true_and_absent_mixed": "Mixed: true and absent",
        "false_and_absent_mixed": "Mixed: false and absent",
        "all_referenced": "All referenced",
        "all_not_referenced": "All not referenced",
        "mixed_reference": "Mixed references",
        "both_namespaces": "Both catalog namespaces",
        "apple_music_only": "Apple Music ID only",
        "purchased_only": "Purchased ID only",
        "unmatched": "Unmatched to catalog IDs",
        "single_library_track": "Maps to one library track",
        "duplicate_catalog_id": "Duplicate catalog ID (2+ tracks)",
        "matched_catalog_ids": "Matched subtotal",
        "all_history": "All daily history",
    }
    return labels.get(state, state)


def render_report(result):
    library = result["library"]
    tracks = library["tracks"]
    playlists = library["playlists"]
    ids = library["id_compatibility"]
    activity = result["play_activity"]
    daily = result["daily_tracks"]
    matching = activity["matching_index"]
    duration = activity["duration_parsing"]
    match = activity["match_summary"]
    local_time = activity["local_time"]

    lines = []
    lines.append("# Apple Music Library Profile (Provisional)")
    lines.append("")
    lines.append(
        "**Provisional descriptive analysis.** Local read-only profile of the exported "
        "Library Tracks and Playlists JSON plus Play Activity and Daily Tracks CSV. "
        "No modeling, no fuzzy guesses; attribution uses conservative exact title + album matching."
    )
    lines.append("")

    lines.append("## Library tracks")
    lines.append("")
    lines.append(f"- Total tracks: **{format_int(tracks['total_tracks'])}**")
    content = ", ".join(
        f"{md_escape(k)}: {format_int(v)}" for k, v in tracks["content_type_counts"].items()
    )
    lines.append(f"- Content types: {content}")
    flags = tracks["membership_flag_counts"]
    lines.append(
        f"- Membership flag: playlist-only **{format_int(flags['playlist_only'])}**, "
        f"saved **{format_int(flags['saved'])}**, unknown membership "
        f"**{format_int(flags['unknown_membership'])}**"
    )
    lines.append(
        f"- Tracks with nonzero play count: {format_int(tracks['tracks_with_nonzero_play_count'])}; "
        f"with last played date: {format_int(tracks['tracks_with_last_played_date'])}"
    )
    favorites = tracks["favorites_coverage"]
    lines.append(
        "- Favorites reported independently (not used for inclusion, exclusion, or attribution): "
        f"track favorite true rows **{format_int(favorites['track_favorite_true_rows'])}**, "
        f"album favorite true rows **{format_int(favorites['album_favorite_true_rows'])}**; "
        "absent fields are unknown, not false."
    )
    lines.append("")
    lines.append("| Field | Non-empty | Coverage |")
    lines.append("|---|---:|---:|")
    for field, values in tracks["metadata_coverage"].items():
        lines.append(
            f"| {md_escape(field)} | {format_int(values['nonempty'])} | {values['pct']:.2f}% |"
        )
    lines.append("")

    lines.append("## Playlists, membership, and overlap")
    lines.append("")
    types = ", ".join(
        f"{md_escape(k)}: {format_int(v)}"
        for k, v in playlists["container_type_counts"].items()
    )
    lines.append(f"- Containers: **{format_int(playlists['total_playlist_containers'])}** ({types})")
    lines.append(
        f"- Containers with item lists: {format_int(playlists['containers_with_item_lists'])}; "
        f"item references: {format_int(playlists['total_item_references'])}; "
        f"unique referenced tracks: {format_int(playlists['unique_referenced_tracks'])}"
    )
    lines.append(
        f"- Duplicate references within a playlist: "
        f"{format_int(playlists['duplicate_references_within_same_playlist'])}; "
        f"unresolved item references: {format_int(playlists['unresolved_item_references'])}"
    )
    lines.append(
        f"- Tracks in any playlist: **{format_int(playlists['tracks_in_any_playlist'])}**; "
        f"in no playlist: **{format_int(playlists['tracks_in_no_playlist'])}**"
    )
    lines.append("")
    ref = playlists["membership_by_playlist_reference"]
    lines.append("| Membership flag | Referenced by playlist | Not referenced |")
    lines.append("|---|---:|---:|")
    for key in ("playlist_only", "saved", "unknown_membership"):
        lines.append(
            f"| {key} | {format_int(ref[key]['referenced'])} | "
            f"{format_int(ref[key]['not_referenced'])} |"
        )
    lines.append("")
    membership_dist = ", ".join(
        f"{k} playlist(s): {format_int(v)}"
        for k, v in playlists["playlist_count_per_track_distribution"].items()
    )
    lines.append(f"- Tracks by playlist count: {membership_dist}")
    overlap = playlists["playlist_overlap"]
    lines.append(
        f"- Playlist pairs: {format_int(overlap['playlist_pairs'])}; with overlap: "
        f"**{format_int(overlap['pairs_with_any_overlap'])}**; without overlap: "
        f"{format_int(overlap['pairs_without_overlap'])}; max pairwise intersection: "
        f"{format_int(overlap['max_pairwise_intersection'])}; median nonzero intersection: "
        f"{format_int(overlap['median_nonzero_intersection'])}"
    )
    overlap_dist = ", ".join(
        f"{k}: {format_int(v)}" for k, v in overlap["pair_intersection_distribution"].items()
    )
    lines.append(f"- Pairwise intersection size distribution: {overlap_dist}")
    pid = playlists["playlist_id_compatibility"]
    lines.append(
        "- Playlist ID compatibility: unique item IDs matching Track Identifier "
        f"**{format_int(pid['unique_playlist_item_ids_matching_track_identifier'])}**; "
        f"matching Apple Music Track Identifier "
        f"{format_int(pid['unique_playlist_item_ids_matching_apple_music_track_identifier'])}; "
        f"matching Purchased Track Identifier "
        f"{format_int(pid['unique_playlist_item_ids_matching_purchased_track_identifier'])}; "
        f"container IDs overlapping Track Identifier "
        f"{format_int(pid['container_identifiers_overlapping_track_identifier'])}"
    )
    lines.append("")

    lines.append("## Library identifier compatibility")
    lines.append("")
    lines.append("| Identifier field | Non-empty rows | Unique values | Duplicate values | Rows in duplicate groups |")
    lines.append("|---|---:|---:|---:|---:|")
    for field, values in ids["fields"].items():
        lines.append(
            f"| {md_escape(field)} | {format_int(values['nonempty_rows'])} | "
            f"{format_int(values['unique_values'])} | {format_int(values['duplicate_values'])} | "
            f"{format_int(values['rows_with_duplicate_value'])} |"
        )
    cross = ids["catalog_namespace_cross_tab"]
    lines.append("")
    lines.append(
        f"- Unique catalog IDs: both namespaces **{format_int(cross['both'])}**, "
        f"Apple Music only {format_int(cross['apple_music_only'])}, "
        f"Purchased only {format_int(cross['purchased_only'])}, "
        f"either {format_int(cross['either'])}"
    )
    lines.append("")

    lines.append("## Daily tracks CSV")
    lines.append("")
    date_range = daily["date_range"]
    lines.append(
        f"- Rows: **{format_int(daily['total_rows'])}**; distinct track IDs: "
        f"**{format_int(daily['distinct_track_identifiers'])}**; date range: "
        f"{date_range['min']} to {date_range['max']} "
        f"({format_int(date_range['distinct_days'])} days, span "
        f"{format_int(date_range['span_days_inclusive'])} days); unparsed dates: "
        f"{format_int(date_range['unparsed_dates'])}"
    )
    media = ", ".join(f"{md_escape(k)}: {format_int(v)}" for k, v in daily["media_type_counts"].items())
    lines.append(f"- Media types: {media}")
    lines.append(
        f"- Rows with nonzero play count: {format_int(daily['rows_with_nonzero_play_count'])}; "
        f"nonzero skip count: {format_int(daily['rows_with_nonzero_skip_count'])}"
    )
    dc = daily["duration_categories"]
    lines.append(
        f"- Play duration categories: positive integer **{format_int(dc['positive_integer'])}**, "
        f"zero {format_int(dc['zero'])}, negative {format_int(dc['negative'])}, "
        f"non-integer {format_int(dc['non_integer'])}, non-numeric {format_int(dc['non_numeric'])}, "
        f"non-finite {format_int(dc['non_finite'])}, blank {format_int(dc['blank'])}"
    )
    lines.append(
        f"- Positive-integer duration sum (descriptive daily total): "
        f"{format_ms(daily['positive_duration_ms_total'])} ms"
    )
    dm = daily["metadata_coverage"]
    lines.append(
        f"- Track Description non-empty: {format_int(dm['track_description_nonempty'])}; "
        f"Track Reference non-empty: {format_int(dm['track_reference_nonempty'])} "
        f"(N/A: {format_int(dm['track_reference_na'])})"
    )
    di = daily["id_compatibility"]
    lines.append(
        f"- Daily distinct IDs matching Track Identifier: "
        f"{format_int(di['distinct_daily_ids_matching_track_identifier'])}; "
        f"Apple Music Track Identifier: "
        f"{format_int(di['distinct_daily_ids_matching_apple_music_track_identifier'])}; "
        f"Purchased Track Identifier: "
        f"{format_int(di['distinct_daily_ids_matching_purchased_track_identifier'])}; "
        f"neither catalog namespace: "
        f"{format_int(di['distinct_daily_id_cross_tab']['neither'])}"
    )
    lines.append(
        f"- Daily rows matching either catalog identifier: "
        f"**{format_int(di['rows_matching_either_catalog_identifier'])}** of "
        f"{format_int(daily['total_rows'])}"
    )
    lines.append("")

    audit = daily["catalog_id_audit"]
    denoms = audit["denominators"]
    all_d = denoms["all_history"]
    matched_d = denoms["matched_catalog_ids"]
    lines.append("### Daily history catalog ID audit (provisional)")
    lines.append("")
    lines.append(
        "- Inclusion rule: every daily-history row and distinct ID is included regardless "
        "of library match, playlist references, playlist-only flags, or favorites; no "
        "membership filter is applied. Listening, flags, references, and favorites are "
        "independent observations and never imply abandonment, dislike, ownership, or manual intent."
    )
    lines.append(
        f"- Explicit whole-history denominators: **{format_int(all_d['distinct_ids'])} distinct IDs**, "
        f"**{format_int(all_d['rows'])} rows**, **{format_int(all_d['positive_duration_rows'])} "
        f"positive-duration rows**, **{format_int(all_d['duration_ms'])} ms = "
        f"{all_d['hours']:,.2f} hours**. Positive-integer Play Duration Milliseconds only "
        "contribute hours; zero-duration rows stay in row and distinct-ID denominators."
    )
    lines.append(
        f"- Matched catalog-ID subtotal: {format_int(matched_d['distinct_ids'])} distinct IDs / "
        f"{format_int(matched_d['rows'])} rows / {format_int(matched_d['duration_ms'])} ms "
        f"({matched_d['hours']:,.2f} hours). Unmatched IDs remain inside all-history denominators."
    )
    lines.append("")
    lines.append("**Catalog namespace groups**")
    lines.append("")
    lines.append("| Group | Distinct IDs | ID share (all) | Rows | Row share (all) | Positive rows | Hours | Time share (all) |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|")
    for key in CATALOG_NAMESPACE_GROUPS:
        lines.append(
            history_distribution_row(
                state_label(key), audit["catalog_namespace_groups"][key], "of_all_history"
            )
        )
    lines.append(
        history_distribution_row(
            "Matched subtotal", audit["matched_catalog_ids"], "of_all_history"
        )
    )
    lines.append(
        history_distribution_row(
            "All daily history", audit["all_history"], "of_all_history"
        )
    )
    lines.append("")
    lines.append("| Group | Repeat IDs | Repeat ID share | Rows from repeat IDs | Repeat-row share | Time from repeat IDs (ms) | Repeat-time share |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|")
    for key in CATALOG_NAMESPACE_GROUPS:
        lines.append(
            history_repeat_row(
                state_label(key), audit["catalog_namespace_groups"][key]
            )
        )
    lines.append(
        history_repeat_row("Matched subtotal", audit["matched_catalog_ids"])
    )
    lines.append(history_repeat_row("All daily history", audit["all_history"]))
    lines.append("")
    lines.append("**Library-track cardinality groups (duplicate catalog IDs)**")
    lines.append("")
    lines.append("| Group | Distinct IDs | ID share (all) | Rows | Row share (all) | Positive rows | Hours | Time share (all) |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|")
    for key in CARDINALITY_GROUPS:
        lines.append(
            history_distribution_row(
                state_label(key),
                audit["library_track_cardinality_groups"][key],
                "of_all_history",
            )
        )
    lines.append(
        history_distribution_row(
            "Matched subtotal", audit["matched_catalog_ids"], "of_all_history"
        )
    )
    lines.append(
        history_distribution_row(
            "All daily history", audit["all_history"], "of_all_history"
        )
    )
    lines.append("")
    lines.append("| Group | Repeat IDs | Repeat ID share | Rows from repeat IDs | Repeat-row share | Time from repeat IDs (ms) | Repeat-time share |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|")
    for key in CARDINALITY_GROUPS:
        lines.append(
            history_repeat_row(
                state_label(key),
                audit["library_track_cardinality_groups"][key],
            )
        )
    lines.append(
        history_repeat_row(
            "Matched subtotal", audit["matched_catalog_ids"]
        )
    )
    lines.append(history_repeat_row("All daily history", audit["all_history"]))
    lines.append("")
    lines.append("**Matched daily IDs: Playlist Only Track true/false/absent states**")
    lines.append("")
    lines.append("| Field state | Distinct IDs | Rows | Hours | Share of matched hours | Share of all-history hours |")
    lines.append("|---|---:|---:|---:|---:|---:|")
    field_groups = audit["matched_attribute_audit"]["playlist_only_field_state_groups"]
    for key in PLAYLIST_ONLY_FIELD_STATES:
        block = field_groups[key]
        lines.append(
            f"| {md_escape(state_label(key))} | {format_int(block['distinct_ids'])} | "
            f"{format_int(block['rows'])} | {block['hours']:,.2f} | "
            f"{block['ms_share_pct_of_matched_history']:.2f}% | "
            f"{block['ms_share_pct_of_all_history']:.2f}% |"
        )
    lines.append("")
    lines.append("**Matched daily IDs: playlist reference states**")
    lines.append("")
    lines.append("| Reference state | Distinct IDs | Rows | Hours | Share of matched hours | Share of all-history hours |")
    lines.append("|---|---:|---:|---:|---:|---:|")
    ref_groups = audit["matched_attribute_audit"]["playlist_reference_state_groups"]
    for key in PLAYLIST_REFERENCE_STATES:
        block = ref_groups[key]
        lines.append(
            f"| {md_escape(state_label(key))} | {format_int(block['distinct_ids'])} | "
            f"{format_int(block['rows'])} | {block['hours']:,.2f} | "
            f"{block['ms_share_pct_of_matched_history']:.2f}% | "
            f"{block['ms_share_pct_of_all_history']:.2f}% |"
        )
    lines.append("")
    lines.append("**Matched daily IDs: Playlist Only Track state by playlist reference state**")
    lines.append("")
    lines.append("| Playlist Only Track state | Playlist reference state | Distinct IDs | Rows | Repeat IDs | Hours | Share of matched hours | Share of all-history hours |")
    lines.append("|---|---|---:|---:|---:|---:|---:|---:|")
    cross_tab = audit["matched_attribute_audit"]["playlist_only_by_reference_cross_tab"]
    for field_key in PLAYLIST_ONLY_FIELD_STATES:
        for ref_key in PLAYLIST_REFERENCE_STATES:
            block = cross_tab[field_key][ref_key]
            if block["distinct_ids"] == 0:
                continue
            lines.append(
                f"| {md_escape(state_label(field_key))} | {md_escape(state_label(ref_key))} | "
                f"{format_int(block['distinct_ids'])} | {format_int(block['rows'])} | "
                f"{format_int(block['repeat']['repeat_row_ids'])} | {block['hours']:,.2f} | "
                f"{block['ms_share_pct_of_matched_history']:.2f}% | "
                f"{block['ms_share_pct_of_all_history']:.2f}% |"
            )
    lines.append("")
    duplicate_audit = audit["duplicate_catalog_id_audit"]
    duplicate_summary = duplicate_audit["summary"]
    multiplicity = ", ".join(
        f"{k} track(s): {format_int(v)} IDs"
        for k, v in duplicate_audit["library_track_multiplicity_distribution"].items()
    )
    lines.append("**Duplicate catalog ID and conflict audit**")
    lines.append("")
    lines.append(
        f"- Duplicate catalog-ID daily IDs: **{format_int(duplicate_summary['distinct_ids'])}** "
        f"IDs / {format_int(duplicate_summary['rows'])} rows / "
        f"{duplicate_summary['hours']:,.2f} hours "
        f"({duplicate_summary['ms_share_pct_of_all_history']:.2f}% of all-history hours, "
        f"{duplicate_summary['ms_share_pct_of_matched_history']:.2f}% of matched hours); "
        f"library track multiplicity: {multiplicity or 'none'}"
    )
    lines.append(
        f"- Duplicate-ID conflicts: true/false flag conflict "
        f"**{format_int(duplicate_audit['true_false_flag_conflict_distinct_ids'])}** IDs; "
        f"present flag mixed with absent "
        f"{format_int(duplicate_audit['present_flag_with_absent_mixed_distinct_ids'])} IDs; "
        f"any non-uniform flag state "
        f"{format_int(duplicate_audit['any_nonuniform_flag_state_distinct_ids'])} IDs; "
        f"mixed playlist references "
        f"**{format_int(duplicate_audit['mixed_playlist_reference_distinct_ids'])}** IDs"
    )
    dup_flag_line = ", ".join(
        f"{state_label(key)}: {format_int(duplicate_audit['playlist_only_field_state_groups'][key]['distinct_ids'])} IDs"
        for key in PLAYLIST_ONLY_FIELD_STATES
        if duplicate_audit["playlist_only_field_state_groups"][key]["distinct_ids"]
    )
    dup_ref_line = ", ".join(
        f"{state_label(key)}: {format_int(duplicate_audit['playlist_reference_state_groups'][key]['distinct_ids'])} IDs"
        for key in PLAYLIST_REFERENCE_STATES
        if duplicate_audit["playlist_reference_state_groups"][key]["distinct_ids"]
    )
    lines.append(f"- Duplicate-ID Playlist Only Track states: {dup_flag_line or 'none'}")
    lines.append(f"- Duplicate-ID playlist reference states: {dup_ref_line or 'none'}")
    lines.append("")
    unmatched_summary = audit["unmatched_audit"]["summary"]
    lines.append("**Unmatched daily history (still included)**")
    lines.append("")
    lines.append(
        f"- Unmatched catalog-ID daily history: **{format_int(unmatched_summary['distinct_ids'])}** "
        f"distinct IDs ({unmatched_summary['distinct_id_share_pct_of_all_history']:.2f}% of all-history IDs), "
        f"**{format_int(unmatched_summary['rows'])}** rows "
        f"({unmatched_summary['rows_share_pct_of_all_history']:.2f}% of rows), "
        f"**{unmatched_summary['hours']:,.2f}** hours "
        f"({unmatched_summary['ms_share_pct_of_all_history']:.2f}% of all-history hours). "
        "These rows remain in every all-history denominator and are not dropped."
    )
    lines.append("")
    repeat_audit = audit["repeat_behavior"]
    overall_repeat = repeat_audit["overall"]
    same_day = repeat_audit["same_id_date_repeats"]
    lines.append("**Repeat behavior**")
    lines.append("")
    lines.append(
        f"- Daily IDs with at least two rows: **{format_int(overall_repeat['repeat_row_ids'])}** "
        f"of {format_int(all_d['distinct_ids'])} IDs "
        f"({overall_repeat['repeat_row_id_share_pct']:.2f}%); those repeat IDs contribute "
        f"**{format_int(overall_repeat['rows_from_repeat_row_ids'])}** rows "
        f"({overall_repeat['rows_from_repeat_row_ids_share_pct']:.2f}% of rows) and "
        f"**{format_int(overall_repeat['ms_from_repeat_row_ids'])} ms** "
        f"({overall_repeat['ms_from_repeat_row_ids_share_pct']:.2f}% of all-history time)."
    )
    lines.append(
        f"- Repeat dates: {format_int(overall_repeat['repeat_date_ids'])} IDs played on at least "
        f"two distinct dates ({overall_repeat['repeat_date_id_share_pct']:.2f}% of IDs); "
        f"max rows per ID: {format_int(overall_repeat['max_rows_per_id'])}; max distinct dates "
        f"per ID: {format_int(overall_repeat['max_distinct_dates_per_id'])}. "
        f"Same ID+date repeated rows: {format_int(same_day['pairs_with_multiple_rows'])} pairs / "
        f"{format_int(same_day['extra_rows_from_same_id_date_repeats'])} extra rows "
        f"(max {format_int(same_day['max_rows_per_id_date'])} rows per ID+date)."
    )
    rows_dist = overall_repeat["rows_per_id_distribution"]
    dates_dist = overall_repeat["dates_per_id_distribution"]
    lines.append(
        "- Rows-per-ID buckets: "
        + ", ".join(f"{bucket}: {format_int(rows_dist[bucket])}" for bucket in REPEAT_BUCKETS)
        + "; dates-per-ID buckets: "
        + ", ".join(f"{bucket}: {format_int(dates_dist[bucket])}" for bucket in REPEAT_BUCKETS)
        + ". Rows are daily-history records, not session or event counts."
    )
    lines.append("")

    lines.append("## Play Activity: AUDIO PLAY_END (provisional)")
    lines.append("")
    lines.append(
        f"- Total play activity rows: {format_int(activity['total_play_activity_rows'])}; "
        f"selected **AUDIO PLAY_END** rows: **{format_int(activity['audio_play_end_rows'])}** "
        f"(`{activity['event_filter']}`)"
    )
    mc = activity["metadata_coverage"]
    lines.append(
        f"- Event metadata: both Song Name and Album Name non-empty "
        f"**{format_int(mc['both_song_and_album_nonempty'])}**; one blank "
        f"{format_int(mc['one_of_song_or_album_blank'])}; both blank "
        f"{format_int(mc['both_song_and_album_blank'])}; Container Artist Name non-empty "
        f"{format_int(mc['container_artist_name_nonempty'])}"
    )
    lines.append(
        f"- Library match index: {format_int(matching['indexable_tracks'])} indexable tracks, "
        f"{format_int(matching['unique_title_album_keys'])} unique title+album keys, "
        f"{format_int(matching['duplicate_keys'])} duplicate keys "
        f"({format_int(matching['consistent_duplicate_keys'])} consistent, "
        f"{format_int(matching['conflicting_duplicate_keys'])} conflicting metadata)"
    )
    lines.append("")
    lines.append("### Comparable recorded time")
    lines.append("")
    lines.append(
        f"- Included: all **{format_int(duration['positive_integer_events_included'])}** "
        f"AUDIO PLAY_END rows with finite positive integer Play Duration Milliseconds, "
        f"no dedup and no caps: **{format_ms(duration['comparable_ms_total'])} ms** "
        f"({duration['comparable_hours_total']:,.2f} hours)"
    )
    ex = duration["anomalies"]["excluded_from_time_sums"]
    fl = duration["anomalies"]["included_but_flagged"]
    lines.append(
        f"- Excluded anomalies ({format_int(ex['total_events'])} rows): zero "
        f"{format_int(ex['zero_ms'])}, negative {format_int(ex['negative_ms'])}, "
        f"non-integer {format_int(ex['non_integer_ms'])}, non-numeric "
        f"{format_int(ex['non_numeric_ms'])}, non-finite {format_int(ex['non_finite_ms'])}, "
        f"blank {format_int(ex['blank_ms'])}"
    )
    lines.append(
        f"- Included but flagged separately: over 24 hours = "
        f"{format_int(fl['over_24h_ms_events'])} rows / {format_int(fl['over_24h_ms'])} ms"
    )
    lines.append("")
    lines.append("### Match outcome (provisional)")
    lines.append("")
    lines.append("| Outcome | Events | Event share | Milliseconds | Time share |")
    lines.append("|---|---:|---:|---:|---:|")
    for key in ("unique", "ambiguous", "unmatched"):
        block = match["by_status"][key]
        lines.append(
            f"| {key} | {format_int(block['events'])} | {block['event_share_pct']:.2f}% | "
            f"{format_int(block['ms'])} | {block['ms_share_pct']:.2f}% |"
        )
    reasons = match["by_status"]["unmatched"]["by_reason"]
    lines.append("")
    lines.append(
        f"- Unmatched detail: missing title/album metadata "
        f"{format_int(reasons['missing_title_or_album']['events'])} events / "
        f"{format_int(reasons['missing_title_or_album']['ms'])} ms; not in library "
        f"{format_int(reasons['not_in_library']['events'])} events / "
        f"{format_int(reasons['not_in_library']['ms'])} ms"
    )
    lines.append(
        "- Ambiguous and unmatched rows are never guessed; they form the unknown attribution bucket."
    )
    lines.append("")
    lines.append("### Local hour breakdown by matched time (provisional)")
    lines.append("")
    lines.append(
        f"Local time rule: {local_time['rule']}. Time parse failures: "
        f"{format_int(local_time['time_parse_failures'])}."
    )
    lines.append("")
    lines.append(
        "| Local hour | Matched ms | Ambiguous ms | Unmatched ms | Unknown ms | Total ms | Matched events | Unknown events |"
    )
    lines.append("|---:|---:|---:|---:|---:|---:|---:|---:|")
    for row in local_time["hourly"]:
        lines.append(
            f"| {row['hour']:02d} | {format_int(row['matched_ms'])} | "
            f"{format_int(row['ambiguous_ms'])} | {format_int(row['unmatched_ms'])} | "
            f"{format_int(row['unknown_ms'])} | {format_int(row['total_ms'])} | "
            f"{format_int(row['matched_events'])} | {format_int(row['unknown_events'])} |"
        )
    lines.append("")
    lines.append("### Daypart breakdown by matched time (provisional)")
    lines.append("")
    lines.append(
        "| Daypart | Matched ms | Ambiguous ms | Unmatched ms | Unknown ms | Total ms | Matched share | Matched events | Unknown events |"
    )
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for row in local_time["daypart"]:
        lines.append(
            f"| {md_escape(row['label'])} | {format_int(row['matched_ms'])} | "
            f"{format_int(row['ambiguous_ms'])} | {format_int(row['unmatched_ms'])} | "
            f"{format_int(row['unknown_ms'])} | {format_int(row['total_ms'])} | "
            f"{row['matched_ms_share_pct']:.2f}% | {format_int(row['matched_events'])} | "
            f"{format_int(row['unknown_events'])} |"
        )
    lines.append("")
    lines.append(f"### Top artists by matched time (top {activity['top_lists_limit']}, provisional)")
    lines.append("")
    lines.append("| Rank | Artist | Matched events | Matched ms | Share of matched ms |")
    lines.append("|---:|---|---:|---:|---:|")
    for entry in activity["top_artists"]:
        lines.append(
            f"| {entry['rank']} | {md_escape(entry['name'])} | {format_int(entry['events'])} | "
            f"{format_int(entry['ms'])} | {entry['share_of_matched_ms_pct']:.2f}% |"
        )
    lines.append("")
    ua = activity["unknown_artist_bucket"]
    lines.append(
        f"- Unknown artist bucket (unique matched tracks lacking artist metadata): "
        f"{format_int(ua['events'])} events / {format_int(ua['ms'])} ms "
        f"({ua['share_of_matched_ms_pct']:.2f}% of matched time)"
    )
    lines.append("")
    lines.append(f"### Top genres by matched time (top {activity['top_lists_limit']}, provisional)")
    lines.append("")
    lines.append("| Rank | Genre | Matched events | Matched ms | Share of matched ms |")
    lines.append("|---:|---|---:|---:|---:|")
    for entry in activity["top_genres"]:
        lines.append(
            f"| {entry['rank']} | {md_escape(entry['name'])} | {format_int(entry['events'])} | "
            f"{format_int(entry['ms'])} | {entry['share_of_matched_ms_pct']:.2f}% |"
        )
    lines.append("")
    ug = activity["unknown_genre_bucket"]
    lines.append(
        f"- Unknown genre bucket (unique matched tracks lacking genre metadata): "
        f"{format_int(ug['events'])} events / {format_int(ug['ms'])} ms "
        f"({ug['share_of_matched_ms_pct']:.2f}% of matched time)"
    )
    lines.append("")

    lines.append("## Limitations")
    lines.append("")
    for item in result["limitations"]:
        lines.append(f"- {item}")
    lines.append("")
    return "\n".join(lines)


def write_outputs(result, output_dir):
    output_path = Path(output_dir)
    json_path = output_path / "library.json"
    report_path = output_path / "library.md"
    private_io.write_json_atomic(json_path, result)
    private_io.write_text_atomic(report_path, render_report(result))
    return report_path, json_path


def safe_summary_line(result):
    activity = result["play_activity"]
    match = activity["match_summary"]["by_status"]
    duration = activity["duration_parsing"]
    daily_audit = result["daily_tracks"]["catalog_id_audit"]
    daily_all = daily_audit["all_history"]
    daily_unmatched = daily_audit["unmatched_audit"]["summary"]
    daily_duplicate = daily_audit["duplicate_catalog_id_audit"]["summary"]
    return (
        "AUDIO PLAY_END rows={events}; comparable_ms={ms}; "
        "unique_events={u}; ambiguous_events={a}; unmatched_events={n}; "
        "unique_ms={um}; ambiguous_ms={am}; unmatched_ms={nm}; "
        "anomaly_rows_excluded={ex}; over_24h_events={over}; "
        "daily_rows={daily_rows}; daily_distinct_ids={daily_ids}; "
        "daily_unmatched_ids={unmatched_ids}; daily_unmatched_ms={unmatched_ms}; "
        "daily_duplicate_catalog_ids={duplicate_ids}; daily_duplicate_ids_ms={duplicate_ms}".format(
            events=activity["audio_play_end_rows"],
            ms=duration["comparable_ms_total"],
            u=match["unique"]["events"],
            a=match["ambiguous"]["events"],
            n=match["unmatched"]["events"],
            um=match["unique"]["ms"],
            am=match["ambiguous"]["ms"],
            nm=match["unmatched"]["ms"],
            ex=duration["anomalies"]["excluded_from_time_sums"]["total_events"],
            over=duration["anomalies"]["included_but_flagged"]["over_24h_ms_events"],
            daily_rows=daily_all["rows"],
            daily_ids=daily_all["distinct_ids"],
            unmatched_ids=daily_unmatched["distinct_ids"],
            unmatched_ms=daily_unmatched["duration_ms"],
            duplicate_ids=daily_duplicate["distinct_ids"],
            duplicate_ms=daily_duplicate["duration_ms"],
        )
    )


def run_analysis(input_path, output_dir="analysis/local", top_n=15):
    activity_dir = locate_activity_dir(input_path)
    tracks = load_json_zip(activity_dir / TRACKS_ZIP)
    playlists = load_json_zip(activity_dir / PLAYLISTS_ZIP)
    activity_rows = read_csv_rows(activity_dir / PLAY_ACTIVITY_CSV)
    daily_rows = read_csv_rows(activity_dir / DAILY_TRACKS_CSV)
    result = analyze_all(tracks, playlists, activity_rows, daily_rows, top_n=top_n)
    report_path, json_path = write_outputs(result, output_dir)
    return result, report_path, json_path


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Provisional descriptive Apple Music library and play activity profile."
    )
    parser.add_argument(
        "--input",
        default="temp",
        help="Extracted export root or Apple Music Activity folder (default: temp; searched recursively).",
    )
    parser.add_argument(
        "--output-dir",
        default="analysis/local",
        help="Private output directory for library.md and library.json (default: analysis/local).",
    )
    parser.add_argument(
        "--top",
        type=int,
        default=15,
        help="Number of top artists and genres to include (default: 15).",
    )
    args = parser.parse_args(argv)
    if args.top < 1:
        parser.error("--top must be at least 1")
    try:
        from amstats.storage import export_cache

        output_dir = Path(args.output_dir)
        report_path = output_dir / "library.md"
        json_path = output_dir / "library.json"
        key = None
        try:
            activity_dir = locate_activity_dir(args.input)
            key = export_cache.compute_key(
                "library",
                1,
                inputs=[
                    ("tracks", activity_dir / TRACKS_ZIP),
                    ("playlists", activity_dir / PLAYLISTS_ZIP),
                    ("play_activity", activity_dir / PLAY_ACTIVITY_CSV),
                    ("daily_tracks", activity_dir / DAILY_TRACKS_CSV),
                ],
                options={
                    "input": str(args.input),
                    "output_dir": str(args.output_dir),
                    "top": args.top,
                },
                modules=[sys.modules[__name__]],
            )
            cached = export_cache.load_cached(
                "library", 1, key, ["json", "md", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(json_path, cached["json"])
                export_cache.write_atomic_bytes(report_path, cached["md"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        result, report_path, json_path = run_analysis(args.input, args.output_dir, top_n=args.top)
        stdout_text = "\n".join(
            [
                safe_summary_line(result),
                f"Wrote private report: {report_path}",
                f"Wrote private JSON: {json_path}",
            ]
        ) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "library",
                1,
                key,
                {
                    "json": Path(json_path).read_bytes(),
                    "md": Path(report_path).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except Exception as exc:
        print(f"Analysis failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
