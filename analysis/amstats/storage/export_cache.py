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
from concurrent.futures import ThreadPoolExecutor
import os
import re
import sys
import tempfile
import zlib
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

from amstats.storage import private_io

CACHE_SCHEMA_VERSION = 1
ENV_CACHE = "AM_STATS_EXPORT_CACHE"
ENV_REFRESH = "AM_STATS_EXPORT_CACHE_REFRESH"
_THIS_DIR = Path(__file__).resolve().parents[2]
DEFAULT_CACHE_ROOT = _THIS_DIR / "local" / "export-cache"
_DISABLED_VALUES = frozenset({"0", "off", "false", "no", "none", "disable", "disabled"})
_TRUE_VALUES = frozenset({"1", "true", "yes", "on"})
_SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$")
_COMPONENT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,60}$")
_STREAM_CHUNK_BYTES = 4 * 1024 * 1024
_GZIP_COMPRESS_LEVEL = 1
_RAW_STREAM_SUFFIXES = frozenset({".duckdb"})
_VALID_ENCODINGS = frozenset({"gzip", "raw"})
_CACHE_EXCEPTIONS = (
    OSError, ValueError, TypeError, KeyError, EOFError,
    gzip.BadGzipFile, zlib.error, UnicodeDecodeError,
)
_last_cache_hit: bool | None = None


def _record_hit(hit: bool) -> None:
    global _last_cache_hit
    _last_cache_hit = hit


def clear_last_hit() -> None:
    """Reset per-stage cache hit tracking (used by the unified pipeline)."""
    _record_hit(None)


def consume_last_hit() -> bool | None:
    """Return and clear whether the most recent cache lookup hit."""
    global _last_cache_hit
    result = _last_cache_hit
    _last_cache_hit = None
    return result


class CacheError(Exception):
    """Internal cache validation/IO failure; callers recompute instead."""


_CACHE_FAILURES = (CacheError, *_CACHE_EXCEPTIONS)


def _remove_file(path: Path) -> None:
    try:
        path.unlink()
    except OSError:
        pass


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
    return private_io.file_digest_cached(path)[1]


def _lookup_precomputed_digest(
    precomputed: Mapping[Any, Any] | None, path: Path
) -> tuple[int, str] | None:
    if precomputed is None:
        return None
    for key in (path, str(path)):
        try:
            entry = precomputed.get(key)
        except TypeError:
            continue
        if entry is None:
            continue
        if (
            isinstance(entry, (tuple, list))
            and len(entry) == 2
            and isinstance(entry[0], int)
            and not isinstance(entry[0], bool)
            and entry[0] >= 0
            and isinstance(entry[1], str)
        ):
            return int(entry[0]), entry[1]
    return None


def fingerprint_inputs(
    inputs: Iterable[tuple[str, str | os.PathLike[str] | None]],
    *,
    precomputed_digests: Mapping[Path, tuple[int, str]] | None = None,
) -> str:
    """Content fingerprint of labeled input files (missing files are explicit).

    File digests are memoized per process against each file's stat signature, so
    repeated stages in one Python process read and hash a large export at most
    once until the file is modified.  ``precomputed_digests`` optionally
    supplies already verified ``(size, sha256)`` pairs keyed by path to avoid
    even the stat-verified cache lookup (a size mismatch falls back to hashing).
    """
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
        size: int | None = None
        file_digest: str | None = None
        precomputed = _lookup_precomputed_digest(precomputed_digests, path)
        if precomputed is not None:
            expected_size, candidate_digest = precomputed
            try:
                current_size = path.stat().st_size
            except OSError as exc:
                raise CacheError("Input file is unreadable") from exc
            if current_size == expected_size:
                size = expected_size
                file_digest = candidate_digest
        if size is None or file_digest is None:
            try:
                size, file_digest = private_io.file_digest_cached(path)
            except OSError as exc:
                raise CacheError("Input file is unreadable") from exc
        digest.update(f"file\x00{size}\x00{file_digest}\x00".encode())
    return digest.hexdigest()


def code_fingerprint(modules: Iterable[Any]) -> str:
    """Fingerprint of the cache module and the supplied analysis modules.

    Module contents use the same stat-verified process digest memo as data
    inputs, so overlapping stage module sets never re-read unchanged source.
    """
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
            _size, module_digest = private_io.file_digest_cached(path)
        except OSError as exc:
            raise CacheError("Relevant analysis module is unreadable") from exc
        digest.update(f"{name}\x00{path.name}\x00{module_digest}\x00".encode())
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
    precomputed_digests: Mapping[Path, tuple[int, str]] | None = None,
) -> str:
    """Stable cache key hash for one component invocation."""
    if not _COMPONENT_RE.match(component):
        raise CacheError("Invalid cache component name")
    digest = hashlib.sha256()
    digest.update(
        f"export-cache-key-v{CACHE_SCHEMA_VERSION}\x00{component}\x00{int(version)}\x00".encode()
    )
    digest.update(
        fingerprint_inputs(inputs, precomputed_digests=precomputed_digests).encode(
            "ascii"
        )
    )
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


def _atomic_write(path: Path, data: bytes, *, mode: int = 0o600) -> None:
    try:
        private_io.write_bytes_atomic(path, data)
    except OSError as exc:
        if "symlink" in str(exc).lower():
            raise CacheError("Refusing to replace a symlink cache path") from exc
        raise
    if mode != 0o600:
        try:
            os.chmod(path, mode)
        except OSError:
            pass


def _fsync_directory(directory: Path) -> None:
    try:
        descriptor = os.open(str(directory), os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
    except OSError:
        pass


def _store_streamed_entry(
    source: Path, destination: Path, *, encoding: str = "gzip"
) -> dict[str, Any]:
    """Compress (or raw-copy) one file into a private temp, then publish it."""
    if encoding not in _VALID_ENCODINGS:
        raise CacheError("Invalid cache stream encoding")
    if destination.is_symlink():
        raise CacheError("Refusing to replace a symlink cache path")
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=str(destination.parent)
    )
    temporary = Path(temp_name)
    handle = None
    digest = hashlib.sha256()
    size = 0
    try:
        os.fchmod(descriptor, 0o600)
        handle = os.fdopen(descriptor, "wb")
        descriptor = -1
        with handle:
            if encoding == "raw":
                sink: Any = handle
            else:
                sink = gzip.GzipFile(
                    filename="",
                    mode="wb",
                    fileobj=handle,
                    compresslevel=_GZIP_COMPRESS_LEVEL,
                    mtime=0,
                )
            try:
                with open(source, "rb") as raw:
                    while chunk := raw.read(_STREAM_CHUNK_BYTES):
                        digest.update(chunk)
                        size += len(chunk)
                        sink.write(chunk)
            finally:
                if sink is not handle:
                    sink.close()
            handle.flush()
            os.fsync(handle.fileno())
        handle = None
        os.chmod(temporary, 0o600)
        os.replace(temporary, destination)
        try:
            os.chmod(destination, 0o600)
        except OSError:
            pass
        _fsync_directory(destination.parent)
    except BaseException:
        if handle is not None:
            handle.close()
        if descriptor != -1:
            os.close(descriptor)
        _remove_file(temporary)
        raise
    return {"size": size, "sha256": digest.hexdigest(), "encoding": encoding}


def _stage_streamed_cache_file(
    data_path: Path,
    destination: Path,
    expected_size: int,
    expected_sha256: str,
    *,
    encoding: str = "gzip",
) -> Path:
    """Bounded-memory gzip/raw copy into a private temp next to destination."""
    if encoding not in _VALID_ENCODINGS:
        raise CacheError("Invalid cache stream encoding")
    if data_path.is_symlink() or not data_path.is_file():
        raise CacheError("Cached stream is missing")
    if destination.is_symlink():
        raise CacheError("Refusing to replace a symlink output path")
    private_io.ensure_private_parent(destination)
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.",
        suffix=".tmp",
        dir=str(destination.parent),
    )
    temporary = Path(temp_name)
    handle = None
    digest = hashlib.sha256()
    size = 0
    try:
        os.fchmod(descriptor, 0o600)
        handle = os.fdopen(descriptor, "wb")
        descriptor = -1
        with handle:
            with open(data_path, "rb") as raw:
                if encoding == "raw":
                    reader: Any = raw
                else:
                    reader = gzip.GzipFile(fileobj=raw, mode="rb")
                try:
                    while True:
                        limit = min(
                            _STREAM_CHUNK_BYTES, expected_size - size + 1
                        )
                        chunk = reader.read(limit)
                        if not chunk:
                            break
                        size += len(chunk)
                        if size > expected_size:
                            raise CacheError("Cached file exceeds expected size")
                        digest.update(chunk)
                        handle.write(chunk)
                finally:
                    if reader is not raw:
                        reader.close()
            handle.flush()
            os.fsync(handle.fileno())
        handle = None
        if size != expected_size or digest.hexdigest() != expected_sha256:
            raise CacheError("Cached file digest mismatch")
        os.chmod(temporary, 0o600)
        return temporary
    except BaseException:
        if handle is not None:
            handle.close()
        if descriptor != -1:
            os.close(descriptor)
        _remove_file(temporary)
        raise


def write_atomic_bytes(path: str | os.PathLike[str], data: bytes) -> Path:
    """Write report bytes atomically, creating new private parent dirs (0700)."""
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
    _record_hit(False)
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
            size = metadata.get("size")
            expected_digest = metadata.get("sha256")
            if (
                not isinstance(size, int)
                or isinstance(size, bool)
                or size < 0
                or not isinstance(expected_digest, str)
            ):
                return None
            encoding = metadata.get("encoding", "gzip")
            if not isinstance(encoding, str) or encoding not in _VALID_ENCODINGS:
                return None
            data_path = entry / (name + ".gz")
            if data_path.is_symlink() or not data_path.is_file():
                return None
            compressed = data_path.read_bytes()
            data = compressed if encoding == "raw" else gzip.decompress(compressed)
            if len(data) != size:
                return None
            if hashlib.sha256(data).hexdigest() != expected_digest:
                return None
            outputs[name] = data
        _record_hit(True)
        return outputs
    except _CACHE_FAILURES:
        return None


def restore_cached_files(
    component: str,
    version: int,
    key: str,
    names: Sequence[str],
    destinations: Mapping[str, str | os.PathLike[str]],
    *,
    root: str | os.PathLike[str] | None = None,
) -> dict[str, bytes] | None:
    """Restore cached outputs, streaming selected names to file destinations.

    Names present in ``destinations`` are decompressed in bounded chunks into
    private same-directory temp files, verified against the manifest size and
    SHA-256, and published atomically only after every requested output passes
    validation. Names not in ``destinations`` are returned as bytes. Returns
    None on any miss, corruption, or IO failure, leaving destinations intact
    and removing any staged temporary files.
    """
    _record_hit(False)
    if not cache_enabled() or refresh_requested():
        return None
    cache_root = resolve_cache_root(root)
    if cache_root is None:
        return None
    staged: list[tuple[Path, Path]] = []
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
        if not set(destinations).issubset(set(requested)):
            return None
        outputs: dict[str, bytes] = {}
        for name in requested:
            _validate_name(name)
            metadata = files.get(name)
            if not isinstance(metadata, dict):
                return None
            size = metadata.get("size")
            expected_digest = metadata.get("sha256")
            if (
                not isinstance(size, int)
                or isinstance(size, bool)
                or size < 0
                or not isinstance(expected_digest, str)
            ):
                return None
            encoding = metadata.get("encoding", "gzip")
            if not isinstance(encoding, str) or encoding not in _VALID_ENCODINGS:
                return None
            data_path = entry / (name + ".gz")
            if data_path.is_symlink() or not data_path.is_file():
                return None
            if name in destinations:
                destination = Path(destinations[name])
                temporary = _stage_streamed_cache_file(
                    data_path,
                    destination,
                    size,
                    expected_digest,
                    encoding=encoding,
                )
                staged.append((temporary, destination))
            else:
                compressed = data_path.read_bytes()
                data = (
                    compressed if encoding == "raw" else gzip.decompress(compressed)
                )
                if (
                    len(data) != size
                    or hashlib.sha256(data).hexdigest() != expected_digest
                ):
                    return None
                outputs[name] = data
        for temporary, destination in staged:
            if destination.is_symlink():
                raise CacheError("Refusing to replace a symlink output path")
            os.replace(temporary, destination)
            try:
                os.chmod(destination, 0o600)
            except OSError:
                pass
        published = staged
        staged = []
        for directory in {destination.parent for _, destination in published}:
            _fsync_directory(directory)
        _record_hit(True)
        return outputs
    except _CACHE_FAILURES:
        return None
    finally:
        for temporary, _destination in staged:
            _remove_file(temporary)


def store_cached(
    component: str,
    version: int,
    key: str,
    outputs: Mapping[str, bytes],
    *,
    source_paths: Mapping[str, str | os.PathLike[str]] | None = None,
    root: str | os.PathLike[str] | None = None,
) -> bool:
    """Best-effort atomic cache write; never raises to callers.

    ``source_paths`` optionally names outputs whose bytes should be streamed
    from a private file into gzip storage instead of being held in memory.
    """
    if not cache_enabled():
        return False
    cache_root = resolve_cache_root(root)
    if cache_root is None:
        return False
    try:
        streamed = dict(source_paths or {})
        if set(streamed) & set(outputs):
            raise CacheError("Duplicate cache output name")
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
        names = sorted(set(outputs) | set(streamed))

        def store_one(name: str) -> tuple[str, dict[str, Any]]:
            _validate_name(name)
            if name in streamed:
                source = Path(streamed[name])
                encoding = (
                    "raw"
                    if source.suffix.lower() in _RAW_STREAM_SUFFIXES
                    else "gzip"
                )
                return name, _store_streamed_entry(
                    source, entry / (name + ".gz"), encoding=encoding
                )
            data = bytes(outputs[name])
            compressed = gzip.compress(
                data, compresslevel=_GZIP_COMPRESS_LEVEL, mtime=0
            )
            _atomic_write(
                entry / (name + ".gz"),
                compressed,
                mode=0o600,
            )
            return name, {
                "size": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
                "encoding": "gzip",
            }

        if len(names) > 1:
            with ThreadPoolExecutor(max_workers=min(4, len(names))) as pool:
                for name, metadata in pool.map(store_one, names):
                    manifest_files[name] = metadata
        else:
            for name in names:
                key_name, metadata = store_one(name)
                manifest_files[key_name] = metadata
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
        _atomic_write(entry / "manifest.json", encoded, mode=0o600)
        try:
            directory_fd = os.open(str(entry), os.O_RDONLY)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
        except OSError:
            pass
        return True
    except _CACHE_FAILURES:
        return False
