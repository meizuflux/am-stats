#!/usr/bin/env python3
"""Export private compact song metadata and monthly listening history.

Reads ``Apple Music - Play History Daily Tracks.csv`` (an explicit CSV file or
recursively under ``--input``, default ``temp``) using the same filtering and
counter parsing conventions as ``statistics_export``, and atomically writes a
private ``songs.json`` (default ``analysis/local/songs.json``).

Output contract (schema version 1)::

    {"schemaVersion": 1, "through": "YYYY-MM-DD",
     "songs": [{"id": "string", "title": "string", "artist": null | "string",
                "months": [{"month": "YYYY-MM", "plays": int, "skips": int,
                            "milliseconds": int}]}]}

Only AUDIO rows are included, and explicit Apple radio-station rows are
excluded by exact display name. Rows with an unparseable description are kept
with the cleaned description as ``title`` and ``artist: null``. Rows with an
empty ``Track Identifier``, or a Track Identifier that maps to conflicting
descriptions, are excluded because no unambiguous identity/label exists.
Months are sparse, sorted ascending; songs are sorted by title, artist, id.
Only aggregate counts are printed; personal metadata is never logged.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import sys
from collections import defaultdict
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from typing import Any

from amstats.ingestion import library  # noqa: E402
from amstats.metrics import statistics_export  # noqa: E402

CSV_NAME = library.DAILY_TRACKS_CSV
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/songs.json"
SCHEMA_VERSION = 1


class SongExplorerError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


@dataclass(frozen=True)
class IncludedRow:
    day_iso: str
    month: str
    track_id: str
    description: str
    plays: int
    skips: int
    milliseconds: int


def _read_rows(
    input_path: str | os.PathLike[str],
) -> tuple[list[IncludedRow], dict[str, int]]:
    try:
        csv_path = statistics_export.find_daily_tracks_csv(input_path)
    except statistics_export.StatisticsExportError as exc:
        raise SongExplorerError(str(exc)) from exc
    stats: dict[str, int] = defaultdict(
        int,
        {
            "rowsScanned": 0,
            "audioRows": 0,
            "nonAudioRowsExcluded": 0,
            "radioRowsExcluded": 0,
            "invalidDateRowsExcluded": 0,
            "invalidCounterRowsExcluded": 0,
            "includedRows": 0,
        },
    )
    rows: list[IncludedRow] = []
    try:
        handle = csv_path.open("r", encoding="utf-8-sig", newline="")
    except OSError as exc:
        raise SongExplorerError("Could not read Daily Tracks CSV") from exc
    try:
        with handle:
            reader = csv.DictReader(handle)
            fieldnames = reader.fieldnames or []
            missing = [name for name in statistics_export.REQUIRED_COLUMNS if name not in fieldnames]
            if missing:
                raise SongExplorerError(
                    "Daily Tracks CSV is missing required column(s): " + ", ".join(missing)
                )
            for raw in reader:
                stats["rowsScanned"] += 1
                if library.clean_display(raw.get("Media type")).upper() != "AUDIO":
                    stats["nonAudioRowsExcluded"] += 1
                    continue
                stats["audioRows"] += 1
                description = library.clean_display(raw.get("Track Description"))
                if description in statistics_export.EXPLICIT_APPLE_RADIO_STATIONS:
                    stats["radioRowsExcluded"] += 1
                    continue
                day = statistics_export.parse_day(raw.get("Date Played"))
                plays = statistics_export.parse_nonnegative_int(raw.get("Play Count"))
                skips = statistics_export.parse_nonnegative_int(raw.get("Skip Count"))
                milliseconds = statistics_export.parse_nonnegative_int(
                    raw.get("Play Duration Milliseconds")
                )
                if day is None:
                    stats["invalidDateRowsExcluded"] += 1
                    continue
                if plays is None or skips is None or milliseconds is None:
                    stats["invalidCounterRowsExcluded"] += 1
                    continue
                day_iso = day.isoformat()
                rows.append(
                    IncludedRow(
                        day_iso=day_iso,
                        month=day_iso[:7],
                        track_id=library.clean_display(raw.get("Track Identifier")),
                        description=description,
                        plays=plays,
                        skips=skips,
                        milliseconds=milliseconds,
                    )
                )
    except SongExplorerError:
        raise
    except UnicodeError as exc:
        raise SongExplorerError("Daily Tracks CSV is not valid UTF-8") from exc
    except csv.Error as exc:
        raise SongExplorerError("Daily Tracks CSV could not be parsed") from exc
    except OSError as exc:
        raise SongExplorerError("Could not read Daily Tracks CSV") from exc
    except (OverflowError, ValueError, TypeError, KeyError) as exc:
        raise SongExplorerError("Daily Tracks CSV contains a malformed value") from exc
    if not rows:
        raise SongExplorerError("No included AUDIO Daily Tracks rows were found")
    stats["includedRows"] = len(rows)
    return rows, dict(stats)


def build_songs(input_path: str | os.PathLike[str]) -> tuple[dict[str, Any], dict[str, int]]:
    """Build the compact v1 songs payload and aggregate-only coverage stats."""
    rows, stats = _read_rows(input_path)

    descriptions_by_id: dict[str, set[str]] = defaultdict(set)
    for row in rows:
        if row.track_id:
            descriptions_by_id[row.track_id].add(row.description)
    colliding_ids = {
        track_id
        for track_id, descriptions in descriptions_by_id.items()
        if len(descriptions) > 1
    }

    # id -> description -> month -> counters
    grouped: dict[str, dict[str, dict[str, dict[str, int]]]] = {}
    for row in rows:
        if not row.track_id or not row.description:
            stats["excludedMissingIdRows"] = stats.get("excludedMissingIdRows", 0) + 1
            continue
        if row.track_id in colliding_ids:
            stats["excludedCollidingRows"] = stats.get("excludedCollidingRows", 0) + 1
            continue
        by_description = grouped.setdefault(row.track_id, {})
        by_month = by_description.setdefault(row.description, {})
        counter = by_month.get(row.month)
        if counter is None:
            counter = {"plays": 0, "skips": 0, "milliseconds": 0}
            by_month[row.month] = counter
        counter["plays"] += row.plays
        counter["skips"] += row.skips
        counter["milliseconds"] += row.milliseconds

    songs: list[dict[str, Any]] = []
    total_months = 0
    for track_id, by_description in grouped.items():
        description = next(iter(by_description))
        by_month = by_description[description]
        parsed = statistics_export.split_description(description)
        if parsed is None:
            artist = None
            title = description
        else:
            artist, title = parsed
        months = [
            {
                "month": month,
                "plays": by_month[month]["plays"],
                "skips": by_month[month]["skips"],
                "milliseconds": by_month[month]["milliseconds"],
            }
            for month in sorted(by_month)
        ]
        total_months += len(months)
        songs.append(
            {"id": track_id, "title": title, "artist": artist, "months": months}
        )

    songs.sort(
        key=lambda song: (
            song["title"].casefold(),
            (song["artist"] or "").casefold(),
            song["id"],
        )
    )
    through = max(row.day_iso for row in rows)
    payload = {"schemaVersion": SCHEMA_VERSION, "through": through, "songs": songs}
    stats["songs"] = len(songs)
    stats["months"] = total_months
    stats["collidingTrackIds"] = len(colliding_ids)
    stats["nullArtistSongs"] = sum(1 for song in songs if song["artist"] is None)
    stats["throughOrdinal"] = date.fromisoformat(through).toordinal()
    return payload, stats


def export_songs(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    staged_database: Path | None = None,
) -> tuple[Path, dict[str, int]]:
    payload, stats = build_songs(input_path)
    if staged_database is not None:
        _stage_songs(staged_database, payload)
    destination = statistics_export.write_json_atomic(output_path, payload)
    return destination, stats


def _stage_songs(database: Path, payload: dict[str, Any]) -> None:
    from amstats.storage.duckdb_songs import write_songs
    from amstats.storage.staged_reports import insert_report

    try:
        if payload["schemaVersion"] != SCHEMA_VERSION:
            raise ValueError("Unsupported Songs schema")
        insert_report(database, payload, write_songs)
    except Exception:
        raise SongExplorerError("Could not store songs in the staged snapshot") from None


def format_summary(stats: dict[str, int]) -> str:
    through = date.fromordinal(stats["throughOrdinal"]).isoformat()
    return (
        "song_explorer: "
        f"rows_scanned={stats['rowsScanned']} "
        f"audio_rows={stats['audioRows']} "
        f"radio_rows_excluded={stats['radioRowsExcluded']} "
        f"non_audio_rows_excluded={stats['nonAudioRowsExcluded']} "
        f"invalid_date_rows_excluded={stats['invalidDateRowsExcluded']} "
        f"invalid_counter_rows_excluded={stats['invalidCounterRowsExcluded']} "
        f"included_rows={stats['includedRows']} "
        f"colliding_track_ids={stats['collidingTrackIds']} "
        f"excluded_colliding_rows={stats.get('excludedCollidingRows', 0)} "
        f"excluded_missing_id_rows={stats.get('excludedMissingIdRows', 0)} "
        f"songs={stats['songs']} months={stats['months']} "
        f"null_artist_songs={stats['nullArtistSongs']} through={through}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export compact private song metadata to analysis/local/songs.json."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Daily Tracks CSV")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private JSON output path")
    parser.add_argument("--staged-database", type=Path, help="Unpublished listening.duckdb to enrich")
    args = parser.parse_args(argv)
    try:
        from amstats.storage import export_cache

        key = None
        destination = Path(args.output)
        try:
            csv_path = statistics_export.find_daily_tracks_csv(args.input)
            key = export_cache.compute_key(
                "song_explorer",
                1,
                inputs=[("daily_tracks", csv_path)],
                options={"input": str(args.input)},
                modules=[
                    sys.modules[__name__],
                    statistics_export,
                    library,
                ],
            )
            cached = export_cache.load_cached(
                "song_explorer", 1, key, ["json", "stdout"]
            )
            if cached is not None:
                if args.staged_database is not None:
                    _stage_songs(args.staged_database, json.loads(cached["json"]))
                export_cache.write_atomic_bytes(destination, cached["json"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        _, stats = export_songs(args.input, args.output, staged_database=args.staged_database)
        stdout_text = format_summary(stats) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "song_explorer",
                1,
                key,
                {
                    "json": Path(destination).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except SongExplorerError as exc:
        print(f"song_explorer error: {exc}", file=sys.stderr)
        return 1
    except UnicodeError:
        print("song_explorer error: Daily Tracks CSV is not valid UTF-8", file=sys.stderr)
        return 1
    except csv.Error:
        print("song_explorer error: Daily Tracks CSV could not be parsed", file=sys.stderr)
        return 1
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"song_explorer error: {detail}", file=sys.stderr)
        return 1
    except (OverflowError, ValueError, TypeError, KeyError):
        print("song_explorer error: Input contains a malformed value", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
