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
import datetime as dt
import json
import os
import re
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path
from typing import Any, Callable

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import enrichment  # noqa: E402
import library  # noqa: E402

CACHE_SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_CACHE_PATH = "analysis/local/itunes-lookup/cache.json"
DEFAULT_COUNTRY = "us"
ITUNES_LOOKUP_BASE = "https://itunes.apple.com/lookup"
ITUNES_LOOKUP_BATCH_SIZE = 100
ITUNES_MIN_INTERVAL_SECONDS = 3.2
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


def _utc_now_iso(now_ts: float | None = None) -> str:
    ts = time.time() if now_ts is None else now_ts
    return dt.datetime.fromtimestamp(ts, tz=dt.timezone.utc).isoformat().replace("+00:00", "Z")


def _parse_iso_ts(value: str | None) -> float | None:
    if not value:
        return None
    text = str(value).strip()
    if text.endswith(("Z", "z")):
        text = text[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.timestamp()


def _write_private_json_atomic(path: str | os.PathLike[str], payload: dict[str, Any]) -> Path:
    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, tmp_path = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=destination.parent
    )
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, destination)
        os.chmod(destination, 0o600)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except FileNotFoundError:
            pass
        raise
    return destination


def _default_http_get(
    url: str, headers: dict[str, str], timeout: float = 15.0
) -> tuple[int, dict[str, str], str]:
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            return int(resp.status), resp_headers, body
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace") if exc.fp else ""
        resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        return int(exc.code), resp_headers, body


def _parse_retry_after(headers: dict[str, str], default_seconds: float) -> float:
    raw = headers.get("retry-after", "").strip()
    if raw:
        try:
            val = float(raw)
            if 0.0 <= val <= 120.0:
                return val
        except ValueError:
            pass
    return default_seconds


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
            "lookupMethod": "itunes_lookup_batch_id",
            "fetchedAt": _utc_now_iso(self._clock()),
            "ttlSeconds": int(ttl),
            "provenance": {
                "provider": "itunes-lookup",
                "source": "iTunes Search API lookup",
                "endpoint": ITUNES_LOOKUP_BASE,
                "country": country,
                "lookupMethod": "itunes_lookup_batch_id",
                "batchSize": ITUNES_LOOKUP_BATCH_SIZE,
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
        written = _write_private_json_atomic(self.path, payload)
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

        eligible: list[str] = []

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

        counts: dict[str, int] = {}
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
        for key in ("validIds", "cache_hit", "cache_miss", "batches_sent", "fetched_ok", "not_found", "batch_errors"):
            print(f"{key}={counts.get(key, 0)}")
        return 0
    except ItunesLookupError as exc:
        print(f"iTunes lookup failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"iTunes lookup failed: {type(exc).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
