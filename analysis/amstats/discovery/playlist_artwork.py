#!/usr/bin/env python3
"""Extract custom playlist covers from local Music.app via AppleScript.

Reads playlist titles from the local private ``library_insights.json`` (never
prints titles, names, hashes, or paths), asks Music.app for ``artwork 1`` of
each matching playlist via ``osascript`` using argv (no string interpolation),
validates image bytes, and stores covers atomically (0600) under
``analysis/local/artwork/playlists/<sha256>.<ext>`` using the same
``artwork-key-v1`` hash scheme as Swift's ``ArtworkKeyHasher``.

Playlists without a custom/downloaded playlist cover are skipped cleanly so
the macOS app can fall back to the playlist's top-played song cover.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unicodedata
from pathlib import Path
from typing import Callable, Sequence

from amstats.storage import private_io

HASH_VERSION_PREFIX = "artwork-key-v1"
DEFAULT_OUTPUT_DIR = Path("analysis/local/artwork/playlists")
DEFAULT_CURRENT_JSON = Path("analysis/local/current.json")
DEFAULT_LEGACY_INSIGHTS = Path("analysis/local/library_insights.json")
DEFAULT_LIMIT = 20
SUPPORTED_EXTENSIONS = (".jpg", ".png", ".jpeg", ".webp", ".heic")

APPLESCRIPT_SOURCE = """
on run argv
    set playlistName to item 1 of argv
    set outPath to item 2 of argv
    tell application "Music"
        if not (exists playlist playlistName) then
            return "missing"
        end if
        set targetPlaylist to playlist playlistName
        if (count of artworks of targetPlaylist) = 0 then
            return "no_artwork"
        end if
        set artData to raw data of artwork 1 of targetPlaylist
    end tell
    set fileRef to open for access POSIX file outPath with write permission
    try
        set eof of fileRef to 0
        write artData to fileRef
        close access fileRef
    on error errMsg
        try
            close access fileRef
        end try
        error errMsg
    end try
    return "saved"
end run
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


def detect_image_extension(data: bytes) -> str | None:
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    if len(data) >= 12 and data[4:8] == b"ftyp":
        brand = data[8:12]
        if brand in {b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1", b"avif"}:
            return ".heic"
    return None


def resolve_insights_path(explicit: Path | None = None) -> Path | None:
    if explicit is not None:
        return explicit if explicit.is_file() else None
    if DEFAULT_CURRENT_JSON.is_file():
        try:
            current = json.loads(DEFAULT_CURRENT_JSON.read_text(encoding="utf-8"))
            snap = current.get("snapshotPath") or current.get("path")
            if isinstance(snap, str) and snap:
                candidate = Path(snap).parent / "library_insights.json"
                if candidate.is_file():
                    return candidate
            gen = current.get("generation") or current.get("id")
            if isinstance(gen, str) and gen:
                candidate = Path("analysis/local/snapshots") / gen / "library_insights.json"
                if candidate.is_file():
                    return candidate
        except (OSError, json.JSONDecodeError, TypeError):
            pass
    if DEFAULT_LEGACY_INSIGHTS.is_file():
        return DEFAULT_LEGACY_INSIGHTS
    return None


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


OsascriptRunner = Callable[[str, Path, float], tuple[int, str, str]]


def default_osascript_runner(title: str, temp_path: Path, timeout: float) -> tuple[int, str, str]:
    completed = subprocess.run(
        ["/usr/bin/osascript", "-e", APPLESCRIPT_SOURCE, "--", title, str(temp_path)],
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return completed.returncode, completed.stdout.strip(), completed.stderr.strip()


def export_playlist_artwork(
    titles: Sequence[str],
    output_dir: Path,
    *,
    force: bool = False,
    runner: OsascriptRunner | None = None,
    first_timeout: float = 60.0,
    timeout: float = 15.0,
) -> dict[str, int | bool]:
    active_runner = runner or default_osascript_runner
    stats: dict[str, int | bool] = {
        "checked": 0,
        "saved": 0,
        "skipped_existing": 0,
        "no_custom_art": 0,
        "missing": 0,
        "errors": 0,
        "permission_denied": False,
    }
    private_io.ensure_private_parent(output_dir / ".keep")
    for idx, title in enumerate(titles):
        key = playlist_artwork_key(title)
        if not key:
            continue
        if not force and existing_cover_path(output_dir, key) is not None:
            stats["skipped_existing"] = int(stats["skipped_existing"]) + 1
            continue
        stats["checked"] = int(stats["checked"]) + 1
        fd, raw_temp = tempfile.mkstemp(prefix=f".{key}.", suffix=".art.tmp", dir=str(output_dir))
        os.close(fd)
        temp_path = Path(raw_temp)
        try:
            call_timeout = first_timeout if idx == 0 or int(stats["checked"]) == 1 else timeout
            code, stdout, stderr = active_runner(title, temp_path, call_timeout)
            if code != 0:
                if "-1743" in stderr or "not authorized" in stderr.lower():
                    stats["permission_denied"] = True
                    stats["errors"] = int(stats["errors"]) + 1
                    break
                stats["errors"] = int(stats["errors"]) + 1
                continue
            status = stdout.strip().lower()
            if status == "missing":
                stats["missing"] = int(stats["missing"]) + 1
                continue
            if status == "no_artwork":
                stats["no_custom_art"] = int(stats["no_custom_art"]) + 1
                continue
            if status != "saved" or not temp_path.is_file():
                stats["errors"] = int(stats["errors"]) + 1
                continue
            data = temp_path.read_bytes()
            ext = detect_image_extension(data)
            if ext is None or not data:
                stats["errors"] = int(stats["errors"]) + 1
                continue
            # Remove any stale extension for this key before writing atomically.
            for old_ext in SUPPORTED_EXTENSIONS:
                old = output_dir / f"{key}{old_ext}"
                if old_ext != ext and old.is_file() and not old.is_symlink():
                    try:
                        old.unlink()
                    except OSError:
                        pass
            private_io.write_bytes_atomic(output_dir / f"{key}{ext}", data)
            stats["saved"] = int(stats["saved"]) + 1
        except (subprocess.TimeoutExpired, OSError):
            stats["errors"] = int(stats["errors"]) + 1
        finally:
            try:
                temp_path.unlink(missing_ok=True)
            except OSError:
                pass
    return stats


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Extract custom playlist covers from local Music.app via AppleScript. "
            "Writes hashed 0600 image files and prints aggregate counts only."
        )
    )
    parser.add_argument("--insights", type=Path, default=None, help="Path to library_insights.json")
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR, help="Output directory")
    parser.add_argument("--limit", type=int, default=DEFAULT_LIMIT, help="Max playlists to inspect")
    parser.add_argument("--force", action="store_true", help="Re-fetch covers that are already cached")
    args = parser.parse_args(argv)

    insights_path = resolve_insights_path(args.insights)
    if insights_path is None:
        print("Error: library_insights.json not found; run 'just library-insights' first.", file=sys.stderr)
        return 1
    try:
        insights = json.loads(insights_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        print("Error: unable to read library_insights.json", file=sys.stderr)
        return 1

    titles = extract_playlist_titles(insights, limit=max(0, args.limit))
    if not titles:
        print("Playlist artwork: checked=0 saved=0 skipped_existing=0 no_custom_art=0 missing=0 errors=0")
        return 0

    stats = export_playlist_artwork(titles, args.output_dir, force=args.force)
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
