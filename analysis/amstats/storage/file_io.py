"""Atomic write helpers for local reports, caches, and JSON artifacts.

Writes use same-directory temporary files, flush/fsync, and atomic
``os.replace``.
"""

from __future__ import annotations

import hashlib
import json
import os
import tempfile
import threading
from pathlib import Path
from typing import Any

_DIGEST_CACHE_LOCK = threading.Lock()
_DIGEST_CACHE_MAX_ENTRIES = 1024
# Normalized path -> (stat signature, size, sha256 hex digest).  The signature
# includes ctime_ns so same-size, same-mtime in-place edits are re-hashed.
_DIGEST_CACHE: dict[
    str, tuple[tuple[int, int, int, int, int], int, str]
] = {}


def file_stat_signature(path: str | os.PathLike[str]) -> tuple[int, int, int, int, int]:
    status = os.stat(path)
    return (
        int(status.st_dev),
        int(status.st_ino),
        int(status.st_size),
        int(status.st_mtime_ns),
        int(status.st_ctime_ns),
    )


def clear_digest_cache() -> None:
    with _DIGEST_CACHE_LOCK:
        _DIGEST_CACHE.clear()


def file_digest_cached(path: str | os.PathLike[str]) -> tuple[int, str]:
    """Return ``(size, sha256_hex)`` using a stat-verified process memo.

    The memo key is the normalized path and the value is tied to the file's
    ``(dev, ino, size, mtime_ns, ctime_ns)`` signature.  Any observed change
    re-hashes the file; unchanged files are hashed at most once per process.
    """
    key = os.path.abspath(os.fspath(path))
    cached = None
    with _DIGEST_CACHE_LOCK:
        cached = _DIGEST_CACHE.get(key)
    if cached is not None:
        signature, size, digest = cached
        try:
            if file_stat_signature(key) == signature:
                return size, digest
        except OSError:
            pass
    with open(key, "rb") as handle:
        digest = hashlib.file_digest(handle, "sha256").hexdigest()
        status = os.fstat(handle.fileno())
    signature = (
        int(status.st_dev),
        int(status.st_ino),
        int(status.st_size),
        int(status.st_mtime_ns),
        int(status.st_ctime_ns),
    )
    size = int(status.st_size)
    with _DIGEST_CACHE_LOCK:
        if key not in _DIGEST_CACHE and len(_DIGEST_CACHE) >= _DIGEST_CACHE_MAX_ENTRIES:
            _DIGEST_CACHE.pop(next(iter(_DIGEST_CACHE)), None)
        _DIGEST_CACHE[key] = (signature, size, digest)
    return size, digest


def ensure_parent(path: str | os.PathLike[str]) -> Path:
    """Create missing parent directories and return the parent path."""
    parent = Path(path).parent
    parent.mkdir(parents=True, exist_ok=True)
    return parent


def write_bytes_atomic(path: str | os.PathLike[str], data: bytes) -> Path:
    """Atomically write bytes, refusing symlink targets."""
    destination = Path(path)
    if destination.is_symlink():
        raise OSError("Refusing to replace a symlink output path")
    parent = ensure_parent(destination)
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=str(parent)
    )
    temporary = Path(temp_name)
    try:
        try:
            with os.fdopen(descriptor, "wb") as handle:
                descriptor = -1
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
        finally:
            if descriptor != -1:
                os.close(descriptor)
        os.replace(temporary, destination)
    except BaseException:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise
    return destination


def write_text_atomic(
    path: str | os.PathLike[str], content: str, *, encoding: str = "utf-8"
) -> Path:
    """Atomically write UTF-8 text (no newline translation)."""
    return write_bytes_atomic(path, content.encode(encoding))


def write_json_atomic(
    path: str | os.PathLike[str],
    payload: Any,
    *,
    indent: int | None = 2,
    sort_keys: bool = False,
    ensure_ascii: bool = False,
    allow_nan: bool = True,
    trailing_newline: bool = True,
) -> Path:
    """Atomically write formatted JSON (plus optional newline)."""
    content = json.dumps(
        payload,
        ensure_ascii=ensure_ascii,
        indent=indent,
        sort_keys=sort_keys,
        allow_nan=allow_nan,
    )
    if trailing_newline:
        content += "\n"
    return write_text_atomic(path, content)
