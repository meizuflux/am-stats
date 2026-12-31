#!/usr/bin/env python3
"""Extract local track/album covers from ITLibrary and AMPArtworkAgent cache.

Reads ``(persistentID, title, artist, album)`` rows from Apple's local
``iTunesLibrary`` framework via ``osascript -l JavaScript`` (does not launch
Music.app), maps each 64-bit unsigned persistent ID (as signed int64) to
``AMPArtworkAgent/artworkd.sqlite`` (``ZSOURCEINFO.ZKIND IN (6, 12, 13)``),
clones unique images onto ``<output-dir>/images/<hash>.<ext>`` (APFS
clonefile when available, atomic copy fallback, mode 0600), and merges hashed
``artwork-key-v1`` lookup keys into ``<output-dir>/manifest.json``
(schemaVersion 1).

Never prints track titles, album names, artist names, persistent IDs, hashes,
or paths.
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
from pathlib import Path
from typing import Callable, Sequence

from amstats.artwork import artist_artwork as _artist
from amstats.artwork import playlist_artwork as _shared
from amstats.storage import file_io

DEFAULT_OUTPUT_DIR = Path("analysis/local/artwork")
SCHEMA_VERSION = 1

LIST_TRACKS_JXA = """
ObjC.import("iTunesLibrary");
var err = $();
var lib = $.ITLibrary.libraryWithAPIVersionError("1.1", err);
if (!lib) {
    throw new Error("ITLibrary unavailable");
}
var items = lib.allMediaItems;
var out = [];
for (var i = 0; i < items.count; i++) {
    var it = items.objectAtIndex(i);
    var pid = it.persistentID ? ObjC.unwrap(it.persistentID.stringValue) : "";
    if (!pid) continue;
    var title = it.title ? ObjC.unwrap(it.title) : "";
    var artist = (it.artist && it.artist.name) ? ObjC.unwrap(it.artist.name) : "";
    var album = (it.album && it.album.title) ? ObjC.unwrap(it.album.title) : "";
    out.push([pid, title, artist, album]);
}
JSON.stringify(out);
""".strip()

_TRACK_ARTWORK_LOOKUP_SQL = """
SELECT di.ZPERSISTENTID, i.ZHASHSTRING, i.ZKIND, c.ZCACHEID, c.ZWIDTH, c.ZHEIGHT, s.ZKIND
FROM ZDATABASEITEMINFO di
JOIN ZSOURCEINFO s ON s.Z_PK = di.ZSOURCEINFO
JOIN ZIMAGEINFO i ON i.Z_PK = s.ZIMAGEINFO
LEFT JOIN ZCACHEITEM c ON c.ZIMAGEINFO = i.Z_PK
WHERE s.ZKIND IN (6, 12, 13)
  AND i.ZHASHSTRING IS NOT NULL
ORDER BY (CASE s.ZKIND WHEN 6 THEN 0 WHEN 12 THEN 1 ELSE 2 END),
         (COALESCE(c.ZWIDTH, 0) * COALESCE(c.ZHEIGHT, 0)) DESC,
         COALESCE(c.ZCACHEID, -1) DESC
""".strip()


def _hash_key(kind: str, parts: list[str]) -> str:
    joined = "\x1f".join([_shared.HASH_VERSION_PREFIX, kind, *parts]).encode("utf-8")
    return hashlib.sha256(joined).hexdigest()


def album_artist_key(album: str, artist: str) -> str:
    norm_album = _shared.normalize_key_part(album)
    if not norm_album:
        return ""
    return _hash_key("albumArtist", [norm_album, _shared.normalize_key_part(artist)])


def title_artist_key(title: str, artist: str) -> str:
    norm_title = _shared.normalize_key_part(title)
    if not norm_title:
        return ""
    return _hash_key("titleArtist", [norm_title, _shared.normalize_key_part(artist)])


def parse_track_listing(stdout: str) -> list[tuple[str, str, str, str]]:
    try:
        parsed = json.loads(stdout)
    except json.JSONDecodeError:
        return []
    if not isinstance(parsed, list):
        return []
    rows: list[tuple[str, str, str, str]] = []
    for item in parsed:
        if isinstance(item, list) and len(item) == 4 and all(isinstance(x, str) for x in item):
            pid = item[0].strip()
            if pid:
                rows.append((pid, item[1].strip(), item[2].strip(), item[3].strip()))
    return rows


TrackLister = Callable[[float], tuple[int, str, str]]


def default_track_lister(timeout: float) -> tuple[int, str, str]:
    completed = subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", LIST_TRACKS_JXA],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return completed.returncode, completed.stdout, completed.stderr.strip()


def _load_clonefile():
    """Return macOS libc clonefile(2) when available, else None."""
    if sys.platform != "darwin":
        return None
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        clonefile = getattr(libc, "clonefile", None)
    except (AttributeError, OSError):
        return None
    if clonefile is None:
        return None
    try:
        clonefile.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint32]
        clonefile.restype = ctypes.c_int
    except (AttributeError, TypeError):
        return None
    return clonefile


_clonefile = _load_clonefile()


def _clone_or_copy_private(source: Path, destination: Path) -> None:
    """Clone `source` into `destination` atomically using native APFS clonefile when possible.

    Writes a same-directory temporary file, enforces mode 0600, and atomically
    replaces `destination`. Any existing destination is left untouched on
    failure, and the temporary file is always cleaned up.
    """
    tmp = destination.with_name(f".{destination.name}.{os.getpid()}.tmp")
    try:
        tmp.unlink(missing_ok=True)
        cloned = False
        clonefile = _clonefile
        if clonefile is not None:
            try:
                ctypes.set_errno(0)
                cloned = clonefile(os.fsencode(source), os.fsencode(tmp), 0) == 0
            except (AttributeError, OSError, TypeError):
                cloned = False
        if not cloned:
            shutil.copyfile(source, tmp)
        os.chmod(tmp, 0o600)
        os.replace(tmp, destination)
    finally:
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass


def _load_existing_manifest(manifest_path: Path) -> dict | None:
    if not manifest_path.is_file() or manifest_path.is_symlink():
        return None
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict) or data.get("schemaVersion") != SCHEMA_VERSION:
        return None
    if not isinstance(data.get("entries"), list) or not isinstance(data.get("index"), dict):
        return None
    return data


def _source_ext_and_format(path: Path) -> tuple[str, str] | None:
    try:
        with path.open("rb") as fh:
            header = fh.read(16)
    except OSError:
        return None
    ext = _shared.detect_image_extension(header)
    if ext is None:
        return None
    fmt = "jpeg" if ext == ".jpg" else ext.lstrip(".")
    return ext, fmt


def export_library_artwork(
    output_dir: Path,
    *,
    force: bool = False,
    artwork_db: Path = _shared.AMP_ARTWORK_INPUT_DB,
    artwork_dir: Path = _shared.AMP_ARTWORK_INPUT_DIR,
    lister: TrackLister | None = None,
    timeout: float = 60.0,
    artwork_index: _shared.ArtworkDirectoryIndex | None = None,
    media_scan: _shared.MediaScan | None = None,
) -> dict[str, int | bool]:
    if lister is not None:
        active_lister = lister
    elif media_scan is not None:
        active_lister = lambda scan_timeout: media_scan.tracks(scan_timeout, default_track_lister)
    else:
        active_lister = default_track_lister
    stats: dict[str, int | bool] = {
        "tracks": 0,
        "matched": 0,
        "entries": 0,
        "cloned": 0,
        "existing_kept": 0,
        "keys_indexed": 0,
        "errors": 0,
        "artwork_db_missing": False,
    }
    images_dir = output_dir / "images"
    file_io.ensure_parent(images_dir / ".keep")

    try:
        code, stdout, _stderr = active_lister(timeout)
    except (subprocess.TimeoutExpired, OSError):
        stats["errors"] = 1
        return stats
    if code != 0:
        stats["errors"] = 1
        return stats

    tracks = parse_track_listing(stdout)
    stats["tracks"] = len(tracks)
    if not tracks:
        return stats

    if not artwork_db.is_file() or not artwork_dir.is_dir():
        stats["artwork_db_missing"] = True
        stats["errors"] = 1
        return stats

    # Build a single-pass map from signed persistent ID -> best artworkd row.
    best_by_pid: dict[int, tuple[str, int, int | None, int, int, int]] = {}
    try:
        con = _shared._open_artwork_db_readonly(artwork_db)
        try:
            for pid, hash_string, img_kind, cache_id, width, height, src_kind in con.execute(
                _TRACK_ARTWORK_LOOKUP_SQL
            ):
                if pid in best_by_pid:
                    continue
                if not isinstance(pid, int) or not isinstance(hash_string, str) or not isinstance(img_kind, int):
                    continue
                cid = cache_id if isinstance(cache_id, int) else None
                w = int(width) if isinstance(width, (int, float)) and width > 0 else 0
                h = int(height) if isinstance(height, (int, float)) and height > 0 else 0
                best_by_pid[pid] = (hash_string, img_kind, cid, w, h, int(src_kind))
        finally:
            con.close()
    except (sqlite3.Error, OSError):
        stats["errors"] = 1
        return stats

    manifest_path = output_dir / "manifest.json"
    existing = _load_existing_manifest(manifest_path)

    entries_by_id: dict[str, dict] = {}
    existing_index = (existing or {}).get("index") or {}
    album_artist_idx: dict[str, str] = dict(existing_index.get("albumArtist") or {})
    title_artist_idx: dict[str, str] = dict(existing_index.get("titleArtist") or {})
    catalog_id_idx: dict[str, str] = dict(existing_index.get("catalogId") or {})

    for entry in (existing or {}).get("entries") or []:
        if isinstance(entry, dict) and isinstance(entry.get("id"), str):
            entries_by_id[entry["id"]] = entry
            stats["existing_kept"] = int(stats["existing_kept"]) + 1

    # Cache file resolution per artworkd hash string so albums aren't globbed repeatedly.
    resolved_by_hash: dict[str, tuple[str, str, int, int, int, str] | None] = {}
    index = artwork_index if artwork_index is not None else _shared.ArtworkDirectoryIndex()

    for raw_pid, title, artist, album in tracks:
        signed = _artist.decimal_persistent_id_to_signed_int64(raw_pid)
        if signed is None:
            continue
        meta = best_by_pid.get(signed)
        if meta is None:
            continue
        hash_string, img_kind, cache_id, width, height, src_kind = meta
        entry_id = hash_string.lower()
        if not entry_id or not all(ch.isalnum() or ch in "_-" for ch in entry_id):
            continue

        cached = resolved_by_hash.get(entry_id)
        if entry_id not in resolved_by_hash:
            source_file = _shared._find_artwork_file(
                artwork_dir, hash_string, img_kind, cache_id, index=index
            )
            if source_file is None:
                resolved_by_hash[entry_id] = None
                continue
            fmt_info = _source_ext_and_format(source_file)
            if fmt_info is None:
                resolved_by_hash[entry_id] = None
                continue
            ext, fmt = fmt_info
            rel_file = f"images/{entry_id}{ext}"
            dest = output_dir / rel_file
            try:
                byte_size = source_file.stat().st_size
                if force or not dest.is_file() or dest.is_symlink():
                    _clone_or_copy_private(source_file, dest)
                    stats["cloned"] = int(stats["cloned"]) + 1
                source_label = "artworkd-embedded" if src_kind == 6 else "artworkd"
                cached = (rel_file, fmt, byte_size, width, height, source_label)
                resolved_by_hash[entry_id] = cached
            except OSError:
                resolved_by_hash[entry_id] = None
                stats["errors"] = int(stats["errors"]) + 1
                continue
        if cached is None:
            continue

        rel_file, fmt, byte_size, w, h, source_label = cached
        if entry_id not in entries_by_id:
            entries_by_id[entry_id] = {
                "id": entry_id,
                "file": rel_file,
                "contentHash": entry_id,
                "source": source_label,
                "sourceFormat": fmt,
                "format": fmt,
                "byteSize": byte_size,
                "width": w,
                "height": h,
            }
        stats["matched"] = int(stats["matched"]) + 1

        # Local artworkd entries fill lookup keys without clobbering existing entries.
        aa_key = album_artist_key(album, artist)
        if aa_key and aa_key not in album_artist_idx:
            album_artist_idx[aa_key] = entry_id
        ta_key = title_artist_key(title, artist)
        if ta_key and ta_key not in title_artist_idx:
            title_artist_idx[ta_key] = entry_id

    merged = {
        "schemaVersion": SCHEMA_VERSION,
        "source": (existing or {}).get("source") or "local-artworkd",
        "entries": [entries_by_id[k] for k in sorted(entries_by_id)],
        "index": {
            "albumArtist": album_artist_idx,
            "titleArtist": title_artist_idx,
            "catalogId": catalog_id_idx,
        },
    }
    stats["entries"] = len(merged["entries"])
    stats["keys_indexed"] = len(album_artist_idx) + len(title_artist_idx) + len(catalog_id_idx)
    payload = json.dumps(merged, indent=2, sort_keys=True).encode("utf-8") + b"\n"
    file_io.write_bytes_atomic(manifest_path, payload)
    return stats


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Extract local track/album covers from ITLibrary and AMPArtworkAgent's "
            "cache into <output-dir>/images/ and manifest.json (schemaVersion 1)."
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
    parser.add_argument("--force", action="store_true", help="Re-clone covers that already exist")
    args = parser.parse_args(argv)

    stats = export_library_artwork(
        args.output_dir,
        force=args.force,
        artwork_db=args.artwork_db,
        artwork_dir=args.artwork_dir,
    )
    print(
        "Library artwork: "
        f"tracks={stats['tracks']} matched={stats['matched']} "
        f"entries={stats['entries']} cloned={stats['cloned']} "
        f"existing_kept={stats['existing_kept']} "
        f"keys_indexed={stats['keys_indexed']} errors={stats['errors']}"
    )
    if stats["artwork_db_missing"]:
        print("Error: AMPArtworkAgent artwork cache was not found on disk.", file=sys.stderr)
        return 3
    return 0 if int(stats["errors"]) == 0 or int(stats["entries"]) > 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
