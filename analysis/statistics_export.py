#!/usr/bin/env python3
"""Export private Daily Tracks statistics for the Replay archive contract.

Reads ``Apple Music - Play History Daily Tracks.csv`` (an explicit CSV file or
recursively under ``--input``, default ``temp``) and atomically writes a
private ``statistics.json`` (default ``analysis/local/statistics.json``).

Only AUDIO rows are included. Explicit Apple radio-station rows (for example
``Apple Music 1``) are excluded by exact station display name. The Apple
``Play Count``, ``Skip Count`` and ``Play Duration Milliseconds`` columns are
summed independently of Play Activity ``PLAY_END`` segments.

Units:
- ``milliseconds``: milliseconds summed from ``Play Duration Milliseconds``.
- ``plays`` / ``skips``: summed ``Play Count`` / ``Skip Count`` counters.
- ``activeDays``: distinct ``Date Played`` dates with an included row having
  a positive play count, skip count, or duration.
- ``firstDay`` / ``lastDay``: observed minimum/maximum ISO dates in the period.
- ``weekdays`` (optional; present only with ``include_weekdays=True`` /
  ``--weekdays``): a per-period list of exactly seven zero-filled entries in
  explicit Monday-to-Sunday order, each shaped as
  ``{"weekday": "Monday", "plays": int, "skips": int,
  "milliseconds": int, "activeDays": int}``. Each included row contributes to
  the weekday of its ``Date Played``; ``activeDays`` counts distinct active
  dates per weekday. Weekday plays, skips and milliseconds sum to the period
  totals, weekday ``activeDays`` sum to ``activeDays``, and every period
  breakdown reconciles with the ``all`` period. Omitting the option keeps the
  default archive unchanged.

Attribution:
- ``Track Description`` is split only when it contains exactly one ``' - '``
  separator and both resulting sides are non-empty after trimming/collapsing
  whitespace. The left side is the artist and the right side is the song.
- Rows whose description cannot be split unambiguously, and rows whose Track
  Identifier maps to conflicting descriptions, remain in period totals but are
  excluded from artist/song ranks rather than guessed or assigned invented
  labels. Unattributed time is therefore preserved in totals.
- Each included row is counted once in totals; ``Play Count`` and ``Skip
  Count`` are counter values, not synthetic per-row play events. Ranks are top
  100 by plays descending, then milliseconds descending, then name ascending.

Only aggregate totals and coverage are printed by the CLI; personal names and
rows are never logged. Standard library only, offline, read-only input.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import sys
import tempfile
from collections import defaultdict
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import private_io  # noqa: E402
import library  # noqa: E402

CSV_NAME = library.DAILY_TRACKS_CSV
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/statistics.json"
TOP_LIMIT = 100

# Exact station display names, never substring guesses (which would drop songs
# or artists containing words such as "radio" or "station").
EXPLICIT_APPLE_RADIO_STATIONS = frozenset(
    {
        "Apple Music 1",
        "Apple Music Hits",
        "Apple Music Country",
        "Apple Music Club",
        "Apple Music Chill",
        "Apple Music Classical",
        "Apple Music Radio",
        "Apple Music TV",
        "Beats 1",
    }
)

REQUIRED_COLUMNS = (
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
)

DATE_RE = re.compile(r"^\d{8}$")
NONNEG_INT_RE = re.compile(r"^\d+$")
WEEKDAY_NAMES = (
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday",
)


class StatisticsExportError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


@dataclass(frozen=True)
class IncludedRow:
    day: date
    day_iso: str
    track_id: str
    description: str
    plays: int
    skips: int
    milliseconds: int


def parse_nonnegative_int(raw: Any) -> int | None:
    text = "" if raw is None else str(raw).strip()
    if text.isascii() and text.isdigit():
        return int(text)
    if not NONNEG_INT_RE.match(text):
        return None
    try:
        return int(text)
    except (OverflowError, ValueError):
        return None


def parse_day(raw: Any) -> date | None:
    text = "" if raw is None else str(raw).strip()
    if len(text) != 8 or not (text.isascii() and text.isdigit()):
        if not DATE_RE.match(text):
            return None
    try:
        return date(int(text[:4]), int(text[4:6]), int(text[6:8]))
    except ValueError:
        return None


def split_description(raw: Any) -> tuple[str, str] | None:
    """Return (artist, song) only for one unambiguous ' - ' separator."""
    text = library.clean_display(raw)
    if text.count(" - ") != 1:
        return None
    artist, song = (part.strip() for part in text.split(" - ", 1))
    if not artist or not song:
        return None
    return artist, song


def find_daily_tracks_csv(input_path: str | os.PathLike[str]) -> Path:
    path = Path(input_path)
    if not path.exists():
        raise StatisticsExportError("Input path does not exist")
    if path.is_file():
        return path
    if not path.is_dir():
        raise StatisticsExportError("Input path is neither a file nor a directory")
    matches: list[Path] = []
    for root, dirs, files in os.walk(path):
        dirs.sort()
        for name in sorted(files):
            if name.casefold() == CSV_NAME.casefold():
                matches.append(Path(root) / name)
    if not matches:
        raise StatisticsExportError(f"Could not locate '{CSV_NAME}' under the input path")
    if len(matches) > 1:
        raise StatisticsExportError(
            f"Found {len(matches)} copies of '{CSV_NAME}'; pass a single file or narrower directory"
        )
    return matches[0]


def write_json_atomic(path: str | os.PathLike[str], payload: Any) -> Path:
    return private_io.write_json_atomic(path, payload)


def _empty_period(key: str) -> dict[str, Any]:
    return {
        "key": key,
        "firstDay": None,
        "lastDay": None,
        "plays": 0,
        "skips": 0,
        "milliseconds": 0,
        "activeDays": 0,
        "artists": [],
        "songs": [],
    }


def _top_ranks(store: dict[str, dict[str, int]]) -> list[dict[str, Any]]:
    ordered = sorted(store.items(), key=lambda item: (-item[1]["plays"], -item[1]["milliseconds"], item[0]))
    return [
        {
            "name": name,
            "plays": values["plays"],
            "skips": values["skips"],
            "milliseconds": values["milliseconds"],
        }
        for name, values in ordered[:TOP_LIMIT]
    ]


def _add_counter(store: dict[str, dict[str, int]], name: str, row: IncludedRow) -> None:
    entry = store.get(name)
    if entry is None:
        entry = {"plays": 0, "skips": 0, "milliseconds": 0}
        store[name] = entry
    entry["plays"] += row.plays
    entry["skips"] += row.skips
    entry["milliseconds"] += row.milliseconds


def build_statistics(
    input_path: str | os.PathLike[str], *, include_weekdays: bool = False
) -> tuple[dict[str, Any], dict[str, int]]:
    """Build the v1 statistics archive and an aggregate-only coverage report.

    When ``include_weekdays`` is true, each period gains the optional
    zero-filled Monday-to-Sunday ``weekdays`` breakdown documented above.
    """
    csv_path = find_daily_tracks_csv(input_path)
    stats: dict[str, int] = defaultdict(
        int,
        {
            key: 0
            for key in (
                "rowsScanned",
                "audioRows",
                "nonAudioRowsExcluded",
                "radioRowsExcluded",
                "invalidDateRowsExcluded",
                "invalidCounterRowsExcluded",
                "includedRows",
                "attributedRows",
                "attributedPlays",
                "attributedSkips",
                "attributedMilliseconds",
                "unattributedRows",
                "unattributedPlays",
                "unattributedSkips",
                "unattributedMilliseconds",
                "collidingTrackIds",
            )
        },
    )
    rows: list[IncludedRow] = []

    try:
        handle = csv_path.open("r", encoding="utf-8-sig", newline="")
    except OSError as exc:
        raise StatisticsExportError("Could not read Daily Tracks CSV") from exc

    try:
        with handle:
            reader = csv.DictReader(handle)
            fieldnames = reader.fieldnames or []
            missing = [name for name in REQUIRED_COLUMNS if name not in fieldnames]
            if missing:
                raise StatisticsExportError(
                    "Daily Tracks CSV is missing required column(s): " + ", ".join(missing)
                )
            for raw in reader:
                stats["rowsScanned"] += 1
                media_type = library.clean_display(raw.get("Media type")).upper()
                if media_type != "AUDIO":
                    stats["nonAudioRowsExcluded"] += 1
                    continue
                stats["audioRows"] += 1
                description = library.clean_display(raw.get("Track Description"))
                if description in EXPLICIT_APPLE_RADIO_STATIONS:
                    stats["radioRowsExcluded"] += 1
                    continue
                day = parse_day(raw.get("Date Played"))
                plays = parse_nonnegative_int(raw.get("Play Count"))
                skips = parse_nonnegative_int(raw.get("Skip Count"))
                milliseconds = parse_nonnegative_int(raw.get("Play Duration Milliseconds"))
                if day is None:
                    stats["invalidDateRowsExcluded"] += 1
                    continue
                if plays is None or skips is None or milliseconds is None:
                    stats["invalidCounterRowsExcluded"] += 1
                    continue
                track_id = library.clean_display(raw.get("Track Identifier"))
                rows.append(
                    IncludedRow(
                        day=day,
                        day_iso=day.isoformat(),
                        track_id=track_id,
                        description=description,
                        plays=plays,
                        skips=skips,
                        milliseconds=milliseconds,
                    )
                )
    except StatisticsExportError:
        raise
    except UnicodeError as exc:
        raise StatisticsExportError("Daily Tracks CSV is not valid UTF-8") from exc
    except csv.Error as exc:
        raise StatisticsExportError("Daily Tracks CSV could not be parsed") from exc
    except OSError as exc:
        raise StatisticsExportError("Could not read Daily Tracks CSV") from exc
    except (OverflowError, ValueError, TypeError, KeyError) as exc:
        raise StatisticsExportError("Daily Tracks CSV contains a malformed value") from exc

    if not rows:
        raise StatisticsExportError("No included AUDIO Daily Tracks rows were found")

    # Conflicting descriptions for one non-empty Track Identifier cannot be
    # resolved without guessing a label; preserve their totals but leave them
    # out of both artist and song ranks.
    descriptions_by_id: dict[str, set[str]] = defaultdict(set)
    for row in rows:
        if row.track_id:
            descriptions_by_id[row.track_id].add(row.description)
    colliding_ids = {
        track_id
        for track_id, descriptions in descriptions_by_id.items()
        if len(descriptions) > 1
    }

    period_data: dict[str, dict[str, Any]] = {}
    artist_stores: dict[str, dict[str, dict[str, int]]] = {}
    song_stores: dict[str, dict[str, dict[str, int]]] = {}
    active_dates: dict[str, set[str]] = {}
    weekday_counters: dict[str, list[dict[str, int]]] = {}
    weekday_active_dates: dict[str, list[set[str]]] = {}
    all_artist_store: dict[str, dict[str, int]] = {}
    all_song_store: dict[str, dict[str, int]] = {}
    all_active_dates: set[str] = set()
    all_period = _empty_period("all")
    all_period["firstDay"] = rows[0].day_iso
    all_period["lastDay"] = rows[0].day_iso

    def ensure_weekdays(key: str) -> None:
        if not include_weekdays or key in weekday_counters:
            return
        weekday_counters[key] = [
            {"plays": 0, "skips": 0, "milliseconds": 0} for _ in WEEKDAY_NAMES
        ]
        weekday_active_dates[key] = [set() for _ in WEEKDAY_NAMES]

    def attach_weekdays(period: dict[str, Any], key: str) -> None:
        if not include_weekdays:
            return
        period["weekdays"] = [
            {
                "weekday": name,
                "plays": weekday_counters[key][index]["plays"],
                "skips": weekday_counters[key][index]["skips"],
                "milliseconds": weekday_counters[key][index]["milliseconds"],
                "activeDays": len(weekday_active_dates[key][index]),
            }
            for index, name in enumerate(WEEKDAY_NAMES)
        ]

    ensure_weekdays("all")

    def period_for(key: str) -> dict[str, Any]:
        period = period_data.get(key)
        if period is None:
            period = _empty_period(key)
            period["firstDay"] = None
            period["lastDay"] = None
            period_data[key] = period
            artist_stores[key] = {}
            song_stores[key] = {}
            active_dates[key] = set()
            ensure_weekdays(key)
        return period

    for row in rows:
        keys = ("all", row.day_iso[:4], row.day_iso[:7])
        weekday_index = row.day.weekday()
        parsed = None
        if not (row.track_id and row.track_id in colliding_ids):
            parsed = split_description(row.description)

        if parsed is None:
            stats["unattributedRows"] += 1
            stats["unattributedPlays"] += row.plays
            stats["unattributedSkips"] += row.skips
            stats["unattributedMilliseconds"] += row.milliseconds
        else:
            stats["attributedRows"] += 1
            stats["attributedPlays"] += row.plays
            stats["attributedSkips"] += row.skips
            stats["attributedMilliseconds"] += row.milliseconds
        is_active = row.plays > 0 or row.skips > 0 or row.milliseconds > 0
        for key in keys:
            period = all_period if key == "all" else period_for(key)
            if period["firstDay"] is None or row.day_iso < period["firstDay"]:
                period["firstDay"] = row.day_iso
            if period["lastDay"] is None or row.day_iso > period["lastDay"]:
                period["lastDay"] = row.day_iso
            period["plays"] += row.plays
            period["skips"] += row.skips
            period["milliseconds"] += row.milliseconds
            if is_active:
                (all_active_dates if key == "all" else active_dates[key]).add(row.day_iso)
            if include_weekdays:
                weekday_counters[key][weekday_index]["plays"] += row.plays
                weekday_counters[key][weekday_index]["skips"] += row.skips
                weekday_counters[key][weekday_index]["milliseconds"] += row.milliseconds
                if is_active:
                    weekday_active_dates[key][weekday_index].add(row.day_iso)
            if parsed is None:
                continue
            artist, song = parsed
            if key == "all":
                _add_counter(all_artist_store, artist, row)
                _add_counter(all_song_store, song, row)
            else:
                _add_counter(artist_stores[key], artist, row)
                _add_counter(song_stores[key], song, row)

    all_period["activeDays"] = len(all_active_dates)
    attach_weekdays(all_period, "all")
    all_period["artists"] = _top_ranks(all_artist_store)
    all_period["songs"] = _top_ranks(all_song_store)

    periods = [all_period]
    for key in sorted(period_data):
        period = period_data[key]
        period["activeDays"] = len(active_dates[key])
        attach_weekdays(period, key)
        period["artists"] = _top_ranks(artist_stores[key])
        period["songs"] = _top_ranks(song_stores[key])
        periods.append(period)

    through = all_period["lastDay"]
    archive = {"schemaVersion": 1, "through": through, "periods": periods}
    stats["includedRows"] = len(rows)
    stats["periods"] = len(periods)
    stats["years"] = sum(1 for period in periods if len(period["key"]) == 4)
    stats["months"] = sum(1 for period in periods if len(period["key"]) == 7)
    stats["activeDays"] = all_period["activeDays"]
    stats["plays"] = all_period["plays"]
    stats["skips"] = all_period["skips"]
    stats["milliseconds"] = all_period["milliseconds"]
    stats["artists"] = len(all_artist_store)
    stats["songs"] = len(all_song_store)
    stats["collidingTrackIds"] = len(colliding_ids)
    stats["distinctTrackIds"] = len({row.track_id for row in rows if row.track_id})
    # First/last dates are aggregate coverage only, never rows or names.
    stats["firstDayOrdinal"] = date.fromisoformat(all_period["firstDay"]).toordinal()
    stats["lastDayOrdinal"] = date.fromisoformat(all_period["lastDay"]).toordinal()
    return archive, dict(stats)


def export_statistics(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    include_weekdays: bool = False,
) -> tuple[Path, dict[str, int]]:
    archive, stats = build_statistics(input_path, include_weekdays=include_weekdays)
    destination = write_json_atomic(output_path, archive)
    return destination, stats


def format_summary(stats: dict[str, int]) -> str:
    first = date.fromordinal(stats["firstDayOrdinal"]).isoformat()
    last = date.fromordinal(stats["lastDayOrdinal"]).isoformat()
    return (
        "statistics_export: "
        f"rows_scanned={stats['rowsScanned']} "
        f"audio_rows={stats['audioRows']} "
        f"radio_rows_excluded={stats['radioRowsExcluded']} "
        f"non_audio_rows_excluded={stats['nonAudioRowsExcluded']} "
        f"invalid_date_rows_excluded={stats['invalidDateRowsExcluded']} "
        f"invalid_counter_rows_excluded={stats['invalidCounterRowsExcluded']} "
        f"included_rows={stats['includedRows']} "
        f"distinct_track_ids={stats['distinctTrackIds']} "
        f"colliding_track_ids={stats['collidingTrackIds']} "
        f"attributed_rows={stats['attributedRows']} "
        f"attributed_ms={stats['attributedMilliseconds']} "
        f"unattributed_rows={stats['unattributedRows']} "
        f"unattributed_ms={stats['unattributedMilliseconds']} "
        f"plays={stats['plays']} skips={stats['skips']} "
        f"milliseconds={stats['milliseconds']} "
        f"active_days={stats['activeDays']} "
        f"periods={stats['periods']} years={stats['years']} months={stats['months']} "
        f"first_day={first} last_day={last} "
        f"artists={stats['artists']} songs={stats['songs']}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export private Daily Tracks statistics to analysis/local/statistics.json."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Daily Tracks CSV")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private JSON output path")
    parser.add_argument(
        "--weekdays",
        "--include-weekdays",
        action="store_true",
        dest="include_weekdays",
        help="Include optional per-period Monday-to-Sunday zero-filled weekday breakdown",
    )
    args = parser.parse_args(argv)
    try:
        import export_cache

        key = None
        destination = Path(args.output)
        try:
            csv_path = find_daily_tracks_csv(args.input)
            key = export_cache.compute_key(
                "statistics_export",
                1,
                inputs=[("daily_tracks", csv_path)],
                options={
                    "input": str(args.input),
                    "output": str(args.output),
                    "include_weekdays": bool(args.include_weekdays),
                },
                modules=[sys.modules[__name__], library],
            )
            cached = export_cache.load_cached(
                "statistics_export", 1, key, ["json", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(destination, cached["json"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        _, stats = export_statistics(
            args.input, args.output, include_weekdays=args.include_weekdays
        )
        stdout_text = format_summary(stats) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "statistics_export",
                1,
                key,
                {
                    "json": Path(destination).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except StatisticsExportError as exc:
        print(f"statistics_export error: {exc}", file=sys.stderr)
        return 1
    except UnicodeError:
        print("statistics_export error: Daily Tracks CSV is not valid UTF-8", file=sys.stderr)
        return 1
    except csv.Error:
        print("statistics_export error: Daily Tracks CSV could not be parsed", file=sys.stderr)
        return 1
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"statistics_export error: {detail}", file=sys.stderr)
        return 1
    except (OverflowError, ValueError, TypeError, KeyError):
        print("statistics_export error: Input contains a malformed value", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
