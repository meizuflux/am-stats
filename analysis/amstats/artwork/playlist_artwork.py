#!/usr/bin/env python3
"""Extract custom playlist covers from local Music.app and AMPArtworkAgent cache.

macOS Music.app no longer exposes playlist artwork via AppleScript's
``artworks`` collection (it returns 0 items even for playlists with custom
covers). Instead, this script:

1. Lists ``user playlist`` and ``subscription playlist`` ``(persistent ID, name)``
   pairs from Music.app in a single ``osascript`` call.
2. Maps each 64-bit hex persistent ID (as signed int64) to Apple's local
   read-only ``AMPArtworkAgent`` SQLite database (``artworkd.sqlite``) and its
   sibling ``artwork/`` directory.
3. Validates image bytes, skips symlinks, and stores covers atomically (0600)
   under ``analysis/local/artwork/playlists/<sha256>.<ext>`` using the same
   ``artwork-key-v1`` hash scheme as Swift's ``ArtworkKeyHasher``.

Never prints playlist titles, persistent IDs, hashes, or paths.
"""

from __future__ import annotations

import argparse
import bisect
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import unicodedata
from pathlib import Path
from typing import Callable, Sequence

from amstats.storage import file_io

HASH_VERSION_PREFIX = "artwork-key-v1"
DEFAULT_OUTPUT_DIR = Path("analysis/local/artwork/playlists")
AMP_ARTWORK_INPUT_DB = (
    Path.home() / "Library/Containers/com.apple.AMPArtworkAgent/Data/Documents/artworkd.sqlite"
)
AMP_ARTWORK_INPUT_DIR = AMP_ARTWORK_INPUT_DB.parent / "artwork"
DEFAULT_LIMIT = 0
SUPPORTED_EXTENSIONS = (".jpg", ".png", ".jpeg", ".webp", ".heic", ".tiff")

_UNIT_SEP = "\x1f"
_RECORD_SEP = "\x1e"

LIST_PLAYLISTS_APPLESCRIPT = """
tell application "Music"
    set us to ASCII character 31
    set rs to ASCII character 30
    set out to ""
    repeat with p in playlists
        set c to class of p
        if c is user playlist or c is subscription playlist then
            set out to out & (persistent ID of p) & us & (name of p) & rs
        end if
    end repeat
    return out
end tell
""".strip()

_ARTWORK_LOOKUP_SQL = """
SELECT i.ZHASHSTRING, i.ZKIND, c.ZCACHEID
FROM ZDATABASEITEMINFO di
JOIN ZSOURCEINFO s ON s.Z_PK = di.ZSOURCEINFO
JOIN ZIMAGEINFO i ON i.Z_PK = s.ZIMAGEINFO
LEFT JOIN ZCACHEITEM c ON c.ZIMAGEINFO = i.Z_PK
WHERE di.ZPERSISTENTID = ?
  AND i.ZHASHSTRING IS NOT NULL
ORDER BY (COALESCE(c.ZWIDTH, 0) * COALESCE(c.ZHEIGHT, 0)) DESC, COALESCE(c.ZCACHEID, -1) DESC
""".strip()


def normalize_key_part(value: str) -> str:
    folded = unicodedata.normalize("NFC", value).lower()
    return " ".join(folded.split())


def playlist_artwork_key(title: str) -> str:
    """Match Swift ArtworkKeyHasher.playlist(title:)."""
    normalized = normalize_key_part(title)
    if not normalized:
        return ""
    payload = f"{HASH_VERSION_PREFIX}\x1fplaylist\x1f{normalized}".encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def persistent_id_to_signed_int64(persistent_id: str) -> int | None:
    """Convert Music.app's 64-bit hex persistent ID into SQLite's signed int64."""
    raw = persistent_id.strip()
    if not raw or len(raw) > 16:
        return None
    try:
        value = int(raw, 16)
    except ValueError:
        return None
    if value < 0 or value >= (1 << 64):
        return None
    if value >= (1 << 63):
        value -= 1 << 64
    return value


def detect_image_extension(data: bytes) -> str | None:
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data.startswith(b"II*\x00") or data.startswith(b"MM\x00*"):
        return ".tiff"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    if len(data) >= 12 and data[4:8] == b"ftyp":
        brand = data[8:12]
        if brand in {b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1", b"avif"}:
            return ".heic"
    return None


def parse_playlist_listing(stdout: str) -> list[tuple[str, str]]:
    """Parse ``<persistent_id>\\x1f<title>\\x1e`` records from AppleScript."""
    entries: list[tuple[str, str]] = []
    for record in stdout.split(_RECORD_SEP):
        if _UNIT_SEP not in record:
            continue
        pid, title = record.split(_UNIT_SEP, 1)
        pid = pid.strip()
        title = title.strip()
        if pid and title:
            entries.append((pid, title))
    return entries


def extract_playlist_titles(insights: dict, limit: int = DEFAULT_LIMIT) -> list[str]:
    playlists = insights.get("playlists")
    if not isinstance(playlists, dict):
        return []
    seen: set[str] = set()
    ordered: list[str] = []
    for section_name in ("topByPlayTime", "largest"):
        section = playlists.get(section_name)
        if not isinstance(section, list):
            continue
        for item in section:
            if not isinstance(item, dict):
                continue
            title = item.get("title")
            if not isinstance(title, str):
                continue
            stripped = title.strip()
            if not stripped:
                continue
            key = playlist_artwork_key(stripped)
            if not key or key in seen:
                continue
            seen.add(key)
            ordered.append(stripped)
            if limit > 0 and len(ordered) >= limit:
                return ordered
    return ordered


def existing_cover_path(output_dir: Path, key: str) -> Path | None:
    for ext in SUPPORTED_EXTENSIONS:
        candidate = output_dir / f"{key}{ext}"
        if candidate.is_file() and not candidate.is_symlink():
            return candidate
    return None


PlaylistLister = Callable[[float], tuple[int, str, str]]

LIST_MEDIA_JXA = """
ObjC.import("iTunesLibrary");
var err = $();
var lib = $.ITLibrary.libraryWithAPIVersionError("1.1", err);
if (!lib) {
    throw new Error("ITLibrary unavailable");
}
var items = lib.allMediaItems;
var tracks = [];
var artists = [];
var seen = {};
for (var i = 0; i < items.count; i++) {
    var it = items.objectAtIndex(i);
    var pid = it.persistentID ? ObjC.unwrap(it.persistentID.stringValue) : "";
    if (pid) {
        var title = it.title ? ObjC.unwrap(it.title) : "";
        var artist = (it.artist && it.artist.name) ? ObjC.unwrap(it.artist.name) : "";
        var album = (it.album && it.album.title) ? ObjC.unwrap(it.album.title) : "";
        tracks.push([pid, title, artist, album]);
    }
    var a = it.artist;
    if (a) {
        var apid = a.persistentID ? ObjC.unwrap(a.persistentID.stringValue) : "";
        var name = a.name ? ObjC.unwrap(a.name) : "";
        if (apid && name) {
            var key = apid + "\\u001f" + name;
            if (!seen[key]) {
                seen[key] = true;
                artists.push([apid, name]);
            }
        }
    }
}
JSON.stringify({tracks: tracks, artists: artists});
""".strip()


def default_playlist_lister(timeout: float) -> tuple[int, str, str]:
    completed = subprocess.run(
        ["/usr/bin/osascript", "-e", LIST_PLAYLISTS_APPLESCRIPT],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return completed.returncode, completed.stdout, completed.stderr.strip()


def default_media_lister(timeout: float) -> tuple[int, str, str]:
    completed = subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", LIST_MEDIA_JXA],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return completed.returncode, completed.stdout, completed.stderr.strip()


class MediaScan:
    """Per-import shared ITLibrary media scan for track and artist listers."""

    def __init__(self, lister: Callable[[float], tuple[int, str, str]] | None = None) -> None:
        self._lister = lister or default_media_lister
        self._attempted = False
        self._data: tuple[list, list] | None = None

    def _scan(self, timeout: float) -> tuple[list, list] | None:
        if not self._attempted:
            self._attempted = True
            try:
                code, stdout, _stderr = self._lister(timeout)
            except (subprocess.TimeoutExpired, OSError):
                code, stdout = 1, ""
            if code == 0:
                try:
                    parsed = json.loads(stdout)
                except json.JSONDecodeError:
                    parsed = None
                if (
                    isinstance(parsed, dict)
                    and isinstance(parsed.get("tracks"), list)
                    and isinstance(parsed.get("artists"), list)
                ):
                    self._data = (parsed["tracks"], parsed["artists"])
        return self._data

    def tracks(self, timeout: float, fallback: Callable[[float], tuple[int, str, str]]) -> tuple[int, str, str]:
        data = self._scan(timeout)
        if data is not None:
            return 0, json.dumps(data[0]), ""
        return fallback(timeout)

    def artists(self, timeout: float, fallback: Callable[[float], tuple[int, str, str]]) -> tuple[int, str, str]:
        data = self._scan(timeout)
        if data is not None:
            return 0, json.dumps(data[1]), ""
        return fallback(timeout)


class ArtworkDirectoryIndex:
    """Per-import sorted index of regular non-symlink artwork cache files."""

    def __init__(self) -> None:
        self._directories: dict[str, list[str] | None] = {}

    def _names(self, artwork_dir: Path) -> list[str] | None:
        key = os.fspath(artwork_dir)
        if key in self._directories:
            return self._directories[key]
        names: list[str] = []
        try:
            with os.scandir(artwork_dir) as entries:
                for entry in entries:
                    try:
                        if entry.is_file(follow_symlinks=False):
                            names.append(entry.name)
                    except OSError:
                        pass
        except OSError:
            result = None
        else:
            names.sort()
            result = names
        self._directories[key] = result
        return result

    def find(self, artwork_dir: Path, hash_string: str, kind: int, cache_id: int | None) -> Path | None:
        if not hash_string or not all(ch.isalnum() or ch in "_-" for ch in hash_string):
            return None
        names = self._names(artwork_dir)
        if names is None:
            return None
        prefixes: list[str] = []
        if cache_id is not None:
            prefixes.append(f"{hash_string}_sk_{kind}_cid_{cache_id}.")
        prefixes.append(f"{hash_string}_sk_{kind}_cid_")
        for prefix in prefixes:
            position = bisect.bisect_left(names, prefix)
            if position < len(names) and names[position].startswith(prefix):
                return artwork_dir / names[position]
        return None


def _find_artwork_file(
    artwork_dir: Path,
    hash_string: str,
    kind: int,
    cache_id: int | None,
    *,
    index: ArtworkDirectoryIndex | None = None,
) -> Path | None:
    active = index if index is not None else ArtworkDirectoryIndex()
    return active.find(artwork_dir, hash_string, kind, cache_id)


def _lookup_artwork_file(
    cursor: sqlite3.Cursor,
    artwork_dir: Path,
    persistent_id: str,
    *,
    index: ArtworkDirectoryIndex | None = None,
) -> Path | None:
    signed_id = persistent_id_to_signed_int64(persistent_id)
    if signed_id is None:
        return None
    rows = cursor.execute(_ARTWORK_LOOKUP_SQL, (signed_id,)).fetchall()
    for hash_string, kind, cache_id in rows:
        if not isinstance(hash_string, str) or not isinstance(kind, int):
            continue
        cid = cache_id if isinstance(cache_id, int) else None
        match = _find_artwork_file(artwork_dir, hash_string, kind, cid, index=index)
        if match is not None:
            return match
    return None


def _open_artwork_db_readonly(artwork_db: Path) -> sqlite3.Connection:
    # URI-encode reserved characters while keeping path separators intact.
    uri = f"file:{artwork_db.resolve().as_posix().replace('?', '%3f').replace('#', '%23')}?mode=ro"
    return sqlite3.connect(uri, uri=True)


def export_playlist_artwork(
    titles: Sequence[str] | None,
    output_dir: Path,
    *,
    force: bool = False,
    limit: int = DEFAULT_LIMIT,
    artwork_db: Path = AMP_ARTWORK_INPUT_DB,
    artwork_dir: Path = AMP_ARTWORK_INPUT_DIR,
    lister: PlaylistLister | None = None,
    timeout: float = 30.0,
    artwork_index: ArtworkDirectoryIndex | None = None,
) -> dict[str, int | bool]:
    """Export playlist covers into ``output_dir``.

    When ``titles`` is provided, only those playlists are processed and titles
    absent from Music.app are counted under ``missing``. When ``titles`` is
    ``None``, all ``user playlist`` and ``subscription playlist`` entries from
    Music.app are processed.
    """
    active_lister = lister or default_playlist_lister
    stats: dict[str, int | bool] = {
        "checked": 0,
        "saved": 0,
        "skipped_existing": 0,
        "no_custom_art": 0,
        "missing": 0,
        "errors": 0,
        "permission_denied": False,
        "artwork_db_missing": False,
    }
    file_io.ensure_parent(output_dir / ".keep")

    try:
        code, stdout, stderr = active_lister(timeout)
    except (subprocess.TimeoutExpired, OSError):
        stats["errors"] = 1
        return stats
    if code != 0:
        if "-1743" in stderr or "not authorized" in stderr.lower():
            stats["permission_denied"] = True
        stats["errors"] = 1
        return stats

    music_playlists = parse_playlist_listing(stdout)
    by_key: dict[str, list[str]] = {}
    for pid, title in music_playlists:
        key = playlist_artwork_key(title)
        if key:
            by_key.setdefault(key, []).append(pid)

    targets: list[tuple[str, list[str]]] = []
    if titles is None:
        seen_keys: set[str] = set()
        for _pid, title in music_playlists:
            key = playlist_artwork_key(title)
            if not key or key in seen_keys:
                continue
            seen_keys.add(key)
            targets.append((key, by_key.get(key, [])))
            if limit > 0 and len(targets) >= limit:
                break
    else:
        seen_keys = set()
        for title in titles:
            key = playlist_artwork_key(title)
            if not key or key in seen_keys:
                continue
            seen_keys.add(key)
            pids = by_key.get(key)
            if not pids:
                stats["missing"] = int(stats["missing"]) + 1
                continue
            targets.append((key, pids))
            if limit > 0 and len(targets) >= limit:
                break

    if not targets:
        return stats

    pending: list[tuple[str, list[str]]] = []
    for key, pids in targets:
        if not force and existing_cover_path(output_dir, key) is not None:
            stats["skipped_existing"] = int(stats["skipped_existing"]) + 1
            continue
        pending.append((key, pids))

    if not pending:
        return stats

    if not artwork_db.is_file() or not artwork_dir.is_dir():
        stats["artwork_db_missing"] = True
        stats["errors"] = int(stats["errors"]) + len(pending)
        return stats

    try:
        con = _open_artwork_db_readonly(artwork_db)
    except (sqlite3.Error, OSError):
        stats["errors"] = int(stats["errors"]) + len(pending)
        return stats

    index = artwork_index if artwork_index is not None else ArtworkDirectoryIndex()
    try:
        cursor = con.cursor()
        for key, pids in pending:
            stats["checked"] = int(stats["checked"]) + 1
            source_file: Path | None = None
            try:
                for pid in pids:
                    source_file = _lookup_artwork_file(cursor, artwork_dir, pid, index=index)
                    if source_file is not None:
                        break
            except sqlite3.Error:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            if source_file is None:
                stats["no_custom_art"] = int(stats["no_custom_art"]) + 1
                continue
            try:
                data = source_file.read_bytes()
            except OSError:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            ext = detect_image_extension(data)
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
            "Extract custom playlist covers from local Music.app and "
            "AMPArtworkAgent's local cache. Writes hashed 0600 image files and "
            "prints aggregate counts only."
        )
    )
    parser.add_argument(
        "--insights",
        type=Path,
        default=None,
        help="Optional library_insights.json used to restrict which playlists are exported",
    )
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR, help="Output directory")
    parser.add_argument(
        "--artwork-db",
        type=Path,
        default=AMP_ARTWORK_INPUT_DB,
        help="Path to AMPArtworkAgent artworkd.sqlite",
    )
    parser.add_argument(
        "--artwork-dir",
        type=Path,
        default=AMP_ARTWORK_INPUT_DIR,
        help="Path to AMPArtworkAgent artwork/ directory",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=DEFAULT_LIMIT,
        help="Max playlists to inspect (0 = no limit)",
    )
    parser.add_argument("--force", action="store_true", help="Re-copy covers that are already cached")
    args = parser.parse_args(argv)

    titles: list[str] | None = None
    if args.insights is not None:
        if not args.insights.is_file():
            print("Error: library_insights.json not found.", file=sys.stderr)
            return 1
        try:
            insights = json.loads(args.insights.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            print("Error: unable to read library_insights.json", file=sys.stderr)
            return 1
        titles = extract_playlist_titles(insights, limit=max(0, args.limit))
        if not titles:
            print("Playlist artwork: checked=0 saved=0 skipped_existing=0 no_custom_art=0 missing=0 errors=0")
            return 0

    stats = export_playlist_artwork(
        titles,
        args.output_dir,
        force=args.force,
        limit=max(0, args.limit),
        artwork_db=args.artwork_db,
        artwork_dir=args.artwork_dir,
    )
    print(
        "Playlist artwork: "
        f"checked={stats['checked']} saved={stats['saved']} "
        f"skipped_existing={stats['skipped_existing']} "
        f"no_custom_art={stats['no_custom_art']} "
        f"missing={stats['missing']} errors={stats['errors']}"
    )
    if stats["permission_denied"]:
        print(
            "Error: Music.app Automation access was denied. Enable it in "
            "System Settings → Privacy & Security → Automation.",
            file=sys.stderr,
        )
        return 2
    if stats["artwork_db_missing"]:
        print(
            "Error: AMPArtworkAgent artwork cache was not found on disk.",
            file=sys.stderr,
        )
        return 3
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
