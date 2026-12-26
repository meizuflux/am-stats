"""Owner-only helpers for private local reports, caches, and JSON artifacts.

All generated analysis outputs may contain personal listening metadata and are
therefore written with owner-only permissions (files ``0600``, directories
``0700``) using same-directory temporary files, flush/fsync, and atomic
``os.replace``.  Existing arbitrary caller-supplied directories outside the
ignored ``analysis/local/`` private tree are never chmod'ed; only newly created
directories (and the final parent inside ``analysis/local/``) are restricted.
"""

from __future__ import annotations

import hashlib
import json
import os
import tempfile
import threading
from pathlib import Path
from typing import Any

PRIVATE_FILE_MODE = 0o600
PRIVATE_DIR_MODE = 0o700
_PRIVATE_ROOT = Path(__file__).resolve().parents[2] / "local"

_DIGEST_CACHE_LOCK = threading.Lock()
_DIGEST_CACHE_MAX_ENTRIES = 1024
# Normalized path -> (stat signature, size, sha256 hex digest).  The signature
# includes ctime_ns so same-size, same-mtime in-place edits are re-hashed.
_DIGEST_CACHE: dict[
    str, tuple[tuple[int, int, int, int, int], int, str]
] = {}


def file_stat_signature(path: str | os.PathLike[str]) -> tuple[int, int, int, int, int]:
    """Return the metadata tuple that identifies one observed file content."""
    status = os.stat(path)
    return (
        int(status.st_dev),
        int(status.st_ino),
        int(status.st_size),
        int(status.st_mtime_ns),
        int(status.st_ctime_ns),
    )


def clear_digest_cache() -> None:
    """Drop memoized file digests (useful for diagnostics and tests)."""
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
        before = os.fstat(handle.fileno())
        digest = hashlib.file_digest(handle, "sha256").hexdigest()
        after = os.fstat(handle.fileno())
    signature = (
        int(after.st_dev),
        int(after.st_ino),
        int(after.st_size),
        int(after.st_mtime_ns),
        int(after.st_ctime_ns),
    )
    if signature != (
        int(before.st_dev),
        int(before.st_ino),
        int(before.st_size),
        int(before.st_mtime_ns),
        int(before.st_ctime_ns),
    ):
        # Re-read once so a concurrent write never yields a torn memo entry.
        with open(key, "rb") as handle:
            before = os.fstat(handle.fileno())
            digest = hashlib.file_digest(handle, "sha256").hexdigest()
            after = os.fstat(handle.fileno())
        signature = (
            int(after.st_dev),
            int(after.st_ino),
            int(after.st_size),
            int(after.st_mtime_ns),
            int(after.st_ctime_ns),
        )
        if signature != (
            int(before.st_dev),
            int(before.st_ino),
            int(before.st_size),
            int(before.st_mtime_ns),
            int(before.st_ctime_ns),
        ):
            raise OSError("Input file changed while reading")
    size = int(after.st_size)
    with _DIGEST_CACHE_LOCK:
        if key not in _DIGEST_CACHE and len(_DIGEST_CACHE) >= _DIGEST_CACHE_MAX_ENTRIES:
            _DIGEST_CACHE.pop(next(iter(_DIGEST_CACHE)), None)
        _DIGEST_CACHE[key] = (signature, size, digest)
    return size, digest


def _inside_private_root(directory: Path) -> bool:
    try:
        resolved = directory.resolve(strict=False)
        root = _PRIVATE_ROOT.resolve(strict=False)
    except OSError:
        return False
    return resolved == root or root in resolved.parents


def _missing_directories(parent: Path) -> list[Path]:
    missing: list[Path] = []
    cursor = parent
    while not cursor.exists() and cursor != cursor.parent:
        missing.append(cursor)
        cursor = cursor.parent
    return missing


def ensure_private_parent(path: str | os.PathLike[str]) -> Path:
    """Create missing parents with ``0700`` and harden ``analysis/local`` dirs.

    Newly created directories are always restricted to ``0700``.  An existing
    final parent is restricted only when it is ``analysis/local/`` or inside
    it; pre-existing unrelated shared directories are left untouched.
    """
    parent = Path(path).parent
    missing = _missing_directories(parent)
    parent.mkdir(mode=PRIVATE_DIR_MODE, parents=True, exist_ok=True)
    for directory in missing:
        try:
            os.chmod(directory, PRIVATE_DIR_MODE)
        except OSError:
            pass
    if not missing and _inside_private_root(parent):
        try:
            os.chmod(parent, PRIVATE_DIR_MODE)
        except OSError:
            pass
    return parent


def _fsync_directory(directory: Path) -> None:
    try:
        descriptor = os.open(str(directory), os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
    except OSError:
        pass


def write_bytes_atomic(path: str | os.PathLike[str], data: bytes) -> Path:
    """Atomically write bytes to a ``0600`` file, refusing symlink targets."""
    destination = Path(path)
    if destination.is_symlink():
        raise OSError("Refusing to replace a symlink output path")
    parent = ensure_private_parent(destination)
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{destination.name}.", suffix=".tmp", dir=str(parent)
    )
    temporary = Path(temp_name)
    try:
        try:
            os.fchmod(descriptor, PRIVATE_FILE_MODE)
            with os.fdopen(descriptor, "wb") as handle:
                descriptor = -1
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
        finally:
            if descriptor != -1:
                os.close(descriptor)
        os.chmod(temporary, PRIVATE_FILE_MODE)
        os.replace(temporary, destination)
        try:
            os.chmod(destination, PRIVATE_FILE_MODE)
        except OSError:
            pass
        _fsync_directory(parent)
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
    """Atomically write UTF-8 text (no newline translation) to a ``0600`` file."""
    return write_bytes_atomic(path, content.encode(encoding))


def write_outputs_atomic(
    outputs: list[tuple[str | os.PathLike[str], str]],
    *,
    encoding: str = "utf-8",
) -> list[Path]:
    """Atomically write a set of UTF-8 text outputs, all-or-nothing.

    Every payload is staged to a unique owner-only same-directory temporary
    file, flushed and fsynced. Destinations are replaced only after all temps
    are ready; any pre-existing destinations are first moved to unique
    same-directory backups. On failure, already-replaced destinations are
    restored from their backups (or unlinked when newly created) and all
    temps/backups are cleaned up, so the previous output set is preserved and
    no partial private output set remains. Backups are removed only after the
    entire replace phase succeeds.
    """
    planned: list[tuple[Path, Path, int]] = []
    destinations: list[Path] = []
    try:
        for path, content in outputs:
            destination = Path(path)
            if destination.is_symlink():
                raise OSError("Refusing to replace a symlink output path")
            parent = ensure_private_parent(destination)
            if destination.exists() and destination.is_dir():
                raise IsADirectoryError(
                    f"Output path is a directory: {destination.name}"
                )
            descriptor, temp_name = tempfile.mkstemp(
                prefix=f".{destination.name}.", suffix=".tmp", dir=str(parent)
            )
            temporary = Path(temp_name)
            planned.append((destination, temporary, descriptor))
            destinations.append(destination)
            try:
                os.fchmod(descriptor, PRIVATE_FILE_MODE)
                with os.fdopen(descriptor, "w", encoding=encoding, newline="\n") as handle:
                    planned[-1] = (destination, temporary, -1)
                    descriptor = -1
                    handle.write(content)
                    handle.flush()
                    os.fsync(handle.fileno())
            finally:
                if descriptor != -1:
                    os.close(descriptor)
            os.chmod(temporary, PRIVATE_FILE_MODE)
        committed: list[tuple[Path, Path | None]] = []
        try:
            for destination, temporary, _ in planned:
                backup: Path | None = None
                if destination.exists():
                    backup_fd, backup_name = tempfile.mkstemp(
                        prefix=f".{destination.name}.",
                        suffix=".bak",
                        dir=str(destination.parent),
                    )
                    os.close(backup_fd)
                    backup = Path(backup_name)
                    try:
                        os.replace(destination, backup)
                    except BaseException:
                        try:
                            backup.unlink()
                        except OSError:
                            pass
                        raise
                try:
                    os.replace(temporary, destination)
                except BaseException:
                    if backup is not None:
                        try:
                            os.replace(backup, destination)
                        except OSError:
                            pass
                    raise
                committed.append((destination, backup))
                try:
                    os.chmod(destination, PRIVATE_FILE_MODE)
                except OSError:
                    pass
        except BaseException:
            for destination, backup in reversed(committed):
                try:
                    if backup is not None:
                        os.replace(backup, destination)
                    else:
                        destination.unlink()
                except OSError:
                    pass
            raise
        for _, backup in committed:
            if backup is not None:
                try:
                    backup.unlink()
                except OSError:
                    pass
        for directory in {p.parent for p in destinations}:
            _fsync_directory(directory)
    except BaseException:
        for _, temporary, _ in planned:
            try:
                temporary.unlink()
            except OSError:
                pass
        raise
    return destinations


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
    """Atomically write formatted JSON (plus optional newline) to a ``0600`` file."""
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
