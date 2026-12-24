#!/usr/bin/env python3
"""Versioned, atomic, private persistent cache for the validated Event table.

The cache stores only the exact, unfiltered ``events.Event`` records returned by
``events.load_events`` (before session reconstruction, eligibility filtering,
splits, or any fitted ML state).  Values are encoded with stdlib JSON (gzip
compressed); pickle and executable formats are never used.  Cache entries are
validated against the source content fingerprint, relevant extraction-code
fingerprint, and cache schema before use.  Any miss, mismatch, corruption, or
permission/write failure falls back transparently to the source loader.

Default location: ignored ``analysis/local/event-cache/events.json.gz``.
Opt out with ``use_cache=False`` or ``AM_STATS_EVENT_CACHE=off``.  Force a
source refresh with ``refresh=True`` or ``AM_STATS_EVENT_CACHE_REFRESH=1``.
Set ``AM_STATS_EVENT_CACHE=/path`` to override the cache file path.
"""

from __future__ import annotations

import gzip
import hashlib
import json
import os
import stat
import sys
import tempfile
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import dashboard  # noqa: E402
import events as events_module  # noqa: E402
import history  # noqa: E402
import library  # noqa: E402
import music_metadata  # noqa: E402
import private_io  # noqa: E402
import segments  # noqa: E402

CACHE_SCHEMA_VERSION = 1
ENV_CACHE = "AM_STATS_EVENT_CACHE"
ENV_REFRESH = "AM_STATS_EVENT_CACHE_REFRESH"
DEFAULT_CACHE_PATH = _THIS_DIR / "local" / "event-cache" / "events.json.gz"
_DISABLED_VALUES = frozenset({"0", "off", "false", "no", "none", "disable", "disabled"})
_TRUE_VALUES = frozenset({"1", "true", "yes", "on"})

_EVENT_FIELDS = (
    "row",
    "start_ms",
    "duration_ms",
    "offset_s",
    "device",
    "track",
    "context",
    "end_reason",
    "genre",
    "artist",
    "shuffle",
    "autoplay",
    "crossfade",
    "item_type",
)
_INT_FIELDS = frozenset({"row", "start_ms", "duration_ms", "offset_s"})
_BOOL_FIELDS = frozenset({"crossfade"})
_OPTIONAL_BOOL_FIELDS = frozenset({"shuffle", "autoplay"})
_STRING_FIELDS = frozenset({"end_reason"})
_OPTIONAL_STRING_FIELDS = frozenset(
    {"device", "track", "context", "genre", "artist", "item_type"}
)

_FINGERPRINT_MODULES = (
    events_module,
    dashboard,
    history,
    library,
    segments,
    music_metadata,
)


class CacheError(Exception):
    """Internal cache validation/IO failure; callers fall back to the source."""


def _enabled_env() -> bool:
    raw = os.environ.get(ENV_CACHE)
    if raw is None:
        return True
    return raw.strip().lower() not in _DISABLED_VALUES


def resolve_cache_path(cache_path: str | os.PathLike[str] | None = None) -> Path | None:
    """Resolve an explicit path, environment override, or default ignored path."""
    if cache_path is not None:
        return Path(cache_path)
    raw = os.environ.get(ENV_CACHE)
    if raw is not None:
        value = raw.strip()
        if value.lower() in _DISABLED_VALUES:
            return None
        if value:
            return Path(value).expanduser()
    return DEFAULT_CACHE_PATH


def _refresh_env() -> bool:
    raw = os.environ.get(ENV_REFRESH)
    return raw is not None and raw.strip().lower() in _TRUE_VALUES


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def source_fingerprint(activity_dir: Path) -> str:
    """Content fingerprint of every input consumed to derive the Event table."""
    digest = hashlib.sha256()
    digest.update(f"event-cache-source-v{CACHE_SCHEMA_VERSION}\x00".encode())
    required = (
        ("play_activity", Path(activity_dir) / library.PLAY_ACTIVITY_CSV),
        ("library_tracks", Path(activity_dir) / library.TRACKS_ZIP),
    )
    for label, path in required:
        if not path.is_file():
            raise CacheError(f"Missing source input: {label}")
        digest.update(f"{label}\x00{path.stat().st_size}\x00{_sha256_file(path)}\x00".encode())
    daily = Path(activity_dir) / library.DAILY_TRACKS_CSV
    if daily.is_file():
        digest.update(
            f"daily_tracks\x00{daily.stat().st_size}\x00{_sha256_file(daily)}\x00".encode()
        )
    else:
        digest.update(b"daily_tracks\x00missing\x00")
    return digest.hexdigest()


def code_fingerprint() -> str:
    """Fingerprint of extraction code and cached Event schema."""
    digest = hashlib.sha256()
    digest.update(
        f"event-cache-code-v{CACHE_SCHEMA_VERSION}\x00".encode()
    )
    digest.update((",".join(_EVENT_FIELDS) + "\x00").encode())
    for module in _FINGERPRINT_MODULES:
        path = Path(module.__file__ or "")
        digest.update(f"{module.__name__}\x00{path.name}\x00".encode())
        try:
            with open(path, "rb") as handle:
                for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                    digest.update(chunk)
        except OSError as exc:
            raise CacheError("Relevant extraction module is unreadable") from exc
        digest.update(b"\x00")
    return digest.hexdigest()


def _event_to_row(event: Any) -> list[Any]:
    return [getattr(event, name) for name in _EVENT_FIELDS]


def _row_to_event(row: Any) -> Any:
    if not isinstance(row, list) or len(row) != len(_EVENT_FIELDS):
        raise CacheError("Invalid cached event row shape")
    for value, name in zip(row, _EVENT_FIELDS):
        if name in _INT_FIELDS:
            if type(value) is not int:
                raise CacheError("Invalid cached integer field")
        elif name in _BOOL_FIELDS:
            if type(value) is not bool:
                raise CacheError("Invalid cached boolean field")
        elif name in _OPTIONAL_BOOL_FIELDS:
            if value is not None and type(value) is not bool:
                raise CacheError("Invalid cached optional boolean field")
        elif name in _STRING_FIELDS:
            if type(value) is not str:
                raise CacheError("Invalid cached string field")
        elif name in _OPTIONAL_STRING_FIELDS:
            if value is not None and type(value) is not str:
                raise CacheError("Invalid cached optional string field")
        else:  # pragma: no cover - defensive schema guard
            raise CacheError("Unknown cached event field")
    event = events_module.Event(**dict(zip(_EVENT_FIELDS, row)))
    for original, name in zip(row, _EVENT_FIELDS):
        if getattr(event, name) != original or type(getattr(event, name)) is not type(original):
            raise CacheError("Cached event round-trip mismatch")
    return event


def _read_cache(
    path: Path, *, source_fp: str, code_fp: str
) -> list[Any] | None:
    if path.is_symlink() or not path.is_file():
        return None
    try:
        if stat.S_IMODE(path.stat().st_mode) & 0o077:
            os.chmod(path, 0o600)
    except OSError:
        pass
    try:
        with open(path, "rb") as handle:
            raw = handle.read()
        payload = json.loads(gzip.decompress(raw).decode("utf-8"))
        if not isinstance(payload, dict):
            raise CacheError("Cache payload is not an object")
        if payload.get("schemaVersion") != CACHE_SCHEMA_VERSION:
            return None
        if payload.get("columns") != list(_EVENT_FIELDS):
            return None
        if payload.get("sourceFingerprint") != source_fp:
            return None
        if payload.get("codeFingerprint") != code_fp:
            return None
        rows = payload.get("events")
        if not isinstance(rows, list):
            raise CacheError("Cache events payload is not a list")
        if payload.get("eventCount") != len(rows):
            raise CacheError("Cache event count mismatch")
        events = [_row_to_event(row) for row in rows]
        if len(events) != len(rows):  # pragma: no cover - defensive
            raise CacheError("Cache event list mismatch")
        return events
    except CacheError:
        raise
    except (OSError, EOFError, ValueError, TypeError, gzip.BadGzipFile, UnicodeDecodeError):
        raise CacheError("Unreadable or corrupt cache file") from None


def _write_cache(
    path: Path,
    events: list[Any],
    *,
    source_fp: str,
    code_fp: str,
) -> None:
    payload = {
        "schemaVersion": CACHE_SCHEMA_VERSION,
        "sourceFingerprint": source_fp,
        "codeFingerprint": code_fp,
        "columns": list(_EVENT_FIELDS),
        "eventCount": len(events),
        "events": [_event_to_row(event) for event in events],
    }
    encoded = json.dumps(
        payload, ensure_ascii=False, separators=(",", ":"), allow_nan=False
    ).encode("utf-8")
    compressed = gzip.compress(encoded, compresslevel=4, mtime=0)

    parent = private_io.ensure_private_parent(path)
    if path.is_symlink():
        raise CacheError("Refusing to replace a symlink cache path")
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(parent)
    )
    temporary_path = Path(temporary_name)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(compressed)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary_path, 0o600)
        os.replace(temporary_path, path)
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
        try:
            directory_fd = os.open(str(parent), os.O_RDONLY)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
        except OSError:
            pass
    except BaseException:
        try:
            temporary_path.unlink()
        except OSError:
            pass
        raise


def load_events(
    root: str | os.PathLike[str],
    *,
    cache_path: str | os.PathLike[str] | None = None,
    use_cache: bool = True,
    refresh: bool = False,
) -> list[Any]:
    """Return exact Event records, using the validated cache when available."""
    if not use_cache or not _enabled_env():
        return events_module.load_events(Path(root))
    path = resolve_cache_path(cache_path)
    if path is None:
        return events_module.load_events(Path(root))
    force_refresh = refresh or _refresh_env()

    try:
        activity_dir = dashboard.locate_activity_dir(Path(root))
    except Exception:
        # Preserve the source loader's exact error type/message.
        return events_module.load_events(Path(root))

    try:
        source_fp = source_fingerprint(activity_dir)
        code_fp = code_fingerprint()
    except Exception:
        return events_module.load_events(Path(root))

    if not force_refresh:
        try:
            cached = _read_cache(path, source_fp=source_fp, code_fp=code_fp)
        except Exception:
            cached = None
        if cached is not None:
            return cached

    events = events_module.load_events(Path(root))
    try:
        # Re-fingerprint source so a concurrent replacement is never cached
        # under the fingerprint observed before loading.
        after_fp = source_fingerprint(activity_dir)
        if after_fp == source_fp:
            _write_cache(path, events, source_fp=source_fp, code_fp=code_fp)
    except Exception:
        # Cache writes are best-effort; source results remain authoritative.
        pass
    return events


def cache_info(
    root: str | os.PathLike[str],
    *,
    cache_path: str | os.PathLike[str] | None = None,
) -> dict[str, Any]:
    """Privacy-safe cache metadata for diagnostics (no event content)."""
    path = resolve_cache_path(cache_path)
    if path is None:
        return {"enabled": False, "cachePath": None, "exists": False}
    activity_dir = dashboard.locate_activity_dir(Path(root))
    source_fp = source_fingerprint(activity_dir)
    code_fp = code_fingerprint()
    try:
        cached = _read_cache(path, source_fp=source_fp, code_fp=code_fp)
        valid = cached is not None
        count = len(cached) if cached is not None else 0
    except Exception:
        valid = False
        count = 0
    return {
        "enabled": True,
        "cachePath": str(path),
        "exists": path.is_file(),
        "valid": valid,
        "eventCount": count,
        "sourceFingerprint": source_fp,
        "codeFingerprint": code_fp,
    }
