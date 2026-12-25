#!/usr/bin/env python3
"""Synthetic mock-HTTP tests for the opt-in artwork fallback (no network)."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import struct
import tempfile
import unittest
from unittest import mock
import zipfile
import zlib
from pathlib import Path

import sys
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.discovery import artwork_fallback as af
from amstats.ingestion import library


def make_png(width: int = 8, height: int = 6) -> bytes:
    def chunk(kind: bytes, payload: bytes) -> bytes:
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + b"\x10\x80\xc0" * width for _ in range(height))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def make_jpeg(width: int = 100, height: int = 100) -> bytes:
    sof = b"\xff\xc0" + struct.pack(">H", 17) + b"\x08" + struct.pack(">HH", height, width) + b"\x03\x01\x11\x00" + b"\x00" * 9
    return b"\xff\xd8" + sof + b"\xff\xd9"


def make_activity(root: Path, tracks: list[dict]) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(activity / library.TRACKS_ZIP, "w") as zf:
        zf.writestr("Apple Music Library Tracks.json", json.dumps(tracks))
    for name in (library.PLAYLISTS_ZIP, library.PLAY_ACTIVITY_CSV, library.DAILY_TRACKS_CSV):
        (activity / name).write_text("", encoding="utf-8")
    return root


class ArtworkFallbackTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.activity = make_activity(self.root, [
            {"Apple Music Track Identifier": 123, "Purchased Track Identifier": None},
            {"Apple Music Track Identifier": None, "Purchased Track Identifier": "456"},
            {"Apple Music Track Identifier": "not-numeric"},
        ])
        self.output = self.root / "out"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_main(self, argv, **kwargs):
        out = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = af.main(argv, **kwargs)
        return rc, out.getvalue(), err.getvalue()

    def test_offline_default_collects_ids_without_network_or_writes(self) -> None:
        def forbidden(*_args, **_kwargs):
            raise AssertionError("network must not be touched without --enable-network")

        rc, out, _err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output)],
            http_get_json=forbidden,
            http_get_bytes=forbidden,
        )
        self.assertEqual(rc, 0)
        self.assertIn("mode=offline_dry_run", out)
        self.assertIn("eligibleIds=2", out)
        self.assertIn("requestsMade=0", out)
        self.assertNotIn("123", out)
        self.assertNotIn("456", out)
        self.assertFalse(self.output.exists())

    def test_opt_in_downloads_artwork_private_manifest_and_aggregate_output(self) -> None:
        png = make_png(8, 6)
        calls = {"json": [], "bytes": [], "sleep": []}

        def fake_json(url, headers, timeout):
            calls["json"].append(url)
            return 200, {}, json.dumps({
                "resultCount": 1,
                "results": [{
                    "trackId": 123,
                    "trackName": "Synthetic Song",
                    "artistName": "Synthetic Artist",
                    "collectionName": "Synthetic Album",
                    "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.png",
                    "artworkUrl60": "https://is1-ssl.mzstatic.com/image/thumb/60x60bb.png",
                }],
            })

        def fake_bytes(url, headers, timeout):
            calls["bytes"].append(url)
            return 200, {}, png

        rc, out, err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output), "--enable-network"],
            http_get_json=fake_json,
            http_get_bytes=fake_bytes,
            sleep_fn=calls["sleep"].append,
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(calls["json"]), 1)
        self.assertEqual(len(calls["bytes"]), 1)
        self.assertIn("/600x600bb.png", calls["bytes"][0])
        # Throttle applies between the lookup request and the artwork download.
        self.assertEqual(len(calls["sleep"]), 1)
        self.assertGreater(calls["sleep"][0], 3.0)
        self.assertLess(calls["sleep"][0], 3.3)
        self.assertIn("mode=online_itunes_artwork_fallback", out)
        self.assertIn("downloaded=1", out)
        self.assertIn("manifestEntries=1", out)
        self.assertIn("manifestKeys=3", out)
        for private in ("Synthetic", "123", "456", "mzstatic", "http"):
            self.assertNotIn(private, out)

        manifest_path = self.output / "manifest.json"
        image_hash = hashlib.sha256(png).hexdigest()
        image_path = self.output / "images" / f"{image_hash}.png"
        self.assertTrue(manifest_path.is_file())
        self.assertTrue(image_path.is_file())
        self.assertEqual(image_path.read_bytes(), png)
        self.assertEqual(os.stat(manifest_path).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(image_path).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(self.output).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(self.output / "images").st_mode & 0o777, 0o700)

        raw = manifest_path.read_text(encoding="utf-8")
        for private in ("Synthetic", "123", "456", "mzstatic"):
            self.assertNotIn(private, raw)
        manifest = json.loads(raw)
        self.assertEqual(manifest["schemaVersion"], 1)
        self.assertEqual(manifest["source"], "itunes-network-fallback")
        entry = manifest["entries"][0]
        self.assertEqual(entry["id"], image_hash)
        self.assertEqual(entry["file"], f"images/{image_hash}.png")
        self.assertEqual(entry["format"], "png")
        self.assertEqual(entry["sourceFormat"], "png")
        self.assertEqual(entry["byteSize"], len(png))
        self.assertEqual((entry["width"], entry["height"]), (8, 6))
        self.assertEqual(entry["source"], "itunes-network-fallback")

        catalog_key = af.hash_key("catalogId", [af.normalize_key_text("123")])
        self.assertEqual(manifest["index"]["catalogId"][catalog_key], image_hash)
        title_key = af.hash_key("titleArtist", ["synthetic song", "synthetic artist"])
        self.assertEqual(manifest["index"]["titleArtist"][title_key], image_hash)
        album_key = af.hash_key("albumArtist", ["synthetic album", "synthetic artist"])
        self.assertEqual(manifest["index"]["albumArtist"][album_key], image_hash)

    def test_disallowed_host_and_download_failures_are_counted(self) -> None:
        def fake_json(url, headers, timeout):
            return 200, {}, json.dumps({"results": [
                {"trackId": 123, "trackName": "A", "artistName": "B",
                 "artworkUrl100": "https://evil.example/image/100x100bb.jpg"},
                {"trackId": 456, "trackName": "C", "artistName": "D",
                 "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"},
            ]})

        def fake_bytes(url, headers, timeout):
            return 404, {}, b""

        rc, out, _err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output), "--enable-network"],
            http_get_json=fake_json,
            http_get_bytes=fake_bytes,
            sleep_fn=lambda _: None,
        )
        self.assertEqual(rc, 0)
        self.assertIn("no_artwork_url=1", out)
        self.assertIn("download_failed=1", out)
        self.assertIn("downloaded=0", out)
        self.assertEqual(os.listdir(self.output / "images"), [])
        manifest = json.loads((self.output / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["entries"], [])
        self.assertEqual(manifest["index"], {"albumArtist": {}, "titleArtist": {}, "catalogId": {}})

    def test_corrupt_image_and_no_prefer_large(self) -> None:
        jpeg = make_jpeg(100, 80)
        seen_urls = []

        def fake_json(url, headers, timeout):
            return 200, {}, json.dumps({"results": [
                {"trackId": 123, "trackName": "A", "artistName": "B",
                 "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"},
                {"trackId": 456, "trackName": "C", "artistName": "D",
                 "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"},
            ]})

        def fake_bytes(url, headers, timeout):
            seen_urls.append(url)
            return 200, {}, jpeg if len(seen_urls) == 1 else b"not an image"

        rc, out, _err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output),
             "--enable-network", "--no-prefer-large"],
            http_get_json=fake_json,
            http_get_bytes=fake_bytes,
            sleep_fn=lambda _: None,
        )
        self.assertEqual(rc, 0)
        # Identical URL is cached in-memory after the first download; second item reuses bytes.
        self.assertEqual(len(seen_urls), 1)
        self.assertNotIn("600x600", seen_urls[0])
        self.assertIn("downloaded=2", out)
        manifest = json.loads((self.output / "manifest.json").read_text(encoding="utf-8"))
        entry = manifest["entries"][0]
        self.assertEqual(entry["format"], "jpeg")
        self.assertEqual((entry["width"], entry["height"]), (100, 80))
        self.assertTrue(entry["file"].endswith(".jpg"))

    def test_invalid_image_bytes_counted_and_atomic_merge_preserves_existing(self) -> None:
        old_manifest = {
            "schemaVersion": 1,
            "source": "local-music-library",
            "entries": [{
                "id": "oldid", "file": "images/oldid.jpg", "contentHash": "oldid",
                "source": "music-library", "sourceFormat": "jpeg", "format": "jpeg",
                "byteSize": 10, "width": 512, "height": 512,
            }],
            "index": {"albumArtist": {"oldkey": "oldid"}, "titleArtist": {}, "catalogId": {}},
        }
        af._ensure_private_dir(self.output / "images")
        af._write_private_json_atomic(old_manifest, self.output / "manifest.json")

        def fake_json(url, headers, timeout):
            return 200, {}, json.dumps({"results": [
                {"trackId": 123, "trackName": "A", "artistName": "B",
                 "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/100x100bb.jpg"},
            ]})

        def fake_bytes(url, headers, timeout):
            return 200, {}, b"garbage"

        rc, out, _err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output), "--enable-network"],
            http_get_json=fake_json,
            http_get_bytes=fake_bytes,
            sleep_fn=lambda _: None,
        )
        self.assertEqual(rc, 0)
        self.assertIn("invalid_image=1", out)
        manifest = json.loads((self.output / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(len(manifest["entries"]), 1)
        self.assertEqual(manifest["entries"][0]["id"], "oldid")
        self.assertEqual(manifest["index"]["albumArtist"], {"oldkey": "oldid"})

    def test_manifest_write_failure_is_reported_and_exits_nonzero(self) -> None:
        with mock.patch.object(af, "_write_private_json_atomic", side_effect=OSError("disk full")):
            rc, out, err = self.run_main(
                ["--input", str(self.activity), "--output-dir", str(self.output), "--enable-network"],
                http_get_json=lambda *_: (200, {}, json.dumps({"results": []})),
                http_get_bytes=lambda *_: (500, {}, b""),
                sleep_fn=lambda _: None,
            )
        self.assertEqual(rc, 1)
        self.assertIn("manifest_failed=1", out)
        self.assertIn("existingEntries=0", out)
        self.assertIn("manifest write failed", err)
        for private in ("Synthetic", "123", "456", "mzstatic", "http"):
            self.assertNotIn(private, out + err)

    def test_corrupt_and_unsupported_manifests_are_backed_up_and_reported(self) -> None:
        cases = [
            ("corrupt-json", b"{not-valid-json"),
            ("unsupported-schema", json.dumps({"schemaVersion": 99, "entries": [], "index": {}}).encode("utf-8")),
        ]
        for index, (label, original) in enumerate(cases):
            output = self.root / f"out-{index}"
            af._ensure_private_dir(output)
            manifest_path = output / "manifest.json"
            manifest_path.write_bytes(original)
            with self.subTest(label=label):
                rc, out, err = self.run_main(
                    ["--input", str(self.activity), "--output-dir", str(output), "--enable-network"],
                    http_get_json=lambda *_: (200, {}, json.dumps({"results": []})),
                    http_get_bytes=lambda *_: (500, {}, b""),
                    sleep_fn=lambda _: None,
                )
                self.assertEqual(rc, 0, err)
                self.assertIn("existingManifestCorrupt=1", out)
                self.assertIn("corruptManifestBackedUp=1", out)
                self.assertIn("manifest_failed=0", out)
                backup = output / "manifest.json.corrupt"
                self.assertEqual(backup.read_bytes(), original)
                self.assertEqual(os.stat(backup).st_mode & 0o777, 0o600)
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
                self.assertEqual(manifest["schemaVersion"], 1)
                self.assertEqual(manifest["entries"], [])

    def test_throttles_between_requests_and_parses_allowed_urls(self) -> None:
        self.assertIsNone(af.validate_artwork_url("http://is1-ssl.mzstatic.com/x.jpg"))
        self.assertIsNone(af.validate_artwork_url("https://evil.example/x.jpg"))
        self.assertEqual(
            af.select_artwork_url({"artworkUrl60": "https://is1-ssl.mzstatic.com/image/thumb/60x60bb.jpg"}, prefer_large=True),
            "https://is1-ssl.mzstatic.com/image/thumb/600x600bb.jpg",
        )
        self.assertIsNone(af.select_artwork_url({}))

        sleeps = []
        now = [100.0]

        def clock():
            return now[0]

        def fake_sleep(seconds):
            sleeps.append(seconds)
            now[0] += seconds

        def fake_json(url, headers, timeout):
            now[0] += 0.5
            return 200, {}, json.dumps({"results": []})

        client = af.ArtworkLookupClient(
            "us", min_interval_seconds=3.2, http_get_json=fake_json,
            sleep_fn=fake_sleep, clock=clock, max_retries=0,
        )
        client._throttle()
        now[0] += 0.5
        client._throttle()
        self.assertEqual(len(sleeps), 1)
        self.assertAlmostEqual(sleeps[0], 2.7, places=2)

        rc, out, _err = self.run_main(
            ["--input", str(self.activity), "--output-dir", str(self.output), "--enable-network"],
            http_get_json=lambda *_: (200, {}, json.dumps({"results": []})),
            http_get_bytes=lambda *_: (500, {}, b""),
            sleep_fn=lambda _: None,
        )
        self.assertEqual(rc, 0)
        self.assertIn("not_found=2", out)

    def test_offline_and_errors_do_not_leak_private_values(self) -> None:
        rc, out, err = self.run_main(["--input", str(self.root / "missing"), "--output-dir", str(self.output)])
        self.assertEqual(rc, 1)
        self.assertIn("Artwork fallback failed", err)
        self.assertNotIn(str(self.root), err)
        self.assertNotIn(str(self.root), out)


if __name__ == "__main__":
    unittest.main()
