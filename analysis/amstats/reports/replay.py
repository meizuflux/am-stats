#!/usr/bin/env python3
"""Build the private historical Replay archive from an Apple Music export.

The export is read locally and read-only. Daily AUDIO rows from
``Apple Music - Play History Daily Tracks.csv`` (excluding explicitly named
Apple radio stations) drive durations, reported plays/skips, artist credits,
song labels, observed streaks/gaps, and exact catalog genre coverage. Album
rankings are kept independent and use positive-duration catalog AUDIO
PLAY_END segments from ``Apple Music Play Activity.csv`` by local date.

Only aggregate, non-personal counts are printed to stdout. The full private
archive is written atomically to an ignored path (analysis/local/replay.json
by default). No network access is used.
"""

from __future__ import annotations

import argparse
import calendar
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
import tempfile
import unicodedata
import zipfile
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any

SCHEMA_VERSION = 1
DAILY_TRACKS_CSV = "Apple Music - Play History Daily Tracks.csv"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"
TRACKS_ZIP = "Apple Music Library Tracks.json.zip"

LIBRARY_ID_FIELDS = (
    "Apple Music Track Identifier",
    "Tag Matched Track Identifier",
    "Purchased Track Identifier",
    "Track Identifier",
)

MAX_ABS_OFFSET_SECONDS = 14 * 3600
TOP_N = 50

REPO_ROOT = Path(__file__).resolve().parents[3]
DEFAULT_INPUT = REPO_ROOT / "temp"
DEFAULT_OUTPUT = REPO_ROOT / "analysis" / "local" / "replay.json"

DAILY_REQUIRED_COLUMNS = (
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
)

PLAY_ACTIVITY_REQUIRED_COLUMNS = (
    "Event Type",
    "Media Type",
    "Item Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Album Name",
)


class ReplayError(Exception):
    """Expected, user-facing Replay error without raw personal values."""


_WHITESPACE_RE = re.compile(r"\s+")


def clean_display(value: Any) -> str:
    """Collapse whitespace and trim without changing wording."""
    if value is None:
        return ""
    text = str(value)
    if not text:
        return ""
    if _WHITESPACE_RE.search(text):
        return _WHITESPACE_RE.sub(" ", text).strip()
    return text


def normalize_key(value: Any) -> str:
    """NFC + casefold normalized metadata key for exact comparisons."""
    return unicodedata.normalize("NFC", clean_display(value)).casefold()


def fold_sort(name: str) -> str:
    return unicodedata.normalize("NFC", name).casefold()


def clean_identifier(value: Any) -> str:
    if value is None or isinstance(value, bool):
        return ""
    text = str(value).strip()
    if not text or text.casefold() == "n/a":
        return ""
    return text


def parse_daily_date(raw: Any) -> str | None:
    """Parse Daily Tracks Date Played (YYYYMMDD or ISO) to ISO date."""
    text = clean_display(raw)
    if not text:
        return None
    try:
        if len(text) == 8 and text.isdigit():
            parsed = dt.date(int(text[:4]), int(text[4:6]), int(text[6:8]))
        elif (
            len(text) == 10
            and text[4] == "-"
            and text[7] == "-"
            and text[:4].isdigit()
            and text[5:7].isdigit()
            and text[8:].isdigit()
        ):
            parsed = dt.date(int(text[:4]), int(text[5:7]), int(text[8:]))
        else:
            return None
    except ValueError:
        return None
    return parsed.isoformat()


def parse_nonnegative_int(raw: Any) -> int | None:
    """Return an integer >= 0, rejecting blanks, fractions, and non-finite text."""
    if raw is None:
        return None
    text = str(raw).strip()
    if not text:
        return None
    if text.isascii():
        if text.isdigit():
            return int(text)
        if len(text) > 1 and text[0] == "+" and text[1:].isdigit():
            return int(text)
        if len(text) > 1 and text[0] == "-" and text[1:].isdigit():
            return None
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite() or number != number.to_integral_value():
        return None
    if number < 0:
        return None
    # Decimal outside integer conversion limits is not a usable duration.
    try:
        return int(number)
    except (OverflowError, ValueError):
        return None


def parse_positive_int(raw: Any) -> int | None:
    value = parse_nonnegative_int(raw)
    if value is None or value <= 0:
        return None
    return value


def parse_offset_seconds(raw: Any) -> int | None:
    if raw is None:
        return None
    text = str(raw).strip()
    if not text:
        return None
    if text.isascii():
        digits = text[1:] if text[0] in "+-" else text
        if digits.isdigit():
            value = int(text)
            return value if abs(value) <= MAX_ABS_OFFSET_SECONDS else None
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite() or number != number.to_integral_value():
        return None
    value = int(number)
    if abs(value) > MAX_ABS_OFFSET_SECONDS:
        return None
    return value


def local_date_from_event(timestamp_raw: Any, offset_raw: Any) -> str | None:
    """Convert Event Start Timestamp (UTC/offset) plus offset to local ISO date."""
    timestamp_text = "" if timestamp_raw is None else str(timestamp_raw).strip()
    if not timestamp_text:
        return None
    offset = parse_offset_seconds(offset_raw)
    if offset is None:
        return None
    normalized = (
        timestamp_text[:-1] + "+00:00"
        if timestamp_text.endswith(("Z", "z"))
        else timestamp_text
    )
    try:
        parsed = dt.datetime.fromisoformat(normalized)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    local = parsed.astimezone(dt.timezone.utc).replace(tzinfo=None) + dt.timedelta(
        seconds=offset
    )
    return local.date().isoformat()


def is_explicit_radio_station(description: Any) -> bool:
    """Explicitly named Apple radio station labels, never normal track rows."""
    text = clean_display(description)
    folded = text.casefold()
    if not folded:
        return False
    if " - " in text:
        return False
    return (
        folded == "beats 1"
        or folded == "apple music"
        or folded.startswith("apple music ")
    )


def locate_activity_dir(input_path: str | os.PathLike[str]) -> Path:
    """Locate the extracted Apple Music Activity folder recursively."""
    return common.locate_activity_dir(
        input_path,
        (DAILY_TRACKS_CSV, PLAY_ACTIVITY_CSV, TRACKS_ZIP),
        error_cls=ReplayError,
        missing_message=(
            "Could not locate an Apple Music Activity folder containing the "
            "library tracks zip, daily tracks CSV, and play activity CSV"
        ),
    )


def load_json_zip(path: Path) -> list[dict[str, Any]]:
    try:
        with zipfile.ZipFile(path) as archive:
            members = [
                item
                for item in archive.infolist()
                if not item.is_dir() and item.filename.lower().endswith(".json")
            ]
            if not members:
                raise ReplayError("Library tracks zip contains no JSON member")
            members.sort(key=lambda item: (item.filename.startswith("__MACOSX"), -item.file_size))
            with archive.open(members[0]) as handle:
                data = json.load(handle)
    except (zipfile.BadZipFile, OSError, json.JSONDecodeError, UnicodeError, RecursionError, TypeError, ValueError) as exc:
        raise ReplayError("Could not read Library Tracks JSON archive") from exc
    if not isinstance(data, list):
        raise ReplayError("Library Tracks JSON must be an array")
    rows: list[dict[str, Any]] = []
    for item in data:
        if isinstance(item, dict):
            rows.append(item)
    return rows


def build_library_index(
    tracks: list[dict[str, Any]],
) -> tuple[dict[str, str], dict[str, str]]:
    """Return unambiguous catalog-ID artist and genre display maps.

    Catalog IDs include Apple Music, tag-matched, purchased, and library
    identifiers. Multiple candidates resolve only when all non-empty
    normalized values agree; conflicting or missing metadata stays unresolved.
    """
    by_id: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for track in tracks:
        ids: set[str] = set()
        for field in LIBRARY_ID_FIELDS:
            identifier = clean_identifier(track.get(field))
            if identifier:
                ids.add(identifier)
        for identifier in ids:
            by_id[identifier].append(track)

    artist_map: dict[str, str] = {}
    genre_map: dict[str, str] = {}
    for identifier, candidates in by_id.items():
        artist_keys = {
            normalize_key(candidate.get("Artist"))
            for candidate in candidates
            if normalize_key(candidate.get("Artist"))
        }
        if len(artist_keys) == 1:
            displays = Counter(
                clean_display(candidate.get("Artist"))
                for candidate in candidates
                if clean_display(candidate.get("Artist"))
            )
            artist_map[identifier] = sorted(
                displays.items(), key=lambda item: (-item[1], fold_sort(item[0]), item[0])
            )[0][0]

        genre_keys = {
            normalize_key(candidate.get("Genre"))
            for candidate in candidates
            if normalize_key(candidate.get("Genre"))
        }
        if len(genre_keys) == 1:
            displays = Counter(
                clean_display(candidate.get("Genre"))
                for candidate in candidates
                if clean_display(candidate.get("Genre"))
            )
            genre_map[identifier] = sorted(
                displays.items(), key=lambda item: (-item[1], fold_sort(item[0]), item[0])
            )[0][0]

    return artist_map, genre_map


def new_period_bucket() -> dict[str, Any]:
    return {
        "milliseconds": 0,
        "plays": 0,
        "skips": 0,
        "days": {},
        "artist_ms": Counter(),
        "artist_plays": Counter(),
        "song_ms": Counter(),
        "song_plays": Counter(),
        "genre_ms": Counter(),
        "genre_plays": Counter(),
        "genre_milliseconds": 0,
    }


def add_daily_row(
    bucket: dict[str, Any],
    date_iso: str,
    milliseconds: int,
    plays: int,
    skips: int,
    artist: str | None,
    song_label: str,
    genre: str | None,
) -> None:
    bucket["milliseconds"] += milliseconds
    bucket["plays"] += plays
    bucket["skips"] += skips
    day = bucket["days"].get(date_iso)
    if day is None:
        day = [0, 0]
        bucket["days"][date_iso] = day
    day[0] += milliseconds
    day[1] += plays

    if artist:
        bucket["artist_ms"][artist] += milliseconds
        bucket["artist_plays"][artist] += plays
    bucket["song_ms"][song_label] += milliseconds
    bucket["song_plays"][song_label] += plays
    if genre:
        bucket["genre_ms"][genre] += milliseconds
        bucket["genre_plays"][genre] += plays
        bucket["genre_milliseconds"] += milliseconds


def load_daily_period_buckets(
    csv_path: Path, artist_map: dict[str, str], genre_map: dict[str, str]
) -> dict[str, dict[str, Any]]:
    buckets: dict[str, dict[str, Any]] = {}
    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        fields = set(reader.fieldnames or [])
        missing = [name for name in DAILY_REQUIRED_COLUMNS if name not in fields]
        if missing:
            raise ReplayError("Daily Tracks CSV is missing required columns")
        for row in reader:
            media_type = clean_display(row.get("Media type")).upper()
            if media_type != "AUDIO":
                continue
            description_raw = row.get("Track Description")
            description = "" if description_raw is None else str(description_raw)
            if is_explicit_radio_station(description):
                continue
            date_iso = parse_daily_date(row.get("Date Played"))
            if date_iso is None:
                continue
            milliseconds = parse_nonnegative_int(row.get("Play Duration Milliseconds"))
            if milliseconds is None:
                continue
            plays = parse_nonnegative_int(row.get("Play Count"))
            skips = parse_nonnegative_int(row.get("Skip Count"))
            if plays is None:
                plays = 0
            if skips is None:
                skips = 0

            identifier = clean_identifier(row.get("Track Identifier"))
            artist: str | None = None
            if " - " in description:
                candidate = clean_display(description.split(" - ", 1)[0])
                if candidate:
                    artist = candidate
            if artist is None and identifier:
                artist = artist_map.get(identifier)
            genre = genre_map.get(identifier) if identifier else None
            song_label = description

            year_key = date_iso[:4]
            month_key = date_iso[:7]
            for key in (year_key, month_key):
                bucket = buckets.get(key)
                if bucket is None:
                    bucket = new_period_bucket()
                    buckets[key] = bucket
                add_daily_row(
                    bucket,
                    date_iso,
                    milliseconds,
                    plays,
                    skips,
                    artist,
                    song_label,
                    genre,
                )
    return buckets


def _classify_album_context(raw: Any) -> str:
    """Classify Play Activity Container Type for album-context breakdown.

    Only exact ALBUM labels count as album context; blank and UNKNOWN labels
    are unknown. Other known contexts (for example playlist) remain part of
    the all-context total only.
    """
    label = clean_display(raw).casefold()
    if label == "album":
        return "album"
    if not label or label == "unknown":
        return "unknown"
    return "other"


def _load_album_totals(
    play_activity_path: Path,
) -> tuple[
    dict[str, Counter[str]],
    dict[str, Counter[str]],
    dict[str, Counter[str]],
    bool,
]:
    """Aggregate catalog AUDIO PLAY_END durations by local year/month.

    Returns all-context, ALBUM-context, and unknown-context counters per
    period, plus whether the optional Container Type column was present.
    """
    albums_by_period: dict[str, Counter[str]] = defaultdict(Counter)
    album_context_by_period: dict[str, Counter[str]] = defaultdict(Counter)
    unknown_context_by_period: dict[str, Counter[str]] = defaultdict(Counter)
    with open(play_activity_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration:
            return (
                albums_by_period,
                album_context_by_period,
                unknown_context_by_period,
                False,
            )
        column_index = {name: index for index, name in enumerate(header)}
        if any(name not in column_index for name in PLAY_ACTIVITY_REQUIRED_COLUMNS):
            raise ReplayError("Play Activity CSV is missing required columns")
        context_available = "Container Type" in column_index

        i_event = column_index["Event Type"]
        i_media = column_index["Media Type"]
        i_item = column_index["Item Type"]
        i_duration = column_index["Play Duration Milliseconds"]
        i_album = column_index["Album Name"]
        i_start = column_index["Event Start Timestamp"]
        i_offset = column_index["UTC Offset In Seconds"]
        i_context = column_index.get("Container Type")
        get_album = albums_by_period.__getitem__
        get_album_context = album_context_by_period.__getitem__
        get_unknown_context = unknown_context_by_period.__getitem__

        for row in reader:
            nrow = len(row)
            if clean_display(row[i_event] if i_event < nrow else "").upper() != "PLAY_END":
                continue
            if clean_display(row[i_media] if i_media < nrow else "").upper() != "AUDIO":
                continue
            if clean_display(row[i_item] if i_item < nrow else "").upper() != "ITUNES_STORE_CONTENT":
                continue
            milliseconds = parse_positive_int(
                row[i_duration] if i_duration < nrow else ""
            )
            if milliseconds is None:
                continue
            album = clean_display(row[i_album] if i_album < nrow else "")
            if not album:
                continue
            local_date = local_date_from_event(
                row[i_start] if i_start < nrow else "",
                row[i_offset] if i_offset < nrow else "",
            )
            if local_date is None:
                continue
            context = "other"
            if context_available and i_context is not None:
                context = _classify_album_context(
                    row[i_context] if i_context < nrow else ""
                )
            for key in (local_date[:4], local_date[:7]):
                get_album(key)[album] += milliseconds
                if context == "album":
                    get_album_context(key)[album] += milliseconds
                elif context == "unknown":
                    get_unknown_context(key)[album] += milliseconds
    return (
        albums_by_period,
        album_context_by_period,
        unknown_context_by_period,
        context_available,
    )


def load_album_totals(play_activity_path: Path) -> dict[str, Counter[str]]:
    """Aggregate catalog AUDIO PLAY_END positive durations by local year/month."""
    albums_by_period, _album_context, _unknown_context, _available = _load_album_totals(
        play_activity_path
    )
    return albums_by_period


def annotate_album_context(
    albums: list[dict[str, Any]],
    album_context: Counter[str],
    unknown_context: Counter[str],
    *,
    available: bool,
) -> list[dict[str, Any]]:
    """Attach optional per-album context milliseconds to ranked albums."""
    for item in albums:
        name = item["name"]
        if available:
            item["albumContextMilliseconds"] = int(album_context[name])
            item["unknownContextMilliseconds"] = int(unknown_context[name])
        else:
            item["albumContextMilliseconds"] = None
            item["unknownContextMilliseconds"] = None
    return albums


def longest_active_streak(days: dict[str, list[int]]) -> tuple[int, str | None, str | None]:
    """Longest consecutive run of positive-playback observed days."""
    active_dates = sorted(date for date, values in days.items() if values[0] > 0)
    if not active_dates:
        return 0, None, None
    best_days = 0
    best_start: str | None = None
    best_end: str | None = None
    current_days = 0
    current_start: str | None = None
    previous: dt.date | None = None
    for date_iso in active_dates:
        current = dt.date.fromisoformat(date_iso)
        if previous is not None and current == previous + dt.timedelta(days=1):
            current_days += 1
        else:
            current_days = 1
            current_start = date_iso
        if current_days > best_days:
            best_days = current_days
            best_start = current_start
            best_end = date_iso
        previous = current
    return best_days, best_start, best_end


def rank_records(
    milliseconds_map: Counter[str], plays_map: Counter[str], *, include_plays: bool
) -> list[dict[str, Any]]:
    """Union top 50 by milliseconds and by reported plays, sorted by time."""
    if include_plays:
        by_ms = sorted(
            milliseconds_map,
            key=lambda name: (-milliseconds_map[name], fold_sort(name), name),
        )[:TOP_N]
        by_plays = sorted(
            plays_map,
            key=lambda name: (-plays_map[name], fold_sort(name), name),
        )[:TOP_N]
        selected = set(by_ms) | set(by_plays)
        ordered = sorted(
            selected,
            key=lambda name: (-milliseconds_map[name], fold_sort(name), name),
        )
        records = []
        for name in ordered:
            records.append(
                {
                    "name": name,
                    "milliseconds": int(milliseconds_map[name]),
                    "plays": int(plays_map[name]),
                }
            )
        return records
    ordered = sorted(
        milliseconds_map,
        key=lambda name: (-milliseconds_map[name], fold_sort(name), name),
    )[:TOP_N]
    return [
        {
            "name": name,
            "milliseconds": int(milliseconds_map[name]),
            "plays": None,
        }
        for name in ordered
    ]


def period_bounds(key: str) -> tuple[dt.date, dt.date]:
    if len(key) == 4:
        year = int(key)
        return dt.date(year, 1, 1), dt.date(year, 12, 31)
    year = int(key[:4])
    month = int(key[5:7])
    last_day = calendar.monthrange(year, month)[1]
    return dt.date(year, month, 1), dt.date(year, month, last_day)


def build_archive(input_path: str | os.PathLike[str]) -> dict[str, Any]:
    activity_dir = locate_activity_dir(input_path)
    tracks = load_json_zip(activity_dir / TRACKS_ZIP)
    artist_map, genre_map = build_library_index(tracks)
    buckets = load_daily_period_buckets(
        activity_dir / DAILY_TRACKS_CSV, artist_map, genre_map
    )
    if not buckets:
        raise ReplayError("No retained daily AUDIO rows were found")
    (
        albums_by_period,
        album_context_by_period,
        unknown_context_by_period,
        context_available,
    ) = _load_album_totals(activity_dir / PLAY_ACTIVITY_CSV)

    all_dates = [
        date for bucket in buckets.values() for date in bucket["days"].keys()
    ]
    earliest_date = min(all_dates)
    latest_date = max(all_dates)
    first_year_key = earliest_date[:4]
    first_month_key = earliest_date[:7]
    last_year_key = latest_date[:4]
    last_month_key = latest_date[:7]

    periods: list[dict[str, Any]] = []
    for key in sorted(buckets):
        bucket = buckets[key]
        days: dict[str, list[int]] = bucket["days"]
        first_day = min(days)
        last_day = max(days)
        calendar_start, calendar_end = period_bounds(key)
        partial = False
        if key in (first_year_key, first_month_key):
            if dt.date.fromisoformat(first_day) > calendar_start:
                partial = True
        if key in (last_year_key, last_month_key):
            if dt.date.fromisoformat(last_day) < calendar_end:
                partial = True

        active_days = sum(1 for values in days.values() if values[0] > 0)
        streak_days, streak_start, streak_end = longest_active_streak(days)
        daily = [
            {
                "date": date_iso,
                "milliseconds": int(days[date_iso][0]),
                "plays": int(days[date_iso][1]),
            }
            for date_iso in sorted(days)
        ]
        albums = annotate_album_context(
            rank_records(
                albums_by_period.get(key, Counter()), Counter(), include_plays=False
            ),
            album_context_by_period.get(key, Counter()),
            unknown_context_by_period.get(key, Counter()),
            available=context_available,
        )
        periods.append(
            {
                "key": key,
                "firstDay": first_day,
                "lastDay": last_day,
                "partial": partial,
                "milliseconds": int(bucket["milliseconds"]),
                "plays": int(bucket["plays"]),
                "skips": int(bucket["skips"]),
                "activeDays": int(active_days),
                "artistCount": len(bucket["artist_ms"]),
                "songCount": len(bucket["song_ms"]),
                "streakDays": int(streak_days),
                "streakStart": streak_start,
                "streakEnd": streak_end,
                "artists": rank_records(
                    bucket["artist_ms"], bucket["artist_plays"], include_plays=True
                ),
                "songs": rank_records(
                    bucket["song_ms"], bucket["song_plays"], include_plays=True
                ),
                "albums": albums,
                "genres": rank_records(
                    bucket["genre_ms"], bucket["genre_plays"], include_plays=True
                ),
                "daily": daily,
                "genreMilliseconds": int(bucket["genre_milliseconds"]),
            }
        )

    return {
        "schemaVersion": SCHEMA_VERSION,
        "through": latest_date,
        "periods": periods,
    }


write_json_atomic = private_io.write_json_atomic


def format_summary(
    archive: dict[str, Any], output_path: str | os.PathLike[str] | None = None
) -> str:
    periods = archive["periods"]
    years = [period for period in periods if len(period["key"]) == 4]
    months = [period for period in periods if len(period["key"]) == 7]
    total_ms = sum(period["milliseconds"] for period in years)
    total_plays = sum(period["plays"] for period in years)
    total_skips = sum(period["skips"] for period in years)
    lines = [
        "Replay archive summary (aggregate only)",
        f"schemaVersion: {archive['schemaVersion']}",
        f"through: {archive['through']}",
        f"periods: {len(periods)} ({len(years)} years, {len(months)} months)",
        f"milliseconds: {total_ms}",
        f"plays: {total_plays}",
        f"skips: {total_skips}",
    ]
    if output_path is not None:
        lines.append(f"output: {output_path}")
    return "\n".join(lines)


def _stdout_with_current_output(text: str, output_path: Path) -> str:
    lines = text.splitlines(keepends=True)
    for index in range(len(lines) - 1, -1, -1):
        line = lines[index]
        if line.startswith("output: "):
            ending = line[len(line.rstrip("\r\n")) :]
            lines[index] = f"output: {output_path}{ending}"
            break
    return "".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Build the private historical Replay archive from an Apple Music export."
    )
    parser.add_argument("--input", default=str(DEFAULT_INPUT), help="Export root or activity folder")
    parser.add_argument("--output", default=str(DEFAULT_OUTPUT), help="Output replay.json path")
    parser.add_argument("--staged-database", type=Path, help="Unpublished listening.duckdb to enrich")
    return parser


def _stage_replay(database: Path | None, archive: dict[str, Any]) -> None:
    if database is None:
        return
    from amstats.storage.duckdb_replay import write_replay
    from amstats.storage.staged_reports import insert_report

    try:
        if archive.get("schemaVersion") != SCHEMA_VERSION:
            raise ValueError("Unsupported Replay schema")
        insert_report(database, archive, write_replay)
    except Exception:
        raise ReplayError("Could not store Replay in the staged snapshot") from None


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        from amstats.storage import export_cache

        destination = Path(args.output)
        key = None
        try:
            activity_dir = locate_activity_dir(args.input)
            key = export_cache.compute_key(
                "replay",
                1,
                inputs=[
                    ("tracks", activity_dir / TRACKS_ZIP),
                    ("daily_tracks", activity_dir / DAILY_TRACKS_CSV),
                    ("play_activity", activity_dir / PLAY_ACTIVITY_CSV),
                ],
                options={"input": str(args.input)},
                modules=[sys.modules[__name__]],
            )
            cached = export_cache.load_cached(
                "replay", 1, key, ["json", "stdout"]
            )
            if cached is not None:
                if args.staged_database is not None:
                    _stage_replay(args.staged_database, json.loads(cached["json"]))
                export_cache.write_atomic_bytes(destination, cached["json"])
                sys.stdout.write(
                    _stdout_with_current_output(
                        cached["stdout"].decode("utf-8"), destination
                    )
                )
                return 0
        except export_cache.CacheError:
            key = None
        archive = build_archive(args.input)
        _stage_replay(args.staged_database, archive)
        destination = write_json_atomic(args.output, archive)
        stdout_text = format_summary(archive, destination) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "replay",
                1,
                key,
                {
                    "json": Path(destination).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except (ReplayError, OSError, UnicodeError, RecursionError, TypeError, ValueError, csv.Error, zipfile.BadZipFile) as exc:
        if isinstance(exc, ReplayError):
            print(f"replay.py: error: {exc}", file=sys.stderr)
        elif isinstance(exc, (OSError,)):
            print(f"replay.py: error: I/O error ({exc.strerror or 'I/O error'})", file=sys.stderr)
        else:
            print("replay.py: error: Could not parse export input", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
