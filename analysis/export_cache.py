#!/usr/bin/env python3
"""Versioned, atomic, private offline cache for report outputs.

CLI commands key their outputs by the full content fingerprint of every source
export file they read, the relevant analysis-module code fingerprint, and the
command options.  A warm repeat therefore skips re-parsing the export and
returns byte-for-byte identical outputs.  Any miss, mismatch, corruption, or
write failure falls back transparently to recomputation.

Entries live under ignored ``analysis/local/export-cache/`` by default and
contain only the same private report bytes the command already writes.  Files
are 0600 inside 0700 directories and replaced atomically.  Stdlib JSON/gzip
only; no pickle, executable formats, network, or raw log output.

Environment controls:
- ``AM_STATS_EXPORT_CACHE=off`` (or ``0``/``false``/``no``/``none``) disables
  the cache; any other non-empty value overrides the cache root directory.
- ``AM_STATS_EXPORT_CACHE_REFRESH=1`` forces recomputation and replacement.
"""

from __future__ import annotations

import gzip
import hashlib
import json
import os
import re
import sys
import tempfile
import zlib
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

CACHE_SCHEMA_VERSION = 1
ENV_CACHE = "AM_STATS_EXPORT_CACHE"
ENV_REFRESH = "AM_STATS_EXPORT_CACHE_REFRESH"
_THIS_DIR = Path(__file__).resolve().parent
DEFAULT_CACHE_ROOT = _THIS_DIR / "local" / "export-cache"
_DISABLED_VALUES = frozenset({"0", "off", "false", "no", "none", "disable", "disabled"})
_TRUE_VALUES = frozenset({"1", "true", "yes", "on"})
_SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$")
_COMPONENT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,60}$")


class CacheError(Exception):
    """Internal cache validation/IO failure; callers recompute instead."""


def cache_enabled() -> bool:
    raw = os.environ.get(ENV_CACHE)
    if raw is None:
        return True
    return raw.strip().lower() not in _DISABLED_VALUES


def refresh_requested() -> bool:
    raw = os.environ.get(ENV_REFRESH)
    return raw is not None and raw.strip().lower() in _TRUE_VALUES


def resolve_cache_root(root: str | os.PathLike[str] | None = None) -> Path | None:
    if not cache_enabled():
        return None
    if root is not None:
        return Path(root)
    raw = os.environ.get(ENV_CACHE)
    if raw is not None and raw.strip():
        return Path(raw.strip()).expanduser()
    return DEFAULT_CACHE_ROOT


def _file_digest(path: Path) -> str:
    with open(path, "rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def fingerprint_inputs(inputs: Iterable[tuple[str, str | os.PathLike[str] | None]]) -> str:
    """Content fingerprint of labeled input files (missing files are explicit)."""
    digest = hashlib.sha256()
    digest.update(f"export-cache-inputs-v{CACHE_SCHEMA_VERSION}\x00".encode())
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
        try:
            size = path.stat().st_size
            file_digest = _file_digest(path)
        except OSError as exc:
            raise CacheError("Input file is unreadable") from exc
        digest.update(f"file\x00{size}\x00{file_digest}\x00".encode())
    return digest.hexdigest()


def code_fingerprint(modules: Iterable[Any]) -> str:
    """Fingerprint of the cache module and the supplied analysis modules."""
    digest = hashlib.sha256()
    digest.update(f"export-cache-code-v{CACHE_SCHEMA_VERSION}\x00".encode())
    seen: set[str] = set()
    for module in (sys.modules[__name__], *modules):
        name = str(getattr(module, "__name__", ""))
        if name in seen:
            continue
        seen.add(name)
        path = Path(getattr(module, "__file__", "") or "")
        try:
            data = path.read_bytes()
        except OSError as exc:
            raise CacheError("Relevant analysis module is unreadable") from exc
        digest.update(f"{name}\x00{path.name}\x00".encode())
        digest.update(data)
        digest.update(b"\x00")
    return digest.hexdigest()


def _canonical_options(options: Mapping[str, Any]) -> bytes:
    def normalize(value: Any) -> Any:
        if isinstance(value, os.PathLike):
            return os.fspath(value)
        if isinstance(value, Path):
            return str(value)
        if isinstance(value, Mapping):
            return {str(k): normalize(v) for k, v in sorted(value.items(), key=lambda kv: str(kv[0]))}
        if isinstance(value, (list, tuple)):
            return [normalize(v) for v in value]
        if isinstance(value, (str, int, float, bool)) or value is None:
            return value
        return repr(value)

    normalized = normalize(options)
    return json.dumps(
        normalized, ensure_ascii=True, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")


def compute_key(
    component: str,
    version: int,
    *,
    inputs: Iterable[tuple[str, str | os.PathLike[str] | None]],
    options: Mapping[str, Any],
    modules: Iterable[Any],
) -> str:
    """Stable cache key hash for one component invocation."""
    if not _COMPONENT_RE.match(component):
        raise CacheError("Invalid cache component name")
    digest = hashlib.sha256()
    digest.update(
        f"export-cache-key-v{CACHE_SCHEMA_VERSION}\x00{component}\x00{int(version)}\x00".encode()
    )
    digest.update(fingerprint_inputs(inputs).encode("ascii"))
    digest.update(b"\x00")
    digest.update(code_fingerprint(modules).encode("ascii"))
    digest.update(b"\x00")
    digest.update(_canonical_options(options))
    return digest.hexdigest()


def _validate_name(name: str) -> None:
    if not _SAFE_NAME.match(name):
        raise CacheError("Invalid cache output name")


def _entry_dir(root: Path, component: str, key: str) -> Path:
    if not _COMPONENT_RE.match(component) or not re.fullmatch(r"[0-9a-f]{64}", key):
        raise CacheError("Invalid cache entry identity")
    return Path(root) / component / key


def _atomic_write(
    path: Path, data: bytes, *, mode: int = 0o600, private_parent: bool = False
) -> None:
    parent = path.parent
    if private_parent:
        parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            os.chmod(parent, 0o700)
        except OSError:
            pass
    else:
        parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise CacheError("Refusing to replace a symlink cache path")
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(parent)
    )
    temporary_path = Path(temporary_name)
    try:
        os.fchmod(descriptor, mode)
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary_path, mode)
        os.replace(temporary_path, path)
        try:
            os.chmod(path, mode)
        except OSError:
            pass
    except BaseException:
        try:
            temporary_path.unlink()
        except OSError:
            pass
        raise


def write_atomic_bytes(path: str | os.PathLike[str], data: bytes) -> Path:
    """Write report bytes atomically via a same-directory temporary file."""
    destination = Path(path)
    _atomic_write(destination, data, mode=0o600)
    return destination


def load_cached(
    component: str,
    version: int,
    key: str,
    names: Sequence[str],
    *,
    root: str | os.PathLike[str] | None = None,
) -> dict[str, bytes] | None:
    """Return validated output bytes for a cache entry, or None on any miss."""
    if not cache_enabled() or refresh_requested():
        return None
    cache_root = resolve_cache_root(root)
    if cache_root is None:
        return None
    try:
        if cache_root.is_symlink():
            return None
        entry = _entry_dir(cache_root, component, key)
        if entry.is_symlink() or not entry.is_dir():
            return None
        manifest_path = entry / "manifest.json"
        if manifest_path.is_symlink() or not manifest_path.is_file():
            return None
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if not isinstance(manifest, dict):
            return None
        if manifest.get("schemaVersion") != CACHE_SCHEMA_VERSION:
            return None
        if manifest.get("component") != component:
            return None
        if manifest.get("version") != int(version):
            return None
        if manifest.get("key") != key:
            return None
        files = manifest.get("files")
        if not isinstance(files, dict):
            return None
        requested = list(names)
        if set(files) != set(requested):
            return None
        outputs: dict[str, bytes] = {}
        for name in requested:
            _validate_name(name)
            metadata = files.get(name)
            if not isinstance(metadata, dict):
                return None
            data_path = entry / (name + ".gz")
            if data_path.is_symlink() or not data_path.is_file():
                return None
            compressed = data_path.read_bytes()
            data = gzip.decompress(compressed)
            if len(data) != metadata.get("size"):
                return None
            if hashlib.sha256(data).hexdigest() != metadata.get("sha256"):
                return None
            outputs[name] = data
        return outputs
    except (
        CacheError,
        OSError,
        ValueError,
        TypeError,
        KeyError,
        EOFError,
        gzip.BadGzipFile,
        zlib.error,
        UnicodeDecodeError,
    ):
        return None


def store_cached(
    component: str,
    version: int,
    key: str,
    outputs: Mapping[str, bytes],
    *,
    root: str | os.PathLike[str] | None = None,
) -> bool:
    """Best-effort atomic cache write; never raises to callers."""
    if not cache_enabled():
        return False
    cache_root = resolve_cache_root(root)
    if cache_root is None:
        return False
    try:
        if cache_root.is_symlink():
            return False
        entry = _entry_dir(cache_root, component, key)
        if entry.is_symlink():
            return False
        entry.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            os.chmod(cache_root, 0o700)
            os.chmod(entry.parent, 0o700)
            os.chmod(entry, 0o700)
        except OSError:
            pass
        manifest_files: dict[str, dict[str, Any]] = {}
        for name in sorted(outputs):
            _validate_name(name)
            data = bytes(outputs[name])
            compressed = gzip.compress(data, compresslevel=4, mtime=0)
            _atomic_write(
                entry / (name + ".gz"),
                compressed,
                mode=0o600,
                private_parent=True,
            )
            manifest_files[name] = {
                "size": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
            }
        manifest = {
            "schemaVersion": CACHE_SCHEMA_VERSION,
            "component": component,
            "version": int(version),
            "key": key,
            "files": manifest_files,
        }
        encoded = json.dumps(
            manifest, ensure_ascii=True, sort_keys=True, separators=(",", ":")
        ).encode("utf-8")
        _atomic_write(
            entry / "manifest.json", encoded, mode=0o600, private_parent=True
        )
        try:
            directory_fd = os.open(str(entry), os.O_RDONLY)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
        except OSError:
            pass
        return True
    except (CacheError, OSError, ValueError, TypeError):
        return False
