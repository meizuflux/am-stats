#!/usr/bin/env python3
"""Synthetic tests for amstats.artwork.library_artwork (no live ITLibrary)."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import sqlite3
import stat
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

TINY_JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
TINY_PNG = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDAT"
    b"\x08\xd7c\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)


def _build_synthetic_db(root: Path, entries: list[dict]) -> tuple[Path, Path]:
    db_path = root / "artworkd.sqlite"
    art_dir = root / "artwork"
    art_dir.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(db_path)
    con.executescript(
        """
        CREATE TABLE ZDATABASEITEMINFO (Z_PK INTEGER PRIMARY KEY, ZPERSISTENTID INTEGER, ZSOURCEINFO INTEGER);
        CREATE TABLE ZSOURCEINFO (Z_PK INTEGER PRIMARY KEY, ZKIND INTEGER, ZIMAGEINFO INTEGER);
        CREATE TABLE ZIMAGEINFO (Z_PK INTEGER PRIMARY KEY, ZHASHSTRING VARCHAR, ZKIND INTEGER);
        CREATE TABLE ZCACHEITEM (Z_PK INTEGER PRIMARY KEY, ZIMAGEINFO INTEGER, ZCACHEID INTEGER, ZWIDTH FLOAT, ZHEIGHT FLOAT);
        """
    )
    for idx, entry in enumerate(entries, start=1):
        signed = artist_artwork.decimal_persistent_id_to_signed_int64(entry["pid"])
        assert signed is not None
        con.execute("INSERT INTO ZIMAGEINFO VALUES (?, ?, ?)", (idx, entry["hash"], entry["kind"]))
        con.execute("INSERT INTO ZSOURCEINFO VALUES (?, ?, ?)", (idx, entry["kind"], idx))
        con.execute("INSERT INTO ZDATABASEITEMINFO VALUES (?, ?, ?)", (idx, signed, idx))
        con.execute("INSERT INTO ZCACHEITEM VALUES (?, ?, ?, ?, ?)", (idx, idx, 1, 600.0, 600.0))
        (art_dir / f"{entry['hash']}_sk_{entry['kind']}_cid_1.{entry['ext']}").write_bytes(entry["data"])
    con.commit()
    con.close()
    return db_path, art_dir


class LibraryArtworkTests(unittest.TestCase):
    def test_key_hashes_match_artwork_key_v1(self):
        self.assertEqual(
            library_artwork.album_artist_key("  My  Album ", "Artist X"),
            hashlib.sha256(b"artwork-key-v1\x1falbumArtist\x1fmy album\x1fartist x").hexdigest(),
        )
        self.assertEqual(
            library_artwork.title_artist_key("Song One", "  Artist  X "),
            hashlib.sha256(b"artwork-key-v1\x1ftitleArtist\x1fsong one\x1fartist x").hexdigest(),
        )

    def test_clone_or_copy_uses_in_process_clonefile_without_subprocess(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "source.jpg"
            destination = root / "images" / "cover.jpg"
            destination.parent.mkdir(parents=True)
            source.write_bytes(TINY_JPEG)
            source.chmod(0o644)
            destination.write_bytes(b"old-cover")
            destination.chmod(0o644)
            calls = []

            def fake_clonefile(src, dst, flags):
                calls.append((src, dst, flags))
                Path(os.fsdecode(dst)).write_bytes(Path(os.fsdecode(src)).read_bytes())
                return 0

            with unittest.mock.patch.object(
                library_artwork, "_clonefile", fake_clonefile, create=True
            ), unittest.mock.patch.object(
                library_artwork.subprocess,
                "run",
                side_effect=AssertionError("subprocess must not be used"),
            ):
                library_artwork._clone_or_copy_private(source, destination)

            self.assertEqual(len(calls), 1)
            self.assertEqual(calls[0][2], 0)
            self.assertEqual(destination.read_bytes(), TINY_JPEG)
            self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)
            self.assertEqual([p.name for p in root.rglob("*.tmp")], [])

    def test_clone_or_copy_falls_back_when_clonefile_missing_or_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "source.png"
            destination = root / "images" / "cover.png"
            destination.parent.mkdir(parents=True)
            source.write_bytes(TINY_PNG)
            source.chmod(0o644)

            for clonefile in (None, lambda _src, _dst, _flags: -1):
                with self.subTest(clonefile=clonefile):
                    destination.write_bytes(b"old-cover")
                    with unittest.mock.patch.object(
                        library_artwork, "_clonefile", clonefile, create=True
                    ), unittest.mock.patch.object(
                        library_artwork.subprocess,
                        "run",
                        side_effect=AssertionError("subprocess must not be used"),
                    ):
                        library_artwork._clone_or_copy_private(source, destination)
                    self.assertEqual(destination.read_bytes(), TINY_PNG)
                    self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)
                    self.assertEqual([p.name for p in root.rglob("*.tmp")], [])

    def test_load_clonefile_handles_non_macos_and_missing_symbol(self):
        with unittest.mock.patch.object(library_artwork.sys, "platform", "linux"):
            self.assertIsNone(library_artwork._load_clonefile())

        class FakeLibc:
            pass

        with unittest.mock.patch.object(
            library_artwork.ctypes, "CDLL", return_value=FakeLibc()
        ):
            self.assertIsNone(library_artwork._load_clonefile())

        with unittest.mock.patch.object(
            library_artwork.ctypes, "CDLL", side_effect=OSError("missing libc")
        ):
            self.assertIsNone(library_artwork._load_clonefile())

    def test_clone_or_copy_failure_preserves_destination_and_cleans_temp(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "source.jpg"
            destination = root / "images" / "cover.jpg"
            destination.parent.mkdir(parents=True)
            source.write_bytes(TINY_JPEG)
            destination.write_bytes(b"keep-existing")

            def failing_copyfile(_src, dst):
                Path(dst).write_bytes(b"partial")
                raise OSError("copy failed")

            with unittest.mock.patch.object(
                library_artwork, "_clonefile", None, create=True
            ), unittest.mock.patch.object(
                library_artwork.subprocess,
                "run",
                side_effect=AssertionError("subprocess must not be used"),
            ), unittest.mock.patch.object(
                library_artwork.shutil, "copyfile", side_effect=failing_copyfile
            ):
                with self.assertRaises(OSError):
                    library_artwork._clone_or_copy_private(source, destination)

            self.assertEqual(destination.read_bytes(), b"keep-existing")
            self.assertEqual([p.name for p in root.rglob("*.tmp")], [])

    def test_shared_media_scan_enumerates_tracks_and_artists_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path, art_dir = _build_synthetic_db(
                root,
                [
                    {"pid": "10", "hash": "TRACKHASH", "kind": 6, "ext": "png", "data": TINY_PNG},
                    {"pid": "20", "hash": "ARTHASH", "kind": 45, "ext": "jpeg", "data": TINY_JPEG},
                ],
            )
            con = sqlite3.connect(db_path)
            con.execute("ALTER TABLE ZSOURCEINFO ADD COLUMN ZURL VARCHAR")
            con.commit()
            con.close()
            calls = []
            combined = json.dumps(
                {
                    "tracks": [["10", "Title", "Artist", "Album"]],
                    "artists": [["20", "Artist Two"]],
                }
            )

            def media_lister(_timeout):
                calls.append(1)
                return 0, combined, ""

            scan = playlist_artwork.MediaScan(lister=media_lister)
            with unittest.mock.patch.object(
                library_artwork,
                "default_track_lister",
                side_effect=AssertionError("track lister should not run"),
            ), unittest.mock.patch.object(
                artist_artwork,
                "default_artist_lister",
                side_effect=AssertionError("artist lister should not run"),
            ):
                lib_stats = library_artwork.export_library_artwork(
                    root / "library", artwork_db=db_path, artwork_dir=art_dir, media_scan=scan
                )
                artist_stats = artist_artwork.export_artist_artwork(
                    root / "artists", artwork_db=db_path, artwork_dir=art_dir, media_scan=scan
                )

            self.assertEqual(len(calls), 1)
            self.assertEqual(lib_stats["tracks"], 1)
            self.assertEqual(lib_stats["entries"], 1)
            self.assertEqual(lib_stats["errors"], 0)
            self.assertEqual(artist_stats["saved"], 1)
            self.assertEqual(artist_stats["errors"], 0)

    def test_shared_media_scan_failure_falls_back_independently(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path, art_dir = _build_synthetic_db(
                root,
                [
                    {"pid": "10", "hash": "TRACKHASH", "kind": 6, "ext": "png", "data": TINY_PNG},
                    {"pid": "20", "hash": "ARTHASH", "kind": 45, "ext": "jpeg", "data": TINY_JPEG},
                ],
            )
            scan_calls, track_calls, artist_calls = [], [], []

            def combined(_timeout):
                scan_calls.append(1)
                return 1, "", "failed"

            def fallback_tracks(_timeout):
                track_calls.append(1)
                return 0, json.dumps([["10", "Title", "Artist", "Album"]]), ""

            def fallback_artists(_timeout):
                artist_calls.append(1)
                return 1, "", "failed"

            scan = playlist_artwork.MediaScan(lister=combined)
            with unittest.mock.patch.object(
                library_artwork, "default_track_lister", side_effect=fallback_tracks
            ), unittest.mock.patch.object(
                artist_artwork, "default_artist_lister", side_effect=fallback_artists
            ):
                lib_stats = library_artwork.export_library_artwork(
                    root / "library", artwork_db=db_path, artwork_dir=art_dir, media_scan=scan
                )
                artist_stats = artist_artwork.export_artist_artwork(
                    root / "artists", artwork_db=db_path, artwork_dir=art_dir, media_scan=scan
                )

            self.assertEqual(len(scan_calls), 1)
            self.assertEqual(len(track_calls), 1)
            self.assertEqual(len(artist_calls), 1)
            self.assertEqual(lib_stats["tracks"], 1)
            self.assertEqual(lib_stats["errors"], 0)
            self.assertEqual(artist_stats["errors"], 1)

    def test_exports_prefers_embedded_merges_existing_and_is_aggregate_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path, art_dir = _build_synthetic_db(
                root,
                [
                    {"pid": "10", "hash": "EMBEDHASH", "kind": 6, "ext": "png", "data": TINY_PNG},
                    {"pid": "10", "hash": "STOREHASH", "kind": 12, "ext": "jpeg", "data": TINY_JPEG},
                    {"pid": "20", "hash": "ARTISTONLY", "kind": 45, "ext": "jpeg", "data": TINY_JPEG},
                ],
            )
            out = root / "artwork"
            (out / "images").mkdir(parents=True)
            (out / "manifest.json").write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "source": "embedded-media-file",
                        "entries": [
                            {
                                "id": "existing1",
                                "file": "images/existing1.jpg",
                                "contentHash": "existing1",
                                "source": "embedded-media-file",
                                "sourceFormat": "jpeg",
                                "format": "jpeg",
                                "byteSize": 10,
                                "width": 500,
                                "height": 500,
                            }
                        ],
                        "index": {"albumArtist": {}, "titleArtist": {}, "catalogId": {}},
                    }
                ),
                encoding="utf-8",
            )
            listing = json.dumps(
                [
                    ["10", "SecretTrackXYZ", "SecretArtistXYZ", "SecretAlbumXYZ"],
                    ["20", "IgnoredArtistKind", "Artist Two", "Album Two"],
                ]
            )
            stdout = io.StringIO()
            with unittest.mock.patch.object(
                library_artwork, "default_track_lister", return_value=(0, listing, "")
            ), contextlib.redirect_stdout(stdout):
                code = library_artwork.main(
                    ["--output-dir", str(out), "--artwork-db", str(db_path), "--artwork-dir", str(art_dir)]
                )
            self.assertEqual(code, 0)
            self.assertNotIn("SecretTrackXYZ", stdout.getvalue())
            self.assertNotIn("SecretArtistXYZ", stdout.getvalue())
            self.assertIn("matched=1", stdout.getvalue())
            self.assertIn("entries=2", stdout.getvalue())
            self.assertIn("existing_kept=1", stdout.getvalue())

            manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest["schemaVersion"], 1)
            by_id = {e["id"]: e for e in manifest["entries"]}
            self.assertIn("existing1", by_id)
            self.assertIn("embedhash", by_id)
            self.assertNotIn("storehash", by_id)
            saved_img = out / by_id["embedhash"]["file"]
            self.assertTrue(saved_img.is_file())
            aa_key = library_artwork.album_artist_key("SecretAlbumXYZ", "SecretArtistXYZ")
            ta_key = library_artwork.title_artist_key("SecretTrackXYZ", "SecretArtistXYZ")
            self.assertEqual(manifest["index"]["albumArtist"][aa_key], "embedhash")
            self.assertEqual(manifest["index"]["titleArtist"][ta_key], "embedhash")


if __name__ == "__main__":
    unittest.main()
