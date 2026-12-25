#!/usr/bin/env python3
"""Optional free iTunes Lookup metadata provider (offline by default).

Collects eligible numeric catalog IDs from the local export via
enrichment.run_enrichment (no media/export data is uploaded except numeric
IDs, and only with explicit --enable-network). Lookups are batched 100 IDs per
request, throttled at 3.2s between requests, and stored in an atomic private
(0600) JSON cache with provenance. Media/artwork/preview URLs are never kept.
Stdout contains aggregate counts only: no names, IDs, URLs, or credentials.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import sys
import time
import urllib.parse
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any, Callable

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.storage import private_io  # noqa: E402
from amstats.identity import enrichment  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.identity import recording_identity  # noqa: E402

CACHE_SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_CACHE_PATH = "analysis/local/itunes-lookup/cache.json"
DEFAULT_COUNTRY = "us"
ITUNES_LOOKUP_BASE = "https://itunes.apple.com/lookup"
ITUNES_SEARCH_BASE = "https://itunes.apple.com/search"
ITUNES_LOOKUP_BATCH_SIZE = 100
ITUNES_MIN_INTERVAL_SECONDS = 3.2
ITUNES_DURATION_TOLERANCE_MS = 1000
OK_TTL_SECONDS = 30 * 86400
NOT_FOUND_TTL_SECONDS = 7 * 86400
ERROR_TTL_SECONDS = 3600
COUNTRY_RE = re.compile(r"^[a-z]{2}$")

# Strict allowlist: no artwork/preview/view URLs or unrelated identifiers.
ALLOWED_ATTRIBUTE_KEYS = (
    "trackId",
    "trackName",
    "artistName",
    "collectionName",
    "primaryGenreName",
    "trackTimeMillis",
    "releaseDate",
    "isrc",
    "trackExplicitness",
    "country",
    "currency",
    "kind",
    "wrapperType",
    "trackNumber",
    "trackCount",
    "discNumber",
    "discCount",
    "contentAdvisoryRating",
)

HttpGetCallable = Callable[[str, dict[str, str], float], tuple[int, dict[str, str], str]]
SleepCallable = Callable[[float], None]
ClockCallable = Callable[[], float]


class ItunesLookupError(Exception):
    """Safe, identifier-free and personal-data-free error."""


def is_valid_country(value: Any) -> bool:
    return isinstance(value, str) and bool(COUNTRY_RE.fullmatch(value.strip().lower()))


def normalize_country(value: str) -> str:
    cc = (value or "").strip().lower()
    if not is_valid_country(cc):
        raise ItunesLookupError("Country must be a 2-letter lowercase ISO code")
    return cc


# Shared helpers live in enrichment.py; alias them so module-local seams remain.
_utc_now_iso = enrichment._utc_now_iso
_parse_iso_ts = enrichment._parse_iso_ts
_default_http_get = enrichment._default_http_get
_parse_retry_after = enrichment._parse_retry_after


def sanitize_itunes_item(raw: Any) -> dict[str, Any] | None:
    """Keep allowlisted metadata fields only; drop all media URLs and extras."""
    if not isinstance(raw, dict):
        return None
    item_id = library.canonical_id(raw.get("trackId"))
    if not enrichment.is_valid_catalog_id(item_id):
        return None
    cleaned: dict[str, Any] = {}
    for key in ALLOWED_ATTRIBUTE_KEYS:
        value = raw.get(key)
        if value is None:
            continue
        if key in ("trackName", "artistName", "collectionName", "primaryGenreName"):
            text = library.clean_display(value)
            if text:
                cleaned[key] = text
        elif key == "isrc":
            text = library.clean_display(value).upper()
            if text:
                cleaned[key] = text
        elif key in ("trackTimeMillis", "trackNumber", "trackCount", "discNumber", "discCount"):
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                cleaned[key] = int(value)
        else:
            text = library.clean_display(value)
            if text:
                cleaned[key] = text
    cleaned["trackId"] = item_id
    return cleaned


class ItunesLookupCache:
    """Atomic private (0600) JSON cache with TTL and provenance."""

    def __init__(self, path: str | os.PathLike[str], clock: ClockCallable = time.time) -> None:
        self.path = Path(path)
        self._clock = clock
        self._entries: dict[str, dict[str, Any]] = {}
        self.hits = 0
        self.misses = 0
        self.dirty = False

    @staticmethod
    def make_key(country: str, identifier: str) -> str:
        return f"itunes-lookup:{country}:{identifier}"

    @staticmethod
    def make_container_key(country: str, container_id: str) -> str:
        return f"itunes-container:{country}:{container_id}"

    @staticmethod
    def make_search_key(country: str, title: str, album: str) -> str:
        norm = f"{recording_identity.normalize_text(title)}\x1f{recording_identity.normalize_album(album)}"
        digest = hashlib.sha256(norm.encode("utf-8")).hexdigest()[:24]
        return f"itunes-search:{country}:{digest}"

    def load(self) -> None:
        if not self.path.is_file():
            self._entries = {}
            return
        try:
            with open(self.path, "r", encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, ValueError):
            raise ItunesLookupError("Cache is unreadable or not valid JSON")
        if (
            not isinstance(data, dict)
            or data.get("schemaVersion") != CACHE_SCHEMA_VERSION
            or data.get("provider") != "itunes-lookup"
            or not isinstance(data.get("entries"), dict)
        ):
            raise ItunesLookupError("Unsupported cache schema version or payload")
        self._entries = data["entries"]

    def get(self, key: str) -> dict[str, Any] | None:
        entry = self._entries.get(key)
        if not isinstance(entry, dict):
            self.misses += 1
            return None
        fetched_ts = _parse_iso_ts(entry.get("fetchedAt"))
        ttl = entry.get("ttlSeconds", OK_TTL_SECONDS)
        if fetched_ts is not None and isinstance(ttl, (int, float)):
            if self._clock() - fetched_ts > ttl:
                self.misses += 1
                return None
        self.hits += 1
        return entry

    def put(
        self,
        key: str,
        *,
        country: str,
        identifier: str,
        status: str,
        attributes: dict[str, Any] | None = None,
        note: str | None = None,
        lookup_method: str = "itunes_lookup_batch_id",
        endpoint: str = ITUNES_LOOKUP_BASE,
    ) -> dict[str, Any]:
        if status == "ok":
            ttl = OK_TTL_SECONDS
        elif status == "not_found":
            ttl = NOT_FOUND_TTL_SECONDS
        else:
            ttl = ERROR_TTL_SECONDS
        record: dict[str, Any] = {
            "provider": "itunes-lookup",
            "scope": country,
            "catalogId": identifier,
            "status": status,
            "lookupMethod": lookup_method,
            "fetchedAt": _utc_now_iso(self._clock()),
            "ttlSeconds": int(ttl),
            "provenance": {
                "provider": "itunes-lookup",
                "source": "iTunes Search API lookup",
                "endpoint": endpoint,
                "country": country,
                "lookupMethod": lookup_method,
                "batchSize": ITUNES_LOOKUP_BATCH_SIZE if lookup_method == "itunes_lookup_batch_id" else 1,
            },
        }
        if attributes is not None:
            record["attributes"] = attributes
        if note:
            record["note"] = note
        self._entries[key] = record
        self.dirty = True
        return record

    def save(self) -> Path:
        payload = {
            "schemaVersion": CACHE_SCHEMA_VERSION,
            "provider": "itunes-lookup",
            "updatedAt": _utc_now_iso(self._clock()),
            "entries": dict(sorted(self._entries.items())),
        }
        written = private_io.write_json_atomic(self.path, payload)
        self.dirty = False
        return written

    def size(self) -> int:
        return len(self._entries)


class ItunesLookupClient:
    """Free iTunes Lookup client: 100 numeric IDs/request, 3.2s throttle."""

    def __init__(
        self,
        country: str = DEFAULT_COUNTRY,
        *,
        min_interval_seconds: float = ITUNES_MIN_INTERVAL_SECONDS,
        max_retries: int = 2,
        http_get: HttpGetCallable = _default_http_get,
        sleep_fn: SleepCallable = time.sleep,
        clock: ClockCallable = time.time,
    ) -> None:
        self.country = normalize_country(country)
        self.min_interval_seconds = max(0.0, float(min_interval_seconds))
        self.max_retries = max(0, int(max_retries))
        self._http_get = http_get
        self._sleep = sleep_fn
        self._clock = clock
        self._last_request_ts: float | None = None
        self.requests_made = 0

    def _throttle(self) -> None:
        if self._last_request_ts is not None and self.min_interval_seconds > 0:
            elapsed = self._clock() - self._last_request_ts
            remaining = self.min_interval_seconds - elapsed
            if remaining > 0:
                self._sleep(remaining)
        self._last_request_ts = self._clock()

    def _get_json(self, url: str) -> tuple[int, dict[str, str], dict[str, Any] | None]:
        headers = {"Accept": "application/json"}
        attempt = 0
        while True:
            self._throttle()
            self.requests_made += 1
            try:
                status, resp_headers, body = self._http_get(url, headers, 20.0)
            except Exception:
                if attempt >= self.max_retries:
                    return 0, {}, None
                self._sleep(min(30.0, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if status == 429 or 500 <= status < 600:
                if attempt >= self.max_retries:
                    return status, resp_headers, None
                delay = _parse_retry_after(resp_headers, 2.0 ** (attempt + 1))
                self._sleep(delay)
                attempt += 1
                continue
            if status != 200 or not body:
                return status, resp_headers, None
            try:
                parsed = json.loads(body)
            except ValueError:
                return status, resp_headers, None
            return status, resp_headers, parsed if isinstance(parsed, dict) else None

    def fetch_by_ids(
        self,
        catalog_ids: list[str],
        cache: ItunesLookupCache,
        *,
        max_batches: int | None = None,
    ) -> dict[str, int]:
        counts: Counter[str] = Counter()
        valid_unique: list[str] = []
        seen: set[str] = set()
        for cid in catalog_ids:
            if isinstance(cid, bool):
                continue
            text = library.canonical_id(cid)
            if enrichment.is_valid_catalog_id(text) and text not in seen:
                seen.add(text)
                valid_unique.append(text)
        valid_unique.sort()
        counts["validIds"] = len(valid_unique)

        to_fetch: list[str] = []
        for cid in valid_unique:
            if cache.get(ItunesLookupCache.make_key(self.country, cid)) is not None:
                counts["cache_hit"] += 1
            else:
                to_fetch.append(cid)

        batches = [
            to_fetch[i : i + ITUNES_LOOKUP_BATCH_SIZE]
            for i in range(0, len(to_fetch), ITUNES_LOOKUP_BATCH_SIZE)
        ]
        if max_batches is not None:
            batches = batches[: max(0, max_batches)]

        for batch in batches:
            counts["batches_sent"] += 1
            query = urllib.parse.urlencode(
                {"id": ",".join(batch), "country": self.country, "entity": "song"}
            )
            url = f"{ITUNES_LOOKUP_BASE}?{query}"
            status, _headers, payload = self._get_json(url)
            if status != 200 or payload is None or not isinstance(payload.get("results"), list):
                counts["batch_errors"] += 1
                note = f"http_{status}" if status != 200 else "invalid_response"
                for cid in batch:
                    cache.put(
                        ItunesLookupCache.make_key(self.country, cid),
                        country=self.country,
                        identifier=cid,
                        status="error",
                        note=note,
                    )
                continue

            found: dict[str, dict[str, Any]] = {}
            for raw_item in payload.get("results"):
                sanitized = sanitize_itunes_item(raw_item)
                if sanitized is None:
                    continue
                found[sanitized["trackId"]] = sanitized

            for cid in batch:
                attrs = found.get(cid)
                if attrs is not None:
                    cache.put(
                        ItunesLookupCache.make_key(self.country, cid),
                        country=self.country,
                        identifier=cid,
                        status="ok",
                        attributes=attrs,
                    )
                    counts["fetched_ok"] += 1
                else:
                    cache.put(
                        ItunesLookupCache.make_key(self.country, cid),
                        country=self.country,
                        identifier=cid,
                        status="not_found",
                    )
                    counts["not_found"] += 1
        return dict(counts)

    def fetch_by_containers(
        self,
        container_ids: list[str],
        cache: ItunesLookupCache,
        *,
        max_containers: int | None = None,
    ) -> dict[str, int]:
        """Look up numeric album Container IDs with entity=song.

        Valid US song results are stored under standard ``itunes-lookup:us:<id>``
        keys so ``recording_sources`` ingests them without schema changes.
        A companion ``itunes-container:us:<albumId>`` entry prevents repeats.
        """
        counts: Counter[str] = Counter()
        valid_unique: list[str] = []
        seen: set[str] = set()
        for cid in container_ids:
            if isinstance(cid, bool):
                continue
            text = library.canonical_id(cid)
            if enrichment.is_valid_catalog_id(text) and text not in seen:
                seen.add(text)
                valid_unique.append(text)
        valid_unique.sort()
        counts["validContainers"] = len(valid_unique)

        to_fetch: list[str] = []
        for cid in valid_unique:
            if cache.get(ItunesLookupCache.make_container_key(self.country, cid)) is not None:
                counts["container_cache_hit"] += 1
            else:
                to_fetch.append(cid)
        if max_containers is not None:
            to_fetch = to_fetch[: max(0, max_containers)]

        for cid in to_fetch:
            counts["containers_queried"] += 1
            query = urllib.parse.urlencode(
                {"id": cid, "country": self.country, "entity": "song", "limit": "200"}
            )
            url = f"{ITUNES_LOOKUP_BASE}?{query}"
            status, _headers, payload = self._get_json(url)
            if status != 200 or payload is None or not isinstance(payload.get("results"), list):
                counts["container_errors"] += 1
                note = f"http_{status}" if status != 200 else "invalid_response"
                cache.put(
                    ItunesLookupCache.make_container_key(self.country, cid),
                    country=self.country,
                    identifier=cid,
                    status="error",
                    note=note,
                    lookup_method="itunes_lookup_container_album",
                )
                continue

            songs_added = 0
            for raw_item in payload.get("results"):
                if not isinstance(raw_item, dict):
                    continue
                if raw_item.get("wrapperType") != "track" or raw_item.get("kind") != "song":
                    continue
                sanitized = sanitize_itunes_item(raw_item)
                if sanitized is None or sanitized.get("country") != "USA":
                    continue
                track_id = sanitized["trackId"]
                cache.put(
                    ItunesLookupCache.make_key(self.country, track_id),
                    country=self.country,
                    identifier=track_id,
                    status="ok",
                    attributes=sanitized,
                    lookup_method="itunes_lookup_container_album",
                )
                songs_added += 1

            if songs_added > 0:
                counts["containers_ok"] += 1
                counts["songs_cached"] += songs_added
                cache.put(
                    ItunesLookupCache.make_container_key(self.country, cid),
                    country=self.country,
                    identifier=cid,
                    status="ok",
                    lookup_method="itunes_lookup_container_album",
                )
            else:
                counts["containers_not_found"] += 1
                cache.put(
                    ItunesLookupCache.make_container_key(self.country, cid),
                    country=self.country,
                    identifier=cid,
                    status="not_found",
                    lookup_method="itunes_lookup_container_album",
                )
        return dict(counts)

    @staticmethod
    def _match_search_results(
        results: list[Any],
        *,
        title: str,
        album: str,
        media_durations_ms: set[int],
    ) -> list[dict[str, Any]]:
        """Conservatively filter iTunes Search songs to unambiguous matches."""
        n_title = recording_identity.normalize_text(title)
        n_album = recording_identity.normalize_album(album)
        base_album = recording_identity._album_base(album)
        if not n_title or not n_album or not media_durations_ms:
            return []
        exact_matches: list[dict[str, Any]] = []
        edition_matches: list[dict[str, Any]] = []
        for raw_item in results:
            if not isinstance(raw_item, dict):
                continue
            if raw_item.get("wrapperType") != "track" or raw_item.get("kind") != "song":
                continue
            sanitized = sanitize_itunes_item(raw_item)
            if sanitized is None or sanitized.get("country") != "USA":
                continue
            if recording_identity.normalize_text(sanitized.get("trackName")) != n_title:
                continue
            artist = sanitized.get("artistName")
            if not artist:
                continue
            dur = sanitized.get("trackTimeMillis")
            if not isinstance(dur, int) or dur <= 0:
                continue
            if not any(abs(dur - obs) <= ITUNES_DURATION_TOLERANCE_MS for obs in media_durations_ms):
                continue
            cand_album = recording_identity.normalize_album(sanitized.get("collectionName"))
            if not cand_album:
                continue
            if cand_album == n_album:
                exact_matches.append(sanitized)
            elif base_album and recording_identity._album_base(cand_album) == base_album:
                edition_matches.append(sanitized)
        chosen = exact_matches if exact_matches else edition_matches
        if not chosen:
            return []
        artists = {recording_identity.normalize_text(item.get("artistName")) for item in chosen}
        if len(artists) != 1:
            return []
        return chosen

    def search_missing_pairs(
        self,
        pairs: list[dict[str, Any]],
        cache: ItunesLookupCache,
        *,
        max_searches: int | None = None,
    ) -> dict[str, int]:
        """Conservatively search missing (title, album, durations) via iTunes Search."""
        counts: Counter[str] = Counter()
        counts["pairs_considered"] = len(pairs)
        to_query: list[dict[str, Any]] = []
        for pair in pairs:
            title = str(pair.get("title") or "").strip()
            album = str(pair.get("album") or "").strip()
            if not title or not album:
                continue
            skey = ItunesLookupCache.make_search_key(self.country, title, album)
            if cache.get(skey) is not None:
                counts["search_cache_hit"] += 1
            else:
                to_query.append(pair)
        if max_searches is not None:
            to_query = to_query[: max(0, max_searches)]

        for pair in to_query:
            title = str(pair["title"]).strip()
            album = str(pair["album"]).strip()
            media_durs = {
                int(d) for d in (pair.get("media_durations_ms") or [])
                if isinstance(d, int) and not isinstance(d, bool) and d > 0
            }
            skey = ItunesLookupCache.make_search_key(self.country, title, album)
            digest = skey.rsplit(":", 1)[-1]
            counts["searches_sent"] += 1
            term = f"{title} {album}"
            query = urllib.parse.urlencode(
                {
                    "term": term,
                    "country": self.country,
                    "media": "music",
                    "entity": "song",
                    "limit": "15",
                }
            )
            url = f"{ITUNES_SEARCH_BASE}?{query}"
            status, _headers, payload = self._get_json(url)
            if status != 200 or payload is None or not isinstance(payload.get("results"), list):
                counts["search_errors"] += 1
                note = f"http_{status}" if status != 200 else "invalid_response"
                cache.put(
                    skey,
                    country=self.country,
                    identifier=digest,
                    status="error",
                    note=note,
                    lookup_method="itunes_search_match",
                    endpoint=ITUNES_SEARCH_BASE,
                )
                continue

            matched = self._match_search_results(
                payload["results"],
                title=title,
                album=album,
                media_durations_ms=media_durs,
            )
            if matched:
                for item in matched:
                    track_id = item["trackId"]
                    cache.put(
                        ItunesLookupCache.make_key(self.country, track_id),
                        country=self.country,
                        identifier=track_id,
                        status="ok",
                        attributes=item,
                        lookup_method="itunes_search_match",
                        endpoint=ITUNES_SEARCH_BASE,
                    )
                    counts["songs_cached"] += 1
                counts["search_matched"] += 1
                cache.put(
                    skey,
                    country=self.country,
                    identifier=digest,
                    status="ok",
                    lookup_method="itunes_search_match",
                    endpoint=ITUNES_SEARCH_BASE,
                )
            else:
                counts["search_not_found"] += 1
                cache.put(
                    skey,
                    country=self.country,
                    identifier=digest,
                    status="not_found",
                    lookup_method="itunes_search_match",
                    endpoint=ITUNES_SEARCH_BASE,
                )
        return dict(counts)


def _load_missing_itc_rows(reconciliation_path: str | os.PathLike[str]) -> dict[int, dict[str, Any]]:
    try:
        data = json.loads(Path(reconciliation_path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        raise ItunesLookupError("Reconciliation file is unreadable or invalid JSON")
    rows = (data.get("overlay") or {}).get("rows")
    if not isinstance(rows, dict):
        raise ItunesLookupError("Reconciliation overlay rows missing")
    out: dict[int, dict[str, Any]] = {}
    for key, entry in rows.items():
        if not isinstance(entry, dict):
            continue
        obs = entry.get("observed") or {}
        inf = entry.get("inferred") or {}
        if (
            inf.get("effectiveArtist") is None
            and obs.get("item_type") == "ITUNES_STORE_CONTENT"
        ):
            try:
                out[int(key)] = entry
            except (TypeError, ValueError):
                continue
    return out


def collect_missing_container_ids(
    input_path: str | os.PathLike[str],
    reconciliation_path: str | os.PathLike[str],
) -> list[str]:
    """Collect numeric ALBUM Container IDs for unresolved ITUNES_STORE_CONTENT rows."""
    missing = _load_missing_itc_rows(reconciliation_path)
    if not missing:
        return []
    root = Path(input_path)
    play_csv = next(root.rglob(library.PLAY_ACTIVITY_CSV), None)
    if play_csv is None:
        raise ItunesLookupError("Play Activity CSV not found under input path")
    cids: set[str] = set()
    with play_csv.open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        for idx, row in enumerate(reader):
            if idx not in missing:
                continue
            ctype = (row.get("Container Type") or "").strip().upper()
            cid = library.canonical_id(row.get("Container ID"))
            if ctype == "ALBUM" and enrichment.is_valid_catalog_id(cid):
                cids.add(cid)
    return sorted(cids)


def collect_missing_pairs(
    reconciliation_path: str | os.PathLike[str],
    *,
    limit: int | None = None,
) -> list[dict[str, Any]]:
    """Collect distinct unresolved (title, album) pairs ranked by listening ms."""
    missing = _load_missing_itc_rows(reconciliation_path)
    grouped: dict[tuple[str, str], dict[str, Any]] = defaultdict(
        lambda: {"title": "", "album": "", "ms": 0, "media_durations_ms": set()}
    )
    for entry in missing.values():
        obs = entry.get("observed") or {}
        title = library.clean_display(obs.get("title"))
        album = library.clean_display(obs.get("album"))
        if not title or not album:
            continue
        bucket = grouped[(title, album)]
        bucket["title"] = title
        bucket["album"] = album
        bucket["ms"] += int(obs.get("duration_ms") or 0)
        med = obs.get("media_duration_ms")
        if isinstance(med, int) and not isinstance(med, bool) and med > 0:
            bucket["media_durations_ms"].add(med)
    ranked = sorted(grouped.values(), key=lambda item: (-item["ms"], item["title"], item["album"]))
    if limit is not None:
        ranked = ranked[: max(0, limit)]
    return [
        {
            "title": item["title"],
            "album": item["album"],
            "ms": item["ms"],
            "media_durations_ms": sorted(item["media_durations_ms"]),
        }
        for item in ranked
    ]


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Free iTunes Lookup provider for eligible numeric catalog IDs (offline by default)."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export directory or activity zip root")
    parser.add_argument("--cache", default=DEFAULT_CACHE_PATH, help="Private JSON cache path")
    parser.add_argument("--country", default=DEFAULT_COUNTRY, help="2-letter lowercase country code")
    parser.add_argument(
        "--enable-network",
        action="store_true",
        help="Explicitly allow live iTunes Lookup requests (disabled by default)",
    )
    parser.add_argument(
        "--max-batches",
        type=int,
        default=None,
        help="Optional cap on batches sent in this run",
    )
    parser.add_argument(
        "--containers-from",
        default=None,
        metavar="RECONCILIATION_JSON",
        help="Look up numeric ALBUM Container IDs for unresolved rows in this reconciliation.json",
    )
    parser.add_argument(
        "--max-containers",
        type=int,
        default=None,
        help="Optional cap on album Container IDs queried in this run",
    )
    parser.add_argument(
        "--search-missing-from",
        default=None,
        metavar="RECONCILIATION_JSON",
        help="Conservatively search missing (title, album) pairs from this reconciliation.json",
    )
    parser.add_argument(
        "--max-searches",
        type=int,
        default=100,
        help="Optional cap on search queries sent in this run (default: 100)",
    )
    return parser


def main(
    argv: list[str] | None = None,
    *,
    http_get: HttpGetCallable = _default_http_get,
    sleep_fn: SleepCallable = time.sleep,
    clock: ClockCallable = time.time,
) -> int:
    args = build_parser().parse_args(argv)
    try:
        country = normalize_country(args.country)
        if args.max_batches is not None and args.max_batches < 0:
            raise ItunesLookupError("--max-batches must be non-negative")

        cache = ItunesLookupCache(args.cache, clock=clock)
        cache.load()

        counts: dict[str, int] = {}
        eligible: list[str] = []
        requests_made = 0

        if args.containers_from:
            container_ids = collect_missing_container_ids(args.input, args.containers_from)
            if args.enable_network:
                client = ItunesLookupClient(
                    country,
                    http_get=http_get,
                    sleep_fn=sleep_fn,
                    clock=clock,
                )
                counts = client.fetch_by_containers(
                    container_ids, cache, max_containers=args.max_containers
                )
                cache.save()
                mode = "online_itunes_container_lookup"
                requests_made = client.requests_made
            else:
                hits = sum(
                    1
                    for cid in container_ids
                    if cache.get(ItunesLookupCache.make_container_key(country, cid)) is not None
                )
                counts = {
                    "validContainers": len(container_ids),
                    "container_cache_hit": hits,
                    "container_cache_miss": len(container_ids) - hits,
                }
                mode = "offline_container_dry_run"
        elif args.search_missing_from:
            pairs = collect_missing_pairs(args.search_missing_from)
            if args.enable_network:
                client = ItunesLookupClient(
                    country,
                    http_get=http_get,
                    sleep_fn=sleep_fn,
                    clock=clock,
                )
                counts = client.search_missing_pairs(
                    pairs, cache, max_searches=args.max_searches
                )
                cache.save()
                mode = "online_itunes_search"
                requests_made = client.requests_made
            else:
                hits = sum(
                    1
                    for p in pairs
                    if cache.get(ItunesLookupCache.make_search_key(country, p["title"], p["album"])) is not None
                )
                counts = {
                    "pairs_considered": len(pairs),
                    "search_cache_hit": hits,
                    "search_cache_miss": len(pairs) - hits,
                }
                mode = "offline_search_dry_run"
        else:
            def _collect(ids: list[str]) -> None:
                eligible.extend(ids)

            unused_cache = Path(args.cache).with_name("__itunes_lookup_unused_enrichment_cache__.json")
            enrichment.run_enrichment(
                args.input,
                cache_path=unused_cache,
                storefront=country,
                enable_network=False,
                on_eligible_ids=_collect,
            )

            if args.enable_network:
                client = ItunesLookupClient(
                    country,
                    http_get=http_get,
                    sleep_fn=sleep_fn,
                    clock=clock,
                )
                counts = client.fetch_by_ids(eligible, cache, max_batches=args.max_batches)
                cache.save()
                mode = "online_itunes_lookup"
                requests_made = client.requests_made
            else:
                valid = sorted(
                    {
                        library.canonical_id(cid)
                        for cid in eligible
                        if enrichment.is_valid_catalog_id(library.canonical_id(cid))
                    }
                )
                for cid in valid:
                    if cache.get(ItunesLookupCache.make_key(country, cid)) is not None:
                        counts["cache_hit"] = counts.get("cache_hit", 0) + 1
                    else:
                        counts["cache_miss"] = counts.get("cache_miss", 0) + 1
                counts["validIds"] = len(valid)
                mode = "offline_dry_run"
                requests_made = 0

        print(f"mode={mode}")
        print(f"country={country}")
        print(f"eligibleIds={len(eligible)}")
        print(f"cacheEntries={cache.size()}")
        print(f"cacheHits={cache.hits}")
        print(f"cacheMisses={cache.misses}")
        print(f"requestsMade={requests_made}")
        for key in sorted(counts):
            print(f"{key}={counts[key]}")
        return 0
    except ItunesLookupError as exc:
        print(f"iTunes lookup failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"iTunes lookup failed: {type(exc).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
