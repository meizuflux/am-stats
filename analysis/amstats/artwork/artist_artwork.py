#!/usr/bin/env python3
"""Extract local artist portraits from ITLibrary and AMPArtworkAgent cache.

Reads ``(artist.persistentID, artist.name)`` pairs from Apple's local
``iTunesLibrary`` framework via ``osascript -l JavaScript`` (does not launch
Music.app), maps each 64-bit unsigned persistent ID (as signed int64) to
``AMPArtworkAgent/artworkd.sqlite`` (``ZSOURCEINFO.ZKIND = 45``), validates image
bytes, skips symlinks, and stores portraits atomically (0600) under
``analysis/local/artwork/artists/<sha256>.<ext>`` using the existing
``artwork-key-v1`` hash scheme.

Never prints artist names, persistent IDs, hashes, or paths.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sqlite3
import subprocess
import sys
from pathlib import Path
from typing import Callable, Sequence

from amstats.artwork import playlist_artwork as _shared
from amstats.storage import file_io

DEFAULT_OUTPUT_DIR = Path("analysis/local/artwork/artists")
SUPPORTED_EXTENSIONS = _shared.SUPPORTED_EXTENSIONS

LIST_ARTISTS_JXA = """
ObjC.import("iTunesLibrary");
var err = $();
var lib = $.ITLibrary.libraryWithAPIVersionError("1.1", err);
if (!lib) {
    throw new Error("ITLibrary unavailable");
}
var items = lib.allMediaItems;
var seen = {};
var out = [];
for (var i = 0; i < items.count; i++) {
    var it = items.objectAtIndex(i);
    var a = it.artist;
    if (!a) continue;
    var pid = a.persistentID ? ObjC.unwrap(a.persistentID.stringValue) : "";
    var name = a.name ? ObjC.unwrap(a.name) : "";
    if (!pid || !name) continue;
    var key = pid + "\\u001f" + name;
    if (seen[key]) continue;
    seen[key] = true;
    out.push([pid, name]);
}
JSON.stringify(out);
""".strip()

_ARTIST_ARTWORK_LOOKUP_SQL = """
SELECT i.ZHASHSTRING, i.ZKIND, c.ZCACHEID
FROM ZDATABASEITEMINFO di
JOIN ZSOURCEINFO s ON s.Z_PK = di.ZSOURCEINFO
JOIN ZIMAGEINFO i ON i.Z_PK = s.ZIMAGEINFO
LEFT JOIN ZCACHEITEM c ON c.ZIMAGEINFO = i.Z_PK
WHERE di.ZPERSISTENTID = ?
  AND s.ZKIND = 45
  AND i.ZHASHSTRING IS NOT NULL
ORDER BY (CASE WHEN s.ZURL LIKE '%AMCArtistImages%' THEN 0 ELSE 1 END),
         (COALESCE(c.ZWIDTH, 0) * COALESCE(c.ZHEIGHT, 0)) DESC,
         COALESCE(c.ZCACHEID, -1) DESC
""".strip()


def artist_artwork_key(name: str) -> str:
    """Match Swift ArtworkKeyHasher.artist(name:)."""
    normalized = _shared.normalize_key_part(name)
    if not normalized:
        return ""
    payload = f"{_shared.HASH_VERSION_PREFIX}\x1fartist\x1f{normalized}".encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def decimal_persistent_id_to_signed_int64(persistent_id: str) -> int | None:
    """Convert ITLibArtist.persistentID decimal string to SQLite signed int64."""
    raw = persistent_id.strip()
    if not raw or not raw.isascii() or not raw.isdigit():
        return None
    value = int(raw, 10)
    if value < 0 or value >= (1 << 64):
        return None
    if value >= (1 << 63):
        value -= 1 << 64
    return value


def parse_artist_listing(stdout: str) -> list[tuple[str, str]]:
    """Parse JSON ``[[persistent_id, name], ...]`` emitted by JXA."""
    try:
        parsed = json.loads(stdout)
    except json.JSONDecodeError:
        return []
    if not isinstance(parsed, list):
        return []
    entries: list[tuple[str, str]] = []
    for item in parsed:
        if (
            isinstance(item, list)
            and len(item) == 2
            and isinstance(item[0], str)
            and isinstance(item[1], str)
        ):
            pid = item[0].strip()
            name = item[1].strip()
            if pid and name:
                entries.append((pid, name))
    return entries


ArtistLister = Callable[[float], tuple[int, str, str]]


def default_artist_lister(timeout: float) -> tuple[int, str, str]:
    completed = subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", LIST_ARTISTS_JXA],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return completed.returncode, completed.stdout, completed.stderr.strip()


def _lookup_artist_file(
    cursor: sqlite3.Cursor,
    artwork_dir: Path,
    persistent_id: str,
    *,
    index: _shared.ArtworkDirectoryIndex | None = None,
) -> Path | None:
    signed_id = decimal_persistent_id_to_signed_int64(persistent_id)
    if signed_id is None:
        return None
    rows = cursor.execute(_ARTIST_ARTWORK_LOOKUP_SQL, (signed_id,)).fetchall()
    for hash_string, kind, cache_id in rows:
        if not isinstance(hash_string, str) or not isinstance(kind, int):
            continue
        cid = cache_id if isinstance(cache_id, int) else None
        match = _shared._find_artwork_file(artwork_dir, hash_string, kind, cid, index=index)
        if match is not None:
            return match
    return None


def export_artist_artwork(
    output_dir: Path,
    *,
    force: bool = False,
    limit: int = 0,
    artwork_db: Path = _shared.AMP_ARTWORK_INPUT_DB,
    artwork_dir: Path = _shared.AMP_ARTWORK_INPUT_DIR,
    lister: ArtistLister | None = None,
    timeout: float = 45.0,
    artwork_index: _shared.ArtworkDirectoryIndex | None = None,
    media_scan: _shared.MediaScan | None = None,
) -> dict[str, int | bool]:
    if lister is not None:
        active_lister = lister
    elif media_scan is not None:
        active_lister = lambda scan_timeout: media_scan.artists(scan_timeout, default_artist_lister)
    else:
        active_lister = default_artist_lister
    stats: dict[str, int | bool] = {
        "checked": 0,
        "saved": 0,
        "skipped_existing": 0,
        "no_portrait": 0,
        "errors": 0,
        "artwork_db_missing": False,
    }
    file_io.ensure_parent(output_dir / ".keep")

    try:
        code, stdout, _stderr = active_lister(timeout)
    except (subprocess.TimeoutExpired, OSError):
        stats["errors"] = 1
        return stats
    if code != 0:
        stats["errors"] = 1
        return stats

    artists = parse_artist_listing(stdout)
    by_key: dict[str, list[str]] = {}
    ordered_keys: list[str] = []
    for pid, name in artists:
        key = artist_artwork_key(name)
        if not key:
            continue
        if key not in by_key:
            ordered_keys.append(key)
        if pid not in by_key.setdefault(key, []):
            by_key[key].append(pid)
        if limit > 0 and len(ordered_keys) >= limit:
            break

    pending: list[tuple[str, list[str]]] = []
    for key in ordered_keys:
        if not force and _shared.existing_cover_path(output_dir, key) is not None:
            stats["skipped_existing"] = int(stats["skipped_existing"]) + 1
            continue
        pending.append((key, by_key[key]))

    if not pending:
        return stats

    if not artwork_db.is_file() or not artwork_dir.is_dir():
        stats["artwork_db_missing"] = True
        stats["errors"] = int(stats["errors"]) + len(pending)
        return stats

    try:
        con = _shared._open_artwork_db_readonly(artwork_db)
    except (sqlite3.Error, OSError):
        stats["errors"] = int(stats["errors"]) + len(pending)
        return stats

    index = artwork_index if artwork_index is not None else _shared.ArtworkDirectoryIndex()
    try:
        cursor = con.cursor()
        for key, pids in pending:
            stats["checked"] = int(stats["checked"]) + 1
            source_file: Path | None = None
            try:
                for pid in pids:
                    source_file = _lookup_artist_file(cursor, artwork_dir, pid, index=index)
                    if source_file is not None:
                        break
            except sqlite3.Error:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            if source_file is None:
                stats["no_portrait"] = int(stats["no_portrait"]) + 1
                continue
            try:
                data = source_file.read_bytes()
            except OSError:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            ext = _shared.detect_image_extension(data)
            if ext is None or not data:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            for old_ext in SUPPORTED_EXTENSIONS:
                old = output_dir / f"{key}{old_ext}"
                if old_ext != ext and old.is_file() and not old.is_symlink():
                    try:
                        old.unlink()
                    except OSError:
                        pass
            try:
                file_io.write_bytes_atomic(output_dir / f"{key}{ext}", data)
                stats["saved"] = int(stats["saved"]) + 1
            except OSError:
                stats["errors"] = int(stats["errors"]) + 1
    finally:
        con.close()
    return stats


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Extract local artist portraits from ITLibrary and AMPArtworkAgent's "
            "cache. Writes hashed 0600 image files and prints aggregate counts only."
        )
    )
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR, help="Output directory")
    parser.add_argument(
        "--artwork-db",
        type=Path,
        default=_shared.AMP_ARTWORK_INPUT_DB,
        help="Path to AMPArtworkAgent artworkd.sqlite",
    )
    parser.add_argument(
        "--artwork-dir",
        type=Path,
        default=_shared.AMP_ARTWORK_INPUT_DIR,
        help="Path to AMPArtworkAgent artwork/ directory",
    )
    parser.add_argument("--limit", type=int, default=0, help="Max artists to inspect (0 = no limit)")
    parser.add_argument("--force", action="store_true", help="Re-copy portraits that are already cached")
    args = parser.parse_args(argv)

    stats = export_artist_artwork(
        args.output_dir,
        force=args.force,
        limit=max(0, args.limit),
        artwork_db=args.artwork_db,
        artwork_dir=args.artwork_dir,
    )
    print(
        "Artist artwork: "
        f"checked={stats['checked']} saved={stats['saved']} "
        f"skipped_existing={stats['skipped_existing']} "
        f"no_portrait={stats['no_portrait']} errors={stats['errors']}"
    )
    if stats["artwork_db_missing"]:
        print("Error: AMPArtworkAgent artwork cache was not found on disk.", file=sys.stderr)
        return 3
    return 0 if int(stats["errors"]) == 0 or int(stats["saved"]) > 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
