#!/usr/bin/env python3
"""Offline recording attribution reconciliation over the dashboard pipeline.

Reads an extracted Apple Music export (or an explicit input path), reuses
``dashboard.py`` final attribution for every positive AUDIO PLAY_END row with a
valid local date, and streams queries only for rows missing artist and/or genre
metadata. Missing-metadata resolution is delegated to the shared, concurrently
developed ``recording_sources`` and ``recording_identity`` modules:

    recording_sources.load_candidates(root) -> list[dict]
    recording_identity.Resolver(candidates).resolve(query) -> dict

The reconciliation report keeps observed event facts and inferred recording
metadata strictly separate in a private row-keyed overlay. Original dashboard
totals and attribution are never modified. The output is written atomically to
an ignored private path (``analysis/local/reconciliation.json`` by default);
stdout prints aggregate counts only and never names, titles, identifiers, or
row content.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import importlib
import importlib.util
import json
import os
import sys
import types
from collections import Counter, defaultdict
from collections.abc import Mapping
from pathlib import Path
from typing import Any, Callable

from amstats.reports import dashboard  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.ingestion import music_metadata  # noqa: E402
from amstats.identity import reconcile_dashboard  # noqa: E402
from amstats.storage import export_cache  # noqa: E402

SNAPSHOT_FILENAME = "listening.duckdb"


def _duckdb_snapshot() -> Any:
    """Import the DuckDB snapshot module lazily (keeps warm cache hits light)."""
    from amstats.storage import duckdb_snapshot

    return duckdb_snapshot


def _module_identity(name: str) -> Any:
    module = sys.modules.get(name)
    if module is not None:
        return module
    try:
        spec = importlib.util.find_spec(name)
    except (ImportError, ValueError):
        spec = None
    if spec is None or not spec.origin:
        return types.SimpleNamespace(__name__=name, __file__="")
    return types.SimpleNamespace(__name__=name, __file__=spec.origin)


def _notify_progress(
    callback: Callable[..., None] | None, value: int, total: int | None = None
) -> None:
    if callback is None:
        return
    try:
        callback(value, total)
    except TypeError:
        callback(value)

DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/reconciliation.json"
DEFAULT_MUSIC_LIBRARY = "analysis/local/music-probe/library.json"
DEFAULT_ITUNES_CACHE = "analysis/local/itunes-lookup/cache.json"
SCHEMA_VERSION = 1
OCT28_DATE = "2026-10-28"

STATUSES = ("confirmed", "probable", "ambiguous", "unresolved")
APPLY_STATUSES = ("confirmed", "probable")
QUERY_KEYS = (
    "title",
    "artist",
    "album",
    "genre",
    "duration_ms",
    "isrc",
    "catalog_id",
    "source",
    "item_type",
)
OBSERVED_PROVENANCE = (
    "library_exact",
    "library_artist_consistent",
    "daily_tracks_utc_date_title",
    "music_library_snapshot",
    "catalog_metadata",
    "unresolved",
)
WINDOW_KEYS = ("total", "unknownArtist", "unknownGenre", "missingMetadata")


class ReconciliationError(Exception):
    """Expected user-facing error without raw personal metadata."""


# Shared-module loading (kept lazy so tests can mock the interfaces)


def load_candidates(
    root: str | os.PathLike[str],
    *,
    tracks: list[Any] | None = None,
    activity_rows: Any | None = None,
    file_hashes: Any | None = None,
    daily_tracks_df: Any | None = None,
) -> list[dict[str, Any]]:
    try:
        recording_sources = importlib.import_module("amstats.ingestion.recording_sources")
    except ImportError:
        raise ReconciliationError(
            "recording_sources module is not available"
        ) from None
    kwargs: dict[str, Any] = {}
    if tracks is not None:
        kwargs["tracks"] = tracks
    if activity_rows is not None:
        kwargs["activity_rows"] = activity_rows
    if file_hashes is not None:
        kwargs["file_hashes"] = file_hashes
    if daily_tracks_df is not None:
        kwargs["daily_tracks_df"] = daily_tracks_df
    try:
        if kwargs:
            candidates = recording_sources.load_candidates(Path(root), **kwargs)
        else:
            candidates = recording_sources.load_candidates(Path(root))
    except Exception:
        raise ReconciliationError(
            "recording_sources.load_candidates failed"
        ) from None
    if not isinstance(candidates, list):
        raise ReconciliationError("recording_sources candidates must be a list")
    return candidates


def load_supplemental(
    music_library_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
) -> list[dict[str, Any]]:
    import importlib

    if music_library_path is None and itunes_cache is None:
        return []
    try:
        recording_sources = importlib.import_module("amstats.ingestion.recording_sources")
    except ImportError:
        raise ReconciliationError(
            "recording_sources module is not available"
        ) from None
    try:
        candidates = recording_sources.load_supplemental(
            music_path=music_library_path,
            itunes_cache=itunes_cache,
        )
    except Exception:
        raise ReconciliationError(
            "recording_sources.load_supplemental failed"
        ) from None
    if not isinstance(candidates, list):
        raise ReconciliationError(
            "recording_sources supplemental candidates must be a list"
        )
    return candidates


def load_album_metadata(
    root: str | os.PathLike[str],
    *,
    tracks: list[Any] | None = None,
    activity_rows: Any | None = None,
    file_hashes: Any | None = None,
) -> list[dict[str, Any]]:
    import importlib

    try:
        recording_sources = importlib.import_module("amstats.ingestion.recording_sources")
    except ImportError:
        return []
    loader = getattr(recording_sources, "load_album_metadata", None)
    if not callable(loader):
        return []
    kwargs: dict[str, Any] = {}
    if tracks is not None:
        kwargs["tracks"] = tracks
    if activity_rows is not None:
        kwargs["activity_rows"] = activity_rows
    if file_hashes is not None:
        kwargs["file_hashes"] = file_hashes
    try:
        if kwargs:
            records = loader(Path(root), **kwargs)
        else:
            records = loader(Path(root))
    except Exception:
        return []
    if not isinstance(records, list):
        return []
    return [dict(record) for record in records if isinstance(record, dict)]


def _album_metadata_summary(records: list[dict[str, Any]] | None) -> dict[str, Any]:
    sources: Counter[str] = Counter()
    albums: set[str] = set()
    count = 0
    for record in records or ():
        if not isinstance(record, dict):
            continue
        count += 1
        source = record.get("source")
        if isinstance(source, str) and source:
            sources[source] += 1
        else:
            sources["unspecified"] += 1
        album = record.get("album")
        if isinstance(album, str) and album.strip():
            albums.add(library.normalize_text(album))
    return {
        "albumMetadataCount": count,
        "albumMetadataDistinctAlbums": len(albums),
        "albumMetadataSources": dict(sorted(sources.items())),
    }


def _probe_supplemental(
    *, music_library_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
) -> bool:
    try:
        load_supplemental(
            music_library_path=music_library_path,
            itunes_cache=itunes_cache,
        )
    except ReconciliationError:
        return False
    return True


def discover_supplemental_paths(
    music_library_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
) -> tuple[Path | None, Path | None]:
    music = Path(music_library_path) if music_library_path is not None else None
    itunes = Path(itunes_cache) if itunes_cache is not None else None
    if music is None:
        default_music = Path(DEFAULT_MUSIC_LIBRARY)
        if default_music.is_file():
            if _probe_supplemental(music_library_path=default_music):
                music = default_music
            else:
                print(
                    "reconciliation: skipped invalid supplemental music cache",
                    file=sys.stderr,
                )
    if itunes is None:
        default_itunes = Path(DEFAULT_ITUNES_CACHE)
        if default_itunes.is_file():
            if _probe_supplemental(itunes_cache=default_itunes):
                itunes = default_itunes
            else:
                print(
                    "reconciliation: skipped invalid supplemental iTunes cache",
                    file=sys.stderr,
                )
    return music, itunes


def make_resolver(
    candidates: list[dict[str, Any]],
    *,
    infer_missing_artist: bool = True,
    infer_missing_genre: bool = True,
    album_metadata: list[dict[str, Any]] | None = None,
) -> Any:
    """Construct recording_identity.Resolver with conservative inference tiers.

    The inference tiers are opt-in on the resolver and default-on for
    reconciliation. Album metadata, missing-genre inference, and history-only
    candidate sources are optional extensions; older resolver doubles without
    those keywords still work in strict mode.
    """
    import importlib

    try:
        recording_identity = importlib.import_module("amstats.identity.recording_identity")
    except ImportError:
        raise ReconciliationError(
            "recording_identity module is not available"
        ) from None
    try:
        if album_metadata is not None:
            try:
                resolver = recording_identity.Resolver(
                    candidates,
                    infer_missing_artist=infer_missing_artist,
                    infer_missing_genre=infer_missing_genre,
                    album_metadata=album_metadata,
                )
            except TypeError:
                try:
                    resolver = recording_identity.Resolver(
                        candidates,
                        infer_missing_artist=infer_missing_artist,
                        album_metadata=album_metadata,
                    )
                except TypeError:
                    try:
                        resolver = recording_identity.Resolver(
                            candidates, infer_missing_artist=infer_missing_artist
                        )
                    except TypeError:
                        resolver = recording_identity.Resolver(candidates)
        else:
            try:
                resolver = recording_identity.Resolver(
                    candidates,
                    infer_missing_artist=infer_missing_artist,
                    infer_missing_genre=infer_missing_genre,
                )
            except TypeError:
                try:
                    resolver = recording_identity.Resolver(
                        candidates, infer_missing_artist=infer_missing_artist
                    )
                except TypeError:
                    resolver = recording_identity.Resolver(candidates)
    except Exception:
        raise ReconciliationError("recording_identity.Resolver failed") from None
    if not callable(getattr(resolver, "resolve", None)):
        raise ReconciliationError("recording identity resolver lacks resolve()")
    return resolver




def _clean_optional(value: Any) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str):
        return None
    return library.clean_display(value) or None


def _positive_int(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    return value if value > 0 else None


def build_query(event: dict[str, Any]) -> dict[str, Any]:
    """Build a query from one streamed missing-metadata event.

    The query carries the full media duration (not the possibly partial play
    duration), the exact observed title/album without remix stripping, and the
    row's item type. Missing media duration is kept as None so upstream
    matching treats an absent length as unknown rather than a 0 ms conflict.
    """
    media_ms = _positive_int(event.get("media_duration_ms"))
    query = {
        "title": _clean_optional(event.get("title")),
        "artist": _clean_optional(event.get("artist")),
        "album": _clean_optional(event.get("album")),
        "genre": _clean_optional(event.get("genre")),
        "duration_ms": media_ms,
        "isrc": None,
        "catalog_id": None,
        "source": None,
        "item_type": _clean_optional(event.get("item_type")),
    }
    return query


def normalize_resolution(raw: Any) -> dict[str, Any]:
    """Normalize a Resolver result to the shared result schema."""
    invalid = {
        "status": "unresolved",
        "artist": None,
        "genre": None,
        "recording_key": None,
        "reason": "invalid_result",
        "evidence": [],
    }
    if not isinstance(raw, dict):
        return invalid
    status = raw.get("status")
    if status not in STATUSES:
        return invalid
    artist = _clean_optional(raw.get("artist"))
    genre = _clean_optional(raw.get("genre"))
    recording_key_raw = raw.get("recording_key")
    recording_key = (
        recording_key_raw
        if isinstance(recording_key_raw, str) and recording_key_raw
        else None
    )
    reason_raw = raw.get("reason")
    reason = (
        reason_raw
        if isinstance(reason_raw, str) and reason_raw
        else "unspecified"
    )
    evidence_raw = raw.get("evidence")
    evidence = (
        [item for item in evidence_raw if isinstance(item, str)]
        if isinstance(evidence_raw, list)
        else []
    )
    return {
        "status": status,
        "artist": artist,
        "genre": genre,
        "recording_key": recording_key,
        "reason": reason,
        "evidence": evidence,
    }


def apply_resolution(
    observed_artist: str | None,
    observed_genre: str | None,
    resolution: dict[str, Any],
) -> dict[str, Any]:
    """Fill only missing observed fields from confirmed/probable results.

    Known observed fields are never overwritten. Conflicting candidate facts
    are recorded for audit but ignored for application.
    """
    known_artist = _clean_optional(observed_artist)
    known_genre = _clean_optional(observed_genre)
    can_apply = resolution["status"] in APPLY_STATUSES
    resolved_artist = resolution["artist"]
    resolved_genre = resolution["genre"]

    filled_artist = None
    if (
        known_artist is None
        and can_apply
        and resolved_artist is not None
    ):
        filled_artist = resolved_artist
    filled_genre = None
    allow_ambiguous_release_genre = (
        known_artist is not None
        and resolution["status"] == "ambiguous"
        and resolution["reason"] == "ambiguous_releases"
    )
    if (
        known_genre is None
        and (can_apply or allow_ambiguous_release_genre)
        and resolved_genre is not None
    ):
        filled_genre = resolved_genre

    conflicts: list[str] = []
    if (
        known_artist is not None
        and resolved_artist is not None
        and library.normalize_text(known_artist)
        != library.normalize_text(resolved_artist)
    ):
        conflicts.append("artist")
    if (
        known_genre is not None
        and resolved_genre is not None
        and library.normalize_text(known_genre)
        != library.normalize_text(resolved_genre)
    ):
        conflicts.append("genre")

    return {
        "filledArtist": filled_artist,
        "filledGenre": filled_genre,
        "effectiveArtist": known_artist if known_artist is not None else filled_artist,
        "effectiveGenre": known_genre if known_genre is not None else filled_genre,
        "knownFieldConflicts": conflicts,
    }




_OBSERVED_PROVENANCE_SET = frozenset(OBSERVED_PROVENANCE)
_PROV_ARTIST_KEYS = {
    name: (f"prov_artist:{name}_events", f"prov_artist:{name}_ms")
    for name in OBSERVED_PROVENANCE
}
_PROV_GENRE_KEYS = {
    name: (f"prov_genre:{name}_events", f"prov_genre:{name}_ms")
    for name in OBSERVED_PROVENANCE
}


def _add_pair(counter: Counter[str], prefix: str, ms: int) -> None:
    counter[prefix + "_events"] += 1
    counter[prefix + "_ms"] += ms


def pair_zero() -> dict[str, int]:
    return {"events": 0, "ms": 0}


def _pair(counter: Counter[str], prefix: str) -> dict[str, int]:
    return {
        "events": int(counter.get(prefix + "_events", 0)),
        "ms": int(counter.get(prefix + "_ms", 0)),
    }


class Reconciler:

    def __init__(
        self,
        resolver: Any,
        *,
        oct28_date: str = OCT28_DATE,
    ) -> None:
        self.resolver = resolver
        self.oct28_date = oct28_date
        self.rows: dict[str, dict[str, Any]] = {}
        self.date_stats: dict[str, defaultdict[str, int]] = defaultdict(
            lambda: defaultdict(int)
        )
        self.date_item_stats: dict[
            tuple[str, str], defaultdict[str, int]
        ] = defaultdict(lambda: defaultdict(int))
        self._query_cache: dict[tuple[Any, ...], dict[str, Any]] = {}
        # Effective (date, artist, genre) totals for the opt-in reconciled
        # dashboard handoff. Observed rows keep dashboard final attribution;
        # only confirmed/probable fills update the missing fields.
        self.grouped: dict[tuple[str, str | None, str | None], int] = defaultdict(int)
        # Optional normalized event sink used by the additive DuckDB snapshot.
        self.on_normalized_event: Callable[[dict[str, Any]], None] | None = None
        # Positional fast path used by the in-process SnapshotDatabase sink.
        self.on_normalized_fields: Callable[..., None] | None = None
        self.normalized_buffer: list[tuple[Any, ...]] | None = None

    def _emit_normalized(
        self,
        date_iso: str,
        title: str | None,
        artist: str | None,
        genre: str | None,
        duration_ms: int,
        event: dict[str, Any],
    ) -> None:
        album = _clean_optional(event.get("album"))
        fields_sink = self.on_normalized_fields
        if fields_sink is not None:
            fields_sink(
                date_iso,
                event.get("local_hour"),
                event.get("playlist_id"),
                event.get("playlist_title"),
                title,
                artist,
                genre,
                duration_ms,
                album,
            )
            return
        sink = self.on_normalized_event
        if sink is not None:
            sink(
                {
                    "date": date_iso,
                    "local_hour": event.get("local_hour"),
                    "playlist_id": event.get("playlist_id"),
                    "playlist_title": event.get("playlist_title"),
                    "title": title,
                    "album": album,
                    "artist": artist,
                    "genre": genre,
                    "duration_ms": duration_ms,
                }
            )

    def resolve_query(self, query: dict[str, Any]) -> dict[str, Any]:
        cache_key = tuple(query.get(name) for name in QUERY_KEYS)
        cached = self._query_cache.get(cache_key)
        if cached is not None:
            return cached
        try:
            raw = self.resolver.resolve(query)
        except Exception:
            result = {
                "status": "unresolved",
                "artist": None,
                "genre": None,
                "recording_key": None,
                "reason": "resolver_error",
                "evidence": [],
            }
        else:
            result = normalize_resolution(raw)
        self._query_cache[cache_key] = result
        return result

    def on_event(self, event: dict[str, Any]) -> None:
        date_iso = event.get("date")
        if not isinstance(date_iso, str) or not date_iso:
            return
        duration_ms = event.get("duration_ms")
        if isinstance(duration_ms, bool) or not isinstance(duration_ms, int):
            return
        if duration_ms <= 0:
            return

        event_get = event.get
        clean_display = library.clean_display
        raw_artist = event_get("artist")
        if isinstance(raw_artist, str):
            artist = clean_display(raw_artist) or None
        else:
            artist = None
        raw_genre = event_get("genre")
        if isinstance(raw_genre, str):
            genre = clean_display(raw_genre) or None
        else:
            genre = None
        item_type = event_get("item_type")
        item_type_label = (
            item_type if isinstance(item_type, str) and item_type else "missing"
        )

        date_stats = self.date_stats
        stats = date_stats[date_iso]
        item_stats = self.date_item_stats[(date_iso, item_type_label)]
        artist_prov = event_get("artist_provenance")
        if (
            not isinstance(artist_prov, str)
            or artist_prov not in _OBSERVED_PROVENANCE_SET
        ):
            artist_prov = "unresolved" if artist is None else "library_exact"
        genre_prov = event_get("genre_provenance")
        if (
            not isinstance(genre_prov, str)
            or genre_prov not in _OBSERVED_PROVENANCE_SET
        ):
            genre_prov = "unresolved" if genre is None else "library_exact"
        events_key, ms_key = _PROV_ARTIST_KEYS[artist_prov]
        genre_events_key, genre_ms_key = _PROV_GENRE_KEYS[genre_prov]
        stats["total_events"] += 1
        stats["total_ms"] += duration_ms
        stats[events_key] += 1
        stats[ms_key] += duration_ms
        stats[genre_events_key] += 1
        stats[genre_ms_key] += duration_ms
        item_stats["total_events"] += 1
        item_stats["total_ms"] += duration_ms

        fields_sink = self.on_normalized_fields
        dict_sink = self.on_normalized_event
        buffer = self.normalized_buffer
        if artist is not None and genre is not None:
            self.grouped[(date_iso, artist, genre)] += duration_ms
            if buffer is not None or fields_sink is not None or dict_sink is not None:
                title = _clean_optional(event_get("title"))
                album = _clean_optional(event_get("album"))
                if buffer is not None:
                    buffer.append(
                        (
                            date_iso,
                            event_get("local_hour"),
                            title,
                            artist,
                            genre,
                            duration_ms,
                            event_get("playlist_id"),
                            event_get("playlist_title"),
                            album,
                        )
                    )
                elif fields_sink is not None:
                    fields_sink(
                        date_iso,
                        event_get("local_hour"),
                        event_get("playlist_id"),
                        event_get("playlist_title"),
                        title,
                        artist,
                        genre,
                        duration_ms,
                        album,
                    )
                else:
                    self._emit_normalized(
                        date_iso,
                        title,
                        artist,
                        genre,
                        duration_ms,
                        event,
                    )
            return

        if artist is None:
            stats["unknownArtist_events"] += 1
            stats["unknownArtist_ms"] += duration_ms
            item_stats["unknownArtist_events"] += 1
            item_stats["unknownArtist_ms"] += duration_ms
        if genre is None:
            stats["unknownGenre_events"] += 1
            stats["unknownGenre_ms"] += duration_ms
            item_stats["unknownGenre_events"] += 1
            item_stats["unknownGenre_ms"] += duration_ms
        stats["missingMetadata_events"] += 1
        stats["missingMetadata_ms"] += duration_ms
        item_stats["missingMetadata_events"] += 1
        item_stats["missingMetadata_ms"] += duration_ms

        title = _clean_optional(event_get("title"))
        album = _clean_optional(event_get("album"))
        row = event_get("row")
        if isinstance(row, bool) or not isinstance(row, int):
            self.grouped[(date_iso, artist, genre)] += duration_ms
            if buffer is not None:
                buffer.append(
                    (
                        date_iso,
                        event_get("local_hour"),
                        title,
                        artist,
                        genre,
                        duration_ms,
                        event_get("playlist_id"),
                        event_get("playlist_title"),
                        album,
                    )
                )
            elif fields_sink is not None:
                fields_sink(
                    date_iso,
                    event_get("local_hour"),
                    event_get("playlist_id"),
                    event_get("playlist_title"),
                    title,
                    artist,
                    genre,
                    duration_ms,
                    album,
                )
            elif dict_sink is not None:
                self._emit_normalized(
                    date_iso, title, artist, genre, duration_ms, event
                )
            return
        query = build_query(event)
        resolution = self.resolve_query(query)
        applied = apply_resolution(artist, genre, resolution)
        self.grouped[
            (date_iso, applied["effectiveArtist"], applied["effectiveGenre"])
        ] += duration_ms
        if buffer is not None:
            buffer.append(
                (
                    date_iso,
                    event_get("local_hour"),
                    title,
                    applied["effectiveArtist"],
                    applied["effectiveGenre"],
                    duration_ms,
                    event_get("playlist_id"),
                    event_get("playlist_title"),
                    album,
                )
            )
        elif fields_sink is not None:
            fields_sink(
                date_iso,
                event_get("local_hour"),
                event_get("playlist_id"),
                event_get("playlist_title"),
                title,
                applied["effectiveArtist"],
                applied["effectiveGenre"],
                duration_ms,
                album,
            )
        elif dict_sink is not None:
            self._emit_normalized(
                date_iso,
                title,
                applied["effectiveArtist"],
                applied["effectiveGenre"],
                duration_ms,
                event,
            )

        media_ms = event_get("media_duration_ms")
        media_duration_ms = (
            media_ms
            if isinstance(media_ms, int) and not isinstance(media_ms, bool)
            else None
        )
        observed = {
            "row": row,
            "date": date_iso,
            "utcDate": event_get("utc_date"),
            "title": title,
            "album": album,
            "artist": artist,
            "genre": genre,
            "reason": event_get("reason"),
            "duration_ms": duration_ms,
            "media_duration_ms": media_duration_ms,
            "item_type": item_type if isinstance(item_type, str) else None,
            "item_type_stratum": event_get("item_type_stratum"),
            "artist_provenance": artist_prov,
            "genre_provenance": genre_prov,
        }
        inferred = {
            "query": query,
            "status": resolution["status"],
            "artist": resolution["artist"],
            "genre": resolution["genre"],
            "recording_key": resolution["recording_key"],
            "reason": resolution["reason"],
            "evidence": resolution["evidence"],
            **applied,
        }
        self.rows[str(row)] = {
            "row": row,
            "date": date_iso,
            "observed": observed,
            "inferred": inferred,
        }




def _date_in_window(
    date_iso: str,
    *,
    start_date: str | None = None,
    end_date: str | None = None,
    exact_date: str | None = None,
) -> bool:
    if exact_date is not None:
        return date_iso == exact_date
    if start_date is not None and date_iso < start_date:
        return False
    if end_date is not None and date_iso > end_date:
        return False
    return True


def _summarize_inferred(entries: list[dict[str, Any]]) -> dict[str, Any]:
    def pair() -> dict[str, int]:
        return {"events": 0, "ms": 0}

    def add(target: dict[str, int], ms: int) -> None:
        target["events"] += 1
        target["ms"] += ms

    by_status = {status: pair() for status in STATUSES}
    by_reason: dict[str, dict[str, int]] = {}
    ambiguous_reasons: dict[str, dict[str, int]] = {}
    unresolved_reasons: dict[str, dict[str, int]] = {}
    inferred_artist: dict[str, Any] = {
        "probable": pair(),
        "ambiguous": pair(),
        "unresolved": pair(),
        "byBasis": {
            "exact_album": pair(),
            "edition_album": pair(),
            "missing_album": pair(),
            "album_metadata": pair(),
            "album_consensus": pair(),
            "title_history": pair(),
            "corroborated_album_conflict": pair(),
        },
    }
    filled_artist = pair()
    filled_genre = pair()
    filled_any = pair()
    remaining_artist = pair()
    remaining_genre = pair()
    remaining_missing = pair()
    recording_key_events = pair()
    confirmed_keys: set[str] = set()
    by_item_type: dict[str, dict[str, Any]] = {}

    for entry in entries:
        observed = entry["observed"]
        inferred = entry["inferred"]
        ms = int(observed["duration_ms"])
        status = inferred["status"]
        add(by_status[status], ms)
        add(by_reason.setdefault(inferred["reason"], pair()), ms)
        if status == "ambiguous":
            add(ambiguous_reasons.setdefault(inferred["reason"], pair()), ms)
        elif status == "unresolved":
            add(unresolved_reasons.setdefault(inferred["reason"], pair()), ms)
        evidence = inferred.get("evidence")
        if isinstance(evidence, list) and "inference:missing_artist" in evidence:
            if status == "probable":
                add(inferred_artist["probable"], ms)
                if "album:exact" in evidence:
                    add(inferred_artist["byBasis"]["exact_album"], ms)
                elif "album:edition_diff" in evidence:
                    add(inferred_artist["byBasis"]["edition_album"], ms)
                elif "album:missing" in evidence:
                    add(inferred_artist["byBasis"]["missing_album"], ms)
                elif "album:conflict_corroborated" in evidence:
                    add(inferred_artist["byBasis"]["corroborated_album_conflict"], ms)
                elif "album:container_details_exact" in evidence:
                    add(inferred_artist["byBasis"]["album_metadata"], ms)
                elif "album:consensus_exact" in evidence:
                    add(inferred_artist["byBasis"]["album_consensus"], ms)
                elif "title:history_exact" in evidence:
                    add(inferred_artist["byBasis"]["title_history"], ms)
            elif status == "ambiguous":
                add(inferred_artist["ambiguous"], ms)
            elif status == "unresolved":
                add(inferred_artist["unresolved"], ms)

        item_key = observed.get("item_type") or "missing"
        item_bucket = by_item_type.setdefault(
            item_key,
            {
                "queries": pair(),
                "byStatus": {name: pair() for name in STATUSES},
                "filledArtist": pair(),
                "filledGenre": pair(),
                "filledAny": pair(),
                "remainingMissingMetadata": pair(),
            },
        )
        add(item_bucket["queries"], ms)
        add(item_bucket["byStatus"][status], ms)

        if inferred.get("filledArtist") is not None:
            add(filled_artist, ms)
            add(item_bucket["filledArtist"], ms)
        if inferred.get("filledGenre") is not None:
            add(filled_genre, ms)
            add(item_bucket["filledGenre"], ms)
        if (
            inferred.get("filledArtist") is not None
            or inferred.get("filledGenre") is not None
        ):
            add(filled_any, ms)
            add(item_bucket["filledAny"], ms)

        if inferred.get("effectiveArtist") is None:
            add(remaining_artist, ms)
        if inferred.get("effectiveGenre") is None:
            add(remaining_genre, ms)
        if (
            inferred.get("effectiveArtist") is None
            or inferred.get("effectiveGenre") is None
        ):
            add(remaining_missing, ms)
            add(item_bucket["remainingMissingMetadata"], ms)

        key = inferred.get("recording_key")
        if isinstance(key, str) and key:
            add(recording_key_events, ms)
            if status == "confirmed":
                confirmed_keys.add(key)

    return {
        "queryCount": len(entries),
        "byStatus": by_status,
        "byReason": dict(sorted(by_reason.items())),
        "ambiguousReasons": dict(sorted(ambiguous_reasons.items())),
        "unresolvedReasons": dict(sorted(unresolved_reasons.items())),
        "inferredArtist": inferred_artist,
        "filledArtist": filled_artist,
        "filledGenre": filled_genre,
        "filledAny": filled_any,
        "remainingUnknownArtist": remaining_artist,
        "remainingUnknownGenre": remaining_genre,
        "remainingMissingMetadata": remaining_missing,
        "recordingKeyPresent": recording_key_events,
        "confirmedRecordingKeys": len(confirmed_keys),
        "byItemType": dict(sorted(by_item_type.items())),
    }


def _summarize_window(
    reconciler: Reconciler,
    *,
    start_date: str | None = None,
    end_date: str | None = None,
    exact_date: str | None = None,
) -> dict[str, Any]:
    observed_counter: Counter[str] = Counter()
    for date_iso, stats in reconciler.date_stats.items():
        if _date_in_window(
            date_iso,
            start_date=start_date,
            end_date=end_date,
            exact_date=exact_date,
        ):
            observed_counter.update(stats)

    entries = [
        entry
        for date_iso, entry in (
            (entry["date"], entry) for entry in reconciler.rows.values()
        )
        if _date_in_window(
            date_iso,
            start_date=start_date,
            end_date=end_date,
            exact_date=exact_date,
        )
    ]
    entries.sort(key=lambda item: item["row"])

    inferred = _summarize_inferred(entries)

    observed = {
        "total": _pair(observed_counter, "total"),
        "unknownArtist": _pair(observed_counter, "unknownArtist"),
        "unknownGenre": _pair(observed_counter, "unknownGenre"),
        "missingMetadata": _pair(observed_counter, "missingMetadata"),
        "provenance": {
            "artist": {
                name: _pair(observed_counter, f"prov_artist:{name}")
                for name in OBSERVED_PROVENANCE
            },
            "genre": {
                name: _pair(observed_counter, f"prov_genre:{name}")
                for name in OBSERVED_PROVENANCE
            },
        },
    }

    item_totals: dict[str, dict[str, Any]] = {}
    for (date_iso, item_type), stats in reconciler.date_item_stats.items():
        if not _date_in_window(
            date_iso,
            start_date=start_date,
            end_date=end_date,
            exact_date=exact_date,
        ):
            continue
        bucket = item_totals.setdefault(
            item_type,
            {
                "total": pair_zero(),
                "missingMetadata": pair_zero(),
            },
        )
        for key in ("total", "missingMetadata"):
            part = _pair(stats, key)
            bucket[key]["events"] += part["events"]
            bucket[key]["ms"] += part["ms"]
    for item_type, inferred_bucket in inferred["byItemType"].items():
        target = item_totals.setdefault(
            item_type, {"total": pair_zero(), "missingMetadata": pair_zero()}
        )
        target["inferred"] = inferred_bucket
    by_item_type = {
        item_type: {
            "total": bucket["total"],
            "missingMetadata": bucket["missingMetadata"],
            "inferred": bucket.get(
                "inferred",
                {
                    "queries": pair_zero(),
                    "byStatus": {name: pair_zero() for name in STATUSES},
                    "filledArtist": pair_zero(),
                    "filledGenre": pair_zero(),
                    "filledAny": pair_zero(),
                    "remainingMissingMetadata": pair_zero(),
                },
            ),
        }
        for item_type, bucket in sorted(item_totals.items())
    }

    return {
        "observed": observed,
        "inferred": inferred,
        "byItemType": by_item_type,
    }


def _original_window(report: dict[str, Any], window_name: str) -> dict[str, Any]:
    attribution = report.get("attributionStats", {})
    window = attribution.get(window_name, {})
    total = window.get("total", {})
    unknown = window.get("unknown", {})
    artist = unknown.get("artist", {})
    genre = unknown.get("genre", {})
    return {
        "total": {"events": int(total.get("events", 0)), "ms": int(total.get("ms", 0))},
        "unknownArtist": {
            "events": int(artist.get("events", 0)),
            "ms": int(artist.get("ms", 0)),
        },
        "unknownGenre": {
            "events": int(genre.get("events", 0)),
            "ms": int(genre.get("ms", 0)),
        },
    }


def _candidate_source_summary(candidates: list[dict[str, Any]]) -> dict[str, Any]:
    sources: Counter[str] = Counter()
    isrc_count = 0
    catalog_count = 0
    for candidate in candidates:
        if not isinstance(candidate, dict):
            continue
        source = candidate.get("source")
        if isinstance(source, str) and source:
            sources[source] += 1
        else:
            sources["unspecified"] += 1
        isrc = candidate.get("isrc")
        if isinstance(isrc, str) and isrc:
            isrc_count += 1
        catalog_id = candidate.get("catalog_id")
        if isinstance(catalog_id, str) and catalog_id:
            catalog_count += 1
    return {
        "candidateCount": len(candidates),
        "candidateSources": dict(sorted(sources.items())),
        "candidatesWithIsrc": isrc_count,
        "candidatesWithCatalogId": catalog_count,
    }


def build_document(
    reconciler: Reconciler,
    report: dict[str, Any],
    candidates: list[dict[str, Any]],
    album_metadata: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    end_date = report.get("endDate")
    if not isinstance(end_date, str) or not end_date:
        raise ReconciliationError("Dashboard report has no endDate")
    start_30 = (
        dt.date.fromisoformat(end_date) - dt.timedelta(days=29)
    ).isoformat()

    all_time = _summarize_window(reconciler)
    last_30 = _summarize_window(
        reconciler, start_date=start_30, end_date=end_date
    )
    oct28 = _summarize_window(reconciler, exact_date=reconciler.oct28_date)

    original_all = _original_window(report, "allTime")
    original_30 = _original_window(report, "last30Days")

    conservation = {
        "allTimeTotalMatchesDashboardIncluded": (
            all_time["observed"]["total"]["events"]
            == int(report.get("includedRows", -1))
            and all_time["observed"]["total"]["ms"]
            == int(report.get("includedMs", -1))
        ),
        "allTimeMatchesOriginalAttribution": (
            all_time["observed"]["total"] == original_all["total"]
            and all_time["observed"]["unknownArtist"]
            == original_all["unknownArtist"]
            and all_time["observed"]["unknownGenre"]
            == original_all["unknownGenre"]
        ),
        "last30DaysMatchesOriginalAttribution": (
            last_30["observed"]["total"] == original_30["total"]
            and last_30["observed"]["unknownArtist"]
            == original_30["unknownArtist"]
            and last_30["observed"]["unknownGenre"]
            == original_30["unknownGenre"]
        ),
        "allTimeUnknownArtistMatches": (
            all_time["observed"]["unknownArtist"]
            == original_all["unknownArtist"]
        ),
        "allTimeUnknownGenreMatches": (
            all_time["observed"]["unknownGenre"] == original_all["unknownGenre"]
        ),
        "last30DaysUnknownArtistMatches": (
            last_30["observed"]["unknownArtist"]
            == original_30["unknownArtist"]
        ),
        "last30DaysUnknownGenreMatches": (
            last_30["observed"]["unknownGenre"] == original_30["unknownGenre"]
        ),
    }
    conservation["preserved"] = all(conservation.values())

    candidate_summary = _candidate_source_summary(candidates)
    provenance = {
        **candidate_summary,
        **_album_metadata_summary(album_metadata),
        "observedArtistProvenance": all_time["observed"]["provenance"]["artist"],
        "observedGenreProvenance": all_time["observed"]["provenance"]["genre"],
        "queryItemTypes": all_time["inferred"]["byItemType"],
        "resolverStatuses": all_time["inferred"]["byStatus"],
        "resolverReasons": all_time["inferred"]["byReason"],
        "inferredArtist": all_time["inferred"]["inferredArtist"],
        "ambiguousReasons": all_time["inferred"]["ambiguousReasons"],
        "unresolvedReasons": all_time["inferred"]["unresolvedReasons"],
    }

    return {
        "schemaVersion": SCHEMA_VERSION,
        "mode": "offline-reconciliation",
        "endDate": end_date,
        "oct28Date": reconciler.oct28_date,
        "observed": {
            "includedRows": int(report.get("includedRows", 0)),
            "includedMs": int(report.get("includedMs", 0)),
            "groupedRows": int(report.get("groupedRows", 0)),
            "distinctDates": int(report.get("distinctDates", 0)),
            "endDate": end_date,
            "last30DaysWindow": {"startDate": start_30, "endDate": end_date},
            "originalTotals": {
                "allTime": original_all,
                "last30Days": original_30,
            },
            "conservation": conservation,
        },
        "inferred": {
            "totalQueries": len(reconciler.rows),
            "allTime": all_time["inferred"],
            "last30Days": last_30["inferred"],
            "oct28": oct28["inferred"],
        },
        "coverage": {
            "allTime": {
                "window": {"kind": "allTime", "endDate": end_date},
                "observed": all_time["observed"],
                "inferred": all_time["inferred"],
                "byItemType": all_time["byItemType"],
            },
            "last30Days": {
                "window": {
                    "kind": "last30Days",
                    "startDate": start_30,
                    "endDate": end_date,
                },
                "observed": last_30["observed"],
                "inferred": last_30["inferred"],
                "byItemType": last_30["byItemType"],
            },
            "oct28": {
                "window": {
                    "kind": "date",
                    "date": reconciler.oct28_date,
                },
                "observed": oct28["observed"],
                "inferred": oct28["inferred"],
                "byItemType": oct28["byItemType"],
            },
        },
        "provenance": provenance,
        "overlay": {
            "schemaVersion": SCHEMA_VERSION,
            "rowIndex": (
                "0-based Play Activity CSV data-row ordinal (header excluded); "
                "aligns with events.Event.row"
            ),
            "observedInferredBoundary": (
                "observed contains dashboard event facts and final attribution "
                "only; inferred contains the resolver query/result, evidence, and "
                "missing-field-only fills. Observed fields and original totals "
                "are never mutated; known observed fields are never overwritten."
            ),
            "rows": dict(sorted(reconciler.rows.items(), key=lambda item: int(item[0]))),
        },
    }


write_json_atomic = dashboard.write_json_atomic


def _resolve_file_digest(
    path: Path, label: str, file_hashes: Mapping[Any, Any]
) -> tuple[int, str] | None:
    value = None
    found = False
    for key in (label, str(path), path, path.name):
        try:
            if key in file_hashes:
                value = file_hashes[key]
                found = True
                break
        except TypeError:
            continue
    if not found:
        return None
    size: int | None = None
    digest: str | None = None
    if isinstance(value, Mapping):
        candidate = (
            value.get("sha256")
            or value.get("digest")
            or value.get("hash")
            or value.get("hex")
        )
        if isinstance(candidate, bytes):
            candidate = candidate.decode("ascii", "ignore")
        if isinstance(candidate, str):
            digest = candidate.strip().lower()
        raw_size = value.get("size")
        if isinstance(raw_size, int) and not isinstance(raw_size, bool):
            size = raw_size
    elif isinstance(value, (tuple, list)):
        for item in value:
            if isinstance(item, int) and not isinstance(item, bool):
                if size is None:
                    size = item
                continue
            if isinstance(item, bytes):
                item = item.decode("ascii", "ignore")
            if isinstance(item, str):
                text = item.strip().lower()
                if len(text) == 64 and all(c in "0123456789abcdef" for c in text):
                    digest = text
                elif text.startswith("stat:") and text[5:].isdigit():
                    digest = text[5:]
                elif text.isdigit() and size is not None and digest is None:
                    digest = text
                elif text.isdigit() and size is None:
                    size = int(text)
    else:
        if isinstance(value, bytes):
            value = value.decode("ascii", "ignore")
        if isinstance(value, str):
            text = value.strip().lower()
            if len(text) == 64 and all(c in "0123456789abcdef" for c in text):
                digest = text
            elif text.startswith("stat:") and text[5:].isdigit():
                digest = text[5:]
    if digest is None:
        return None
    if size is None:
        try:
            size = path.stat().st_size
        except OSError:
            return None
    return size, digest


def _fingerprint_inputs_with_file_hashes(
    inputs: list[tuple[str, Any]],
    file_hashes: Mapping[Any, Any],
) -> str | None:
    digest = hashlib.sha256()
    digest.update(
        f"export-cache-inputs-v{export_cache.CACHE_SCHEMA_VERSION}\x00".encode()
    )
    for label, raw_path in inputs:
        digest.update(f"{label}\x00".encode())
        if raw_path is None:
            digest.update(b"none\x00")
            continue
        path = Path(raw_path)
        try:
            is_file = path.is_file()
        except OSError:
            is_file = False
        if not is_file:
            digest.update(b"missing\x00")
            continue
        resolved = _resolve_file_digest(path, label, file_hashes)
        if resolved is None:
            return None
        size, file_digest = resolved
        if file_digest.startswith("stat:"):
            file_digest = file_digest[5:]
        digest.update(f"file\x00{size}\x00{file_digest}\x00".encode())
    return digest.hexdigest()


def dashboard_completion_stats(payload: Any) -> dict[str, Any]:
    is_mapping = isinstance(payload, Mapping)
    rows = payload.get("rows") if is_mapping else None
    rows = rows if isinstance(rows, list) else []
    row_dates: set[str] = set()
    artists: set[str] = set()
    total_milliseconds = 0
    start_date: str | None = None
    for row in rows:
        if type(row) is not dict and not isinstance(row, Mapping):
            continue
        date_iso = row.get("date")
        if type(date_iso) is str and date_iso:
            row_dates.add(date_iso)
            if start_date is None or date_iso < start_date:
                start_date = date_iso
        artist = row.get("artist")
        if type(artist) is str and artist:
            artists.add(artist)
        milliseconds = row.get("milliseconds")
        if type(milliseconds) is int:
            total_milliseconds += milliseconds
    end_date = payload.get("endDate") if is_mapping else None
    if type(end_date) is not str or not end_date:
        end_date = max(row_dates) if row_dates else None
    return {
        "totalMilliseconds": int(total_milliseconds),
        "distinctArtists": len(artists),
        "distinctDays": len(row_dates),
        "startDate": start_date,
        "endDate": end_date,
    }


def _compute_cache_key(
    component: str,
    version: int,
    *,
    inputs: list[tuple[str, Any]],
    options: dict[str, Any],
    modules: list[Any],
    file_hashes: Any | None,
) -> str:
    if isinstance(file_hashes, Mapping):
        input_fingerprint = _fingerprint_inputs_with_file_hashes(inputs, file_hashes)
        canonical_options = getattr(export_cache, "_canonical_options", None)
        if input_fingerprint is not None and callable(canonical_options):
            key_digest = hashlib.sha256()
            key_digest.update(
                (
                    f"export-cache-key-v{export_cache.CACHE_SCHEMA_VERSION}\x00"
                    f"{component}\x00{int(version)}\x00"
                ).encode()
            )
            key_digest.update(input_fingerprint.encode("ascii"))
            key_digest.update(b"\x00")
            key_digest.update(export_cache.code_fingerprint(modules).encode("ascii"))
            key_digest.update(b"\x00")
            key_digest.update(canonical_options(options))
            return key_digest.hexdigest()
    return export_cache.compute_key(
        component,
        version,
        inputs=inputs,
        options=options,
        modules=modules,
    )


def run_reconciliation(
    input_path: str | os.PathLike[str] = DEFAULT_INPUT,
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    music_library_path: str | os.PathLike[str] | None = None,
    itunes_cache: str | os.PathLike[str] | None = None,
    oct28_date: str = OCT28_DATE,
    dashboard_output_path: str | os.PathLike[str] | None = None,
    dashboard_report_path: str | os.PathLike[str] | None = None,
    auto_supplements: bool = False,
    infer_missing_artist: bool = True,
    infer_missing_genre: bool = True,
    days_output_path: str | os.PathLike[str] | None = None,
    database_output_path: str | os.PathLike[str] | None = None,
    progress_callback: Callable[..., None] | None = None,
    tracks: list[Any] | None = None,
    activity_rows: Any | None = None,
    file_hashes: Any | None = None,
    daily_tracks_df: Any | None = None,
    shared_sources: Any | None = None,
    keep_database_open: bool = False,
    return_cached_document: bool = True,
    write_json_reports: bool = True,
) -> dict[str, Any]:
    if auto_supplements:
        music_library_path, itunes_cache = discover_supplemental_paths(
            music_library_path, itunes_cache
        )
    if dashboard_output_path is None:
        if dashboard_report_path is not None:
            raise ReconciliationError("--dashboard-report requires --dashboard-output")
        if days_output_path is not None:
            raise ReconciliationError("--days-output requires --dashboard-output")
        if database_output_path is not None:
            raise ReconciliationError("--duckdb-output requires --dashboard-output")
    database_destination: Path | None = None
    if dashboard_output_path is not None:
        database_destination = (
            Path(database_output_path)
            if database_output_path is not None
            else Path(dashboard_output_path).with_name(SNAPSHOT_FILENAME)
        )
    cache_version = 2
    cache_key: str | None = None
    cache_names: list[str] = []
    cache_destinations: dict[str, str | os.PathLike[str]] = {}
    try:
        if export_cache.cache_enabled():
            activity_dir = dashboard.locate_activity_dir(input_path)
            inputs: list[tuple[str, Any]] = [
                ("play_activity", activity_dir / library.PLAY_ACTIVITY_CSV),
                ("tracks", activity_dir / library.TRACKS_ZIP),
                ("playlists", activity_dir / library.PLAYLISTS_ZIP),
                ("daily_tracks", activity_dir / library.DAILY_TRACKS_CSV),
            ]
            if music_library_path is not None:
                inputs.append(("music_library", music_library_path))
            if itunes_cache is not None:
                inputs.append(("itunes_cache", itunes_cache))
            modules: list[Any] = [
                sys.modules[__name__],
                dashboard,
                library,
                music_metadata,
                _module_identity("amstats.storage.duckdb_snapshot"),
                reconcile_dashboard,
                _module_identity("amstats.import_pipeline"),
                _module_identity("amstats.storage.duckdb_songs"),
                _module_identity("amstats.storage.duckdb_library"),
                _module_identity("amstats.storage.duckdb_library_details"),
                _module_identity("amstats.storage.duckdb_bulk"),
                _module_identity("amstats.storage.staged_reports"),
            ]
            for module_name in (
                "amstats.ingestion.recording_sources",
                "amstats.identity.recording_identity",
                "amstats.ingestion.itunes_metadata",
            ):
                modules.append(_module_identity(module_name))
            cache_key = _compute_cache_key(
                "reconcile",
                cache_version,
                inputs=inputs,
                options={
                    "oct28_date": oct28_date,
                    "infer_missing_artist": bool(infer_missing_artist),
                    "infer_missing_genre": bool(infer_missing_genre),
                    "has_music_library": music_library_path is not None,
                    "has_itunes_cache": itunes_cache is not None,
                    "keep_database_open": bool(keep_database_open),
                },
                modules=modules,
                file_hashes=file_hashes,
            )
            cache_names = ["reconciliation"]
            if dashboard_output_path is not None:
                cache_names.extend(["dashboard", "report"])
                if database_destination is not None:
                    cache_names.append("duckdb")
                    cache_destinations["duckdb"] = database_destination
            if days_output_path is not None:
                cache_names.append("days")
            fast_summary_only = (
                not return_cached_document
                and not write_json_reports
                and dashboard_output_path is not None
                and days_output_path is None
            )
            if fast_summary_only:
                cached_summary: dict[str, Any] = {}
                cached_fast = export_cache.restore_cached_files(
                    "reconcile",
                    cache_version,
                    cache_key,
                    cache_names,
                    cache_destinations,
                    skip_names=("reconciliation", "dashboard", "report"),
                    summary_out=cached_summary,
                )
                if cached_fast is not None and type(
                    cached_summary.get("totalMilliseconds")
                ) is int:
                    result_fast: dict[str, Any] = {
                        "document": None,
                        "outputPath": Path(output_path),
                        "dashboard": None,
                        "dashboardSummary": None,
                        "completionStats": cached_summary,
                    }
                    if database_destination is not None:
                        result_fast["duckdbOutputPath"] = database_destination
                    _notify_progress(progress_callback, 0, None)
                    return result_fast
            cached = export_cache.restore_cached_files(
                "reconcile",
                cache_version,
                cache_key,
                cache_names,
                cache_destinations,
            )
            if cached is not None:
                export_cache.write_atomic_bytes(output_path, cached["reconciliation"])
                document_cached = (
                    json.loads(cached["reconciliation"].decode("utf-8"))
                    if return_cached_document
                    else None
                )
                result_cached: dict[str, Any] = {
                    "document": document_cached,
                    "outputPath": Path(output_path),
                }
                if dashboard_output_path is not None:
                    dashboard_payload_cached = json.loads(cached["dashboard"].decode("utf-8"))
                    cache_report_path = (
                        Path(dashboard_report_path)
                        if dashboard_report_path is not None
                        else dashboard.report_path_for(dashboard_output_path)
                    )
                    result_cached.update(
                        {
                            "dashboard": dashboard_payload_cached,
                            "dashboardSummary": json.loads(cached["report"].decode("utf-8")),
                        }
                    )
                    if write_json_reports:
                        export_cache.write_atomic_bytes(
                            dashboard_output_path, cached["dashboard"]
                        )
                        export_cache.write_atomic_bytes(
                            cache_report_path, cached["report"]
                        )
                        result_cached.update(
                            {
                                "dashboardOutputPath": Path(dashboard_output_path),
                                "dashboardReportPath": cache_report_path,
                            }
                        )
                if days_output_path is not None and write_json_reports:
                    export_cache.write_atomic_bytes(days_output_path, cached["days"])
                if database_destination is not None:
                    result_cached["duckdbOutputPath"] = database_destination
                _notify_progress(progress_callback, 0, None)
                return result_cached
    except export_cache.CacheError:
        cache_key = None
    except (ImportError, NameError):
        cache_key = None
    builder = None
    daily_executor = None
    daily_future = None
    try:
        if shared_sources is not None:
            if tracks is None:
                tracks = shared_sources.tracks()
            if activity_rows is None:
                activity_rows = shared_sources.play_activity()
            if daily_tracks_df is None:
                daily_tracks_df = shared_sources.daily_tracks()
        candidate_kwargs: dict[str, Any] = {}
        if tracks is not None:
            candidate_kwargs["tracks"] = tracks
        if activity_rows is not None:
            candidate_kwargs["activity_rows"] = activity_rows
        if file_hashes is not None:
            candidate_kwargs["file_hashes"] = file_hashes
        if daily_tracks_df is not None:
            candidate_kwargs["daily_tracks_df"] = daily_tracks_df
        if candidate_kwargs:
            candidates = load_candidates(Path(input_path), **candidate_kwargs)
        else:
            candidates = load_candidates(Path(input_path))
        if music_library_path is not None or itunes_cache is not None:
            candidates = candidates + load_supplemental(
                music_library_path=music_library_path,
                itunes_cache=itunes_cache,
            )
        if shared_sources is not None and hasattr(shared_sources, "set_candidates"):
            shared_sources.set_candidates(candidates)
        album_kwargs: dict[str, Any] = {}
        if tracks is not None:
            album_kwargs["tracks"] = tracks
        if activity_rows is not None:
            album_kwargs["activity_rows"] = activity_rows
        if file_hashes is not None:
            album_kwargs["file_hashes"] = file_hashes
        album_metadata = (
            load_album_metadata(Path(input_path), **album_kwargs)
            if album_kwargs
            else load_album_metadata(Path(input_path))
        )
        resolver = make_resolver(
            candidates,
            infer_missing_artist=infer_missing_artist,
            infer_missing_genre=infer_missing_genre,
            album_metadata=album_metadata,
        )
        reconciler = Reconciler(resolver, oct28_date=oct28_date)
        snapshot_needed = (
            database_destination is not None or days_output_path is not None
        )
        snapshot_module = _duckdb_snapshot() if snapshot_needed else None
        if database_destination is not None:
            assert snapshot_module is not None
            builder = snapshot_module.SnapshotDatabase(
                database_destination,
                defer_close=bool(keep_database_open),
                single_transaction=bool(keep_database_open),
            )
            if hasattr(builder, "normalized_buffer"):
                reconciler.normalized_buffer = builder.normalized_buffer
            else:
                reconciler.on_normalized_fields = builder.add_normalized_event
        days_grouped: dict[str, dict[tuple[Any, ...], int]] | None = (
            {} if snapshot_needed else None
        )
        analyze_kwargs: dict[str, Any] = {}
        if tracks is not None:
            analyze_kwargs["tracks"] = tracks
        if activity_rows is not None:
            analyze_kwargs["activity_rows"] = activity_rows
        if file_hashes is not None:
            analyze_kwargs["file_hashes"] = file_hashes
        if daily_tracks_df is not None:
            analyze_kwargs["daily_tracks_df"] = daily_tracks_df
        if snapshot_module is None and (days_grouped is not None or builder is not None):
            snapshot_module = _duckdb_snapshot()
        if snapshot_module is not None and (
            days_grouped is not None or builder is not None
        ):
            from concurrent.futures import ThreadPoolExecutor

            activity_dir = dashboard.locate_activity_dir(input_path)
            daily_kwargs: dict[str, Any] = {}
            if daily_tracks_df is not None:
                daily_kwargs["daily_tracks_df"] = daily_tracks_df
            daily_executor = ThreadPoolExecutor(max_workers=1)
            daily_future = daily_executor.submit(
                snapshot_module.load_daily_tracks_records,
                activity_dir / library.DAILY_TRACKS_CSV,
                **daily_kwargs,
            )
        _payload, dashboard_report = dashboard.analyze_export(
            input_path,
            music_library_path=music_library_path,
            itunes_cache=itunes_cache,
            event_callback=reconciler.on_event,
            days_grouped=days_grouped,
            progress_callback=progress_callback,
            **analyze_kwargs,
        )
        document = build_document(
            reconciler, dashboard_report, candidates, album_metadata=album_metadata
        )
        outputs: list[tuple[str | os.PathLike[str], dict[str, Any]]] = [
            (output_path, document)
        ]
        dashboard_payload: dict[str, Any] | None = None
        summary: dict[str, Any] | None = None
        dashboard_index = -1
        report_index = -1
        if dashboard_output_path is not None:
            try:
                dashboard_payload = reconcile_dashboard.build_dashboard_payload(
                    reconciler, dashboard_report
                )
                reconcile_dashboard.validate_dashboard_payload(dashboard_payload)
            except ValueError as exc:
                raise ReconciliationError("Invalid reconciled dashboard payload") from exc
            summary = reconcile_dashboard.build_provenance_summary(
                dashboard_payload, reconciler, dashboard_report, document
            )
            if not summary["conservation"]["preserved"]:
                raise ReconciliationError("Reconciled dashboard conservation failed")
            cache_report_path = (
                Path(dashboard_report_path)
                if dashboard_report_path is not None
                else dashboard.report_path_for(dashboard_output_path)
            )
            if write_json_reports:
                outputs.append((dashboard_output_path, dashboard_payload))
                outputs.append((cache_report_path, summary))
        daily_records = None
        daily_stats = None
        daily_coverage = None
        if daily_future is not None:
            try:
                daily_records, daily_stats, daily_coverage = daily_future.result()
            finally:
                if daily_executor is not None:
                    daily_executor.shutdown(wait=True)
                daily_executor = None
                daily_future = None
        elif days_grouped is not None or builder is not None:
            assert snapshot_module is not None
            activity_dir = dashboard.locate_activity_dir(input_path)
            daily_kwargs = {}
            if daily_tracks_df is not None:
                daily_kwargs["daily_tracks_df"] = daily_tracks_df
            daily_records, daily_stats, daily_coverage = (
                snapshot_module.load_daily_tracks_records(
                    activity_dir / library.DAILY_TRACKS_CSV,
                    **daily_kwargs,
                )
            )
        day_payload: dict[str, Any] | None = None
        if days_grouped is not None:
            for entry in reconciler.rows.values():
                observed, inferred = entry["observed"], entry["inferred"]
                artist, genre = inferred["effectiveArtist"], inferred["effectiveGenre"]
                item_type = observed.get("item_type")
                if artist is not None:
                    new_reason = None
                elif item_type == "AGGREGATE_NON_CATALOG_PLAY_TIME":
                    new_reason = "non_catalog_aggregate"
                elif item_type == "STREAM":
                    new_reason = "radio_stream"
                else:
                    new_reason = observed["reason"]
                if (artist, genre, new_reason) == (
                    observed["artist"],
                    observed["genre"],
                    observed["reason"],
                ):
                    continue
                bucket = days_grouped[observed["date"]]
                old = (
                    observed["title"], observed["album"], observed["artist"],
                    observed["genre"], observed["reason"],
                )
                new = (
                    observed["title"], observed["album"], artist, genre,
                    new_reason,
                )
                ms = observed["duration_ms"]
                if bucket.get(old, 0) < ms:
                    raise ReconciliationError("Day reconciliation did not match observed events")
                bucket[old] -= ms
                if not bucket[old]:
                    del bucket[old]
                bucket[new] = bucket.get(new, 0) + ms
            day_payload = dashboard.build_days_payload(
                days_grouped,
                snapshot_module.counts_by_key(daily_records or []),
                daily_stats,
            )
            if days_output_path is not None and write_json_reports:
                outputs.append((days_output_path, day_payload))
        if builder is not None:
            builder.add_daily_tracks(
                daily_records or [],
                daily_stats,
                daily_coverage,
            )
            if day_payload is not None:
                builder.add_day_detail(day_payload)
            if keep_database_open:
                builder.finish_writes()
            else:
                builder.close()
        destinations = dashboard.write_json_outputs_atomic(outputs)
        destination = destinations[0]
        result: dict[str, Any] = {"document": document, "outputPath": destination}
        if dashboard_payload is not None and summary is not None:
            result.update(
                {
                    "dashboard": dashboard_payload,
                    "dashboardSummary": summary,
                }
            )
            if write_json_reports:
                result.update(
                    {
                        "dashboardOutputPath": Path(dashboard_output_path),
                        "dashboardReportPath": cache_report_path,
                    }
                )
        def _json_bytes(payload: dict[str, Any]) -> bytes:
            return (
                json.dumps(
                    payload,
                    ensure_ascii=True,
                    separators=(",", ":"),
                    check_circular=False,
                )
                + "\n"
            ).encode("utf-8")

        cache_outputs_bytes: dict[str, bytes] = {
            "reconciliation": _json_bytes(document),
        }
        if dashboard_output_path is not None and dashboard_payload is not None:
            cache_outputs_bytes["dashboard"] = _json_bytes(dashboard_payload)
        if dashboard_output_path is not None and summary is not None:
            cache_outputs_bytes["report"] = _json_bytes(summary)
        if days_output_path is not None and day_payload is not None:
            cache_outputs_bytes["days"] = _json_bytes(day_payload)
        cache_source_paths: dict[str, str | os.PathLike[str]] = {}
        if database_destination is not None:
            cache_source_paths["duckdb"] = database_destination

        cache_summary = (
            dashboard_completion_stats(dashboard_payload)
            if dashboard_output_path is not None and dashboard_payload is not None
            else None
        )

        def _store_cache() -> None:
            if cache_key is None:
                return
            try:
                export_cache.store_cached(
                    "reconcile",
                    cache_version,
                    cache_key,
                    cache_outputs_bytes,
                    source_paths=cache_source_paths,
                    summary=cache_summary,
                )
            except (OSError, KeyError, TypeError, ValueError):
                pass

        if builder is not None:
            if keep_database_open:
                result["duckdbOutputPath"] = database_destination
                result["_snapshot_builder"] = builder
                if cache_key is not None:
                    result["_finalize_cache"] = _store_cache
                builder = None
                return result
            builder.publish()
            builder = None
            result["duckdbOutputPath"] = database_destination
        _store_cache()
        return result
    except BaseException:
        if daily_future is not None:
            try:
                daily_future.result()
            except Exception:
                pass
        if daily_executor is not None:
            daily_executor.shutdown(wait=True)
        if builder is not None:
            builder.abort()
        raise




def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Offline recording reconciliation over dashboard final attribution "
            "(private output; aggregate stdout only)."
        )
    )
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    parser.add_argument("--days-output", default=None, metavar="PATH")
    parser.add_argument("--music-library", default=None, metavar="PATH")
    parser.add_argument("--itunes-cache", default=None, metavar="PATH")
    parser.add_argument(
        "--auto-supplements",
        action="store_true",
        help=(
            "Auto-detect existing local supplemental caches at "
            f"{DEFAULT_MUSIC_LIBRARY} and {DEFAULT_ITUNES_CACHE}; "
            "absent or invalid caches are skipped."
        ),
    )
    parser.add_argument(
        "--no-infer-artist",
        dest="infer_missing_artist",
        action="store_false",
        default=True,
        help=(
            "Disable the conservative probable-only missing-artist "
            "inference tier (strict metadata-only resolution only)."
        ),
    )
    parser.add_argument(
        "--dashboard-output",
        nargs="?",
        const=reconcile_dashboard.DEFAULT_OUTPUT,
        default=None,
        metavar="PATH",
        help=(
            "Opt-in path for the reconciled schemaVersion 1 dashboard JSON "
            "(default when flag is given without PATH: "
            f"{reconcile_dashboard.DEFAULT_OUTPUT})"
        ),
    )
    parser.add_argument(
        "--dashboard-report",
        default=None,
        metavar="PATH",
        help=(
            "Private aggregate provenance sidecar for --dashboard-output "
            "(default: <dashboard-output>-report.json next to it)"
        ),
    )
    parser.add_argument(
        "--duckdb-output",
        default=None,
        metavar="PATH",
        help=(
            "Private versioned DuckDB snapshot path written with --dashboard-output "
            "(default: listening.duckdb next to the dashboard output)"
        ),
    )
    return parser


def format_summary(result: dict[str, Any]) -> str:
    document = result["document"]
    observed = document["observed"]
    all_inferred = document["inferred"]["allTime"]
    oct28 = document["coverage"]["oct28"]

    def statuses(block: dict[str, Any]) -> str:
        return " ".join(
            f"{status}={block['byStatus'][status]['events']}"
            for status in STATUSES
        )

    summary = (
        "reconciliation: "
        f"events={observed['includedRows']} "
        f"ms={observed['includedMs']} "
        f"queries={all_inferred['queryCount']} "
        f"{statuses(all_inferred)} "
        f"filled_artist_events={all_inferred['filledArtist']['events']} "
        f"inferred_artist_events={all_inferred['inferredArtist']['probable']['events']} "
        f"inferred_artist_ms={all_inferred['inferredArtist']['probable']['ms']} "
        f"inferred_album_metadata_events={all_inferred['inferredArtist']['byBasis']['album_metadata']['events']} "
        f"inferred_album_metadata_ms={all_inferred['inferredArtist']['byBasis']['album_metadata']['ms']} "
        f"inferred_album_consensus_events={all_inferred['inferredArtist']['byBasis']['album_consensus']['events']} "
        f"inferred_album_consensus_ms={all_inferred['inferredArtist']['byBasis']['album_consensus']['ms']} "
        f"inferred_title_history_events={all_inferred['inferredArtist']['byBasis']['title_history']['events']} "
        f"inferred_title_history_ms={all_inferred['inferredArtist']['byBasis']['title_history']['ms']} "
        f"filled_genre_events={all_inferred['filledGenre']['events']} "
        f"filled_any_ms={all_inferred['filledAny']['ms']} "
        f"oct28_events={oct28['observed']['total']['events']} "
        f"oct28_ms={oct28['observed']['total']['ms']} "
        f"oct28_queries={oct28['inferred']['queryCount']} "
        f"preserved={observed['conservation']['preserved']} "
        f"output={result['outputPath']}"
    )
    dashboard_summary = result.get("dashboardSummary")
    if dashboard_summary is not None:
        conservation = dashboard_summary["conservation"]
        fills = dashboard_summary["fills"]
        overlay = dashboard_summary["overlay"]
        summary += (
            " reconciled_dashboard: "
            f"rows={conservation['rowsAfter']} "
            f"ms={dashboard_summary['totals']['after']['ms']} "
            f"rows_changed={dashboard_summary['rowsChanged']} "
            f"filled_events={fills['events']} "
            f"filled_artist_events={fills['artist']['events']} "
            f"filled_genre_events={fills['genre']['events']} "
            f"filled_ms={fills['ms']} "
            f"inferred_artist_events={overlay['inferredArtist']['probable']['events']} "
            f"inferred_artist_ms={overlay['inferredArtist']['probable']['ms']} "
            f"inferred_exact_album_events={overlay['inferredArtist']['byBasis']['exact_album']['events']} "
            f"inferred_edition_album_events={overlay['inferredArtist']['byBasis']['edition_album']['events']} "
            f"inferred_album_metadata_events={overlay['inferredArtist']['byBasis']['album_metadata']['events']} "
            f"inferred_album_consensus_events={overlay['inferredArtist']['byBasis']['album_consensus']['events']} "
            f"inferred_title_history_events={overlay['inferredArtist']['byBasis']['title_history']['events']} "
            f"unassigned_artist_ms={dashboard_summary['unassignedArtist']['after']['ms']} "
            f"per_date_preserved={conservation['perDateTotalsMatch']}"
        )
        if result.get("dashboardOutputPath") is not None:
            summary += f" dashboard_output={result['dashboardOutputPath']}"
        if result.get("dashboardReportPath") is not None:
            summary += f" dashboard_report={result['dashboardReportPath']}"
    database_output = result.get("duckdbOutputPath")
    if database_output is not None:
        summary += f" duckdb_output={database_output}"
    return summary


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        result = run_reconciliation(
            args.input,
            args.output,
            music_library_path=args.music_library,
            itunes_cache=args.itunes_cache,
            dashboard_output_path=args.dashboard_output,
            dashboard_report_path=args.dashboard_report,
            auto_supplements=args.auto_supplements,
            infer_missing_artist=args.infer_missing_artist,
            days_output_path=args.days_output,
            database_output_path=args.duckdb_output,
        )
    except (ReconciliationError, dashboard.DashboardError) as exc:
        print(f"reconciliation failed: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:
        print(f"reconciliation failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2
    print(format_summary(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
