#!/usr/bin/env python3
"""Offline catalog metadata adapter over the opt-in Apple Music cache.

This module is read-only and strictly offline: it never imports network
clients for use, never calls HTTP, and never reads credentials. It reuses
``analysis/enrichment.py`` for Daily Tracks indexing, cache TTL parsing,
storefront-scoped cache keys, and cached song validation.

Populate the cache first with the existing opt-in command (network is only
used there, never here)::

    uv run --project analysis python analysis/enrichment.py \
        --input temp --storefront us \
        --cache analysis/local/enrichment/cache.json \
        --output analysis/local/enrichment/overlay.json \
        --enable-network

Then build the private local lookup file offline::

    uv run --project analysis python analysis/catalog_metadata.py \
        --input temp --storefront us \
        --cache analysis/local/enrichment/cache.json \
        --output analysis/local/catalog-metadata.json

Each Daily Tracks row is keyed by its exact UTC ``Date Played`` (YYYY-MM-DD)
and the normalized ``Track Description`` title (conservative exact
normalization from ``library.normalize_text``). Keys that map to more than one
numeric catalog ID are collisions and are rejected. A key is accepted only
when the cache has a fresh, ``ok`` entry for the same storefront/catalog ID
whose Apple artist, title, and non-empty album are validated, whose artist
agrees with the Daily Tracks artist (when present), and whose canonical genre
is not empty or an umbrella placeholder such as ``Music``.

At lookup time the album must agree with the cached Apple album and, when
supplied, the artist must agree with the cached Apple artist. Misses return
``(None, None)`` rather than guessing.

What remains unknown: tracks without an uncollided Daily Tracks row, cache
entries that are missing, stale/expired, non-``ok``, from another storefront,
or missing album/genre; metadata in other storefronts; and the true metadata
of any rejected ambiguity. No metadata or genre is ever inferred.

Stdout prints aggregate counts only, never titles, artists, albums, or
catalog identifiers.
"""

from __future__ import annotations

import argparse
import sys
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.identity import enrichment  # noqa: E402
from amstats.ingestion import library  # noqa: E402

SCHEMA_VERSION = 1
DEFAULT_OUTPUT = "analysis/local/catalog-metadata.json"


class CatalogMetadataError(Exception):
    """Safe, aggregate-only error without personal metadata."""


@dataclass(frozen=True)
class CatalogEntry:
    catalog_id: str
    artist: str
    title: str
    album: str
    genre: str
    artist_norm: str
    album_norm: str


class CatalogMetadata:
    """Validated offline date+title -> Apple catalog metadata lookup."""

    def __init__(
        self,
        storefront: str,
        entries: dict[tuple[str, str], CatalogEntry] | None = None,
    ) -> None:
        self.storefront = storefront
        self._entries = entries or {}

    def lookup(
        self,
        utc_date: str,
        title: str,
        album: str,
        artist: str | None,
    ) -> tuple[str | None, str | None]:
        date_key = (utc_date or "").strip()
        title_key = library.normalize_text(title)
        if not date_key or not title_key:
            return None, None
        entry = self._entries.get((date_key, title_key))
        if entry is None:
            return None, None
        album_norm = enrichment.normalize_loose_punct(album)
        if not album_norm or album_norm != entry.album_norm:
            return None, None
        if artist is not None:
            artist_norm = enrichment.normalize_loose_punct(artist)
            if not artist_norm or artist_norm != entry.artist_norm:
                return None, None
        return entry.artist, entry.genre


def _parse_entries(payload: Any) -> dict[tuple[str, str], CatalogEntry]:
    if not isinstance(payload, dict):
        raise CatalogMetadataError("Invalid catalog metadata payload")
    if payload.get("schemaVersion") != SCHEMA_VERSION:
        raise CatalogMetadataError("Unsupported catalog metadata schema version")
    storefront = payload.get("storefront")
    if not isinstance(storefront, str) or not enrichment.is_valid_storefront(storefront):
        raise CatalogMetadataError("Invalid catalog metadata storefront")
    raw_entries = payload.get("entries")
    if not isinstance(raw_entries, dict):
        raise CatalogMetadataError("Invalid catalog metadata entries")

    entries: dict[tuple[str, str], CatalogEntry] = {}
    for key, item in raw_entries.items():
        if not isinstance(key, str) or key.count("\t") != 1 or not isinstance(item, dict):
            continue
        utc_date, title_norm = key.split("\t")
        utc_date = utc_date.strip()
        title_norm = library.normalize_text(title_norm)
        cid = library.canonical_id(item.get("catalogId"))
        artist = library.clean_display(item.get("artistName"))
        title = library.clean_display(item.get("name"))
        album = library.clean_display(item.get("albumName"))
        genre = library.clean_display(item.get("genre"))
        if (
            not utc_date
            or not title_norm
            or not enrichment.is_valid_catalog_id(cid)
            or not artist
            or not title
            or not album
            or not genre
        ):
            continue
        artist_norm = enrichment.normalize_loose_punct(artist)
        album_norm = enrichment.normalize_loose_punct(album)
        if not artist_norm or not album_norm:
            continue
        entries.setdefault(
            (utc_date, title_norm),
            CatalogEntry(
                catalog_id=cid,
                artist=artist,
                title=title,
                album=album,
                genre=genre,
                artist_norm=artist_norm,
                album_norm=album_norm,
            ),
        )
    return entries


def load(path: str | Path) -> CatalogMetadata:
    """Load a validated offline catalog metadata store from JSON."""
    file_path = Path(path)
    if not file_path.is_file():
        raise CatalogMetadataError("Catalog metadata file does not exist")
    import json

    try:
        with open(file_path, "r", encoding="utf-8") as handle:
            payload = json.load(handle)
    except (OSError, ValueError) as exc:
        raise CatalogMetadataError("Could not read catalog metadata file") from exc
    entries = _parse_entries(payload)
    return CatalogMetadata(storefront=payload["storefront"], entries=entries)


def _validate_cached_entry(
    record: dict[str, Any] | None,
    *,
    storefront: str,
    catalog_id: str,
    title_norm: str,
    expected_artist_norm: str,
) -> tuple[CatalogEntry | None, str]:
    if record is None:
        return None, "cache_miss_or_expired"
    if not isinstance(record, dict):
        return None, "invalid_cache_entry"
    if record.get("provider") != "apple-music":
        return None, "wrong_provider"
    if record.get("scope") != storefront:
        return None, "wrong_storefront"
    if library.canonical_id(record.get("catalogId")) != catalog_id:
        return None, "catalog_id_mismatch"
    if record.get("status") != "ok":
        return None, "cache_status_not_ok"

    attributes = record.get("attributes")
    ok, reason, normalized = enrichment.validate_catalog_song_response(
        attributes,
        local_song=title_norm,
        local_media_ms=None,
        expected_artist_norm=expected_artist_norm,
    )
    if not ok or normalized is None:
        return None, f"validation_failed:{reason}"

    artist = library.clean_display(normalized.get("artistName"))
    title = library.clean_display(normalized.get("name"))
    album = library.clean_display(normalized.get("albumName"))
    genre = library.clean_display(normalized.get("genre"))
    artist_norm = enrichment.normalize_loose_punct(artist)
    album_norm = enrichment.normalize_loose_punct(album)
    if not artist or not artist_norm:
        return None, "missing_artist"
    if not title:
        return None, "missing_title"
    if not album or not album_norm:
        return None, "missing_album"
    # validate_catalog_song_response extracts non-umbrella canonical genres.
    if not genre:
        return None, "missing_or_placeholder_genre"
    return (
        CatalogEntry(
            catalog_id=catalog_id,
            artist=artist,
            title=title,
            album=album,
            genre=genre,
            artist_norm=artist_norm,
            album_norm=album_norm,
        ),
        "validated",
    )


def build_catalog_metadata(
    input_path: str | Path,
    *,
    storefront: str = enrichment.DEFAULT_STOREFRONT,
    cache_path: str | Path = enrichment.DEFAULT_CACHE_PATH,
    output_path: str | Path = DEFAULT_OUTPUT,
) -> dict[str, Any]:
    """Build and atomically write the private offline catalog metadata file."""
    sf = storefront.strip().lower()
    if not enrichment.is_valid_storefront(sf):
        raise CatalogMetadataError("Storefront must be a 2-letter lowercase ISO code")

    try:
        activity_dir = library.locate_activity_dir(input_path)
    except FileNotFoundError as exc:
        raise CatalogMetadataError("Export activity folder not found") from exc

    daily_csv = activity_dir / library.DAILY_TRACKS_CSV
    daily_index = enrichment.build_daily_track_id_index(daily_csv)

    cache = enrichment.EnrichmentCache(cache_path)
    try:
        cache.load()
    except Exception as exc:
        raise CatalogMetadataError("Could not load enrichment cache") from exc

    entries_payload: dict[str, dict[str, str]] = {}
    entries: dict[tuple[str, str], CatalogEntry] = {}
    counts: Counter[str] = Counter()
    counts["indexed_keys"] = len(daily_index.by_date_title)
    for reason, value in daily_index.collision_counts.items():
        counts[f"daily_collisions_{reason}"] = value

    for (utc_date, title_norm), link in sorted(daily_index.by_date_title.items()):
        counts["keys_evaluated"] += 1
        cid = library.canonical_id(link.catalog_id)
        if not enrichment.is_valid_catalog_id(cid):
            counts["rejected:invalid_catalog_id"] += 1
            continue
        if not link.expected_artist_norm:
            counts["rejected:missing_daily_artist"] += 1
            continue
        key = cache.make_key("apple-music", sf, cid)
        record = cache.get(key)
        entry, reason = _validate_cached_entry(
            record,
            storefront=sf,
            catalog_id=cid,
            title_norm=title_norm,
            expected_artist_norm=link.expected_artist_norm,
        )
        if entry is None:
            counts[f"rejected:{reason}"] += 1
            continue
        store_key = (utc_date, title_norm)
        if store_key in entries:
            counts["rejected:duplicate_key"] += 1
            continue
        entries[store_key] = entry
        entries_payload[f"{utc_date}\t{title_norm}"] = {
            "catalogId": entry.catalog_id,
            "artistName": entry.artist,
            "name": entry.title,
            "albumName": entry.album,
            "genre": entry.genre,
        }
        counts["validated"] += 1

    payload: dict[str, Any] = {
        "schemaVersion": SCHEMA_VERSION,
        "storefront": sf,
        "entries": entries_payload,
        "summary": {
            "indexedKeys": counts["indexed_keys"],
            "validated": counts["validated"],
            "rejected": counts["keys_evaluated"] - counts["validated"],
            "reasons": dict(sorted(counts.items())),
        },
    }
    enrichment.write_json_atomic(output_path, payload)
    return payload["summary"]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Build offline catalog metadata from an existing opt-in enrichment "
            "cache. Never performs network requests."
        )
    )
    parser.add_argument("--input", default=enrichment.DEFAULT_INPUT, help="Export root or Activity folder.")
    parser.add_argument("--storefront", default=enrichment.DEFAULT_STOREFRONT, help="2-letter ISO storefront.")
    parser.add_argument("--cache", default=enrichment.DEFAULT_CACHE_PATH, help="Private enrichment cache JSON path.")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private catalog metadata JSON path.")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        summary = build_catalog_metadata(
            args.input,
            storefront=args.storefront,
            cache_path=args.cache,
            output_path=args.output,
        )
    except CatalogMetadataError as exc:
        print(f"Catalog metadata failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"Catalog metadata failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    print(
        "Catalog metadata: indexed_keys={indexedKeys}, validated={validated}, rejected={rejected}".format(
            **summary
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
