#!/usr/bin/env python3
"""Synthetic tests for amstats.discovery.playlist_artwork (no live Music.app)."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import stat
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.discovery import playlist_artwork

TINY_PNG = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDAT"
    b"\x08\xd7c\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


class PlaylistArtworkTests(unittest.TestCase):
    def test_key_hash_matches_artwork_key_v1(self):
        expected = hashlib.sha256(
            b"artwork-key-v1\x1fplaylist\x1f\"music\""
        ).hexdigest()
        self.assertEqual(playlist_artwork.playlist_artwork_key('  "MUSIC"  '), expected)
        self.assertEqual(playlist_artwork.playlist_artwork_key("   "), "")

    def test_detect_image_extension(self):
        self.assertEqual(playlist_artwork.detect_image_extension(TINY_PNG), ".png")
        self.assertEqual(playlist_artwork.detect_image_extension(b"\xff\xd8\xff\xe0abc"), ".jpg")
        self.assertEqual(playlist_artwork.detect_image_extension(b"RIFF\x00\x00\x00\x00WEBP"), ".webp")
        self.assertEqual(playlist_artwork.detect_image_extension(b"\x00\x00\x00\x18ftypheic"), ".heic")
        self.assertIsNone(playlist_artwork.detect_image_extension(b"not-an-image"))

    def test_extract_playlist_titles_prefers_playtime_and_deduplicates(self):
        insights = {
            "playlists": {
                "topByPlayTime": [
                    {"title": "Playtime First"},
                    {"title": "Shared Mix"},
                ],
                "largest": [
                    {"title": "shared   mix"},
                    {"title": "Largest Only"},
                ],
            }
        }
        self.assertEqual(
            playlist_artwork.extract_playlist_titles(insights, limit=5),
            ["Playtime First", "Shared Mix", "Largest Only"],
        )
        self.assertEqual(
            playlist_artwork.extract_playlist_titles(insights, limit=2),
            ["Playtime First", "Shared Mix"],
        )

    def test_export_saves_0600_skips_existing_and_stops_on_permission_denied(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "playlists"
            calls: list[str] = []

            def fake_runner(title: str, temp_path: Path, _timeout: float):
                calls.append(title)
                if title == "Custom One":
                    temp_path.write_bytes(TINY_PNG)
                    return 0, "saved", ""
                if title == "No Cover":
                    return 0, "no_artwork", ""
                if title == "Missing":
                    return 0, "missing", ""
                return 0, "saved", ""

            stats = playlist_artwork.export_playlist_artwork(
                ["Custom One", "No Cover", "Missing"], out, runner=fake_runner
            )
            self.assertEqual(stats["saved"], 1)
            self.assertEqual(stats["no_custom_art"], 1)
            self.assertEqual(stats["missing"], 1)
            self.assertEqual(stats["errors"], 0)
            saved_path = out / f"{playlist_artwork.playlist_artwork_key('Custom One')}.png"
            self.assertTrue(saved_path.is_file())
            self.assertEqual(stat.S_IMODE(saved_path.stat().st_mode), 0o600)
            # Temp files are cleaned up.
            self.assertEqual([p.name for p in out.iterdir()], [saved_path.name])

            # Second run skips already-cached cover.
            calls.clear()
            stats2 = playlist_artwork.export_playlist_artwork(
                ["Custom One"], out, runner=fake_runner
            )
            self.assertEqual(stats2["skipped_existing"], 1)
            self.assertEqual(calls, [])

            # Permission denied (-1743) stops early.
            def denied_runner(_title: str, _temp_path: Path, _timeout: float):
                calls.append("denied")
                return 1, "", "execution error: Not authorized to send Apple events to Music. (-1743)"

            stats3 = playlist_artwork.export_playlist_artwork(
                ["A", "B", "C"], out, force=True, runner=denied_runner
            )
            self.assertTrue(stats3["permission_denied"])
            self.assertEqual(len(calls), 1)

    def test_cli_stdout_is_aggregate_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            insights = root / "library_insights.json"
            insights.write_text(
                json.dumps({"playlists": {"topByPlayTime": [{"title": "SecretPlaylistXYZ"}]}}),
                encoding="utf-8",
            )
            out = root / "playlists"
            stdout = io.StringIO()
            stderr = io.StringIO()
            with unittest.mock.patch.object(
                playlist_artwork,
                "default_osascript_runner",
                return_value=(0, "no_artwork", ""),
            ), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = playlist_artwork.main(["--insights", str(insights), "--output-dir", str(out)])
            self.assertEqual(code, 0)
            self.assertEqual(stderr.getvalue(), "")
            self.assertNotIn("SecretPlaylistXYZ", stdout.getvalue())
            self.assertIn("no_custom_art=1", stdout.getvalue())


if __name__ == "__main__":
    unittest.main()
