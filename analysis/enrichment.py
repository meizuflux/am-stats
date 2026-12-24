#!/usr/bin/env python3
"""Offline-first optional metadata enrichment layer for Apple Music exports.

Strictly read-only against raw exports and baseline pipeline outputs
(analysis/dashboard.py, analysis/library.py, analysis/local/dashboard.json).
Network lookups are disabled by default and require explicit opt-in via
--enable-network plus provider credentials supplied exclusively through
environment variables.

Primary provider:
  - Apple Music Catalog API batch ID lookup:
    GET https://api.music.apple.com/v1/catalog/{storefront}/songs?ids=...
    (max 300 IDs per request; Bearer ES256 developer token via
    APPLE_MUSIC_DEVELOPER_TOKEN env var).

Optional fallback adapters (kept strictly separate from Apple Music genres):
  - MusicBrainz API v2 (ISRC / MBID lookup, <= 1 req/sec, mandatory descriptive
    User-Agent via MUSICBRAINZ_USER_AGENT env var).
  - Last.fm API (folksonomy tags only via LASTFM_API_KEY env var; tags are
    NEVER written into canonical genre / genreNames).

Stdout contains aggregate statistics only — never track/album/artist names,
catalog identifiers, ISRCs, URLs, or credentials.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import hashlib
import json
import os
import re
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import dashboard  # noqa: E402
import library  # noqa: E402

CACHE_SCHEMA_VERSION = 1
OVERLAY_SCHEMA_VERSION = 1

DEFAULT_INPUT = "temp"
DEFAULT_CACHE_PATH = "analysis/local/enrichment/cache.json"
DEFAULT_OVERLAY_PATH = "analysis/local/enrichment/overlay.json"
DEFAULT_STOREFRONT = "us"
DEFAULT_BATCH_SIZE = 100
MAX_APPLE_MUSIC_IDS_PER_BATCH = 300
MAX_APPLE_MUSIC_ISRC_PER_BATCH = 25
DEFAULT_DURATION_TOLERANCE_MS = 5000
DEFAULT_WINDOW_DAYS = 30

OK_TTL_SECONDS = 30 * 86400
NOT_FOUND_TTL_SECONDS = 7 * 86400
ERROR_TTL_SECONDS = 3600

APPLE_MUSIC_MIN_INTERVAL_SECONDS = 0.25
MUSICBRAINZ_MIN_INTERVAL_SECONDS = 1.05
LASTFM_MIN_INTERVAL_SECONDS = 0.25

ENV_APPLE_TOKEN = "APPLE_MUSIC_DEVELOPER_TOKEN"
ENV_MUSICBRAINZ_UA = "MUSICBRAINZ_USER_AGENT"
ENV_LASTFM_KEY = "LASTFM_API_KEY"

APPLE_MUSIC_API_BASE = "https://api.music.apple.com/v1/catalog"
MUSICBRAINZ_API_BASE = "https://musicbrainz.org/ws/2"
LASTFM_API_BASE = "https://ws.audioscrobbler.com/2.0/"

NUMERIC_ID_RE = re.compile(r"^\d{1,20}$")
STOREFRONT_RE = re.compile(r"^[a-z]{2}$")
ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
MBID_RE = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
    re.IGNORECASE,
)

# Umbrella genre Apple Music places on almost every catalog song.
UMBRELLA_GENRES = frozenset({"music"})

HttpGetCallable = Callable[[str, dict[str, str], float], tuple[int, dict[str, str], str]]
SleepCallable = Callable[[float], None]
ClockCallable = Callable[[], float]


class EnrichmentError(Exception):
    """Safe, credential-free and personal-data-free error."""


@dataclass(frozen=True)
class DailyTrackLink:
    catalog_id: str
    link_method: str
    expected_artist_norm: str
    expected_title_norm: str
    tier: int


@dataclass
class DailyTrackIndex:
    by_date_title_dur: dict[tuple[str, str, int], DailyTrackLink] = field(default_factory=dict)
    by_date_title: dict[tuple[str, str], DailyTrackLink] = field(default_factory=dict)
    by_date_hour_dur: dict[tuple[str, int, int], DailyTrackLink] = field(default_factory=dict)
    collision_counts: dict[str, int] = field(default_factory=dict)
    rows_scanned: int = 0
    numeric_id_rows: int = 0
    unique_numeric_ids: int = 0
    unsplit_descriptions: int = 0
    date_min: str | None = None
    date_max: str | None = None
    country_counts: dict[str, int] = field(default_factory=dict)


def is_valid_catalog_id(value: Any) -> bool:
    if value is None or isinstance(value, bool):
        return False
    text = str(value).strip()
    return bool(NUMERIC_ID_RE.fullmatch(text))


def is_valid_storefront(value: str | None) -> bool:
    return bool(value and STOREFRONT_RE.fullmatch(value.strip().lower()))


def is_valid_isrc(value: str | None) -> bool:
    return bool(value and ISRC_RE.fullmatch(value.strip().upper()))


def is_valid_mbid(value: str | None) -> bool:
    return bool(value and MBID_RE.fullmatch(value.strip()))


def normalize_loose_punct(value: Any) -> str:
    text = library.normalize_text(value)
    if not text:
        return ""
    text = (
        text.replace("\u2019", "'")
        .replace("\u2018", "'")
        .replace("\u201c", '"')
        .replace("\u201d", '"')
        .replace("\u2013", "-")
        .replace("\u2014", "-")
        .replace("\u2026", "...")
    )
    text = re.sub(r"[\u200b\u200c\u200d\ufeff]", "", text)
    return re.sub(r"\s+", " ", text).strip()


def split_artist_title(description: str | None) -> tuple[str, str] | None:
    """Conservatively split 'Artist - Title' only when ' - ' appears once."""
    if not description:
        return None
    text = library.clean_display(description)
    if text.count(" - ") != 1:
        return None
    artist, title = text.split(" - ", 1)
    artist = library.clean_display(artist)
    title = library.clean_display(title)
    if not artist or not title:
        return None
    return artist, title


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


def write_json_atomic(path: str | os.PathLike[str], payload: dict[str, Any]) -> Path:
    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=destination.parent
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_path, destination)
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


def _extract_canonical_genres(raw_genres: Any) -> list[str]:
    """Return non-umbrella Apple Music canonical genres in order, never inferred."""
    if not isinstance(raw_genres, list):
        return []
    result: list[str] = []
    seen: set[str] = set()
    for item in raw_genres:
        cleaned = library.clean_display(item)
        normed = library.normalize_text(cleaned)
        if not cleaned or normed in UMBRELLA_GENRES or normed in seen:
            continue
        seen.add(normed)
        result.append(cleaned)
    return result


# ---------------------------------------------------------------------------
# Local Persistent Cache
# ---------------------------------------------------------------------------


class EnrichmentCache:
    """Versioned, atomic local JSON cache with TTL and negative caching."""

    def __init__(self, path: str | os.PathLike[str], clock: ClockCallable = time.time) -> None:
        self.path = Path(path)
        self._clock = clock
        self._entries: dict[str, dict[str, Any]] = {}
        self.hits = 0
        self.misses = 0
        self.stale_hits = 0
        self.dirty = False

    @staticmethod
    def make_key(provider: str, scope: str, identifier: str) -> str:
        return f"{provider}:{scope}:{identifier}"

    def load(self) -> None:
        if not self.path.is_file():
            self._entries = {}
            return
        with open(self.path, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        if not isinstance(data, dict) or data.get("schemaVersion") != CACHE_SCHEMA_VERSION:
            raise EnrichmentError("Unsupported cache schema version")
        entries = data.get("entries")
        if not isinstance(entries, dict):
            raise EnrichmentError("Invalid cache entries payload")
        self._entries = entries

    def save(self) -> Path | None:
        if not self.dirty and self.path.is_file():
            return self.path
        payload = {
            "schemaVersion": CACHE_SCHEMA_VERSION,
            "updatedAt": _utc_now_iso(self._clock()),
            "entries": dict(sorted(self._entries.items())),
        }
        written = write_json_atomic(self.path, payload)
        self.dirty = False
        return written

    def get(self, key: str, *, allow_stale: bool = False) -> dict[str, Any] | None:
        entry = self._entries.get(key)
        if entry is None:
            self.misses += 1
            return None
        fetched_ts = _parse_iso_ts(entry.get("fetchedAt"))
        ttl = entry.get("ttlSeconds", OK_TTL_SECONDS)
        if fetched_ts is not None and isinstance(ttl, (int, float)):
            age = self._clock() - fetched_ts
            if age > ttl:
                if allow_stale:
                    self.stale_hits += 1
                    return entry
                self.misses += 1
                return None
        self.hits += 1
        return entry

    def put(
        self,
        key: str,
        *,
        provider: str,
        scope: str,
        identifier: str,
        status: str,
        lookup_method: str,
        attributes: dict[str, Any] | None = None,
        folksonomy_tags: list[dict[str, Any]] | None = None,
        ttl_seconds: int | None = None,
        note: str | None = None,
    ) -> dict[str, Any]:
        if status == "ok":
            ttl = OK_TTL_SECONDS if ttl_seconds is None else ttl_seconds
        elif status == "not_found":
            ttl = NOT_FOUND_TTL_SECONDS if ttl_seconds is None else ttl_seconds
        else:
            ttl = ERROR_TTL_SECONDS if ttl_seconds is None else ttl_seconds
        record: dict[str, Any] = {
            "provider": provider,
            "scope": scope,
            "catalogId": identifier,
            "status": status,
            "lookupMethod": lookup_method,
            "fetchedAt": _utc_now_iso(self._clock()),
            "ttlSeconds": int(ttl),
        }
        if attributes is not None:
            record["attributes"] = attributes
        if folksonomy_tags is not None:
            record["folksonomyTags"] = folksonomy_tags
        if note:
            record["note"] = note
        self._entries[key] = record
        self.dirty = True
        return record

    def size(self) -> int:
        return len(self._entries)

    def stats(self) -> dict[str, int]:
        return {
            "entries": len(self._entries),
            "hits": self.hits,
            "misses": self.misses,
            "staleHits": self.stale_hits,
        }


# ---------------------------------------------------------------------------
# Daily Track ID Linker & Collision Detection
# ---------------------------------------------------------------------------


def build_daily_track_id_index(daily_csv_path: Path) -> DailyTrackIndex:
    """Build collision-free lookup maps from Daily Tracks CSV to catalog IDs.

    Any key mapping to more than one distinct numeric Track Identifier is
    discarded and counted as a collision (never guessed).
    """
    raw_dtd: dict[tuple[str, str, int], set[tuple[str, str, str]]] = defaultdict(set)
    raw_dt: dict[tuple[str, str], set[tuple[str, str, str]]] = defaultdict(set)
    raw_hd: dict[tuple[str, int, int], set[tuple[str, str, str]]] = defaultdict(set)

    rows_scanned = 0
    numeric_rows = 0
    unsplit = 0
    unique_ids: set[str] = set()
    date_min: str | None = None
    date_max: str | None = None
    countries: Counter[str] = Counter()

    with open(daily_csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            rows_scanned += 1
            tid = (row.get("Track Identifier") or "").strip()
            if not is_valid_catalog_id(tid):
                continue
            numeric_rows += 1
            unique_ids.add(tid)

            country = (row.get("Country") or "").strip().lower()
            if country:
                countries[country] += 1

            dp = (row.get("Date Played") or "").strip()
            dp_iso = f"{dp[:4]}-{dp[4:6]}-{dp[6:8]}" if len(dp) == 8 and dp.isdigit() else ""
            if dp_iso:
                if date_min is None or dp_iso < date_min:
                    date_min = dp_iso
                if date_max is None or dp_iso > date_max:
                    date_max = dp_iso

            parts = split_artist_title(row.get("Track Description"))
            if parts is None:
                unsplit += 1
                art_norm = ""
                title_norm = ""
            else:
                art_norm = library.normalize_text(parts[0])
                title_norm = library.normalize_text(parts[1])

            dur_ms, _ = library.parse_duration_ms(row.get("Play Duration Milliseconds"))
            hours_raw = (row.get("Hours") or "").strip()

            if dp_iso and title_norm:
                raw_dt[(dp_iso, title_norm)].add((tid, art_norm, title_norm))
                if dur_ms is not None:
                    raw_dtd[(dp_iso, title_norm, dur_ms)].add((tid, art_norm, title_norm))
            if dp_iso and dur_ms is not None and "," not in hours_raw and hours_raw.isdigit():
                raw_hd[(dp_iso, int(hours_raw), dur_ms)].add((tid, art_norm, title_norm))

    def finalize(
        raw_map: dict[Any, set[tuple[str, str, str]]], method: str, tier: int
    ) -> tuple[dict[Any, DailyTrackLink], int]:
        unique: dict[Any, DailyTrackLink] = {}
        collisions = 0
        for key, vals in raw_map.items():
            ids = {v[0] for v in vals}
            if len(ids) != 1:
                collisions += 1
                continue
            cid = next(iter(ids))
            artists = {v[1] for v in vals if v[1]}
            titles = {v[2] for v in vals if v[2]}
            # If the same catalog ID ever carries conflicting artists, refuse artist cross-check guess.
            art_val = next(iter(artists)) if len(artists) == 1 else ""
            title_val = next(iter(titles)) if len(titles) == 1 else ""
            unique[key] = DailyTrackLink(
                catalog_id=cid,
                link_method=method,
                expected_artist_norm=art_val,
                expected_title_norm=title_val,
                tier=tier,
            )
        return unique, collisions

    by_dtd, col_dtd = finalize(raw_dtd, "daily_utc_date_title_dur", 1)
    by_dt, col_dt = finalize(raw_dt, "daily_utc_date_title", 2)
    by_hd, col_hd = finalize(raw_hd, "daily_utc_date_hour_dur", 3)

    return DailyTrackIndex(
        by_date_title_dur=by_dtd,
        by_date_title=by_dt,
        by_date_hour_dur=by_hd,
        collision_counts={
            "daily_utc_date_title_dur": col_dtd,
            "daily_utc_date_title": col_dt,
            "daily_utc_date_hour_dur": col_hd,
        },
        rows_scanned=rows_scanned,
        numeric_id_rows=numeric_rows,
        unique_numeric_ids=len(unique_ids),
        unsplit_descriptions=unsplit,
        date_min=date_min,
        date_max=date_max,
        country_counts=dict(countries.most_common()),
    )


def link_event_to_catalog_id(
    *,
    utc_date: str,
    utc_hour: int,
    song_name: str,
    duration_ms: int,
    item_type: str,
    daily_index: DailyTrackIndex,
    include_date_hour_dur: bool = False,
) -> tuple[DailyTrackLink | None, str]:
    """Conservatively link a Play Activity row to a numeric Daily Track ID.

    Returns (DailyTrackLink or None, reason).
    """
    song_norm = library.normalize_text(song_name)
    if song_norm:
        link = daily_index.by_date_title_dur.get((utc_date, song_norm, duration_ms))
        if link is not None:
            return link, "linked"
        link = daily_index.by_date_title.get((utc_date, song_norm))
        if link is not None:
            return link, "linked"
    if include_date_hour_dur and item_type == "ITUNES_STORE_CONTENT":
        link = daily_index.by_date_hour_dur.get((utc_date, utc_hour, duration_ms))
        if link is not None:
            return link, "linked"
    if not song_norm:
        return None, "missing_song_name"
    return None, "no_confident_daily_id_link"


def validate_catalog_song_response(
    attributes: dict[str, Any] | None,
    *,
    local_song: str,
    local_media_ms: int | None,
    expected_artist_norm: str = "",
    duration_tolerance_ms: int = DEFAULT_DURATION_TOLERANCE_MS,
) -> tuple[bool, str, dict[str, Any] | None]:
    """Reject colliding or inconsistent Apple Music catalog song responses.

    Never guesses or infers genres. Returns (accepted, reason, normalized_attrs).
    """
    if not isinstance(attributes, dict):
        return False, "missing_attributes", None

    artist_display = library.clean_display(attributes.get("artistName"))
    if not artist_display:
        return False, "missing_catalog_artist", None

    title_display = library.clean_display(attributes.get("name"))
    album_display = library.clean_display(attributes.get("albumName"))

    if local_song and title_display:
        if normalize_loose_punct(local_song) != normalize_loose_punct(title_display):
            return False, "title_collision", None

    if expected_artist_norm:
        if normalize_loose_punct(expected_artist_norm) != normalize_loose_punct(artist_display):
            return False, "artist_conflict_with_daily_tracks", None

    cat_dur, _ = library.parse_duration_ms(attributes.get("durationInMillis"))
    if local_media_ms is not None and cat_dur is not None:
        if abs(cat_dur - local_media_ms) > duration_tolerance_ms:
            return False, "duration_mismatch", None

    canonical_genres = _extract_canonical_genres(attributes.get("genreNames"))
    normalized = {
        "name": title_display or None,
        "artistName": artist_display,
        "albumName": album_display or None,
        "genre": canonical_genres[0] if canonical_genres else None,
        "genreNames": canonical_genres,
        "rawGenreNames": attributes.get("genreNames") if isinstance(attributes.get("genreNames"), list) else [],
        "durationInMillis": cat_dur,
        "isrc": library.clean_display(attributes.get("isrc")).upper() or None,
        "releaseDate": library.clean_display(attributes.get("releaseDate")) or None,
    }
    return True, "ok", normalized


# ---------------------------------------------------------------------------
# Provider Clients (strictly opt-in; credentials from env only)
# ---------------------------------------------------------------------------


def credential_status() -> dict[str, bool]:
    """Report presence of provider env vars without ever exposing their values."""
    return {
        "appleMusicDeveloperToken": bool(os.environ.get(ENV_APPLE_TOKEN, "").strip()),
        "musicBrainzUserAgent": bool(os.environ.get(ENV_MUSICBRAINZ_UA, "").strip()),
        "lastFmApiKey": bool(os.environ.get(ENV_LASTFM_KEY, "").strip()),
    }


def _chunked(items: list[str], size: int) -> list[list[str]]:
    return [items[i : i + size] for i in range(0, len(items), size)]


class AppleMusicCatalogClient:
    """Batch ID lookup client for Apple Music Catalog API (max 300 IDs/call)."""

    def __init__(
        self,
        storefront: str,
        *,
        token: str | None = None,
        batch_size: int = DEFAULT_BATCH_SIZE,
        min_interval_seconds: float = APPLE_MUSIC_MIN_INTERVAL_SECONDS,
        max_retries: int = 3,
        http_get: HttpGetCallable = _default_http_get,
        sleep_fn: SleepCallable = time.sleep,
        clock: ClockCallable = time.time,
    ) -> None:
        sf = storefront.strip().lower()
        if not is_valid_storefront(sf):
            raise EnrichmentError("Storefront must be a 2-letter lowercase ISO code")
        if not (1 <= batch_size <= MAX_APPLE_MUSIC_IDS_PER_BATCH):
            raise EnrichmentError(
                f"Apple Music batch size must be between 1 and {MAX_APPLE_MUSIC_IDS_PER_BATCH}"
            )
        raw_token = (os.environ.get(ENV_APPLE_TOKEN, "") if token is None else token).strip()
        if not raw_token or any(ch.isspace() for ch in raw_token):
            raise EnrichmentError(
                f"Missing or malformed {ENV_APPLE_TOKEN} environment variable"
            )
        self.storefront = sf
        self._token = raw_token
        self.batch_size = batch_size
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
        headers = {
            "Authorization": f"Bearer {self._token}",
            "Accept": "application/json",
        }
        attempt = 0
        while True:
            self._throttle()
            self.requests_made += 1
            status, resp_headers, body = self._http_get(url, headers, 20.0)
            if status in (401, 403):
                raise EnrichmentError(
                    f"Apple Music API authentication/authorization failed (HTTP {status})"
                )
            if status == 429 or 500 <= status < 600:
                if attempt >= self.max_retries:
                    return status, resp_headers, None
                delay = _parse_retry_after(resp_headers, 2.0 ** (attempt + 1))
                self._sleep(delay)
                attempt += 1
                continue
            if not body:
                return status, resp_headers, None
            try:
                parsed = json.loads(body)
            except ValueError:
                return status, resp_headers, None
            return status, resp_headers, parsed if isinstance(parsed, dict) else None

    def fetch_songs_by_ids(
        self,
        catalog_ids: list[str],
        cache: EnrichmentCache,
        *,
        max_batches: int | None = None,
    ) -> tuple[dict[str, int], set[str]]:
        """Batch-fetch catalog songs by numeric ID, populating cache safely.

        Returns (aggregate_counts, live_fetched_ids_set).
        """
        counts: Counter[str] = Counter()
        live_ids: set[str] = set()
        valid_unique = sorted({cid.strip() for cid in catalog_ids if is_valid_catalog_id(cid)})
        to_fetch: list[str] = []
        for cid in valid_unique:
            key = cache.make_key("apple-music", self.storefront, cid)
            if cache.get(key) is not None:
                counts["cache_hit"] += 1
            else:
                to_fetch.append(cid)

        batches = _chunked(to_fetch, self.batch_size)
        if max_batches is not None:
            batches = batches[: max(0, max_batches)]

        for batch in batches:
            counts["batches_sent"] += 1
            query = urllib.parse.urlencode({"ids": ",".join(batch)})
            url = f"{APPLE_MUSIC_API_BASE}/{self.storefront}/songs?{query}"
            status, _headers, payload = self._get_json(url)
            if status != 200 or payload is None:
                counts["batch_errors"] += 1
                for cid in batch:
                    live_ids.add(cid)
                    cache.put(
                        cache.make_key("apple-music", self.storefront, cid),
                        provider="apple-music",
                        scope=self.storefront,
                        identifier=cid,
                        status="error",
                        lookup_method="catalog_songs_batch_id",
                        note=f"http_{status}",
                    )
                continue

            data_items = payload.get("data")
            found_ids: set[str] = set()
            if isinstance(data_items, list):
                for item in data_items:
                    if not isinstance(item, dict):
                        continue
                    item_id = library.canonical_id(item.get("id"))
                    attrs = item.get("attributes")
                    if not is_valid_catalog_id(item_id) or not isinstance(attrs, dict):
                        continue
                    found_ids.add(item_id)
                    live_ids.add(item_id)
                    sanitized = {
                        "name": attrs.get("name"),
                        "artistName": attrs.get("artistName"),
                        "albumName": attrs.get("albumName"),
                        "genreNames": attrs.get("genreNames") if isinstance(attrs.get("genreNames"), list) else [],
                        "durationInMillis": attrs.get("durationInMillis"),
                        "isrc": attrs.get("isrc"),
                        "releaseDate": attrs.get("releaseDate"),
                    }
                    cache.put(
                        cache.make_key("apple-music", self.storefront, item_id),
                        provider="apple-music",
                        scope=self.storefront,
                        identifier=item_id,
                        status="ok",
                        lookup_method="catalog_songs_batch_id",
                        attributes=sanitized,
                    )
                    counts["fetched_ok"] += 1

            for cid in batch:
                if cid not in found_ids:
                    live_ids.add(cid)
                    cache.put(
                        cache.make_key("apple-music", self.storefront, cid),
                        provider="apple-music",
                        scope=self.storefront,
                        identifier=cid,
                        status="not_found",
                        lookup_method="catalog_songs_batch_id",
                    )
                    counts["not_found"] += 1

        return dict(counts), live_ids

    def fetch_songs_by_isrcs(self, isrcs: list[str]) -> dict[str, list[dict[str, Any]]]:
        """Optional helper for filter[isrc] lookups (max 25 ISRCs per request).

        Returns mapping ISRC -> list of raw attribute dicts (multiple editions
        possible; callers MUST perform collision rejection).
        """
        valid = sorted({i.strip().upper() for i in isrcs if is_valid_isrc(i)})
        grouped: dict[str, list[dict[str, Any]]] = defaultdict(list)
        for batch in _chunked(valid, MAX_APPLE_MUSIC_ISRC_PER_BATCH):
            query = urllib.parse.urlencode({"filter[isrc]": ",".join(batch)})
            url = f"{APPLE_MUSIC_API_BASE}/{self.storefront}/songs?{query}"
            status, _headers, payload = self._get_json(url)
            if status != 200 or payload is None:
                continue
            for item in payload.get("data") or []:
                if not isinstance(item, dict):
                    continue
                attrs = item.get("attributes")
                if not isinstance(attrs, dict):
                    continue
                isrc = library.clean_display(attrs.get("isrc")).upper()
                if isrc:
                    grouped[isrc].append(
                        {
                            "catalogId": library.canonical_id(item.get("id")),
                            "name": attrs.get("name"),
                            "artistName": attrs.get("artistName"),
                            "albumName": attrs.get("albumName"),
                            "genreNames": attrs.get("genreNames") if isinstance(attrs.get("genreNames"), list) else [],
                            "durationInMillis": attrs.get("durationInMillis"),
                            "isrc": isrc,
                        }
                    )
        return dict(grouped)


class MusicBrainzClient:
    """Optional MusicBrainz v2 ISRC lookup client (<= 1 req/sec, CC0 core data)."""

    def __init__(
        self,
        *,
        user_agent: str | None = None,
        min_interval_seconds: float = MUSICBRAINZ_MIN_INTERVAL_SECONDS,
        max_retries: int = 2,
        http_get: HttpGetCallable = _default_http_get,
        sleep_fn: SleepCallable = time.sleep,
        clock: ClockCallable = time.time,
    ) -> None:
        ua = (os.environ.get(ENV_MUSICBRAINZ_UA, "") if user_agent is None else user_agent).strip()
        if not ua or "/" not in ua or ("@" not in ua and "http" not in ua):
            raise EnrichmentError(
                f"{ENV_MUSICBRAINZ_UA} must include app name/version and contact URL or email"
            )
        self._user_agent = ua
        self.min_interval_seconds = max(MUSICBRAINZ_MIN_INTERVAL_SECONDS, float(min_interval_seconds))
        self.max_retries = max(0, int(max_retries))
        self._http_get = http_get
        self._sleep = sleep_fn
        self._clock = clock
        self._last_request_ts: float | None = None
        self.requests_made = 0

    def _throttle(self) -> None:
        if self._last_request_ts is not None:
            remaining = self.min_interval_seconds - (self._clock() - self._last_request_ts)
            if remaining > 0:
                self._sleep(remaining)
        self._last_request_ts = self._clock()

    def fetch_by_isrc(self, isrc: str, cache: EnrichmentCache) -> dict[str, Any]:
        norm_isrc = isrc.strip().upper()
        if not is_valid_isrc(norm_isrc):
            raise EnrichmentError("Invalid ISRC format")
        key = cache.make_key("musicbrainz", "isrc", norm_isrc)
        cached = cache.get(key)
        if cached is not None:
            return cached

        query = urllib.parse.urlencode({"inc": "genres+tags+artist-credits+releases", "fmt": "json"})
        url = f"{MUSICBRAINZ_API_BASE}/isrc/{urllib.parse.quote(norm_isrc)}?{query}"
        headers = {"User-Agent": self._user_agent, "Accept": "application/json"}

        attempt = 0
        status = 0
        payload: dict[str, Any] | None = None
        while True:
            self._throttle()
            self.requests_made += 1
            status, resp_headers, body = self._http_get(url, headers, 20.0)
            if status in (429, 503) and attempt < self.max_retries:
                self._sleep(_parse_retry_after(resp_headers, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if body:
                try:
                    parsed = json.loads(body)
                    if isinstance(parsed, dict):
                        payload = parsed
                except ValueError:
                    payload = None
            break

        if status == 404:
            return cache.put(
                key,
                provider="musicbrainz",
                scope="isrc",
                identifier=norm_isrc,
                status="not_found",
                lookup_method="mb_isrc_lookup",
            )
        if status != 200 or payload is None:
            return cache.put(
                key,
                provider="musicbrainz",
                scope="isrc",
                identifier=norm_isrc,
                status="error",
                lookup_method="mb_isrc_lookup",
                note=f"http_{status}",
            )

        recordings = payload.get("recordings")
        if not isinstance(recordings, list) or not recordings:
            return cache.put(
                key,
                provider="musicbrainz",
                scope="isrc",
                identifier=norm_isrc,
                status="not_found",
                lookup_method="mb_isrc_lookup",
            )

        # Reject ambiguous multi-artist recording collisions across one ISRC.
        artists_seen: set[str] = set()
        genres_out: list[str] = []
        tags_out: list[dict[str, Any]] = []
        seen_genres: set[str] = set()
        for rec in recordings:
            if not isinstance(rec, dict):
                continue
            credits = rec.get("artist-credit") or []
            artist_name = "".join(
                (c.get("name", "") + c.get("joinphrase", "")) if isinstance(c, dict) else ""
                for c in credits
            ).strip()
            if artist_name:
                artists_seen.add(library.normalize_text(artist_name))
            for g in rec.get("genres") or []:
                if isinstance(g, dict) and g.get("name"):
                    gname = library.clean_display(g["name"])
                    gn = library.normalize_text(gname)
                    if gn and gn not in seen_genres:
                        seen_genres.add(gn)
                        genres_out.append(gname)
            for tag in rec.get("tags") or []:
                if isinstance(tag, dict) and tag.get("name"):
                    tags_out.append(
                        {"name": library.clean_display(tag["name"]), "count": int(tag.get("count") or 0)}
                    )

        if len(artists_seen) > 1:
            return cache.put(
                key,
                provider="musicbrainz",
                scope="isrc",
                identifier=norm_isrc,
                status="collision_rejected",
                lookup_method="mb_isrc_lookup",
                note="multiple_artists_for_isrc",
            )

        first = recordings[0] if isinstance(recordings[0], dict) else {}
        credits = first.get("artist-credit") or []
        artist_display = "".join(
            (c.get("name", "") + c.get("joinphrase", "")) if isinstance(c, dict) else ""
            for c in credits
        ).strip()
        return cache.put(
            key,
            provider="musicbrainz",
            scope="isrc",
            identifier=norm_isrc,
            status="ok",
            lookup_method="mb_isrc_lookup",
            attributes={
                "mbid": first.get("id"),
                "name": library.clean_display(first.get("title")) or None,
                "artistName": artist_display or None,
                "genreNames": genres_out,
                "durationInMillis": first.get("length"),
                "license": "CC0-core",
            },
            folksonomy_tags=sorted(tags_out, key=lambda x: (-x["count"], x["name"]))[:20],
        )


class LastFmClient:
    """Optional Last.fm top-tags client (folksonomy tags ONLY, never canonical genre)."""

    def __init__(
        self,
        *,
        api_key: str | None = None,
        min_interval_seconds: float = LASTFM_MIN_INTERVAL_SECONDS,
        http_get: HttpGetCallable = _default_http_get,
        sleep_fn: SleepCallable = time.sleep,
        clock: ClockCallable = time.time,
    ) -> None:
        key = (os.environ.get(ENV_LASTFM_KEY, "") if api_key is None else api_key).strip()
        if not key or any(ch.isspace() for ch in key):
            raise EnrichmentError(f"Missing or malformed {ENV_LASTFM_KEY} environment variable")
        self._api_key = key
        self.min_interval_seconds = max(LASTFM_MIN_INTERVAL_SECONDS, float(min_interval_seconds))
        self._http_get = http_get
        self._sleep = sleep_fn
        self._clock = clock
        self._last_request_ts: float | None = None
        self.requests_made = 0

    def _throttle(self) -> None:
        if self._last_request_ts is not None:
            remaining = self.min_interval_seconds - (self._clock() - self._last_request_ts)
            if remaining > 0:
                self._sleep(remaining)
        self._last_request_ts = self._clock()

    def fetch_top_tags_by_mbid(self, mbid: str, cache: EnrichmentCache) -> dict[str, Any]:
        """Fetch crowd-sourced Last.fm tags by MBID.

        Tags are stored strictly in `folksonomyTags`; `genre` and `genreNames`
        are never populated from Last.fm.
        """
        norm_mbid = mbid.strip().lower()
        if not is_valid_mbid(norm_mbid):
            raise EnrichmentError("Invalid MBID format")
        key = cache.make_key("lastfm", "mbid", norm_mbid)
        cached = cache.get(key)
        if cached is not None:
            return cached

        params = {
            "method": "track.getTopTags",
            "mbid": norm_mbid,
            "api_key": self._api_key,
            "format": "json",
        }
        url = f"{LASTFM_API_BASE}?{urllib.parse.urlencode(params)}"
        headers = {
            "User-Agent": "am-stats-local-enrichment/1.0",
            "Accept": "application/json",
        }
        self._throttle()
        self.requests_made += 1
        status, _resp_headers, body = self._http_get(url, headers, 15.0)
        payload: dict[str, Any] | None = None
        if body:
            try:
                parsed = json.loads(body)
                if isinstance(parsed, dict):
                    payload = parsed
            except ValueError:
                payload = None

        if status != 200 or payload is None:
            return cache.put(
                key,
                provider="lastfm",
                scope="mbid",
                identifier=norm_mbid,
                status="error",
                lookup_method="lastfm_top_tags_mbid",
                note=f"http_{status}",
            )

        err_code = payload.get("error")
        if err_code is not None:
            if int(err_code) == 26:
                raise EnrichmentError("Last.fm API key suspended (error 26)")
            if int(err_code) == 29:
                return cache.put(
                    key,
                    provider="lastfm",
                    scope="mbid",
                    identifier=norm_mbid,
                    status="error",
                    lookup_method="lastfm_top_tags_mbid",
                    note="rate_limited_29",
                )
            return cache.put(
                key,
                provider="lastfm",
                scope="mbid",
                identifier=norm_mbid,
                status="not_found",
                lookup_method="lastfm_top_tags_mbid",
                note=f"lastfm_error_{err_code}",
            )

        toptags = payload.get("toptags") or {}
        raw_tags = toptags.get("tag") if isinstance(toptags, dict) else []
        if isinstance(raw_tags, dict):
            raw_tags = [raw_tags]
        tags: list[dict[str, Any]] = []
        if isinstance(raw_tags, list):
            for tag in raw_tags:
                if not isinstance(tag, dict):
                    continue
                name = library.clean_display(tag.get("name"))
                if not name:
                    continue
                try:
                    count = int(tag.get("count") or 0)
                except (TypeError, ValueError):
                    count = 0
                tags.append({"name": name, "count": count})
        tags.sort(key=lambda item: (-item["count"], item["name"]))

        return cache.put(
            key,
            provider="lastfm",
            scope="mbid",
            identifier=norm_mbid,
            status="ok",
            lookup_method="lastfm_top_tags_mbid",
            attributes={"genre": None, "genreNames": []},
            folksonomy_tags=tags[:20],
            note="folksonomy_tags_only_not_canonical_genre",
        )


# ---------------------------------------------------------------------------
# Overlay Pipeline (Offline-First)
# ---------------------------------------------------------------------------


def classify_export_states(
    match_status: str, match_reason: str, base_genre: str | None
) -> tuple[str, str]:
    """Return independent (exportMatchState, exportGenreState) from local export only."""
    if match_status == "unique":
        export_match = "unique_match"
        export_genre = "present" if base_genre is not None else "missing_on_matched_track"
    elif match_status == "ambiguous":
        export_match = "ambiguous_match"
        export_genre = "unavailable_due_to_match"
    elif match_reason == "missing_title_or_album":
        export_match = "unmatched_missing_title_or_album"
        export_genre = "unavailable_due_to_match"
    else:
        export_match = "unmatched_not_in_library"
        export_genre = "unavailable_due_to_match"
    return export_match, export_genre


def _build_library_ta_to_catalog_ids(tracks: list[dict[str, Any]]) -> dict[tuple[str, str], set[str]]:
    mapping: dict[tuple[str, str], set[str]] = defaultdict(set)
    for track in tracks:
        tn = library.normalize_text(track.get("Title"))
        an = library.normalize_text(track.get("Album"))
        if not tn or not an:
            continue
        for field_name in ("Apple Music Track Identifier", "Purchased Track Identifier"):
            cid = library.canonical_id(track.get(field_name))
            if is_valid_catalog_id(cid):
                mapping[(tn, an)].add(cid)
    return dict(mapping)


def run_enrichment(
    input_path: str | os.PathLike[str],
    *,
    cache_path: str | os.PathLike[str] = DEFAULT_CACHE_PATH,
    storefront: str = DEFAULT_STOREFRONT,
    enable_network: bool = False,
    provider: str = "apple-music",
    include_date_hour_dur: bool = False,
    batch_size: int = DEFAULT_BATCH_SIZE,
    max_batches: int | None = None,
    duration_tolerance_ms: int = DEFAULT_DURATION_TOLERANCE_MS,
    window_days: int = DEFAULT_WINDOW_DAYS,
    apple_client: AppleMusicCatalogClient | None = None,
    on_eligible_ids: Callable[[list[str]], None] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build a separate enriched overlay payload plus aggregate-only report.

    Never modifies input files or analysis/local/dashboard.json.
    """
    sf = storefront.strip().lower()
    if not is_valid_storefront(sf):
        raise EnrichmentError("Storefront must be a 2-letter lowercase ISO code")

    activity_dir = library.locate_activity_dir(input_path)
    tracks = library.load_json_zip(activity_dir / library.TRACKS_ZIP)
    base_index = library.build_track_index(tracks)
    lib_ta_ids = _build_library_ta_to_catalog_ids(tracks)

    daily_csv = activity_dir / library.DAILY_TRACKS_CSV
    daily_index = build_daily_track_id_index(daily_csv)

    cache = EnrichmentCache(cache_path)
    cache.load()

    # Pass 1: stream Play Activity once to discover eligible catalog IDs & endDate.
    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    events_cache_rows: list[tuple[str, str, str, int, str | None, str | None, str, str, int | None, DailyTrackLink | None, str]] = []
    # Tuple: (date_iso, export_match_state, export_genre_state, dur_ms, base_artist, base_genre, song, album, media_ms, link, link_reason)

    total_events = 0
    total_ms = 0
    baseline_unk_artist_events = 0
    baseline_unk_artist_ms = 0
    baseline_unk_genre_events = 0
    baseline_unk_genre_ms = 0
    eligible_ids_all: set[str] = set()
    eligible_ids_by_method: dict[str, set[str]] = defaultdict(set)
    ambiguous_with_lib_ids_events = 0
    ambiguous_with_lib_ids_ms = 0
    end_date_iso: str | None = None

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        ci = {name: idx for idx, name in enumerate(header)}
        missing = [name for name in dashboard.REQUIRED_COLUMNS if name not in ci]
        if missing:
            raise EnrichmentError("Missing required CSV column(s): " + ", ".join(missing))

        i_et = ci["Event Type"]
        i_mt = ci["Media Type"]
        i_dur = ci["Play Duration Milliseconds"]
        i_mdur = ci.get("Media Duration In Milliseconds")
        i_song = ci["Song Name"]
        i_album = ci["Album Name"]
        i_start = ci["Event Start Timestamp"]
        i_off = ci["UTC Offset In Seconds"]
        i_item = ci.get("Item Type")

        for row in reader:
            if library.clean_display(row[i_et] if i_et < len(row) else "") != "PLAY_END":
                continue
            if library.clean_display(row[i_mt] if i_mt < len(row) else "") != "AUDIO":
                continue
            dur_ms, _ = library.parse_duration_ms(row[i_dur] if i_dur < len(row) else "")
            if dur_ms is None:
                continue
            local_dt, _ = dashboard.parse_local_event_start(
                row[i_start] if i_start < len(row) else "",
                row[i_off] if i_off < len(row) else "",
            )
            if local_dt is None:
                continue

            date_iso = local_dt.date().isoformat()
            if end_date_iso is None or date_iso > end_date_iso:
                end_date_iso = date_iso

            total_events += 1
            total_ms += dur_ms

            song = library.clean_display(row[i_song] if i_song < len(row) else "")
            album = library.clean_display(row[i_album] if i_album < len(row) else "")
            status, match_reason, artist_key, genre_key = library.classify_match(song, album, base_index)
            if status == "unique":
                base_artist = dashboard._display_or_none(base_index, "artist_display", artist_key)
                base_genre = dashboard._display_or_none(base_index, "genre_display", genre_key)
            else:
                base_artist = None
                base_genre = None
            export_match_state, export_genre_state = classify_export_states(
                status, match_reason, base_genre
            )

            if base_artist is None:
                baseline_unk_artist_events += 1
                baseline_unk_artist_ms += dur_ms
            if base_genre is None:
                baseline_unk_genre_events += 1
                baseline_unk_genre_ms += dur_ms

            # Only unattributed rows are eligible for enrichment.
            if base_artist is not None and base_genre is not None:
                events_cache_rows.append(
                    (
                        date_iso,
                        export_match_state,
                        export_genre_state,
                        dur_ms,
                        base_artist,
                        base_genre,
                        song,
                        album,
                        None,
                        None,
                        "baseline_complete",
                    )
                )
                continue

            sn = library.normalize_text(song)
            an = library.normalize_text(album)
            if status == "ambiguous" and lib_ta_ids.get((sn, an)):
                ambiguous_with_lib_ids_events += 1
                ambiguous_with_lib_ids_ms += dur_ms

            ts_raw = (row[i_start] if i_start < len(row) else "").strip()
            norm_ts = ts_raw[:-1] + "+00:00" if ts_raw.endswith(("Z", "z")) else ts_raw
            utc_dt = dt.datetime.fromisoformat(norm_ts).astimezone(dt.timezone.utc)
            item_type = library.clean_display(row[i_item] if i_item is not None and i_item < len(row) else "")
            media_ms, _ = library.parse_duration_ms(
                row[i_mdur] if i_mdur is not None and i_mdur < len(row) else ""
            )

            link, link_reason = link_event_to_catalog_id(
                utc_date=utc_dt.date().isoformat(),
                utc_hour=utc_dt.hour,
                song_name=song,
                duration_ms=dur_ms,
                item_type=item_type,
                daily_index=daily_index,
                include_date_hour_dur=include_date_hour_dur,
            )
            if link is not None:
                eligible_ids_all.add(link.catalog_id)
                eligible_ids_by_method[link.link_method].add(link.catalog_id)

            events_cache_rows.append(
                (
                    date_iso,
                    export_match_state,
                    export_genre_state,
                    dur_ms,
                    base_artist,
                    base_genre,
                    song,
                    album,
                    media_ms,
                    link,
                    link_reason,
                )
            )

    if end_date_iso is None:
        raise EnrichmentError("No included AUDIO PLAY_END rows with valid local date")

    end_date = dt.date.fromisoformat(end_date_iso)
    window_start_iso = (end_date - dt.timedelta(days=max(1, window_days) - 1)).isoformat()

    if on_eligible_ids is not None:
        on_eligible_ids(sorted(eligible_ids_all))

    # Optional live Apple Music fetch (strictly gated by enable_network=True).
    fetch_counts: dict[str, int] = {}
    live_fetched_ids: set[str] = set()
    mode = "offline_dry_run"
    if enable_network:
        if provider == "apple-music":
            client = apple_client or AppleMusicCatalogClient(
                sf, batch_size=batch_size
            )
            fetch_counts, live_fetched_ids = client.fetch_songs_by_ids(
                sorted(eligible_ids_all), cache, max_batches=max_batches
            )
            cache.save()
            mode = "online_apple_music"
        else:
            raise EnrichmentError(
                f"Live network mode for provider '{provider}' is not enabled in batch pipeline; use explicit client adapter"
            )

    # Pass 2: build separate overlay rows + aggregate coverage comparison.
    grouped_rows: dict[tuple[Any, ...], int] = defaultdict(int)
    overlay_status_events: Counter[str] = Counter()
    overlay_status_ms: Counter[str] = Counter()
    link_method_events: Counter[str] = Counter()
    link_method_ms: Counter[str] = Counter()
    rejection_events: Counter[str] = Counter()
    rejection_ms: Counter[str] = Counter()

    export_match_ev: Counter[str] = Counter()
    export_match_ms: Counter[str] = Counter()
    export_genre_ev: Counter[str] = Counter()
    export_genre_ms: Counter[str] = Counter()
    cat_lookup_ev: Counter[str] = Counter()
    cat_lookup_ms: Counter[str] = Counter()
    cat_genre_ev: Counter[str] = Counter()
    cat_genre_ms: Counter[str] = Counter()
    cat_source_ev: Counter[str] = Counter()
    cat_source_ms: Counter[str] = Counter()
    cross_tab_ev: Counter[str] = Counter()
    cross_tab_ms: Counter[str] = Counter()

    w30_export_match_ev: Counter[str] = Counter()
    w30_export_match_ms: Counter[str] = Counter()
    w30_export_genre_ev: Counter[str] = Counter()
    w30_export_genre_ms: Counter[str] = Counter()
    w30_cat_lookup_ev: Counter[str] = Counter()
    w30_cat_lookup_ms: Counter[str] = Counter()
    w30_cat_genre_ev: Counter[str] = Counter()
    w30_cat_genre_ms: Counter[str] = Counter()
    w30_cat_source_ev: Counter[str] = Counter()
    w30_cat_source_ms: Counter[str] = Counter()

    all_cached_ids = 0
    all_uncached_ids = 0
    for cid in eligible_ids_all:
        if cache.get(cache.make_key("apple-music", sf, cid)) is not None:
            all_cached_ids += 1
        else:
            all_uncached_ids += 1

    # Reset cache read counters for clean pass-2 reporting.
    eligible_ids_30d: set[str] = set()
    w30_total_events = 0
    w30_total_ms = 0
    w30_base_unk_art_ev = 0
    w30_base_unk_art_ms = 0
    w30_base_unk_gen_ev = 0
    w30_base_unk_gen_ms = 0
    w30_enr_unk_art_ev = 0
    w30_enr_unk_art_ms = 0
    w30_enr_unk_gen_ev = 0
    w30_enr_unk_gen_ms = 0
    w30_eligible_ev = 0
    w30_eligible_ms = 0

    all_enr_unk_art_ev = 0
    all_enr_unk_art_ms = 0
    all_enr_unk_gen_ev = 0
    all_enr_unk_gen_ms = 0
    all_eligible_ev = 0
    all_eligible_ms = 0

    for (
        date_iso,
        export_match_state,
        export_genre_state,
        dur_ms,
        base_artist,
        base_genre,
        song,
        _album,
        media_ms,
        link,
        link_reason,
    ) in events_cache_rows:
        in_window = window_start_iso <= date_iso <= end_date_iso
        if in_window:
            w30_total_events += 1
            w30_total_ms += dur_ms
            if base_artist is None:
                w30_base_unk_art_ev += 1
                w30_base_unk_art_ms += dur_ms
            if base_genre is None:
                w30_base_unk_gen_ev += 1
                w30_base_unk_gen_ms += dur_ms

        enriched_artist = base_artist
        enriched_genre = base_genre
        enr_status = "baseline_attributed"
        apple_lookup_state = "not_needed_baseline_complete"
        apple_genre_state = "not_applicable"
        apple_source = "none"
        prov_provider: str | None = None
        prov_method: str | None = None
        prov_catalog_id: str | None = None
        prov_tier: int | None = None

        if base_artist is None or base_genre is None:
            if link is None:
                enr_status = f"unlinked:{link_reason}"
                apple_lookup_state = (
                    "no_link_missing_song_name"
                    if link_reason == "missing_song_name"
                    else "no_link_no_daily_id"
                )
            else:
                all_eligible_ev += 1
                all_eligible_ms += dur_ms
                link_method_events[link.link_method] += 1
                link_method_ms[link.link_method] += dur_ms
                if in_window:
                    w30_eligible_ev += 1
                    w30_eligible_ms += dur_ms
                    eligible_ids_30d.add(link.catalog_id)

                cache_entry = cache.get(cache.make_key("apple-music", sf, link.catalog_id))
                if cache_entry is None:
                    enr_status = "eligible_uncached"
                    apple_lookup_state = "unchecked_uncached"
                else:
                    apple_source = "live" if link.catalog_id in live_fetched_ids else "cache"
                    c_status = cache_entry.get("status")
                    if c_status == "not_found":
                        enr_status = "cache_not_found"
                        apple_lookup_state = "storefront_miss"
                    elif c_status != "ok":
                        enr_status = f"cache_{c_status}"
                        apple_lookup_state = "failed_lookup"
                    else:
                        accepted, reject_reason, normalized = validate_catalog_song_response(
                            cache_entry.get("attributes"),
                            local_song=song,
                            local_media_ms=media_ms,
                            expected_artist_norm=link.expected_artist_norm,
                            duration_tolerance_ms=duration_tolerance_ms,
                        )
                        if not accepted or normalized is None:
                            enr_status = "collision_rejected"
                            apple_lookup_state = "inconclusive_collision"
                            rejection_events[reject_reason] += 1
                            rejection_ms[reject_reason] += dur_ms
                        else:
                            enr_status = "enriched_apple_music"
                            apple_lookup_state = "returned_record"
                            apple_genre_state = (
                                "returned_genre"
                                if normalized["genre"] is not None
                                else "returned_no_usable_genre"
                            )
                            if enriched_artist is None:
                                enriched_artist = normalized["artistName"]
                            if enriched_genre is None:
                                enriched_genre = normalized["genre"]
                            prov_provider = "apple-music"
                            prov_method = link.link_method
                            prov_catalog_id = link.catalog_id
                            prov_tier = link.tier

        overlay_status_events[enr_status] += 1
        overlay_status_ms[enr_status] += dur_ms
        export_match_ev[export_match_state] += 1
        export_match_ms[export_match_state] += dur_ms
        export_genre_ev[export_genre_state] += 1
        export_genre_ms[export_genre_state] += dur_ms
        cat_lookup_ev[apple_lookup_state] += 1
        cat_lookup_ms[apple_lookup_state] += dur_ms
        cat_genre_ev[apple_genre_state] += 1
        cat_genre_ms[apple_genre_state] += dur_ms
        cat_source_ev[apple_source] += 1
        cat_source_ms[apple_source] += dur_ms
        ct_key = f"{export_match_state}|{export_genre_state}|{apple_lookup_state}|{apple_genre_state}|{apple_source}"
        cross_tab_ev[ct_key] += 1
        cross_tab_ms[ct_key] += dur_ms
        if in_window:
            w30_export_match_ev[export_match_state] += 1
            w30_export_match_ms[export_match_state] += dur_ms
            w30_export_genre_ev[export_genre_state] += 1
            w30_export_genre_ms[export_genre_state] += dur_ms
            w30_cat_lookup_ev[apple_lookup_state] += 1
            w30_cat_lookup_ms[apple_lookup_state] += dur_ms
            w30_cat_genre_ev[apple_genre_state] += 1
            w30_cat_genre_ms[apple_genre_state] += dur_ms
            w30_cat_source_ev[apple_source] += 1
            w30_cat_source_ms[apple_source] += dur_ms

        if enriched_artist is None:
            all_enr_unk_art_ev += 1
            all_enr_unk_art_ms += dur_ms
            if in_window:
                w30_enr_unk_art_ev += 1
                w30_enr_unk_art_ms += dur_ms
        if enriched_genre is None:
            all_enr_unk_gen_ev += 1
            all_enr_unk_gen_ms += dur_ms
            if in_window:
                w30_enr_unk_gen_ev += 1
                w30_enr_unk_gen_ms += dur_ms

        group_key = (
            date_iso,
            base_artist,
            base_genre,
            enriched_artist,
            enriched_genre,
            enr_status,
            export_match_state,
            export_genre_state,
            apple_lookup_state,
            apple_genre_state,
            apple_source,
            prov_provider,
            prov_method,
            prov_catalog_id,
            prov_tier,
        )
        grouped_rows[group_key] += dur_ms

    rows_out = [
        {
            "date": k[0],
            "baselineArtist": k[1],
            "baselineGenre": k[2],
            "artist": k[3],
            "genre": k[4],
            "enrichmentStatus": k[5],
            "exportMatchState": k[6],
            "exportGenreState": k[7],
            "appleCatalogLookupState": k[8],
            "appleCatalogGenreState": k[9],
            "appleCatalogSource": k[10],
            "provenance": (
                {
                    "provider": k[11],
                    "lookupMethod": k[12],
                    "catalogId": k[13],
                    "tier": k[14],
                    "storefront": sf,
                    "source": k[10],
                }
                if k[11] is not None
                else None
            ),
            "milliseconds": ms,
        }
        for k, ms in sorted(
            grouped_rows.items(),
            key=lambda item: (
                item[0][0],
                item[0][3] is None,
                item[0][3] or "",
                item[0][4] is None,
                item[0][4] or "",
                item[0][5],
                item[0][8],
                item[0][13] or "",
            ),
        )
    ]

    def _state_map(ev: Counter[str], ms: Counter[str]) -> dict[str, dict[str, int]]:
        return {k: {"events": ev[k], "ms": ms[k]} for k in sorted(ev)}

    def _pct(part: int, whole: int) -> float:
        return round(100.0 * part / whole, 4) if whole else 0.0

    report: dict[str, Any] = {
        "schemaVersion": OVERLAY_SCHEMA_VERSION,
        "mode": mode,
        "provider": provider,
        "storefront": sf,
        "endDate": end_date_iso,
        "windowStart": window_start_iso,
        "windowDays": window_days,
        "includeDateHourDur": include_date_hour_dur,
        "batchSize": batch_size,
        "durationToleranceMs": duration_tolerance_ms,
        "credentialsPresent": credential_status(),
        "dailyTracksIndex": {
            "rowsScanned": daily_index.rows_scanned,
            "numericIdRows": daily_index.numeric_id_rows,
            "uniqueNumericIds": daily_index.unique_numeric_ids,
            "unsplitDescriptions": daily_index.unsplit_descriptions,
            "dateMin": daily_index.date_min,
            "dateMax": daily_index.date_max,
            "distinctCountries": len(daily_index.country_counts),
            "collisionCounts": daily_index.collision_counts,
        },
        "cache": cache.stats(),
        "fetchCounts": fetch_counts,
        "conservation": {
            "totalEvents": total_events,
            "totalMs": total_ms,
            "overlaySumMs": sum(r["milliseconds"] for r in rows_out),
            "exactMatch": total_ms == sum(r["milliseconds"] for r in rows_out),
        },
        "eligibleCatalogIds": {
            "allTimeUniqueIds": len(eligible_ids_all),
            "windowUniqueIds": len(eligible_ids_30d),
            "byMethodUniqueIds": {k: len(v) for k, v in sorted(eligible_ids_by_method.items())},
            "cachedIds": all_cached_ids,
            "uncachedIds": all_uncached_ids,
            "batchesAt100": (all_uncached_ids + 99) // 100,
            "batchesAt300": (all_uncached_ids + 299) // 300,
            "ambiguousWithLibraryIdsEvents": ambiguous_with_lib_ids_events,
            "ambiguousWithLibraryIdsMs": ambiguous_with_lib_ids_ms,
        },
        "allTime": {
            "totalEvents": total_events,
            "totalMs": total_ms,
            "baselineUnknownArtistEvents": baseline_unk_artist_events,
            "baselineUnknownArtistMs": baseline_unk_artist_ms,
            "baselineUnknownArtistPct": _pct(baseline_unk_artist_ms, total_ms),
            "baselineUnknownGenreEvents": baseline_unk_genre_events,
            "baselineUnknownGenreMs": baseline_unk_genre_ms,
            "eligibleEvents": all_eligible_ev,
            "eligibleMs": all_eligible_ms,
            "eligibleShareOfUnknownPct": _pct(all_eligible_ms, baseline_unk_artist_ms),
            "enrichedUnknownArtistEvents": all_enr_unk_art_ev,
            "enrichedUnknownArtistMs": all_enr_unk_art_ms,
            "enrichedUnknownArtistPct": _pct(all_enr_unk_art_ms, total_ms),
            "enrichedUnknownGenreEvents": all_enr_unk_gen_ev,
            "enrichedUnknownGenreMs": all_enr_unk_gen_ms,
            "recoveredArtistMs": baseline_unk_artist_ms - all_enr_unk_art_ms,
            "recoveredGenreMs": baseline_unk_genre_ms - all_enr_unk_gen_ms,
        },
        "lastWindow": {
            "totalEvents": w30_total_events,
            "totalMs": w30_total_ms,
            "baselineUnknownArtistEvents": w30_base_unk_art_ev,
            "baselineUnknownArtistMs": w30_base_unk_art_ms,
            "baselineUnknownArtistPct": _pct(w30_base_unk_art_ms, w30_total_ms),
            "baselineUnknownGenreEvents": w30_base_unk_gen_ev,
            "baselineUnknownGenreMs": w30_base_unk_gen_ms,
            "eligibleEvents": w30_eligible_ev,
            "eligibleMs": w30_eligible_ms,
            "eligibleShareOfUnknownPct": _pct(w30_eligible_ms, w30_base_unk_art_ms),
            "enrichedUnknownArtistEvents": w30_enr_unk_art_ev,
            "enrichedUnknownArtistMs": w30_enr_unk_art_ms,
            "enrichedUnknownArtistPct": _pct(w30_enr_unk_art_ms, w30_total_ms),
            "enrichedUnknownGenreEvents": w30_enr_unk_gen_ev,
            "enrichedUnknownGenreMs": w30_enr_unk_gen_ms,
            "recoveredArtistMs": w30_base_unk_art_ms - w30_enr_unk_art_ms,
            "recoveredGenreMs": w30_base_unk_gen_ms - w30_enr_unk_gen_ms,
        },
        "semanticNote": (
            "Export match/genre states and Apple catalog lookup/genre states are "
            "independent. storefront_miss means not returned by the queried "
            "storefront API only; it never implies global Apple Music catalog "
            "absence, availability in other storefronts, or local download status."
        ),
        "exportMatchStateBreakdown": _state_map(export_match_ev, export_match_ms),
        "exportGenreStateBreakdown": _state_map(export_genre_ev, export_genre_ms),
        "appleCatalogLookupStateBreakdown": _state_map(cat_lookup_ev, cat_lookup_ms),
        "appleCatalogGenreStateBreakdown": _state_map(cat_genre_ev, cat_genre_ms),
        "appleCatalogSourceBreakdown": _state_map(cat_source_ev, cat_source_ms),
        "stateCrossTab": _state_map(cross_tab_ev, cross_tab_ms),
        "lastWindowStateBreakdowns": {
            "exportMatchState": _state_map(w30_export_match_ev, w30_export_match_ms),
            "exportGenreState": _state_map(w30_export_genre_ev, w30_export_genre_ms),
            "appleCatalogLookupState": _state_map(w30_cat_lookup_ev, w30_cat_lookup_ms),
            "appleCatalogGenreState": _state_map(w30_cat_genre_ev, w30_cat_genre_ms),
            "appleCatalogSource": _state_map(w30_cat_source_ev, w30_cat_source_ms),
        },
        "statusBreakdown": {
            k: {"events": overlay_status_events[k], "ms": overlay_status_ms[k]}
            for k in sorted(overlay_status_events)
        },
        "linkMethodBreakdown": {
            k: {"events": link_method_events[k], "ms": link_method_ms[k]}
            for k in sorted(link_method_events)
        },
        "collisionRejections": {
            k: {"events": rejection_events[k], "ms": rejection_ms[k]}
            for k in sorted(rejection_events)
        },
        "groupedRows": len(rows_out),
    }

    payload: dict[str, Any] = {
        "schemaVersion": OVERLAY_SCHEMA_VERSION,
        "mode": mode,
        "provider": provider,
        "storefront": sf,
        "endDate": end_date_iso,
        "semanticNote": report["semanticNote"],
        "baselineConservation": report["conservation"],
        "aggregateCoverage": {
            "allTime": report["allTime"],
            "lastWindow": report["lastWindow"],
            "eligibleCatalogIds": report["eligibleCatalogIds"],
            "exportMatchStateBreakdown": report["exportMatchStateBreakdown"],
            "exportGenreStateBreakdown": report["exportGenreStateBreakdown"],
            "appleCatalogLookupStateBreakdown": report["appleCatalogLookupStateBreakdown"],
            "appleCatalogGenreStateBreakdown": report["appleCatalogGenreStateBreakdown"],
            "appleCatalogSourceBreakdown": report["appleCatalogSourceBreakdown"],
            "stateCrossTab": report["stateCrossTab"],
            "lastWindowStateBreakdowns": report["lastWindowStateBreakdowns"],
            "collisionRejections": report["collisionRejections"],
        },
        "rows": rows_out,
    }
    return payload, report


def format_report(report: dict[str, Any], output_path: str | os.PathLike[str] | None = None) -> str:
    """Render aggregate-only diagnostics (no names, IDs, or credentials)."""
    dt_idx = report["dailyTracksIndex"]
    elig = report["eligibleCatalogIds"]
    at = report["allTime"]
    lw = report["lastWindow"]
    cons = report["conservation"]
    creds = report["credentialsPresent"]

    def _hm(ms: int) -> str:
        h, m = divmod(round(ms / 60_000), 60)
        return f"{h}h{m:02d}m"

    lines = [
        f"Mode: {report['mode']} (provider={report['provider']}, storefront={report['storefront']}, include_date_hour_dur={report['includeDateHourDur']})",
        (
            "Credentials present (boolean only): "
            f"apple_music={creds['appleMusicDeveloperToken']}, "
            f"musicbrainz={creds['musicBrainzUserAgent']}, "
            f"lastfm={creds['lastFmApiKey']}"
        ),
        (
            f"Conservation: events={cons['totalEvents']}, total_ms={cons['totalMs']}, "
            f"overlay_sum_ms={cons['overlaySumMs']}, exact_match={cons['exactMatch']}"
        ),
        (
            f"Daily Tracks index: rows={dt_idx['rowsScanned']}, numeric_id_rows={dt_idx['numericIdRows']}, "
            f"unique_ids={dt_idx['uniqueNumericIds']}, dates={dt_idx['dateMin']}..{dt_idx['dateMax']}, "
            f"countries={dt_idx['distinctCountries']}, collisions={dt_idx['collisionCounts']}"
        ),
        (
            f"Eligible catalog IDs: all_time_unique={elig['allTimeUniqueIds']}, "
            f"window_unique={elig['windowUniqueIds']}, cached={elig['cachedIds']}, "
            f"uncached={elig['uncachedIds']}, batches@100={elig['batchesAt100']}, batches@300={elig['batchesAt300']}"
        ),
        (
            f"Eligible by method (unique IDs): {elig['byMethodUniqueIds']}; "
            f"ambiguous_with_library_ids={elig['ambiguousWithLibraryIdsEvents']} ev ({_hm(elig['ambiguousWithLibraryIdsMs'])})"
        ),
        (
            f"All time: total={_hm(at['totalMs'])} ({at['totalMs']} ms), "
            f"baseline_unk={_hm(at['baselineUnknownArtistMs'])} ({at['baselineUnknownArtistPct']:.2f}%), "
            f"eligible={at['eligibleEvents']} ev / {_hm(at['eligibleMs'])} ({at['eligibleShareOfUnknownPct']:.2f}% of unk), "
            f"enriched_unk={_hm(at['enrichedUnknownArtistMs'])} ({at['enrichedUnknownArtistPct']:.2f}%)"
        ),
        (
            f"Last {report['windowDays']}d ({report['windowStart']}..{report['endDate']}): "
            f"total={_hm(lw['totalMs'])} ({lw['totalMs']} ms), "
            f"baseline_unk={_hm(lw['baselineUnknownArtistMs'])} ({lw['baselineUnknownArtistPct']:.2f}%), "
            f"eligible={lw['eligibleEvents']} ev / {_hm(lw['eligibleMs'])} ({lw['eligibleShareOfUnknownPct']:.2f}% of unk), "
            f"enriched_unk={_hm(lw['enrichedUnknownArtistMs'])} ({lw['enrichedUnknownArtistPct']:.2f}%)"
        ),
        f"Cache stats: {report['cache']}",
        f"Export match states (all time): {report['exportMatchStateBreakdown']}",
        f"Export genre states (all time): {report['exportGenreStateBreakdown']}",
        f"Apple catalog lookup states (all time, storefront={report['storefront']}): {report['appleCatalogLookupStateBreakdown']}",
        f"Apple catalog genre states (all time): {report['appleCatalogGenreStateBreakdown']}",
        f"Apple catalog source (all time): {report['appleCatalogSourceBreakdown']}",
        f"Collision rejections: {report['collisionRejections']}",
        f"Grouped overlay rows: {report['groupedRows']}",
    ]
    if output_path is not None:
        lines.append(f"Wrote overlay to {output_path}")
    return "\n".join(lines)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Offline-first optional metadata enrichment overlay for Apple Music "
            "exports (network disabled unless --enable-network is passed)."
        )
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Activity folder.")
    parser.add_argument("--cache", default=DEFAULT_CACHE_PATH, help="Private local cache JSON path.")
    parser.add_argument("--output", default=DEFAULT_OVERLAY_PATH, help="Separate overlay JSON path.")
    parser.add_argument("--summary-output", default=None, help="Optional aggregate-only JSON summary path.")
    parser.add_argument("--storefront", default=DEFAULT_STOREFRONT, help="2-letter ISO storefront (default: us).")
    parser.add_argument(
        "--provider",
        choices=("apple-music", "musicbrainz", "lastfm"),
        default="apple-music",
        help="Enrichment provider (default: apple-music).",
    )
    parser.add_argument(
        "--enable-network",
        action="store_true",
        help="Explicit opt-in required before making any outbound HTTP requests.",
    )
    parser.add_argument(
        "--include-date-hour-dur",
        action="store_true",
        help="Include lower-tier (UTC date, UTC hour, exact ms) link for ITUNES_STORE_CONTENT.",
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=DEFAULT_BATCH_SIZE,
        help="Apple Music batch size (1..300, default: 100).",
    )
    parser.add_argument(
        "--max-batches",
        type=int,
        default=None,
        help="Optional cap on number of live API batches.",
    )
    parser.add_argument(
        "--duration-tolerance-ms",
        type=int,
        default=DEFAULT_DURATION_TOLERANCE_MS,
        help="Max allowed |catalog_dur - media_dur| ms before collision rejection (default: 5000).",
    )
    parser.add_argument(
        "--window-days",
        type=int,
        default=DEFAULT_WINDOW_DAYS,
        help="Trailing window days for coverage summary (default: 30).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        payload, report = run_enrichment(
            args.input,
            cache_path=args.cache,
            storefront=args.storefront,
            enable_network=args.enable_network,
            provider=args.provider,
            include_date_hour_dur=args.include_date_hour_dur,
            batch_size=args.batch_size,
            max_batches=args.max_batches,
            duration_tolerance_ms=args.duration_tolerance_ms,
            window_days=args.window_days,
        )
        out_path = write_json_atomic(args.output, payload)
        if args.summary_output:
            write_json_atomic(args.summary_output, report)
    except EnrichmentError as exc:
        print(f"Enrichment failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"Enrichment failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    print(format_report(report, out_path))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
