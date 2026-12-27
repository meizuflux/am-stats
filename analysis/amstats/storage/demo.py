#!/usr/bin/env python3
"""Generate a fully synthetic Apple Music export and run the analysis pipeline.

The demo is deterministic, offline, standard-library-only for generation, and
never reads or writes the real ``temp/`` export or real ``analysis/local``
outputs. Default outputs live under the git-ignored ``analysis/local/demo/``
directory and are marked synthetic. Fictional catalog names are generated from
local word banks; no personal data is used.

Typical use (from the repository root):
    just demo
    uv run --project analysis python -m amstats.storage.demo --no-pipeline
    uv run --project analysis python -m amstats.storage.demo --clean

Stdout prints aggregate counts, timings, and launch instructions only.
"""

from __future__ import annotations

import argparse
import calendar
import csv
import importlib.util
import json
import os
import random
import shutil
import subprocess
import sys
import time
import zipfile
from collections import defaultdict
from datetime import date, datetime, timedelta
from pathlib import Path
from typing import Any, Iterable

SCRIPT_DIR = Path(__file__).resolve().parents[2]
REPO_ROOT = SCRIPT_DIR.parent
DEMO_ROOT = (REPO_ROOT / "analysis" / "local" / "demo").resolve()
DEFAULT_OUTPUT_DIR = DEMO_ROOT / "export"
DEFAULT_DATA_DIR = DEMO_ROOT / "data"
DEFAULT_SEED = 20261024
ACTIVITY_DIR_NAME = "Apple Music Activity"
MARKER_NAME = ".synthetic-demo"
MARKER_TEXT = "synthetic demo data; no real listening history\n"

TRACKS_ZIP = "Apple Music Library Tracks.json.zip"
PLAYLISTS_ZIP = "Apple Music Library Playlists.json.zip"
IMPORT_TRACKS_ZIP = "Apple Music Library Import Tracks.json.zip"
IMPORT_PLAYLISTS_ZIP = "Apple Music Library Import Playlists.json.zip"
ALBUMS_ZIP = "Apple Music Library Albums.json.zip"
ARTISTS_ZIP = "Apple Music Library Artists.json.zip"
ACTIVITY_ZIP = "Apple Music Library Activity.json.zip"
FAVORITES_CSV = "Apple Music - Favorites.csv"
DAILY_CSV = "Apple Music - Play History Daily Tracks.csv"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"

PLAY_HEADER = [
    "Event ID",
    "Event Type",
    "Media Type",
    "Item Type",
    "Event Start Timestamp",
    "Event End Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "Start Position In Milliseconds",
    "End Position In Milliseconds",
    "End Reason Type",
    "Device Identifier",
    "Device OS Name",
    "Device Type",
    "Device App Name",
    "Device App Version",
    "Source Type",
    "Container Type",
    "Container ID",
    "Container iTunes Playlist ID",
    "Container Description",
    "Container Name",
    "Offline",
    "Auto Play",
    "Shuffle Play",
    "Ownership Type",
    "Song Name",
    "Album Name",
    "Container Artist Name",
    "Transition Type",
    "User's Transition Type",
]

DAILY_HEADER = [
    "Country",
    "Track Identifier",
    "Media type",
    "Date Played",
    "Hours",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Source Type",
    "Play Count",
    "Skip Count",
    "Ignore For Recommendations",
    "Track Reference",
    "Track Description",
]

FAVORITES_HEADER = [
    "Track Identifier",
    "Title",
    "Artist",
    "Album",
    "Genre",
    "Date Favorited",
]

GENRES = [
    "Alternative",
    "Ambient",
    "Art Pop",
    "Chamber Folk",
    "City Pop",
    "Dream Pop",
    "Electronic",
    "Indie Rock",
    "Jazz Fusion",
    "Neo-Soul",
    "Post-Punk",
    "Progressive Metal",
    "Synthwave",
    "Trip-Hop",
]

ARTIST_NAMES = [
    "Velvet Meridian",
    "Cobalt Lantern",
    "Juniper Static",
    "Paper Astronauts",
    "Marlowe & the Tide",
    "Saffron Circuit",
    "Harbor Lights Choir & The All-Night Brass Section",
    "Low Orbit Cinema",
    "Tangerine Relay",
    "The Quiet Arcades",
    "Copper Wren",
    "Glasshouse Satellites",
    "Moss & Marrow",
    "Nova Provincial",
    "Rookery Hall",
    "Silver Kestrel",
    "Pale Telegraph",
    "Umbra Motion",
    "Cardamom Radio",
    "Brass Compass",
    "Kestrel & Kin",
    "Nightjar Society",
    "Atlas Fern",
    "Bitter Orange Club",
    "Cellar Door Ensemble",
    "Dovetail Ghosts",
    "Emberline",
    "Fathom Parade",
    "Gilded Antenna",
    "Hollow Meadow",
    "Inkwell Divers",
    "Jetstream Orchard",
    "Kite Museum",
    "Lattice Bloom",
]

TITLE_A = [
    "Glass", "Midnight", "Paper", "Slow", "Neon", "Quiet", "Borrowed", "Golden",
    "Hollow", "Winter", "Static", "Open", "Salt", "Velvet", "After", "Small",
    "Distant", "Electric", "Soft", "Northern", "Burning", "Blue", "Fading",
    "Signal", "Honey", "Copper", "Summer", "Rain", "Lantern", "Orbit", "Echo",
    "Garden",
]
TITLE_B = [
    "Horizon", "Weather", "Avenue", "Orchard", "Parade", "Receiver", "Machine",
    "Ferry", "Hours", "Letters", "Cinema", "Mirage", "Tide", "Season", "Motive",
    "Afterglow", "Departure", "Postcard", "Alibi", "Ceiling", "Current",
    "Corridor", "Anthem", "Interview", "Balcony", "Relay", "Fever", "Gardens",
    "Transmission", "Harbor", "Field", "Chorus",
]
ALBUM_A = [
    "Low", "Bright", "Quiet", "Distant", "Paper", "Velvet", "Open", "Northern",
    "Small", "Golden", "Blue", "Slow", "Hollow", "Winter", "Neon", "Soft",
]
ALBUM_B = [
    "Rooms", "Signals", "Weather", "Arcades", "Cinema", "Gardens", "Hours",
    "Tides", "Letters", "Mornings", "Lanterns", "Mirage", "Avenues", "Ferries",
    "Orchards", "Postcards",
]

DEVICES = [
    {"id": "demo-iphone-finch", "os": "iOS", "type": "iPhone", "app": "Music", "version": "4.9.1", "source": "IPHONE"},
    {"id": "demo-mac-studio", "os": "macOS", "type": "Mac", "app": "Music", "version": "1.5.2", "source": "MAC"},
    {"id": "demo-ipad-kitchen", "os": "iPadOS", "type": "iPad", "app": "Music", "version": "4.9.0", "source": "IPAD"},
]

RADIO_LABELS = [
    "Apple Music 1",
    "Beats 1",
    "Apple Music Chill",
    "Apple Music Country",
    "Apple Music 1",
    "Beats 1",
]

ERA_GAPS = [
    (date(2023, 7, 1), date(2023, 9, 10)),
    (date(2024, 6, 1), date(2024, 8, 25)),
]


class DemoError(Exception):
    """Expected user-facing demo error without private values."""


# ---------------------------------------------------------------------------
# Filesystem safety and deterministic output helpers


def _is_within(path: Path, parent: Path) -> bool:
    try:
        path.relative_to(parent)
        return True
    except ValueError:
        return False


def validate_output_path(path: Path, label: str) -> Path:
    resolved = path.expanduser().resolve()
    real_temp = (REPO_ROOT / "temp").resolve()
    if resolved == Path(resolved.anchor) or resolved == Path.home().resolve() or resolved == REPO_ROOT:
        raise DemoError(f"Refusing unsafe {label}: {path}")
    if resolved == real_temp or _is_within(resolved, real_temp):
        raise DemoError(f"Refusing to write inside the real export directory for {label}")
    if _is_within(resolved, REPO_ROOT) and not _is_within(resolved, DEMO_ROOT):
        raise DemoError(
            f"Demo {label} inside the repository must stay under analysis/local/demo"
        )
    return resolved


def _chmod_private(path: Path, directory: bool) -> None:
    try:
        os.chmod(path, 0o700 if directory else 0o600)
    except OSError:
        pass


def _ensure_dir(path: Path) -> Path:
    path.mkdir(parents=True, exist_ok=True)
    _chmod_private(path, True)
    return path


def _write_text(path: Path, text: str) -> None:
    _ensure_dir(path.parent)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)
    _chmod_private(path, False)


def _write_csv(path: Path, header: list[str], rows: Iterable[dict[str, Any]]) -> int:
    _ensure_dir(path.parent)
    count = 0
    with open(path, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=header, lineterminator="\n")
        writer.writeheader()
        for row in rows:
            writer.writerow({name: row.get(name, "") for name in header})
            count += 1
    _chmod_private(path, False)
    return count


def _write_json_zip(path: Path, payload: Any) -> None:
    _ensure_dir(path.parent)
    inner = path.name[: -len(".zip")]
    data = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        info = zipfile.ZipInfo(inner, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o600 << 16
        archive.writestr(info, data)
    _chmod_private(path, False)


def _iso(dt: datetime) -> str:
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def _utc_text(local_dt: datetime, offset_seconds: int) -> str:
    utc = local_dt - timedelta(seconds=offset_seconds)
    return utc.strftime("%Y-%m-%dT%H:%M:%SZ")


def _offset_for_day(day: date) -> int:
    # A plausible US-style DST rhythm: EST in winter, EDT in summer.
    return -14400 if 3 <= day.month <= 11 else -18000


def _epoch_ms(local_dt: datetime, offset_seconds: int) -> int:
    return int(calendar.timegm(local_dt.timetuple()) * 1000) - offset_seconds * 1000


# ---------------------------------------------------------------------------
# Fictional catalog construction


def _build_library(rng: random.Random) -> dict[str, Any]:
    title_pairs = [(a, b) for a in TITLE_A for b in TITLE_B]
    rng.shuffle(title_pairs)
    # Reserve a few recognizably long titles for layout testing.
    custom_titles = [
        "The Long Way Home Through the Winter Orchard",
        "Everything We Left Beside the Northern Receiver",
        "A Slow Parade Past the Glasshouse Satellites at Dawn",
        "Postcard from the Last Quiet Avenue Before the Rain",
        "Notes for a Departure Written on the Back of a Cinema Ticket",
        "Small Hours, Distant Weather, and the Long Corridor Home",
    ]
    titles = custom_titles + [f"{a} {b}" for a, b in title_pairs[:136]]
    albums_pool = [f"{a} {b}" for a in ALBUM_A for b in ALBUM_B]
    rng.shuffle(albums_pool)
    album_cursor = 0

    artists: list[dict[str, Any]] = []
    for i, name in enumerate(ARTIST_NAMES):
        genre = GENRES[i % len(GENRES)]
        artist_albums = []
        for _ in range(2):
            base = albums_pool[album_cursor % len(albums_pool)]
            album_cursor += 1
            artist_albums.append(base)
        artists.append(
            {
                "index": i,
                "name": name,
                "genre": genre,
                "albums": artist_albums,
                "year": 2008 + ((i * 3) % 17),
            }
        )

    tracks: list[dict[str, Any]] = []
    base_tracks: list[dict[str, Any]] = []
    next_index = 0

    def add_track(
        *,
        title: str,
        album: str,
        artist: dict[str, Any],
        artist_name: str,
        genre: str | None,
        year: int,
        edition: bool = False,
        content_type: str = "Song",
        playable: bool = True,
    ) -> dict[str, Any]:
        nonlocal next_index
        idx = next_index
        next_index += 1
        lib_id = 100000 + idx if not edition else 200000 + idx
        catalog_id = 700000000 + idx * 7919 + 123
        purchased_id = (300000000 + idx * 4513 + 41) if idx % 11 == 5 else None
        duration = rng.randrange(128000, 338000, 500)
        track = {
            "idx": idx,
            "lib_id": lib_id,
            "catalog_id": catalog_id,
            "purchased_id": purchased_id,
            "title": title,
            "album": album,
            "artist": artist_name,
            "artist_ref": artist,
            "artist_idx": artist["index"] if artist else -1,
            "genre": genre,
            "duration": duration,
            "year": year,
            "edition": edition,
            "playable": playable,
            "content_type": content_type,
            "play_count": 0,
            "last_played": "",
            "added": None,
            "icloud_added": None,
            "modified": None,
            "favorite_track": False,
            "favorite_album": False,
            "playlist_only": False,
            "in_playlist": False,
        }
        tracks.append(track)
        if not edition and playable:
            base_tracks.append(track)
        return track

    # 34 artists * 4 songs = 136 plus 6 extras = 142 distinct base songs.
    for artist in artists:
        album_a, album_b = artist["albums"]
        for j in range(4):
            title = titles[artist["index"] * 4 + j]
            add_track(
                title=title,
                album=album_a if j < 2 else album_b,
                artist=artist,
                artist_name=artist["name"],
                genre=artist["genre"],
                year=artist["year"],
            )
    for offset in range(6):
        artist = artists[(offset * 5) % len(artists)]
        title = titles[136 + offset]
        album = artist["albums"][offset % 2]
        add_track(
            title=title,
            album=album,
            artist=artist,
            artist_name=artist["name"],
            genre=artist["genre"],
            year=artist["year"] + 1,
        )

    # Alternate editions reuse titles on different albums (same title, distinct
    # album keys) so library/explorer/discovery layouts see realistic duplicates.
    variants = [" (Deluxe Edition)", " (Live Session)", " (Anniversary Edition)"]
    for i, base in enumerate(list(base_tracks)[:120]):
        edition_album = base["album"] + variants[i % len(variants)]
        add_track(
            title=base["title"],
            album=edition_album,
            artist=base["artist_ref"],
            artist_name=base["artist"],
            genre=base["genre"],
            year=base["year"] + 1,
            edition=True,
        )

    # Missing/unusual metadata rows and a couple of non-Song entries.
    bare_artist = {"index": -2, "name": "", "genre": "", "albums": [], "year": 2020}
    unusual_specs = [
        ("Unmarked Reel One", "Basement Transfers", "", "", 2020),
        ("Field Recording Without Genre", "Basement Transfers", "Copper Wren", "", 2021),
        ("Sleeve Notes Missing", "Basement Transfers", "", "Ambient", 2019),
        ("Voice Memo Ballad", "Basement Transfers", "Unknown Artist", "Unknown Genre", 2021),
    ]
    unusual: list[dict[str, Any]] = []
    for title, album, artist_name, genre, year in unusual_specs:
        ref = next((a for a in artists if a["name"] == artist_name), bare_artist)
        track = add_track(
            title=title,
            album=album,
            artist=ref,
            artist_name=artist_name,
            genre=genre,
            year=year,
            playable=True,
        )
        unusual.append(track)
    # Non-Song library rows for content-type diversity (never in normal plays).
    for i, base in enumerate(list(base_tracks)[10:12]):
        add_track(
            title=base["title"],
            album=base["album"] + " (Video Single)",
            artist=base["artist_ref"],
            artist_name=base["artist"],
            genre=base["genre"],
            year=base["year"],
            edition=True,
            content_type="Music Video",
            playable=False,
        )

    # Phantom catalog songs played but absent from the current library snapshot.
    phantoms: list[dict[str, Any]] = []
    phantom_specs = [
        ("Unfiled Transmission One", "Unfiled Broadcasts"),
        ("Unfiled Transmission Two", "Unfiled Broadcasts"),
        ("No Signal on the Service Road", "Unfiled Broadcasts"),
        ("Borrowed Receiver, Empty Sleeve", "Unfiled Broadcasts Vol. 2"),
        ("Late Request Without a Label", "Unfiled Broadcasts Vol. 2"),
    ]
    for i, (title, album) in enumerate(phantom_specs):
        phantoms.append(
            {
                "idx": 9000 + i,
                "lib_id": None,
                "catalog_id": 990000000 + i * 101,
                "purchased_id": None,
                "title": title,
                "album": album,
                "artist": "",
                "artist_ref": bare_artist,
                "artist_idx": -1,
                "genre": "",
                "duration": rng.randrange(170000, 260000, 500),
                "year": 2021,
                "edition": False,
                "playable": True,
                "content_type": "Song",
            }
        )

    # Library/iCloud addition dates spanning several years for library_insights.
    base_time = datetime(2021, 3, 1, 9, 0, 0)
    for track in tracks:
        if track["content_type"] != "Song":
            added = base_time + timedelta(days=rng.randrange(0, 1200))
            track["added"] = added
            track["icloud_added"] = added
            track["modified"] = added
            continue
        if track["edition"]:
            added = datetime(2023, 1, 10, 10, 0, 0) + timedelta(
                days=rng.randrange(0, 780), minutes=rng.randrange(0, 600)
            )
        else:
            added = base_time + timedelta(
                days=rng.randrange(0, 1400), minutes=rng.randrange(0, 600)
            )
        icloud = added
        if rng.random() < 0.28:
            icloud = added + timedelta(days=rng.randrange(-45, 90), minutes=rng.randrange(0, 240))
        modified = max(added, icloud) + timedelta(days=rng.randrange(0, 400))
        track["added"] = added
        track["icloud_added"] = icloud
        track["modified"] = modified
        track["favorite_track"] = rng.random() < 0.18
        track["favorite_album"] = rng.random() < 0.09

    return {
        "artists": artists,
        "tracks": tracks,
        "base_tracks": base_tracks,
        "phantoms": phantoms,
        "unusual": unusual,
        "bare_artist": bare_artist,
    }


# ---------------------------------------------------------------------------
# Playlists (generated before listening so sessions can anchor to them)


def _build_playlists(
    rng: random.Random, catalog: dict[str, Any]
) -> tuple[list[dict[str, Any]], dict[int, list[dict[str, Any]]]]:
    tracks: list[dict[str, Any]] = catalog["tracks"]
    artists: list[dict[str, Any]] = catalog["artists"]
    by_genre: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_artist: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for track in tracks:
        if track["content_type"] == "Song" and track["artist"]:
            by_genre[track["genre"]].append(track)
            by_artist[track["artist"]].append(track)

    def pick(pool: list[dict[str, Any]], n: int, *, prefer_recent: bool = False) -> list[dict[str, Any]]:
        candidates = list(pool)
        if not candidates:
            return []
        if prefer_recent:
            candidates.sort(key=lambda t: (t["added"] or datetime(2020, 1, 1)), reverse=True)
            head = candidates[: max(n * 3, n)]
            rng.shuffle(head)
            return head[: min(n, len(head))]
        rng.shuffle(candidates)
        chosen: list[dict[str, Any]] = []
        while len(chosen) < n and candidates:
            chosen.append(candidates.pop())
            if not candidates:
                candidates = list(pool)
                rng.shuffle(candidates)
        return chosen

    era1 = [t for t in tracks if t["content_type"] == "Song" and t["artist"] and t["artist_idx"] < 12 and not t["edition"]]
    mellow_genres = ["Ambient", "Dream Pop", "Chamber Folk", "City Pop", "Trip-Hop", "Art Pop", "Neo-Soul"]
    mellow = [t for t in tracks if t["content_type"] == "Song" and t["artist"] and t["genre"] in mellow_genres]
    long_titles = sorted(
        [t for t in tracks if t["content_type"] == "Song" and t["artist"]],
        key=lambda t: (len(t["title"]) + len(t["artist"]) + len(t["album"])),
        reverse=True,
    )[:30]
    drive = [t for t in tracks if t["content_type"] == "Song" and t["artist"] and t["genre"] in ("Synthwave", "Electronic", "City Pop", "Alternative")]
    recent = [t for t in tracks if t["content_type"] == "Song" and t["artist"] and t["favorite_track"]]

    definitions = [
        ("folder", "Late Night Archive", None, None),
        ("playlist", "Night Bus Reveries", 1, pick(mellow, 16)),
        ("playlist", "Sunday Slow Burn", 1, pick(mellow + era1, 14)),
        ("playlist", "Era One Keepers", None, pick(era1, 18)),
        ("playlist", "New Favorites", None, pick(recent or mellow, 14, prefer_recent=True)),
        ("playlist", "Shared with Mira", None, pick(mellow + drive, 15)),
        ("playlist", "Long Titles for Long Drives", None, pick(long_titles, 13)),
        ("playlist", "Synth Drive", None, pick(drive, 18)),
        ("smart", "Recently Added", None, None),
        ("subscribed", "Friend Mix: Winter Tape", None, pick(mellow, 12)),
        ("folder", "Old Imports", None, None),
        ("playlist", "Imported Favorites", 11, pick(era1 + mellow, 10)),
    ]
    playlists: list[dict[str, Any]] = []
    playlist_tracks: dict[int, list[dict[str, Any]]] = {}
    now = datetime(2025, 3, 20, 18, 0, 0)
    for index, (kind, title, parent_slot, chosen) in enumerate(definitions):
        container_id = 810000 + index
        type_name = {
            "folder": "Folder",
            "playlist": "Playlist",
            "smart": "Smart Playlist",
            "subscribed": "Subscribed Playlist",
        }[kind]
        item_ids = [track["lib_id"] for track in chosen] if chosen else None
        added = now - timedelta(days=rng.randrange(25, 1080))
        modified = added + timedelta(days=rng.randrange(0, 200))
        if kind != "folder" and chosen:
            for track in chosen:
                track["in_playlist"] = True
            playlist_tracks[container_id] = {"title": title, "tracks": list(chosen)}
        playlists.append(
            {
                "Container Type": type_name,
                "Container Identifier": container_id,
                "Title": title,
                "Playlist Item Identifiers": item_ids,
                "Parent Container Identifier": (810000 + parent_slot - 1) if parent_slot else None,
                "Date Added": _iso(added),
                "Last Modified": _iso(modified),
                "Is Favorite": bool(kind == "playlist" and index in (2, 4, 7)),
                "Shared": bool(kind == "playlist" and index == 5),
                "Description": (
                    "Synthetic demo folder" if kind == "folder" else "Synthetic demo playlist"
                ),
            }
        )

    # Playlist-only flag variation across library rows.
    for track in tracks:
        if track["content_type"] != "Song":
            continue
        if track["in_playlist"]:
            roll = rng.random()
            track["playlist_only"] = True if roll < 0.34 else (False if roll < 0.90 else None)
        else:
            roll = rng.random()
            track["playlist_only"] = True if roll < 0.04 else (False if roll < 0.86 else None)

    return playlists, playlist_tracks


# ---------------------------------------------------------------------------
# Listening history generation


def _era_index(day: date) -> int:
    if day <= date(2023, 6, 30):
        return 0
    if day <= date(2024, 5, 31):
        return 1
    return 2


def _artist_weight(artist_idx: int, era: int) -> float:
    if era == 0:
        if artist_idx < 12:
            return 1.0
        if artist_idx < 22:
            return 0.15
        if artist_idx < 26:
            return 0.08
        return 0.015
    if era == 1:
        if artist_idx < 10:
            return 0.08
        if artist_idx < 22:
            return 1.0
        if artist_idx < 28:
            return 0.18
        return 0.06
    if artist_idx < 12:
        return 0.025
    if artist_idx < 22:
        return 0.11
    return 1.0


def _in_gap(day: date) -> bool:
    return any(start <= day <= end for start, end in ERA_GAPS)


def _generate_plays(
    rng: random.Random,
    catalog: dict[str, Any],
    playlist_tracks: dict[int, dict[str, Any]],
    *,
    scale: str,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    artists: list[dict[str, Any]] = catalog["artists"]
    base_tracks: list[dict[str, Any]] = catalog["base_tracks"]
    phantoms: list[dict[str, Any]] = catalog["phantoms"]
    unusual: list[dict[str, Any]] = catalog["unusual"]

    playable_base = [t for t in base_tracks if t["playable"] and t["artist"]]
    editions = [t for t in catalog["tracks"] if t["edition"] and t["playable"] and t["artist"]]
    # Each artist's playable tracks include base and edition rows.
    by_artist: dict[int, list[dict[str, Any]]] = defaultdict(list)
    by_genre: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for track in playable_base + editions:
        by_artist[track["artist_idx"]].append(track)
        by_genre[track["genre"]].append(track)

    unknown_pool = list(unusual) + list(phantoms)
    playlist_pool = [
        (pid, entry["title"], entry["tracks"])
        for pid, entry in playlist_tracks.items()
        if len(entry["tracks"]) >= 3
    ]
    track_playlists: dict[int, list[tuple[int, str]]] = defaultdict(list)
    for pid, title, tracks in playlist_pool:
        for track in tracks:
            track_playlists[track["idx"]].append((pid, title))

    start_day = date(2022, 1, 1) if scale == "demo" else date(2024, 1, 1)
    end_day = date(2025, 3, 30) if scale == "demo" else date(2024, 3, 31)

    plays: list[dict[str, Any]] = []
    days = []
    cursor = start_day
    while cursor <= end_day:
        if not (scale == "demo" and _in_gap(cursor)):
            days.append(cursor)
        cursor += timedelta(days=1)

    def weighted_artists(era: int) -> tuple[list[int], list[float]]:
        indices = list(range(len(artists)))
        weights = [_artist_weight(i, era) for i in indices]
        return indices, weights

    for day in days:
        weekday = day.weekday() < 5
        era = _era_index(day)
        active_prob = 0.97 if weekday else 0.99
        if scale == "small":
            active_prob = 0.86 if weekday else 0.97
        if rng.random() > active_prob:
            continue
        if weekday:
            sessions = 1
            if scale == "demo":
                if rng.random() < 0.42:
                    sessions += 1  # morning commute
                if rng.random() < 0.32:
                    sessions += 1  # second evening session
        else:
            roll = rng.random()
            sessions = 1 if roll < 0.25 else (2 if roll < 0.92 else 3)
        if scale == "small":
            sessions = 1
        device = rng.choice(DEVICES) if weekday else rng.choices(DEVICES, weights=[0.45, 0.25, 0.30])[0]
        if weekday and rng.random() < 0.70:
            device = DEVICES[0] if rng.random() < 0.7 else DEVICES[1]

        for session_no in range(sessions):
            if weekday:
                if sessions >= 2 and session_no == 0:
                    start_hour = rng.choices([7, 8, 9, 10], weights=[2, 3, 2, 1])[0]
                    count = rng.randint(3, 5)
                else:
                    start_hour = rng.choices([17, 18, 19, 20, 21, 22], weights=[1, 2, 3, 3, 2, 1])[0]
                    count = rng.randint(5, 8)
            else:
                if sessions == 1:
                    start_hour = rng.choice([9, 10, 11, 12, 13, 14, 15, 16, 17, 20, 21])
                    count = rng.randint(5, 9)
                elif session_no == 0:
                    start_hour = rng.choice([9, 10, 11, 12, 13, 14, 15])
                    count = rng.randint(5, 9)
                else:
                    start_hour = rng.choice([18, 19, 20, 21, 22])
                    count = rng.randint(5, 9)
            if scale == "small":
                count = rng.randint(2, 4)
            local_dt = datetime(day.year, day.month, day.day, start_hour, rng.randint(0, 55), rng.randint(0, 59))

            # Choose a session anchor so sequential tracks co-occur in sessions,
            # giving discovery real repeated co-listening structure.
            anchor_kind = rng.choices(["artist", "genre", "playlist", "mixed"], weights=[0.52, 0.26, 0.17, 0.05])[0]
            anchor_pool: list[dict[str, Any]] = []
            anchor_weights: list[float] | None = None
            session_playlist: tuple[int, str] | None = None
            if anchor_kind == "artist":
                indices, weights = weighted_artists(era)
                artist_idx = rng.choices(indices, weights=weights)[0]
                anchor_pool = by_artist[artist_idx]
                anchor_weights = [
                    2.5 if t["idx"] == artist_idx * 4 else (1.0 if not t["edition"] else 0.35)
                    for t in anchor_pool
                ]
            elif anchor_kind == "genre":
                # Pick a genre represented by era artists, then draw their tracks.
                artist_indices, artist_weights = weighted_artists(era)
                artist_idx = rng.choices(artist_indices, weights=artist_weights)[0]
                genre = artists[artist_idx]["genre"]
                anchor_pool = by_genre[genre]
            elif anchor_kind == "playlist" and playlist_pool:
                pid, ptitle, playlist_tracks_list = rng.choice(playlist_pool)
                anchor_pool = playlist_tracks_list
                session_playlist = (pid, ptitle)
            if not anchor_pool:
                artist_idx = rng.randrange(len(artists))
                anchor_pool = by_artist[artist_idx]
            if anchor_weights is not None and len(anchor_weights) == len(anchor_pool):
                paired = [
                    (t, w)
                    for t, w in zip(anchor_pool, anchor_weights)
                    if t and t.get("playable", True)
                ]
                anchor_pool = [t for t, _ in paired]
                anchor_weights = [w for _, w in paired]
            else:
                anchor_pool = [t for t in anchor_pool if t and t.get("playable", True)]
            if not anchor_pool:
                anchor_pool = playable_base
                anchor_weights = None

            def pick_anchor() -> dict[str, Any]:
                if anchor_weights is not None and len(anchor_weights) == len(anchor_pool):
                    return rng.choices(anchor_pool, weights=anchor_weights)[0]
                return rng.choice(anchor_pool)

            for position in range(count):
                # Occasional unknown/unassigned listen.
                if rng.random() < (0.055 if scale == "demo" else 0.07):
                    track = rng.choice(unknown_pool)
                elif position == 0 or rng.random() < 0.80:
                    track = pick_anchor()
                else:
                    indices, weights = weighted_artists(era)
                    artist_idx = rng.choices(indices, weights=weights)[0]
                    pool = by_artist[artist_idx]
                    track = rng.choice(pool) if pool else rng.choice(playable_base)

                playlist_ctx = session_playlist
                if playlist_ctx is None:
                    memberships = track_playlists.get(track["idx"])
                    if memberships and rng.random() < 0.38:
                        playlist_ctx = rng.choice(memberships)

                offset_s = _offset_for_day(day)
                media_duration = int(track["duration"])
                skip = rng.random() < 0.085
                if skip:
                    duration = rng.randrange(15000, min(95000, max(20000, media_duration - 1000)), 500)
                    end_reason = rng.choice(["TRACK_SKIPPED_FORWARDS", "TRACK_SKIPPED_FORWARDS", "TRACK_SKIPPED_BACKWARDS"])
                    play_count = 0
                    skip_count = 1
                else:
                    roll = rng.random()
                    if roll < 0.025:
                        duration = int(media_duration * rng.uniform(0.35, 0.8))
                        end_reason = "PLAYBACK_MANUALLY_PAUSED"
                    elif roll < 0.04:
                        duration = int(media_duration * rng.uniform(0.5, 0.9))
                        end_reason = "MANUALLY_SELECTED_PLAYBACK_OF_A_DIFF_ITEM"
                    else:
                        duration = media_duration - rng.choice([0, 0, 0, 1000, 2000, 3000])
                        end_reason = "NATURAL_END_OF_TRACK"
                        duration = max(duration, 1000)
                    play_count = 1
                    skip_count = 0

                crossfade = False
                if position < count - 1 and rng.random() < 0.045 and not skip:
                    crossfade = True
                    duration = media_duration + rng.choice([1500, 2500, 4000])
                    end_reason = "NATURAL_END_OF_TRACK"
                    play_count = 1
                    skip_count = 0

                start_local = local_dt
                end_local = start_local + timedelta(milliseconds=duration)
                utc_start = _utc_text(start_local, offset_s)
                utc_end = _utc_text(end_local, offset_s)
                start_ms = _epoch_ms(start_local, offset_s)
                end_ms = start_ms + duration
                plays.append(
                    {
                        "kind": "normal",
                        "track": track,
                        "local_dt": start_local,
                        "end_dt": end_local,
                        "local_date": start_local.date().isoformat(),
                        "offset": offset_s,
                        "utc_start": utc_start,
                        "utc_end": utc_end,
                        "start_ms": start_ms,
                        "end_ms": end_ms,
                        "media_duration": media_duration,
                        "duration": int(duration),
                        "end_reason": end_reason,
                        "play_count": play_count,
                        "skip_count": skip_count,
                        "crossfade": crossfade,
                        "device": device,
                        "item_type": "ITUNES_STORE_CONTENT",
                        "phantom": track["lib_id"] is None or track in unusual,
                        "playlist_id": playlist_ctx[0] if playlist_ctx else None,
                        "playlist_title": playlist_ctx[1] if playlist_ctx else None,
                        "source": device["source"],
                        "start_position": 0,
                        "end_position": int(duration),
                    }
                )
                local_dt = end_local + timedelta(seconds=rng.randint(1, 6))

    return plays, {"start_day": start_day, "end_day": end_day, "candidate_days": len(days)}


# ---------------------------------------------------------------------------
# Extras / dirtiness rows


def _make_extra_rows(
    rng: random.Random, catalog: dict[str, Any]
) -> list[dict[str, Any]]:
    base = [t for t in catalog["base_tracks"] if t["playable"] and t["artist"]]
    extras: list[dict[str, Any]] = []

    def add_extra(
        local_dt: datetime,
        track: dict[str, Any],
        *,
        duration: int,
        end_reason: str,
        item_type: str = "ITUNES_STORE_CONTENT",
        media: str = "AUDIO",
        song_override: str | None = None,
        album_override: str | None = None,
        artist_override: str | None = None,
        device: dict[str, Any] | None = None,
        media_duration: int | None = None,
        transition: str = "",
        user_transition: str = "",
    ) -> None:
        offset_s = _offset_for_day(local_dt.date())
        start_ms = _epoch_ms(local_dt, offset_s)
        end_local = local_dt + timedelta(milliseconds=duration)
        dev = device or rng.choice(DEVICES)
        extras.append(
            {
                "kind": "extra",
                "media_type": media,
                "item_type": item_type,
                "start_local": local_dt,
                "end_local": end_local,
                "offset": offset_s,
                "utc_start": _utc_text(local_dt, offset_s),
                "utc_end": _utc_text(end_local, offset_s),
                "start_ms": start_ms,
                "end_ms": start_ms + duration,
                "duration": duration,
                "media_duration": media_duration if media_duration is not None else track["duration"],
                "song": song_override if song_override is not None else track["title"],
                "album": album_override if album_override is not None else track["album"],
                "artist": artist_override if artist_override is not None else track["artist"],
                "track": track,
                "end_reason": end_reason,
                "device": dev,
                "source": dev["source"],
                "transition": transition,
                "user_transition": user_transition,
                "start_position": 0,
                "end_position": duration,
            }
        )

    # One over-24h anomaly (25 hours) with normal track metadata.
    add_extra(
        datetime(2024, 10, 12, 21, 15, 0),
        base[6],
        duration=90_000_000,
        media_duration=base[6]["duration"],
        end_reason="PLAYBACK_SUSPENDED",
        device=DEVICES[1],
    )

    # Pause and scrub segments spread across the years.
    pause_dates = [
        datetime(2022, 2, 12, 20, 10, 0),
        datetime(2022, 8, 4, 19, 32, 0),
        datetime(2022, 11, 18, 21, 5, 0),
        datetime(2023, 3, 9, 18, 45, 0),
        datetime(2023, 5, 21, 22, 12, 0),
        datetime(2023, 10, 27, 20, 48, 0),
        datetime(2024, 1, 14, 19, 20, 0),
        datetime(2024, 4, 6, 21, 42, 0),
        datetime(2024, 9, 22, 18, 5, 0),
        datetime(2024, 12, 1, 20, 30, 0),
        datetime(2025, 1, 19, 19, 11, 0),
        datetime(2025, 3, 8, 21, 40, 0),
    ]
    for i, moment in enumerate(pause_dates):
        add_extra(
            moment,
            base[(i * 11) % len(base)],
            duration=rng.randrange(30000, 125000, 500),
            end_reason="PLAYBACK_MANUALLY_PAUSED",
        )
    scrub_dates = [
        datetime(2022, 4, 9, 20, 18, 0),
        datetime(2022, 12, 8, 21, 40, 0),
        datetime(2023, 4, 2, 19, 5, 0),
        datetime(2023, 11, 11, 22, 4, 0),
        datetime(2024, 3, 16, 20, 22, 0),
        datetime(2024, 10, 5, 21, 15, 0),
        datetime(2025, 2, 1, 19, 38, 0),
        datetime(2025, 3, 22, 20, 5, 0),
    ]
    for i, moment in enumerate(scrub_dates):
        add_extra(
            moment,
            base[(i * 13 + 3) % len(base)],
            duration=rng.randrange(2500, 16000, 250),
            end_reason="SCRUB_BEGIN",
        )

    # Aggregate non-catalog rows (structural Item Type) with missing artists.
    for i in range(10):
        track = base[(i * 17 + 5) % len(base)]
        moment = datetime(2022, 5, 14, 11, 10, 0) + timedelta(days=i * 113, minutes=i * 7)
        add_extra(
            moment,
            track,
            duration=rng.randrange(120000, 260000, 1000),
            media_duration=rng.randrange(240000, 340000, 1000),
            end_reason="NOT_APPLICABLE",
            item_type="AGGREGATE_NON_CATALOG_PLAY_TIME",
            artist_override="",
        )

    # Stream/radio rows preserved as structural Item Type.
    for i, label in enumerate(RADIO_LABELS):
        moment = datetime(2022, 7, 9, 15, 0, 0) + timedelta(days=i * 67, minutes=i * 13)
        track = base[(i * 5) % len(base)]
        add_extra(
            moment,
            track,
            duration=rng.randrange(90000, 210000, 1000),
            end_reason="NATURAL_END_OF_TRACK",
            item_type="STREAM",
            song_override=label,
            album_override="",
            artist_override="",
        )

    for i in range(4):
        moment = datetime(2023, 2, 2, 10, 0, 0) + timedelta(days=i * 199, seconds=i * 37)
        track = base[(i * 9 + 1) % len(base)]
        add_extra(
            moment,
            track,
            duration=1000 + i * 250,
            end_reason="NOT_APPLICABLE",
            item_type="TIMED_METADATA_PING",
            song_override="Timed Metadata",
            album_override="",
            artist_override="",
        )

    # Blank-metadata rows.
    for i in range(2):
        moment = datetime(2024, 2, 20, 23, 50, 0) + timedelta(days=i * 120)
        track = base[i]
        add_extra(
            moment,
            track,
            duration=45000,
            end_reason="NATURAL_END_OF_TRACK",
            song_override="",
            album_override="",
            artist_override="",
        )

    # Non-AUDIO rows.
    for i in range(2):
        moment = datetime(2023, 8, 12, 14, 20, 0) + timedelta(days=i * 270)
        track = base[(i * 7 + 2) % len(base)]
        add_extra(
            moment,
            track,
            duration=track["duration"],
            end_reason="NATURAL_END_OF_TRACK",
            media="VIDEO",
            song_override=track["title"] + " (Video)",
            album_override=track["album"] + " (Video Single)",
        )

    # Invalid/zero-duration rows for diritiness without polluting valid plays.
    zero_dates = [datetime(2022, 9, 15, 19, 0, 0), datetime(2024, 4, 18, 20, 30, 0)]
    for moment in zero_dates:
        track = base[4]
        add_extra(
            moment,
            track,
            duration=0,
            end_reason="NATURAL_END_OF_TRACK",
        )
    return extras


# ---------------------------------------------------------------------------
# Row writers


def _play_activity_row(
    event_id: str,
    *,
    event_type: str,
    media_type: str,
    item_type: str,
    utc_start: str,
    utc_end: str,
    offset: int,
    duration: int,
    media_duration: int,
    end_reason: str,
    device: dict[str, Any],
    source: str,
    song: str,
    album: str,
    artist: str,
    start_pos: int = 0,
    end_pos: int = 0,
    transition: str = "",
    user_transition: str = "",
    container_type: str = "UNKNOWN",
    container_id: str = "",
    container_name: str = "",
) -> dict[str, Any]:
    return {
        "Event ID": event_id,
        "Event Type": event_type,
        "Media Type": media_type,
        "Item Type": item_type,
        "Event Start Timestamp": utc_start,
        "Event End Timestamp": utc_end,
        "UTC Offset In Seconds": str(offset),
        "Play Duration Milliseconds": str(duration),
        "Media Duration In Milliseconds": str(media_duration),
        "Start Position In Milliseconds": str(start_pos),
        "End Position In Milliseconds": str(end_pos),
        "End Reason Type": end_reason,
        "Device Identifier": device["id"],
        "Device OS Name": device["os"],
        "Device Type": device["type"],
        "Device App Name": device["app"],
        "Device App Version": device["version"],
        "Source Type": source,
        "Container Type": container_type,
        "Container ID": container_id,
        "Container iTunes Playlist ID": container_id,
        "Container Description": container_name,
        "Container Name": container_name,
        "Offline": "false",
        "Auto Play": "AUTO_OFF",
        "Shuffle Play": "SHUFFLE_OFF",
        "Ownership Type": "ORIGINATING_DEVICE",
        "Song Name": song,
        "Album Name": album,
        "Container Artist Name": artist,
        "Transition Type": transition,
        "User's Transition Type": user_transition,
    }


def _build_play_rows(plays: list[dict[str, Any]], extras: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], dict[str, int]]:
    entries: list[tuple[int, int, dict[str, Any]]] = []
    for play in plays:
        track = play["track"]
        common = dict(
            media_type="AUDIO",
            item_type=play["item_type"],
            offset=play["offset"],
            media_duration=play["media_duration"],
            device=play["device"],
            source=play["source"],
            song=track["title"],
            album=track["album"],
            artist=track["artist"],
            transition="CROSSFADE" if play["crossfade"] else "",
            user_transition="CROSSFADE" if play["crossfade"] else "",
            container_type="PLAYLIST" if play.get("playlist_id") else "UNKNOWN",
            container_id=str(play["playlist_id"]) if play.get("playlist_id") else "",
            container_name=play.get("playlist_title") or "",
        )
        entries.append(
            (
                play["start_ms"],
                0,
                _play_activity_row(
                    "pending",
                    event_type="PLAY_START",
                    utc_start=play["utc_start"],
                    utc_end=play["utc_start"],
                    duration=0,
                    end_reason="NOT_APPLICABLE",
                    start_pos=play["start_position"],
                    end_pos=play["start_position"],
                    **common,
                ),
            )
        )
        entries.append(
            (
                play["start_ms"],
                1,
                _play_activity_row(
                    "pending",
                    event_type="PLAY_END",
                    utc_start=play["utc_start"],
                    utc_end=play["utc_end"],
                    duration=play["duration"],
                    end_reason=play["end_reason"],
                    start_pos=play["start_position"],
                    end_pos=play["end_position"],
                    **common,
                ),
            )
        )
    for extra in extras:
        entries.append(
            (
                extra["start_ms"],
                2,
                _play_activity_row(
                    "pending",
                    event_type="PLAY_END",
                    media_type=extra["media_type"],
                    item_type=extra["item_type"],
                    utc_start=extra["utc_start"],
                    utc_end=extra["utc_end"],
                    offset=extra["offset"],
                    duration=extra["duration"],
                    media_duration=extra["media_duration"],
                    end_reason=extra["end_reason"],
                    device=extra["device"],
                    source=extra["source"],
                    song=extra["song"],
                    album=extra["album"],
                    artist=extra["artist"],
                    start_pos=extra["start_position"],
                    end_pos=extra["end_position"],
                    transition=extra["transition"],
                    user_transition=extra["user_transition"],
                ),
            )
        )
    entries.sort(key=lambda item: (item[0], item[1], item[2].get("Event Type", ""), item[2].get("Song Name", "")))
    rows: list[dict[str, Any]] = []
    for index, (_start, _order, row) in enumerate(entries, start=1):
        row["Event ID"] = f"DEMO-{index:06d}"
        rows.append(row)
    counts = {
        "rows": len(rows),
        "play_end": sum(1 for r in rows if r["Event Type"] == "PLAY_END"),
        "play_start": sum(1 for r in rows if r["Event Type"] == "PLAY_START"),
        "audio_play_end": sum(
            1 for r in rows if r["Event Type"] == "PLAY_END" and r["Media Type"] == "AUDIO"
        ),
    }
    return rows, counts


def _build_daily_rows(
    rng: random.Random, plays: list[dict[str, Any]], catalog: dict[str, Any]
) -> tuple[list[dict[str, Any]], dict[str, int]]:
    grouped: dict[tuple[str, str], dict[str, Any]] = {}
    for play in plays:
        track = play["track"]
        date_compact = play["local_date"].replace("-", "")
        identifier = str(track["catalog_id"])
        key = (date_compact, identifier)
        entry = grouped.get(key)
        if entry is None:
            entry = {
                "date": date_compact,
                "identifier": identifier,
                "duration": 0,
                "plays": 0,
                "skips": 0,
                "hours": set(),
                "reasons": defaultdict(int),
                "sources": defaultdict(int),
                "track": track,
            }
            grouped[key] = entry
        entry["duration"] += play["duration"]
        entry["plays"] += play["play_count"]
        entry["skips"] += play["skip_count"]
        entry["hours"].add(play["local_dt"].hour)
        entry["reasons"][play["end_reason"]] += 1
        entry["sources"][play["source"]] += 1

    rows: list[dict[str, Any]] = []
    for key in sorted(grouped):
        entry = grouped[key]
        track = entry["track"]
        artist = track.get("artist") or ""
        title = track["title"]
        description = f"{artist} - {title}" if artist else title
        reason = sorted(entry["reasons"].items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        source = sorted(entry["sources"].items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        rows.append(
            {
                "Country": "US",
                "Track Identifier": entry["identifier"],
                "Media type": "AUDIO",
                "Date Played": entry["date"],
                "Hours": ", ".join(str(h) for h in sorted(entry["hours"])),
                "Play Duration Milliseconds": str(entry["duration"]),
                "End Reason Type": reason,
                "Source Type": source,
                "Play Count": str(entry["plays"]),
                "Skip Count": str(entry["skips"]),
                "Ignore For Recommendations": "true" if rng.random() < 0.04 else "false",
                "Track Reference": entry["identifier"],
                "Track Description": description,
            }
        )

    # Explicit radio rows that every statistics/song/export consumer must skip.
    radio_dates = ["20220416", "20220723", "20221008", "20230114", "20230527", "20230930", "20240217", "20240706", "20241116", "20250208", "20250315"]
    for i, date_compact in enumerate(radio_dates):
        rows.append(
            {
                "Country": "US",
                "Track Identifier": str(950000 + i),
                "Media type": "AUDIO",
                "Date Played": date_compact,
                "Hours": str(9 + (i % 8)),
                "Play Duration Milliseconds": str(43_200_000 if i == 0 else rng.randrange(600000, 2400000, 1000)),
                "End Reason Type": "NATURAL_END_OF_TRACK",
                "Source Type": "IPHONE",
                "Play Count": str(1 + (i % 3)),
                "Skip Count": "0",
                "Ignore For Recommendations": "false",
                "Track Reference": "N/A",
                "Track Description": RADIO_LABELS[i % len(RADIO_LABELS)],
            }
        )
    # Two non-AUDIO rows.
    for i, base in enumerate(catalog["base_tracks"][:2]):
        rows.append(
            {
                "Country": "US",
                "Track Identifier": str(base["catalog_id"]),
                "Media type": "VIDEO",
                "Date Played": "20230512" if i == 0 else "20240921",
                "Hours": "20",
                "Play Duration Milliseconds": str(base["duration"]),
                "End Reason Type": "NATURAL_END_OF_TRACK",
                "Source Type": "MAC",
                "Play Count": "1",
                "Skip Count": "0",
                "Ignore For Recommendations": "false",
                "Track Reference": str(base["catalog_id"]),
                "Track Description": f"{base['artist']} - {base['title']} (Video)",
            }
        )
    rows.sort(key=lambda row: (row["Date Played"], row["Track Identifier"], row["Media type"]))
    return rows, {"rows": len(rows), "audio_rows": sum(1 for r in rows if r["Media type"] == "AUDIO")}


def _library_track_row(track: dict[str, Any]) -> dict[str, Any]:
    title = track["title"]
    return {
        "Content Type": track["content_type"],
        "Track Identifier": track["lib_id"],
        "Title": title,
        "Album": track["album"],
        "Artist": track["artist"],
        "Genre": track["genre"],
        "Track Duration": track["duration"],
        "Track Play Count": track["play_count"],
        "Last Played Date": track["last_played"] or "",
        "Playlist Only Track": track["playlist_only"],
        "Favorite Status - Track": track["favorite_track"],
        "Favorite Status - Album": track["favorite_album"],
        "Apple Music Track Identifier": track["catalog_id"],
        "Purchased Track Identifier": track["purchased_id"],
        "Tag Matched Track Identifier": None,
        "Date Added To Library": _iso(track["added"]),
        "Date Added To iCloud Music Library": _iso(track["icloud_added"]),
        "Last Modified Date": _iso(track["modified"]),
        "Track Year": track["year"],
        "Audio File Extension": "m4a",
        "Artwork Available": bool(track["idx"] % 5 != 0),
        "Artwork File": "",
        "Artwork URL": "",
    }


def _build_imports(
    catalog: dict[str, Any]
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    base = [t for t in catalog["base_tracks"] if t["artist"]][:6]
    imported: list[dict[str, Any]] = []
    for i, track in enumerate(base):
        matched = i % 3 != 1
        isrc = f"QZ{chr(65 + (i * 7) % 26)}DE{2600000 + i * 13:07d}"
        imported.append(
            {
                "Track Identifier": 500100 + i,
                "Track Name": track["title"],
                "Track Artist Name": track["artist"],
                "Album Name": track["album"],
                "Track Duration": str(track["duration"]),
                "ISRC ID": isrc,
                "Match State": "MATCHED_BY_SERVICE" if matched else "NOT_MATCHED",
                "Library State": "ADDED",
                "Matched IDs": [track["catalog_id"]] if matched else [],
            }
        )
    import_playlists = [
        {
            "Container Type": "Import Playlist",
            "Container Identifier": 770101,
            "Title": "Imported Road Mix",
            "Playlist Item Identifiers": [500100, 500102, 500103, 500105],
            "Date Added": "2024-02-14T12:00:00Z",
        },
        {
            "Container Type": "Import Playlist",
            "Container Identifier": 770102,
            "Title": "Old Service Transfer",
            "Playlist Item Identifiers": [500101, 500104, 500100],
            "Date Added": "2023-06-03T12:00:00Z",
        },
    ]
    return imported, import_playlists


def _build_activity(
    catalog: dict[str, Any], playlists: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    transactions: list[dict[str, Any]] = []
    tracks = [t for t in catalog["tracks"] if t["content_type"] == "Song" and t["added"]]
    sorted_tracks = sorted(tracks, key=lambda t: t["added"])
    transaction_id = 910000
    # Historical addItems batches across years.
    for i in range(0, min(len(sorted_tracks), 240), 6):
        batch = sorted_tracks[i : i + 6]
        moment = max(t["added"] for t in batch)
        transactions.append(
            {
                "Transaction Identifier": transaction_id,
                "Transaction Type": "addItems",
                "Transaction Date": _iso(moment),
                "Tracks": [
                    {
                        "Title": t["title"],
                        "Album": t["album"],
                        "Artist": t["artist"],
                        "Track Identifier": t["lib_id"],
                        "Track Duration": t["duration"],
                    }
                    for t in batch
                ],
            }
        )
        transaction_id += 1
    # Deleted tracks from earlier years (not in current library).
    removed = [
        ("Removed from the Shelf", "Deleted Reels", "Former Regulars", 883001, 198000),
        ("Night Bus Sketch", "Deleted Reels", "Former Regulars", 883002, 214000),
        ("Untitled Demo 4", "Deleted Reels", "Former Regulars", 883003, 176000),
        ("Old Apartment Radio", "Deleted Reels", "Former Regulars", 883004, 231000),
        ("Winter Tape Fragment", "Deleted Reels", "Former Regulars", 883005, 205000),
    ]
    for i, (title, album, artist, identifier, duration) in enumerate(removed):
        transactions.append(
            {
                "Transaction Identifier": transaction_id,
                "Transaction Type": "deleteItems",
                "Transaction Date": _iso(datetime(2023, 2, 11, 14, 0, 0) + timedelta(days=i * 73)),
                "Tracks": [
                    {
                        "Title": title,
                        "Album": album,
                        "Artist": artist,
                        "Track Identifier": identifier,
                        "Track Duration": duration,
                    }
                ],
            }
        )
        transaction_id += 1
    # Playlist update transactions.
    for playlist in playlists:
        items = playlist.get("Playlist Item Identifiers")
        if not items:
            continue
        moment = datetime.fromisoformat(playlist["Last Modified"].replace("Z", "+00:00")).replace(tzinfo=None)
        transactions.append(
            {
                "Transaction Identifier": transaction_id,
                "Transaction Type": "updatePlaylist",
                "Transaction Date": _iso(moment),
                "Playlist Item Identifiers Appended": items[:4],
                "Track Identifiers": items[:4],
            }
        )
        transaction_id += 1
    transactions.sort(key=lambda tx: (tx["Transaction Date"], tx["Transaction Identifier"]))
    return transactions


def _build_albums_artists(catalog: dict[str, Any]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    albums: dict[tuple[str, str], dict[str, Any]] = {}
    for track in catalog["tracks"]:
        if track["content_type"] != "Song" or not track["artist"]:
            continue
        key = (track["album"], track["artist"])
        entry = albums.get(key)
        if entry is None:
            entry = {
                "Title": track["album"],
                "Artist": track["artist"],
                "Genre": track["genre"],
                "Track Count": 0,
                "Year": track["year"],
                "Date Added": _iso(min(t["added"] for t in catalog["tracks"] if t["album"] == track["album"] and t["artist"] == track["artist"] and t["added"])),
                "Apple Music Album Identifier": 650000000 + len(albums) * 101,
                "Artwork Available": len(albums) % 6 != 0,
            }
            albums[key] = entry
        entry["Track Count"] += 1
    artists: list[dict[str, Any]] = []
    for artist in catalog["artists"]:
        owned = [t for t in catalog["tracks"] if t["artist"] == artist["name"] and t["content_type"] == "Song"]
        if not owned:
            continue
        artists.append(
            {
                "Name": artist["name"],
                "Genre": artist["genre"],
                "Album Count": len({t["album"] for t in owned}),
                "Track Count": len(owned),
                "Date Added": _iso(min(t["added"] for t in owned)),
                "Apple Music Artist Identifier": 640000000 + artist["index"] * 101,
                "Artwork Available": artist["index"] % 5 != 0,
            }
        )
    return list(albums.values()), artists


# ---------------------------------------------------------------------------
# Generation entry point


def generate_export(
    output_dir: Path,
    *,
    seed: int = DEFAULT_SEED,
    scale: str = "demo",
    clean: bool = False,
) -> dict[str, Any]:
    """Write the full synthetic export under ``output_dir`` and return counts."""
    if scale not in ("demo", "small"):
        raise DemoError("scale must be 'demo' or 'small'")
    output_dir = validate_output_path(output_dir, "output directory")
    if clean and output_dir.exists():
        shutil.rmtree(output_dir)
    if output_dir.exists() and any(output_dir.iterdir()):
        marker = output_dir / MARKER_NAME
        if not marker.is_file() or marker.read_text(encoding="utf-8") != MARKER_TEXT:
            raise DemoError(
                "Refusing to overwrite a non-demo output directory; pass --clean or choose a fresh path"
            )
    _ensure_dir(output_dir)
    activity_dir = _ensure_dir(output_dir / ACTIVITY_DIR_NAME)

    rng = random.Random(seed)
    catalog = _build_library(rng)
    playlists, playlist_tracks = _build_playlists(rng, catalog)

    plays, play_meta = _generate_plays(rng, catalog, playlist_tracks, scale=scale)
    extras = _make_extra_rows(rng, catalog)

    # Update library play counts / last played dates from non-skipped plays.
    latest: dict[int, datetime] = {}
    for play in plays:
        track = play["track"]
        if track.get("lib_id") is None or track in catalog["unusual"]:
            continue
        if play["play_count"]:
            track["play_count"] += 1
        track["last_played"] = play["utc_start"]
        latest[track["idx"]] = max(latest.get(track["idx"], play["local_dt"]), play["local_dt"])
    for track in catalog["tracks"]:
        if track["idx"] in latest:
            track["last_played"] = _utc_text(latest[track["idx"]], _offset_for_day(latest[track["idx"]].date()))

    play_rows, play_counts = _build_play_rows(plays, extras)
    daily_rows, daily_counts = _build_daily_rows(rng, plays, catalog)

    # JSON archives.
    track_rows = [_library_track_row(track) for track in catalog["tracks"]]
    imported_tracks, import_playlists = _build_imports(catalog)
    albums, artists = _build_albums_artists(catalog)
    activity = _build_activity(catalog, playlists)

    favorite_rows = []
    for track in catalog["tracks"]:
        if track["favorite_track"] and track["content_type"] == "Song":
            favorited = max(track["added"], datetime(2022, 1, 1)) + timedelta(
                days=rng.randrange(0, 500), hours=rng.randrange(0, 20)
            )
            favorite_rows.append(
                {
                    "Track Identifier": track["lib_id"],
                    "Title": track["title"],
                    "Artist": track["artist"],
                    "Album": track["album"],
                    "Genre": track["genre"] if track["genre"] is not None else "",
                    "Date Favorited": _iso(favorited),
                }
            )

    _write_csv(activity_dir / PLAY_ACTIVITY_CSV, PLAY_HEADER, play_rows)
    _write_csv(activity_dir / DAILY_CSV, DAILY_HEADER, daily_rows)
    _write_json_zip(activity_dir / TRACKS_ZIP, track_rows)
    _write_json_zip(activity_dir / PLAYLISTS_ZIP, playlists)
    _write_json_zip(activity_dir / IMPORT_TRACKS_ZIP, imported_tracks)
    _write_json_zip(activity_dir / IMPORT_PLAYLISTS_ZIP, import_playlists)
    _write_json_zip(activity_dir / ALBUMS_ZIP, albums)
    _write_json_zip(activity_dir / ARTISTS_ZIP, artists)
    _write_json_zip(activity_dir / ACTIVITY_ZIP, activity)
    _write_csv(activity_dir / FAVORITES_CSV, FAVORITES_HEADER, favorite_rows)
    _write_text(output_dir / MARKER_NAME, MARKER_TEXT)

    song_titles = {t["title"] for t in catalog["tracks"] if t["content_type"] == "Song"}
    genres = {t["genre"] for t in catalog["tracks"] if t.get("genre")} | {"Unknown/blank"}
    # Summary dates come from play activity local dates (radio rows excluded).
    activity_dates = sorted({play["local_date"] for play in plays})
    return {
        "output_dir": str(output_dir),
        "activity_dir": str(activity_dir),
        "scale": scale,
        "seed": seed,
        "library_tracks": len(track_rows),
        "distinct_songs": len(song_titles),
        "artists": len(artists),
        "genres": len(genres),
        "playlists": len(playlists),
        "play_activity_rows": play_counts["rows"],
        "play_activity_play_end": play_counts["play_end"],
        "play_activity_play_start": play_counts["play_start"],
        "play_activity_audio_play_end": play_counts["audio_play_end"],
        "daily_rows": daily_counts["rows"],
        "daily_audio_rows": daily_counts["audio_rows"],
        "normal_plays": len(plays),
        "imports": len(imported_tracks),
        "favorites": len(favorite_rows),
        "activity_transactions": len(activity),
        "first_date": activity_dates[0] if activity_dates else "",
        "last_date": activity_dates[-1] if activity_dates else "",
        "gaps": [f"{a.isoformat()}..{b.isoformat()}" for a, b in (ERA_GAPS if scale == "demo" else [])],
    }


# ---------------------------------------------------------------------------
# Pipeline execution


def _ml_available() -> bool:
    return importlib.util.find_spec("numpy") is not None and importlib.util.find_spec("scipy") is not None


def _run_step(name: str, args: list[str]) -> dict[str, Any]:
    started = time.perf_counter()
    env = os.environ.copy()
    existing_pp = env.get("PYTHONPATH", "")
    env["PYTHONPATH"] = f"{SCRIPT_DIR}{os.pathsep}{existing_pp}" if existing_pp else str(SCRIPT_DIR)
    completed = subprocess.run(
        args,
        cwd=str(REPO_ROOT),
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    elapsed = time.perf_counter() - started
    result = {
        "name": name,
        "seconds": elapsed,
        "returncode": completed.returncode,
        "stdout": completed.stdout,
        "stderr": completed.stderr,
    }
    if completed.returncode != 0:
        tail = "\n".join((completed.stderr or completed.stdout).strip().splitlines()[-8:])
        raise DemoError(f"Pipeline step {name} failed (exit {completed.returncode}):\n{tail}")
    return result


def _eras_command(py: str, export_dir: Path, data_dir: Path) -> list[str]:
    # eras.py validates input-to-output conservation for any export by default.
    # Demo runs the same production entry point without patching validation.
    return [
        py,
        "-m",
        "amstats.reports.eras",
        "--input",
        str(export_dir),
        "--output-prefix",
        str(data_dir / "eras"),
        "--skip-sensitivity",
    ]


def run_pipeline(
    export_dir: Path,
    data_dir: Path,
    *,
    skip_discovery: bool = False,
) -> list[dict[str, Any]]:
    export_dir = validate_output_path(export_dir, "export directory")
    data_dir = validate_output_path(data_dir, "data directory")
    if data_dir.exists() and any(data_dir.iterdir()):
        marker = data_dir / MARKER_NAME
        if not marker.is_file() or marker.read_text(encoding="utf-8") != MARKER_TEXT:
            raise DemoError(
                "Refusing to write pipeline outputs into a non-demo data directory; pass --clean or choose a fresh path"
            )
    _ensure_dir(data_dir)
    _write_text(data_dir / MARKER_NAME, MARKER_TEXT)

    py = sys.executable
    steps: list[list[str]] = [
        [
            py, "-m", "amstats.reports.dashboard",
            "--input", str(export_dir),
            "--output", str(data_dir / "dashboard.json"),
            "--days-output", str(data_dir / "days.json"),
        ],
        [
            py, "-m", "amstats.reports.replay",
            "--input", str(export_dir),
            "--output", str(data_dir / "replay.json"),
        ],
        [
            py, "-m", "amstats.reports.insights",
            "--input", str(data_dir / "replay.json"),
            "--output", str(data_dir / "insights.json"),
        ],
        [
            py, "-m", "amstats.metrics.statistics_export",
            "--input", str(export_dir),
            "--output", str(data_dir / "statistics.json"),
            "--weekdays",
        ],
        [
            py, "-m", "amstats.metrics.song_explorer",
            "--input", str(export_dir),
            "--output", str(data_dir / "songs.json"),
        ],
        [
            py, "-m", "amstats.metrics.song_behavior",
            "--input", str(export_dir),
            "--output", str(data_dir / "song_behavior.json"),
        ],
        _eras_command(py, export_dir, data_dir),
    ]
    has_library_insights = (SCRIPT_DIR / "amstats" / "reports" / "library_insights.py").is_file()
    if has_library_insights:
        steps.append(
            [
                py, "-m", "amstats.reports.library_insights",
                "--input", str(export_dir),
                "--output", str(data_dir / "library_insights.json"),
            ]
        )
    discovery_note = ""
    if skip_discovery:
        discovery_note = "skipped by flag"
    elif not _ml_available():
        discovery_note = "skipped (ml extra unavailable)"
    else:
        steps.append(
            [
                py, "-m", "amstats.discovery.discovery",
                "--input", str(export_dir),
                "--output", str(data_dir / "discovery.json"),
            ]
        )

    results: list[dict[str, Any]] = []
    names = ["dashboard", "replay", "insights", "statistics", "songs", "song_behavior", "eras"]
    if has_library_insights:
        names.append("library_insights")
    if not discovery_note:
        names.append("discovery")
    for name, args in zip(names, steps):
        result = _run_step(name, args)
        results.append(result)

    # Ensure every pipeline output is private-readable only.
    for path in data_dir.iterdir():
        if path.is_file():
            _chmod_private(path, False)
    if discovery_note:
        results.append({"name": "discovery", "skipped": discovery_note, "seconds": 0.0})
    return results


# ---------------------------------------------------------------------------
# Aggregate output summaries


def _safe_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def summarize_outputs(data_dir: Path) -> dict[str, Any]:
    summary: dict[str, Any] = {}
    dashboard = _safe_json(data_dir / "dashboard.json")
    if isinstance(dashboard, dict):
        rows = dashboard.get("rows")
        summary["dashboard_rows"] = len(rows) if isinstance(rows, list) else 0
        summary["dashboard_end_date"] = dashboard.get("endDate")
        summary["dashboard_dates"] = len({r.get("date") for r in rows if isinstance(r, dict)}) if isinstance(rows, list) else 0
    days = _safe_json(data_dir / "days.json")
    if isinstance(days, dict):
        day_map = days.get("days")
        summary["days"] = len(day_map) if isinstance(day_map, (dict, list)) else 0
    replay = _safe_json(data_dir / "replay.json")
    if isinstance(replay, dict):
        periods = replay.get("periods")
        summary["replay_periods"] = len(periods) if isinstance(periods, list) else 0
    insights = _safe_json(data_dir / "insights.json")
    if isinstance(insights, dict):
        insight_list = insights.get("insights")
        summary["insights"] = len(insight_list) if isinstance(insight_list, list) else 0
    statistics = _safe_json(data_dir / "statistics.json")
    if isinstance(statistics, dict):
        periods = statistics.get("periods")
        summary["statistics_periods"] = len(periods) if isinstance(periods, list) else 0
    songs = _safe_json(data_dir / "songs.json")
    if isinstance(songs, dict):
        song_list = songs.get("songs")
        summary["songs"] = len(song_list) if isinstance(song_list, list) else 0
    eras = _safe_json(data_dir / "eras.json")
    if isinstance(eras, dict):
        primary = eras.get("primary")
        summary["eras"] = primary.get("era_count") if isinstance(primary, dict) else None
    discovery = _safe_json(data_dir / "discovery.json")
    if isinstance(discovery, dict):
        tracks = discovery.get("tracks")
        summary["discovery_tracks"] = len(tracks) if isinstance(tracks, list) else None
    return summary


# ---------------------------------------------------------------------------
# CLI


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Generate a deterministic synthetic Apple Music export and run the "
            "offline analysis pipeline into an ignored demo data directory."
        )
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=DEFAULT_OUTPUT_DIR,
        help="Synthetic export root (default: analysis/local/demo/export)",
    )
    parser.add_argument(
        "--data-dir",
        type=Path,
        default=DEFAULT_DATA_DIR,
        help="Pipeline output directory (default: analysis/local/demo/data)",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=DEFAULT_SEED,
        help=f"Deterministic RNG seed (default: {DEFAULT_SEED})",
    )
    parser.add_argument(
        "--scale",
        choices=("demo", "small"),
        default="demo",
        help="demo is the full multi-year dataset; small is a quick test fixture",
    )
    parser.add_argument(
        "--skip-discovery",
        action="store_true",
        help="Skip discovery.py even when numpy/scipy are available",
    )
    parser.add_argument(
        "--no-pipeline",
        action="store_true",
        help="Generate the synthetic export only; do not run pipeline scripts",
    )
    parser.add_argument(
        "--clean",
        action="store_true",
        help="Replace prior synthetic demo directories before generating",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        output_dir = validate_output_path(args.output_dir, "output directory")
        data_dir = validate_output_path(args.data_dir, "data directory")
        if args.clean:
            for path in (output_dir, data_dir):
                if path.exists():
                    shutil.rmtree(path)
        started = time.perf_counter()
        export_summary = generate_export(output_dir, seed=args.seed, scale=args.scale, clean=False)
        generation_seconds = time.perf_counter() - started

        print(f"Synthetic demo export: {export_summary['output_dir']}")
        print(
            "Generated: "
            f"library_tracks={export_summary['library_tracks']} "
            f"distinct_songs={export_summary['distinct_songs']} "
            f"artists={export_summary['artists']} "
            f"genres={export_summary['genres']} "
            f"playlists={export_summary['playlists']} "
            f"play_activity_rows={export_summary['play_activity_rows']} "
            f"daily_rows={export_summary['daily_rows']} "
            f"imports={export_summary['imports']} "
            f"favorites={export_summary['favorites']} "
            f"activity_transactions={export_summary['activity_transactions']}"
        )
        print(
            f"Date coverage: {export_summary['first_date']} .. {export_summary['last_date']} "
            f"(gaps={', '.join(export_summary['gaps']) or 'none'}) "
            f"in {generation_seconds:.2f}s"
        )
        if args.no_pipeline:
            print("Pipeline skipped (--no-pipeline).")
            return 0

        results = run_pipeline(output_dir, data_dir, skip_discovery=args.skip_discovery)
        total_pipeline = sum(r.get("seconds", 0.0) for r in results)
        for result in results:
            if "skipped" in result:
                print(f"pipeline {result['name']}: {result['skipped']}")
            else:
                print(f"pipeline {result['name']}: ok {result['seconds']:.2f}s")
        summary = summarize_outputs(data_dir)
        summary_bits = " ".join(f"{key}={value}" for key, value in summary.items())
        print(f"Pipeline total: {total_pipeline:.2f}s | outputs: {data_dir}")
        print(f"Output summary: {summary_bits}")
        snapshot = (data_dir / "dashboard.json").resolve()
        print("")
        print("Launch the macOS app with this synthetic demo snapshot:")
        print(f"  macos/run.command {snapshot}")
        print("Headless verification (aggregate output only):")
        print(f"  macos/run.command --verify {snapshot}")
        print("Days detail and sibling analysis files (discovery/eras/insights/songs/statistics) load from the same directory.")
        print("Everything here is synthetic and lives under git-ignored analysis/local/demo/.")
        return 0
    except DemoError as exc:
        print(f"demo error: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("demo interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
