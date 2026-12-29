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
import importlib
import json
import os
import sys
from collections import defaultdict
from collections.abc import Iterable, Mapping
from datetime import date
from operator import itemgetter
from pathlib import Path
from typing import Any, NamedTuple

from amstats.ingestion import library  # noqa: E402
from amstats.metrics import statistics_export  # noqa: E402

CSV_NAME = library.DAILY_TRACKS_CSV
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/songs.json"
SCHEMA_VERSION = 1
_CACHE_VERSION = 2
_IDENTITY_SOURCE_FILENAMES = frozenset(
    {
        "Apple Music Library Tracks.json.zip",
        "Apple Music Library Import Tracks.json.zip",
        "Apple Music Play Activity.csv",
        library.DAILY_TRACKS_CSV,
        "Apple Music - Track Play History.csv",
        "Apple Music - Recently Played Tracks.csv",
        "Apple Music - Favorites.csv",
        "Apple Music - Container Details.csv",
    }
)


class SongExplorerError(Exception):
    """Expected user-facing error without raw rows or personal metadata."""


class IncludedRow(NamedTuple):
    day_iso: str
    month: str
    track_id: str
    description: str
    plays: int
    skips: int
    milliseconds: int


_DAILY_CELL_FIELDS = (
    "Media type",
    "Track Description",
    "Date Played",
    "Play Count",
    "Skip Count",
    "Play Duration Milliseconds",
    "Track Identifier",
)
_MISSING = object()


def _missing_columns_message(fieldnames: Iterable[Any]) -> str | None:
    present = set(fieldnames)
    missing = [
        name for name in statistics_export.REQUIRED_COLUMNS if name not in present
    ]
    if missing:
        return "Daily Tracks CSV is missing required column(s): " + ", ".join(missing)
    return None


def _csv_daily_cells(reader: Any, indices: list[int]) -> Iterable[tuple[Any, ...]]:
    max_index = max(indices)
    get = itemgetter(*indices)
    padding = [None] * (max_index + 1)
    for raw in reader:
        if not raw:
            # csv.DictReader skips blank physical lines rather than yielding None.
            continue
        if len(raw) <= max_index:
            raw = raw + padding[: max_index + 1 - len(raw)]
        yield get(raw)


def _mapping_daily_cells(
    rows: Iterable[Mapping[str, Any]],
) -> Iterable[tuple[Any, ...]]:
    for raw in rows:
        if not isinstance(raw, Mapping):
            raise TypeError("Daily Tracks row is not a mapping")
        yield (
            raw.get("Media type"),
            raw.get("Track Description"),
            raw.get("Date Played"),
            raw.get("Play Count"),
            raw.get("Skip Count"),
            raw.get("Play Duration Milliseconds"),
            raw.get("Track Identifier"),
        )


def _dataframe_daily_cells(
    daily_tracks_df: Any,
) -> tuple[list[Any], Iterable[tuple[Any, ...]]]:
    if hasattr(daily_tracks_df, "collect"):
        daily_tracks_df = daily_tracks_df.collect()
    if hasattr(daily_tracks_df, "columns"):
        columns = list(daily_tracks_df.columns)
        values = []
        for name in _DAILY_CELL_FIELDS:
            series = daily_tracks_df[name]
            values.append(
                series.to_list() if hasattr(series, "to_list") else list(series)
            )
    elif hasattr(daily_tracks_df, "to_dicts"):
        records = daily_tracks_df.to_dicts()
        columns = list(records[0].keys()) if records else []
        values = [
            [record.get(name) for record in records] for name in _DAILY_CELL_FIELDS
        ]
    else:
        raise TypeError("daily_tracks_df does not provide dataframe columns")
    return columns, zip(*values)


def _read_rows(
    input_path: str | os.PathLike[str],
    *,
    daily_tracks_df: Any | None = None,
    daily_rows: Iterable[Mapping[str, Any]] | None = None,
) -> tuple[list[IncludedRow], dict[str, int]]:
    preloaded = daily_rows is not None or daily_tracks_df is not None
    if not preloaded:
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
    media_cache: dict[Any, bool] = {}
    clean_cache: dict[Any, str] = {}
    day_cache: dict[Any, tuple[str, str] | None] = {}
    int_cache: dict[Any, int | None] = {}

    def consume(cells: Iterable[tuple[Any, ...]]) -> None:
        clean_display = library.clean_display
        parse_day = statistics_export.parse_day
        parse_nonnegative_int = statistics_export.parse_nonnegative_int
        radio_stations = statistics_export.EXPLICIT_APPLE_RADIO_STATIONS
        append_row = rows.append
        missing = _MISSING
        media_get = media_cache.get
        clean_get = clean_cache.get
        day_get = day_cache.get
        int_get = int_cache.get
        rows_scanned = 0
        audio_rows = 0
        non_audio_excluded = 0
        radio_excluded = 0
        invalid_date_excluded = 0
        invalid_counter_excluded = 0
        last_media_raw = missing
        last_is_audio = False
        last_day_raw = missing
        last_day_info: tuple[str, str] | None = None
        for raw in cells:
            rows_scanned += 1
            (
                media_raw,
                description_raw,
                day_raw,
                plays_raw,
                skips_raw,
                milliseconds_raw,
                track_raw,
            ) = raw
            if media_raw == last_media_raw:
                is_audio = last_is_audio
            else:
                is_audio = media_get(media_raw, missing)
                if is_audio is missing:
                    is_audio = clean_display(media_raw).upper() == "AUDIO"
                    media_cache[media_raw] = is_audio
                last_media_raw = media_raw
                last_is_audio = is_audio
            if not is_audio:
                non_audio_excluded += 1
                continue
            audio_rows += 1
            description = clean_get(description_raw, missing)
            if description is missing:
                description = clean_display(description_raw)
                clean_cache[description_raw] = description
            if description in radio_stations:
                radio_excluded += 1
                continue
            if day_raw == last_day_raw:
                day_info = last_day_info
            else:
                day_info = day_get(day_raw, missing)
                if day_info is missing:
                    day = parse_day(day_raw)
                    if day is None:
                        day_info = None
                    else:
                        day_iso = day.isoformat()
                        day_info = (day_iso, day_iso[:7])
                    day_cache[day_raw] = day_info
                last_day_raw = day_raw
                last_day_info = day_info
            if day_info is None:
                invalid_date_excluded += 1
                continue
            plays = int_get(plays_raw, missing)
            if plays is missing:
                if (
                    type(plays_raw) is str
                    and plays_raw.isascii()
                    and plays_raw.isdigit()
                ):
                    plays = int(plays_raw)
                else:
                    plays = parse_nonnegative_int(plays_raw)
                int_cache[plays_raw] = plays
            skips = int_get(skips_raw, missing)
            if skips is missing:
                if (
                    type(skips_raw) is str
                    and skips_raw.isascii()
                    and skips_raw.isdigit()
                ):
                    skips = int(skips_raw)
                else:
                    skips = parse_nonnegative_int(skips_raw)
                int_cache[skips_raw] = skips
            milliseconds = int_get(milliseconds_raw, missing)
            if milliseconds is missing:
                if (
                    type(milliseconds_raw) is str
                    and milliseconds_raw.isascii()
                    and milliseconds_raw.isdigit()
                ):
                    milliseconds = int(milliseconds_raw)
                else:
                    milliseconds = parse_nonnegative_int(milliseconds_raw)
                int_cache[milliseconds_raw] = milliseconds
            if plays is None or skips is None or milliseconds is None:
                invalid_counter_excluded += 1
                continue
            track_id = clean_get(track_raw, missing)
            if track_id is missing:
                track_id = clean_display(track_raw)
                clean_cache[track_raw] = track_id
            day_iso, month = day_info
            append_row(
                IncludedRow(
                    day_iso,
                    month,
                    track_id,
                    description,
                    plays,
                    skips,
                    milliseconds,
                )
            )
        stats["rowsScanned"] = rows_scanned
        stats["audioRows"] = audio_rows
        stats["nonAudioRowsExcluded"] = non_audio_excluded
        stats["radioRowsExcluded"] = radio_excluded
        stats["invalidDateRowsExcluded"] = invalid_date_excluded
        stats["invalidCounterRowsExcluded"] = invalid_counter_excluded

    try:
        if daily_rows is not None:
            iterator = iter(daily_rows)
            try:
                first = next(iterator)
            except StopIteration:
                first = None
                rows_iter: Iterable[Mapping[str, Any]] = ()
            else:
                rows_iter = _chain_first(first, iterator)
                if isinstance(first, Mapping):
                    message = _missing_columns_message(first.keys())
                    if message is not None:
                        raise SongExplorerError(message)
            consume(_mapping_daily_cells(rows_iter))
        elif daily_tracks_df is not None:
            fieldnames, cells = _dataframe_daily_cells(daily_tracks_df)
            message = _missing_columns_message(fieldnames)
            if message is not None:
                raise SongExplorerError(message)
            consume(cells)
        else:
            try:
                handle = csv_path.open("r", encoding="utf-8-sig", newline="")
            except OSError as exc:
                raise SongExplorerError("Could not read Daily Tracks CSV") from exc
            with handle:
                reader = csv.reader(handle)
                try:
                    header = next(reader)
                except StopIteration:
                    header = []
                message = _missing_columns_message(header)
                if message is not None:
                    raise SongExplorerError(message)
                column_index: dict[Any, int] = {}
                for index, name in enumerate(header):
                    column_index[name] = index
                indices = [column_index[name] for name in _DAILY_CELL_FIELDS]
                consume(_csv_daily_cells(reader, indices))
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


def _chain_first(
    first: Mapping[str, Any], rest: Iterable[Mapping[str, Any]]
) -> Iterable[Mapping[str, Any]]:
    yield first
    yield from rest


def build_songs(
    input_path: str | os.PathLike[str],
    *,
    daily_tracks_df: Any | None = None,
    daily_rows: Iterable[Mapping[str, Any]] | None = None,
) -> tuple[dict[str, Any], dict[str, int]]:
    rows, stats = _read_rows(
        input_path,
        daily_tracks_df=daily_tracks_df,
        daily_rows=daily_rows,
    )

    # Each track id maps to one description in the final catalog because any id
    # with conflicting descriptions is excluded.  Track the first description
    # per id and fold the monthly counters in one pass; colliding ids are
    # dropped afterwards.
    first_description_by_id: dict[str, str] = {}
    colliding_ids: set[str] = set()
    grouped: dict[str, list[Any]] = {}
    excluded_missing = 0
    through = rows[0].day_iso
    missing = _MISSING

    for row in rows:
        (
            day_iso,
            month,
            track_id,
            description,
            plays,
            skips,
            milliseconds,
        ) = row
        if day_iso > through:
            through = day_iso
        if track_id:
            previous = first_description_by_id.get(track_id, missing)
            if previous is missing:
                first_description_by_id[track_id] = description
            elif previous != description:
                colliding_ids.add(track_id)
        if not track_id or not description:
            excluded_missing += 1
            continue
        entry = grouped.get(track_id)
        if entry is None:
            grouped[track_id] = [
                description,
                1,
                {month: [plays, skips, milliseconds]},
            ]
            continue
        entry[1] += 1
        by_month = entry[2]
        counter = by_month.get(month)
        if counter is None:
            by_month[month] = [plays, skips, milliseconds]
        else:
            counter[0] += plays
            counter[1] += skips
            counter[2] += milliseconds

    excluded_colliding = 0
    for track_id in colliding_ids:
        entry = grouped.pop(track_id, None)
        if entry is not None:
            excluded_colliding += entry[1]
    if excluded_missing:
        stats["excludedMissingIdRows"] = excluded_missing
    if excluded_colliding:
        stats["excludedCollidingRows"] = excluded_colliding

    songs: list[dict[str, Any]] = []
    total_months = 0
    for track_id, entry in grouped.items():
        description = entry[0]
        by_month = entry[2]
        parsed = statistics_export.split_description(description)
        if parsed is None:
            artist = None
            title = description
        else:
            artist, title = parsed
        months = [
            {
                "month": month,
                "plays": counter[0],
                "skips": counter[1],
                "milliseconds": counter[2],
            }
            for month, counter in sorted(by_month.items())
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
    payload = {"schemaVersion": SCHEMA_VERSION, "through": through, "songs": songs}
    stats["songs"] = len(songs)
    stats["months"] = total_months
    stats["collidingTrackIds"] = len(colliding_ids)
    stats["nullArtistSongs"] = sum(1 for song in songs if song["artist"] is None)
    stats["throughOrdinal"] = date.fromisoformat(through).toordinal()
    return payload, stats


def _identity_input_root(input_path: str | os.PathLike[str]) -> Path:
    path = Path(input_path).expanduser()
    try:
        if path.is_file():
            return path.parent
    except OSError:
        pass
    return path


def _identity_source_paths(input_path: str | os.PathLike[str]) -> list[Path]:
    root = _identity_input_root(input_path)
    try:
        if not root.is_dir():
            return []
    except OSError:
        return []
    matches: list[Path] = []
    for current, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files):
            if name in _IDENTITY_SOURCE_FILENAMES:
                matches.append(Path(current) / name)
    return matches


def _load_enrich_songs() -> Any | None:
    try:
        from amstats.identity.song_catalog import enrich_songs
    except ModuleNotFoundError as exc:
        if exc.name in (
            "amstats.identity.song_catalog",
            "amstats.identity.song_catalog.__init__",
        ):
            return None
        raise
    return enrich_songs


def enrich_song_report(
    input_path: str | os.PathLike[str],
    report: Mapping[str, Any],
    *,
    candidates: Any | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
) -> bool:
    songs = report.get("songs")
    if not isinstance(songs, list) or not songs:
        return True
    root = _identity_input_root(input_path)
    try:
        if not root.is_dir():
            return True
    except OSError:
        return True
    enrich_songs = _load_enrich_songs()
    if enrich_songs is None:
        return False
    if candidates is None and itunes_cache is not None:
        from amstats.ingestion import recording_sources

        candidates = recording_sources.load_candidates(root) + recording_sources.load_supplemental(
            itunes_cache=itunes_cache,
        )
    if candidates is not None:
        import inspect

        params = inspect.signature(enrich_songs).parameters
        if "candidates" in params or any(
            p.kind is inspect.Parameter.VAR_KEYWORD for p in params.values()
        ):
            enrich_songs(root, songs, candidates=candidates)
        else:
            enrich_songs(root, songs)
    else:
        enrich_songs(root, songs)
    return True


def export_songs(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    staged_database: Path | None = None,
    daily_tracks_df: Any | None = None,
    daily_rows: Iterable[Mapping[str, Any]] | None = None,
    enrich: bool = True,
) -> tuple[Path, dict[str, int]]:
    payload, stats = build_songs(
        input_path,
        daily_tracks_df=daily_tracks_df,
        daily_rows=daily_rows,
    )
    if enrich:
        enrich_song_report(input_path, payload)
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


def _stage_cache_key(
    input_path: str | os.PathLike[str],
    *,
    itunes_cache: str | os.PathLike[str] | None = None,
    precomputed_digests: Any | None = None,
    enrich: bool = True,
) -> str:
    from amstats.storage import export_cache

    csv_path = statistics_export.find_daily_tracks_csv(input_path)
    inputs: list[tuple[str, Any]] = [("daily_tracks", csv_path)]
    for index, path in enumerate(_identity_source_paths(input_path)):
        inputs.append((f"identity_source_{index}", path))
    options: dict[str, Any] = {
        "enrich": bool(enrich),
        "has_itunes_cache": itunes_cache is not None,
    }
    if itunes_cache is not None:
        itunes_path = Path(itunes_cache)
        digest_entry = None
        if isinstance(precomputed_digests, Mapping):
            digest_entry = precomputed_digests.get(itunes_path) or precomputed_digests.get(
                str(itunes_path)
            )
        if digest_entry is not None:
            options["itunes_cache_digest"] = list(digest_entry)
        else:
            inputs.append(("itunes_cache", itunes_path))
    modules: list[Any] = [sys.modules[__name__], statistics_export, library]
    for module_name in (
        "amstats.ingestion.recording_sources",
        "amstats.identity.recording_identity",
        "amstats.identity.song_catalog",
    ):
        try:
            module = importlib.import_module(module_name)
        except ModuleNotFoundError as exc:
            if exc.name == module_name:
                continue
            raise
        module_file = getattr(module, "__file__", None)
        if not module_file:
            continue
        try:
            if not Path(module_file).is_file():
                continue
        except OSError:
            continue
        modules.append(module)
    return export_cache.compute_key(
        "song_explorer",
        _CACHE_VERSION,
        inputs=inputs,
        options=options,
        modules=modules,
        precomputed_digests=precomputed_digests,
    )


def _song_stage_error(exc: BaseException) -> tuple[int, str]:
    if isinstance(exc, SongExplorerError):
        return 1, f"song_explorer error: {exc}\n"
    if isinstance(exc, UnicodeError):
        return 1, "song_explorer error: Daily Tracks CSV is not valid UTF-8\n"
    if isinstance(exc, csv.Error):
        return 1, "song_explorer error: Daily Tracks CSV could not be parsed\n"
    if isinstance(exc, OSError):
        detail = exc.strerror or "I/O error"
        return 1, f"song_explorer error: {detail}\n"
    if isinstance(exc, (OverflowError, ValueError, TypeError, KeyError)):
        return 1, "song_explorer error: Input contains a malformed value\n"
    raise exc


def run_pipeline_stage(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str],
    *,
    daily_tracks_df: Any | None = None,
    daily_tracks_provider: Any | None = None,
    candidates: Any | None = None,
    candidates_provider: Any | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
    precomputed_digests: Any | None = None,
    write_json: bool = True,
    enrich: bool = True,
    load_payload: bool = True,
) -> dict[str, Any]:
    from amstats.storage import export_cache

    destination = Path(output_path)
    key: str | None = None
    try:
        try:
            key = _stage_cache_key(
                input_path,
                itunes_cache=itunes_cache,
                precomputed_digests=precomputed_digests,
                enrich=enrich,
            )
            if not load_payload and not write_json:
                cached_summary: dict[str, Any] = {}
                cached_meta = export_cache.load_cached(
                    "song_explorer",
                    _CACHE_VERSION,
                    key,
                    ["json", "stdout"],
                    skip_names=("json",),
                    summary_out=cached_summary,
                )
                if (
                    cached_meta is not None
                    and type(cached_summary.get("distinctSongs")) is int
                    and cached_summary["distinctSongs"] >= 0
                ):
                    cache_key_captured = key

                    def _reload_payload() -> Any:
                        data = export_cache.load_cached(
                            "song_explorer",
                            _CACHE_VERSION,
                            cache_key_captured,
                            ["json", "stdout"],
                        )
                        if data is None:
                            return {}
                        return json.loads(data["json"])

                    return {
                        "exit_code": 0,
                        "stdout": cached_meta["stdout"].decode("utf-8"),
                        "stderr": "",
                        "payload": None,
                        "reload_payload": _reload_payload,
                        "distinct_songs": cached_summary["distinctSongs"],
                        "cached": True,
                        "enriched": bool(enrich),
                    }
            cached = export_cache.load_cached(
                "song_explorer", _CACHE_VERSION, key, ["json", "stdout"]
            )
            if cached is not None:
                payload = json.loads(cached["json"])
                if write_json:
                    export_cache.write_atomic_bytes(destination, cached["json"])
                return {
                    "exit_code": 0,
                    "stdout": cached["stdout"].decode("utf-8"),
                    "stderr": "",
                    "payload": payload,
                    "distinct_songs": len(payload.get("songs") or []),
                    "cached": True,
                    "enriched": bool(enrich),
                }
        except export_cache.CacheError:
            key = None
        if daily_tracks_df is None and daily_tracks_provider is not None:
            daily_tracks_df = daily_tracks_provider()
        payload, stats = build_songs(
            input_path, daily_tracks_df=daily_tracks_df
        )
        if enrich:
            if candidates is None and candidates_provider is not None:
                candidates = candidates_provider()
            enrich_song_report(
                input_path,
                payload,
                candidates=candidates,
                itunes_cache=itunes_cache,
            )
        stdout_text = format_summary(stats) + "\n"
        distinct_songs = len(payload.get("songs") or [])
        if write_json:
            statistics_export.write_json_atomic(output_path, payload, indent=None)
            json_bytes = Path(destination).read_bytes()
        else:
            json_bytes = (
                json.dumps(payload, ensure_ascii=False, indent=None) + "\n"
            ).encode("utf-8")
        if key is not None:
            try:
                export_cache.store_cached(
                    "song_explorer",
                    _CACHE_VERSION,
                    key,
                    {
                        "json": json_bytes,
                        "stdout": stdout_text.encode("utf-8"),
                    },
                    summary={"distinctSongs": distinct_songs},
                )
            except OSError:
                pass
        return {
            "exit_code": 0,
            "stdout": stdout_text,
            "stderr": "",
            "payload": payload,
            "distinct_songs": distinct_songs,
            "cached": False,
            "enriched": bool(enrich),
        }
    except BaseException as exc:  # preserve CLI error classification
        code, stderr = _song_stage_error(exc)
        return {
            "exit_code": code,
            "stdout": "",
            "stderr": stderr,
            "payload": None,
            "cached": False,
        }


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
            key = _stage_cache_key(args.input)
            cached = export_cache.load_cached(
                "song_explorer", _CACHE_VERSION, key, ["json", "stdout"]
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
                _CACHE_VERSION,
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
