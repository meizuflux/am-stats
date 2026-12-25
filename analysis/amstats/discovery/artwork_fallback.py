#!/usr/bin/env python3
"""Opt-in network fallback for album artwork (offline by default).

The local-first artwork pipeline (`just artwork`, using MusicLibraryBridge and
the local Music library) should always run first. This script is a separate,
explicit opt-in fallback for machines where local artwork is unavailable:
it reads numeric catalog IDs from the local Apple Music export, asks the US
iTunes Lookup service for `artworkUrl100`/`artworkUrl60`, and stores the
downloaded images plus a schemaVersion 1 manifest under the private ignored
`analysis/local/artwork/itunes/` directory.

Without `--enable-network` it makes no network requests and writes nothing.
Stdout prints aggregate counts only: no titles, names, IDs, URLs, or paths.
Reuses the opt-in/throttle/private-atomic-write approach from
`analysis/itunes_lookup.py`; mock HTTP tests are in `test_artwork_fallback.py`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import struct
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import unicodedata
from collections import Counter
from pathlib import Path
from typing import Any, Callable

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.storage import private_io  # noqa: E402
from amstats.identity import enrichment  # noqa: E402
from amstats.ingestion import library  # noqa: E402

DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT_DIR = "analysis/local/artwork/itunes"
DEFAULT_COUNTRY = "us"
ITUNES_LOOKUP_BASE = "https://itunes.apple.com/lookup"
ITUNES_LOOKUP_BATCH_SIZE = 100
ITUNES_MIN_INTERVAL_SECONDS = 3.2
MAX_ARTWORK_BYTES = 8 * 1024 * 1024
ALLOWED_ARTWORK_HOST_SUFFIXES = (".mzstatic.com",)
MANIFEST_SCHEMA_VERSION = 1
KEY_VERSION_PREFIX = "artwork-key-v1"
COUNTRY_RE = re.compile(r"^[a-z]{2}$")
SIZE_TOKEN_RE = re.compile(r"/\d+x\d+bb\.(jpg|jpeg|png)$", re.IGNORECASE)

HttpGetJsonCallable = Callable[[str, dict[str, str], float], tuple[int, dict[str, str], str]]
HttpGetBytesCallable = Callable[[str, dict[str, str], float], tuple[int, dict[str, str], bytes]]
SleepCallable = Callable[[float], None]
ClockCallable = Callable[[], float]


class ArtworkFallbackError(Exception):
    """Safe error without personal data, identifiers, or URLs."""


def normalize_key_text(value: Any) -> str:
    text = unicodedata.normalize("NFC", "" if value is None else str(value)).lower()
    return re.sub(r"\s+", " ", text).strip()


def hash_key(kind: str, parts: list[str]) -> str:
    joined = "\x1f".join([KEY_VERSION_PREFIX, kind, *parts])
    return hashlib.sha256(joined.encode("utf-8")).hexdigest()


def is_valid_country(value: Any) -> bool:
    return isinstance(value, str) and bool(COUNTRY_RE.fullmatch(value.strip().lower()))


def normalize_country(value: str) -> str:
    cc = (value or "").strip().lower()
    if not is_valid_country(cc):
        raise ArtworkFallbackError("Country must be a 2-letter lowercase ISO code")
    return cc


def collect_catalog_ids(input_path: str | os.PathLike[str]) -> list[str]:
    """Collect unique numeric catalog IDs from the local Library Tracks zip."""
    activity = library.locate_activity_dir(input_path)
    tracks = library.load_json_zip(activity / library.TRACKS_ZIP)
    if not isinstance(tracks, list):
        raise ArtworkFallbackError("Library Tracks export is not a list")
    ids: set[str] = set()
    for track in tracks:
        if not isinstance(track, dict):
            continue
        for key in ("Apple Music Track Identifier", "Purchased Track Identifier"):
            value = library.canonical_id(track.get(key))
            if enrichment.is_valid_catalog_id(value):
                ids.add(value)
    return sorted(ids)


def _default_http_get(url: str, headers: dict[str, str], timeout: float = 20.0) -> tuple[int, dict[str, str], bytes]:
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read(MAX_ARTWORK_BYTES + 1)
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            return int(resp.status), resp_headers, body
    except urllib.error.HTTPError as exc:
        body = exc.read(MAX_ARTWORK_BYTES + 1) if exc.fp else b""
        resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        return int(exc.code), resp_headers, body


def _default_http_json(url: str, headers: dict[str, str], timeout: float = 20.0) -> tuple[int, dict[str, str], str]:
    status, resp_headers, body = _default_http_get(url, headers, timeout)
    return status, resp_headers, body[:MAX_ARTWORK_BYTES].decode("utf-8", errors="replace")


_parse_retry_after = enrichment._parse_retry_after


def validate_artwork_url(url: Any) -> str | None:
    """Allow only HTTPS artwork URLs on Apple's mzstatic host."""
    if not isinstance(url, str) or not url:
        return None
    try:
        parsed = urllib.parse.urlsplit(url)
    except ValueError:
        return None
    if parsed.scheme != "https" or not parsed.hostname:
        return None
    host = parsed.hostname.lower()
    if not any(host.endswith(suffix) for suffix in ALLOWED_ARTWORK_HOST_SUFFIXES):
        return None
    return url


def select_artwork_url(item: dict[str, Any], prefer_large: bool = True) -> str | None:
    """Pick artworkUrl100 then artworkUrl60; optionally request 600x600bb art."""
    for key in ("artworkUrl100", "artworkUrl60"):
        candidate = validate_artwork_url(item.get(key))
        if candidate is None:
            continue
        if prefer_large:
            parsed = urllib.parse.urlsplit(candidate)
            replaced = SIZE_TOKEN_RE.sub("/600x600bb.\\1", parsed.path)
            if replaced != parsed.path:
                candidate = urllib.parse.urlunsplit(
                    (parsed.scheme, parsed.netloc, replaced, parsed.query, parsed.fragment)
                )
        return candidate
    return None


def detect_image_format(data: bytes) -> str | None:
    if data.startswith(b"\xff\xd8\xff"):
        return "jpeg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    return None


def parse_image_dimensions(data: bytes, fmt: str) -> tuple[int, int] | None:
    if fmt == "png":
        if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
            return None
        width, height = struct.unpack(">II", data[16:24])
        return (width, height) if width > 0 and height > 0 else None
    if fmt == "jpeg":
        i = 2
        length = len(data)
        while i + 9 < length:
            if data[i] != 0xFF:
                i += 1
                continue
            marker = data[i + 1]
            i += 2
            if marker in (0xD8, 0xD9) or 0xD0 <= marker <= 0xD7:
                continue
            if i + 2 > length:
                return None
            seg_len = struct.unpack(">H", data[i : i + 2])[0]
            if seg_len < 2 or i + seg_len > length:
                return None
            if marker in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                if seg_len < 7:
                    return None
                height, width = struct.unpack(">HH", data[i + 3 : i + 7])
                return (width, height) if width > 0 and height > 0 else None
            i += seg_len
    return None


def _ensure_private_dir(path: Path) -> None:
    # private_io derives the directory to create from a destination path.
    private_io.ensure_private_parent(path / "manifest.json")
    try:
        os.chmod(path, private_io.PRIVATE_DIR_MODE)
    except OSError:
        pass


def _write_private_bytes_atomic(data: bytes, destination: Path) -> None:
    _ensure_private_dir(destination.parent)
    private_io.write_bytes_atomic(destination, data)


def _write_private_json_atomic(payload: dict[str, Any], destination: Path) -> None:
    _ensure_private_dir(destination.parent)
    private_io.write_json_atomic(destination, payload, sort_keys=True)


def load_existing_manifest(path: Path) -> dict[str, Any] | None:
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict) or data.get("schemaVersion") != MANIFEST_SCHEMA_VERSION:
        return None
    if not isinstance(data.get("entries"), list) or not isinstance(data.get("index"), dict):
        return None
    return data


class ArtworkLookupClient:
    """Throttled iTunes Lookup artwork client (only used with --enable-network)."""

    def __init__(
        self,
        country: str = DEFAULT_COUNTRY,
        *,
        min_interval_seconds: float = ITUNES_MIN_INTERVAL_SECONDS,
        max_retries: int = 2,
        http_get_json: HttpGetJsonCallable = _default_http_json,
        http_get_bytes: HttpGetBytesCallable = _default_http_get,
        sleep_fn: SleepCallable = time.sleep,
        clock: ClockCallable = time.time,
    ) -> None:
        self.country = normalize_country(country)
        self.min_interval_seconds = max(0.0, float(min_interval_seconds))
        self.max_retries = max(0, int(max_retries))
        self._http_get_json = http_get_json
        self._http_get_bytes = http_get_bytes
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

    def _request_json(self, url: str) -> tuple[int, dict[str, Any] | None]:
        attempt = 0
        while True:
            self._throttle()
            self.requests_made += 1
            try:
                status, headers, body = self._http_get_json(url, {"Accept": "application/json"}, 20.0)
            except Exception:
                if attempt >= self.max_retries:
                    return 0, None
                self._sleep(min(30.0, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if status == 429 or 500 <= status < 600:
                if attempt >= self.max_retries:
                    return status, None
                self._sleep(_parse_retry_after(headers, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if status != 200 or not body:
                return status, None
            try:
                parsed = json.loads(body)
            except ValueError:
                return status, None
            return status, parsed if isinstance(parsed, dict) else None

    def _request_bytes(self, url: str) -> bytes | None:
        attempt = 0
        while True:
            self._throttle()
            self.requests_made += 1
            try:
                status, headers, body = self._http_get_bytes(url, {"Accept": "image/*"}, 20.0)
            except Exception:
                if attempt >= self.max_retries:
                    return None
                self._sleep(min(30.0, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if status == 429 or 500 <= status < 600:
                if attempt >= self.max_retries:
                    return None
                self._sleep(_parse_retry_after(headers, 2.0 ** (attempt + 1)))
                attempt += 1
                continue
            if status != 200 or not body or len(body) > MAX_ARTWORK_BYTES:
                return None
            return body

    def fetch(self, catalog_ids: list[str], output_dir: Path, *, max_batches: int | None = None, prefer_large: bool = True) -> dict[str, int]:
        counts: Counter[str] = Counter()
        cache: dict[str, bytes] = {}
        entries_by_id: dict[str, dict[str, Any]] = {}
        album_artist_index: dict[str, str] = {}
        title_artist_index: dict[str, str] = {}
        catalog_index: dict[str, str] = {}

        manifest_path = output_dir / "manifest.json"
        existing = load_existing_manifest(manifest_path)
        if existing is not None:
            for entry in existing.get("entries", []):
                if isinstance(entry, dict) and isinstance(entry.get("id"), str):
                    entries_by_id[entry["id"]] = entry
            idx = existing.get("index", {})
            if isinstance(idx.get("albumArtist"), dict):
                album_artist_index.update(idx["albumArtist"])
            if isinstance(idx.get("titleArtist"), dict):
                title_artist_index.update(idx["titleArtist"])
            if isinstance(idx.get("catalogId"), dict):
                catalog_index.update(idx["catalogId"])
            counts["existingEntries"] = len(entries_by_id)
        elif manifest_path.exists():
            # Preserve an unreadable/incompatible manifest before replacing it.
            counts["existingManifestCorrupt"] = 1
            try:
                corrupt_bytes = manifest_path.read_bytes()
                _write_private_bytes_atomic(corrupt_bytes, output_dir / "manifest.json.corrupt")
                counts["corruptManifestBackedUp"] = 1
            except OSError:
                counts["manifest_failed"] += 1
                return dict(counts)

        batches = [catalog_ids[i : i + ITUNES_LOOKUP_BATCH_SIZE] for i in range(0, len(catalog_ids), ITUNES_LOOKUP_BATCH_SIZE)]
        if max_batches is not None:
            batches = batches[: max(0, max_batches)]
        counts["validIds"] = len(catalog_ids)

        image_dir = output_dir / "images"
        for batch in batches:
            counts["batches_sent"] += 1
            query = urllib.parse.urlencode({"id": ",".join(batch), "country": self.country, "entity": "song"})
            status, payload = self._request_json(f"{ITUNES_LOOKUP_BASE}?{query}")
            if status != 200 or payload is None or not isinstance(payload.get("results"), list):
                counts["batch_errors"] += 1
                continue
            found: dict[str, dict[str, Any]] = {}
            for item in payload.get("results"):
                if not isinstance(item, dict):
                    continue
                cid = library.canonical_id(item.get("trackId"))
                if enrichment.is_valid_catalog_id(cid):
                    found[cid] = item
            for cid in batch:
                item = found.get(cid)
                if item is None:
                    counts["not_found"] += 1
                    continue
                counts["lookup_ok"] += 1
                url = select_artwork_url(item, prefer_large=prefer_large)
                if url is None:
                    counts["no_artwork_url"] += 1
                    continue
                if url in cache:
                    data = cache[url]
                else:
                    data = self._request_bytes(url)
                    if data is None:
                        counts["download_failed"] += 1
                        continue
                    cache[url] = data
                fmt = detect_image_format(data)
                dims = parse_image_dimensions(data, fmt) if fmt else None
                if fmt is None or dims is None:
                    counts["invalid_image"] += 1
                    continue
                content_hash = hashlib.sha256(data).hexdigest()
                ext = "jpg" if fmt == "jpeg" else "png"
                relative = f"images/{content_hash}.{ext}"
                try:
                    image_path = image_dir / f"{content_hash}.{ext}"
                    if not image_path.is_file() or image_path.stat().st_size != len(data):
                        _write_private_bytes_atomic(data, image_path)
                except OSError:
                    counts["write_failed"] += 1
                    continue
                entries_by_id[content_hash] = {
                    "id": content_hash,
                    "file": relative,
                    "contentHash": content_hash,
                    "source": "itunes-network-fallback",
                    "sourceFormat": fmt,
                    "format": fmt,
                    "byteSize": len(data),
                    "width": dims[0],
                    "height": dims[1],
                }
                title_key = hash_key("titleArtist", [normalize_key_text(item.get("trackName")), normalize_key_text(item.get("artistName"))])
                album_key = hash_key("albumArtist", [normalize_key_text(item.get("collectionName")), normalize_key_text(item.get("artistName"))])
                catalog_key = hash_key("catalogId", [normalize_key_text(cid)])
                title_artist_index[title_key] = content_hash
                album_artist_index[album_key] = content_hash
                catalog_index[catalog_key] = content_hash
                counts["downloaded"] += 1

        _ensure_private_dir(output_dir)
        _ensure_private_dir(image_dir)
        manifest = {
            "schemaVersion": MANIFEST_SCHEMA_VERSION,
            "source": "itunes-network-fallback",
            "entries": [entries_by_id[k] for k in sorted(entries_by_id)],
            "index": {
                "albumArtist": dict(sorted(album_artist_index.items())),
                "titleArtist": dict(sorted(title_artist_index.items())),
                "catalogId": dict(sorted(catalog_index.items())),
            },
        }
        try:
            _write_private_json_atomic(manifest, output_dir / "manifest.json")
        except OSError:
            counts["manifest_failed"] += 1
            return dict(counts)
        counts["manifestEntries"] = len(entries_by_id)
        counts["manifestKeys"] = len(album_artist_index) + len(title_artist_index) + len(catalog_index)
        return dict(counts)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Opt-in iTunes artwork fallback (offline by default)."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export directory or activity zip root")
    parser.add_argument("--output-dir", default=DEFAULT_OUTPUT_DIR, help="Private artwork output directory")
    parser.add_argument("--country", default=DEFAULT_COUNTRY, help="2-letter lowercase country code")
    parser.add_argument(
        "--enable-network",
        action="store_true",
        help="Explicitly allow live iTunes Lookup and artwork downloads (disabled by default)",
    )
    parser.add_argument("--max-batches", type=int, default=None, help="Optional cap on lookup batches")
    parser.add_argument(
        "--no-prefer-large",
        action="store_true",
        help="Use the returned artworkUrl100/60 size instead of requesting 600x600bb",
    )
    return parser


def main(
    argv: list[str] | None = None,
    *,
    http_get_json: HttpGetJsonCallable = _default_http_json,
    http_get_bytes: HttpGetBytesCallable = _default_http_get,
    sleep_fn: SleepCallable = time.sleep,
    clock: ClockCallable = time.time,
) -> int:
    args = build_parser().parse_args(argv)
    try:
        country = normalize_country(args.country)
        if args.max_batches is not None and args.max_batches < 0:
            raise ArtworkFallbackError("--max-batches must be non-negative")
        ids = collect_catalog_ids(args.input)
        counts: dict[str, int] = {}
        requests_made = 0
        if args.enable_network:
            client = ArtworkLookupClient(
                country,
                http_get_json=http_get_json,
                http_get_bytes=http_get_bytes,
                sleep_fn=sleep_fn,
                clock=clock,
            )
            counts = client.fetch(
                ids,
                Path(args.output_dir),
                max_batches=args.max_batches,
                prefer_large=not args.no_prefer_large,
            )
            requests_made = client.requests_made
            mode = "online_itunes_artwork_fallback"
        else:
            mode = "offline_dry_run"
            counts["validIds"] = len(ids)
        print(f"mode={mode}")
        print(f"country={country}")
        print(f"eligibleIds={len(ids)}")
        print(f"requestsMade={requests_made}")
        for key in (
            "validIds",
            "existingEntries",
            "existingManifestCorrupt",
            "corruptManifestBackedUp",
            "batches_sent",
            "batch_errors",
            "lookup_ok",
            "not_found",
            "no_artwork_url",
            "downloaded",
            "download_failed",
            "invalid_image",
            "write_failed",
            "manifest_failed",
            "manifestEntries",
            "manifestKeys",
        ):
            print(f"{key}={counts.get(key, 0)}")
        if counts.get("manifest_failed", 0) > 0:
            print("Artwork fallback failed: manifest write failed", file=sys.stderr)
            return 1
        return 0
    except (ArtworkFallbackError, FileNotFoundError):
        print("Artwork fallback failed: input or options are invalid", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"Artwork fallback failed: {type(exc).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
