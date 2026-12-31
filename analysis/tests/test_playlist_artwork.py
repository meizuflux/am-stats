#!/usr/bin/env python3
"""Synthetic tests for amstats.artwork.playlist_artwork (no live Music.app)."""

from __future__ import annotations

import contextlib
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

from amstats.artwork import playlist_artwork

TINY_PNG = (
    b"\x89PNG\r\n\x1a\n"
    b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDAT"
    b"\x08\xd7c\xf8\xcf\xc0\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0"
    b"\x00\x00\x00\x00IEND\xaeB`\x82"
)
TINY_JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
TINY_TIFF_LE = b"II*\x00\x08\x00\x00\x00"
TINY_TIFF_BE = b"MM\x00*\x00\x00\x00\x08"


def _build_synthetic_artwork_cache(root: Path, entries: list[dict]) -> tuple[Path, Path]:
    db_path = root / "artworkd.sqlite"
    art_dir = root / "artwork"
    art_dir.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(db_path)
    con.executescript(
        """
        CREATE TABLE ZDATABASEITEMINFO (Z_PK INTEGER PRIMARY KEY, ZPERSISTENTID INTEGER, ZSOURCEINFO INTEGER);
        CREATE TABLE ZSOURCEINFO (Z_PK INTEGER PRIMARY KEY, ZIMAGEINFO INTEGER);
        CREATE TABLE ZIMAGEINFO (Z_PK INTEGER PRIMARY KEY, ZHASHSTRING VARCHAR, ZKIND INTEGER);
        CREATE TABLE ZCACHEITEM (Z_PK INTEGER PRIMARY KEY, ZIMAGEINFO INTEGER, ZCACHEID INTEGER, ZWIDTH FLOAT, ZHEIGHT FLOAT);
        """
    )
    img_pk = 1
    cache_pk = 1
    for idx, entry in enumerate(entries, start=1):
        signed_pid = playlist_artwork.persistent_id_to_signed_int64(entry["pid"])
        assert signed_pid is not None
        con.execute("INSERT INTO ZIMAGEINFO VALUES (?, ?, ?)", (img_pk, entry["hash"], entry["kind"]))
        con.execute("INSERT INTO ZSOURCEINFO VALUES (?, ?)", (idx, img_pk))
        con.execute("INSERT INTO ZDATABASEITEMINFO VALUES (?, ?, ?)", (idx, signed_pid, idx))
        for cache in entry.get("caches", []):
            con.execute(
                "INSERT INTO ZCACHEITEM VALUES (?, ?, ?, ?, ?)",
                (cache_pk, img_pk, cache["cid"], cache["width"], cache["height"]),
            )
            file_path = art_dir / f"{entry['hash']}_sk_{entry['kind']}_cid_{cache['cid']}.{cache['ext']}"
            if cache.get("symlink"):
                target = root / f"outside_{cache_pk}.bin"
                target.write_bytes(cache["data"])
                os.symlink(target, file_path)
            else:
                file_path.write_bytes(cache["data"])
            cache_pk += 1
        img_pk += 1
    con.commit()
    con.close()
    return db_path, art_dir


def _listing(pairs: list[tuple[str, str]]) -> str:
    return "".join(f"{pid}\x1f{title}\x1e" for pid, title in pairs)


class PlaylistArtworkTests(unittest.TestCase):
    def test_key_hash_matches_artwork_key_v1(self):
        import hashlib

        expected = hashlib.sha256(
            b"artwork-key-v1\x1fplaylist\x1f\"music\""
        ).hexdigest()
        self.assertEqual(playlist_artwork.playlist_artwork_key('  "MUSIC"  '), expected)
        self.assertEqual(playlist_artwork.playlist_artwork_key("   "), "")





    def test_artwork_directory_index_preserves_prefix_order_and_fresh_import_semantics(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            art = root / "artwork"
            art.mkdir()
            (art / "abc_sk_6_cid_2.jpg").write_bytes(TINY_JPEG)
            (art / "abc_sk_6_cid_2.png").write_bytes(TINY_PNG)
            (art / "abc_sk_6_cid_10.jpg").write_bytes(TINY_JPEG)
            (art / "other_sk_6_cid_1.jpg").write_bytes(TINY_JPEG)
            (art / "abc_sk_6_cid_1.jpg").symlink_to(root / "outside.bin")
            (art / "abc_sk_6_cid_3.jpg").mkdir()

            index = playlist_artwork.ArtworkDirectoryIndex()
            cases = [
                ("abc", 6, 2, art / "abc_sk_6_cid_2.jpg"),
                ("abc", 6, 1, art / "abc_sk_6_cid_10.jpg"),
                ("abc", 6, 99, art / "abc_sk_6_cid_10.jpg"),
                ("abc", 6, None, art / "abc_sk_6_cid_10.jpg"),
                ("abc", 6, 3, art / "abc_sk_6_cid_10.jpg"),
                ("missing", 6, 1, None),
                ("bad/hash", 6, 1, None),
            ]
            for hash_string, kind, cache_id, expected in cases:
                with self.subTest(hash_string=hash_string, kind=kind, cache_id=cache_id):
                    self.assertEqual(index.find(art, hash_string, kind, cache_id), expected)
                    self.assertEqual(
                        playlist_artwork._find_artwork_file(art, hash_string, kind, cache_id),
                        expected,
                    )

            before = playlist_artwork.ArtworkDirectoryIndex()
            self.assertIsNone(before.find(art, "fresh", 6, 1))
            (art / "fresh_sk_6_cid_1.jpg").write_bytes(TINY_JPEG)
            self.assertIsNone(before.find(art, "fresh", 6, 1))
            fresh = playlist_artwork.ArtworkDirectoryIndex()
            self.assertEqual(fresh.find(art, "fresh", 6, 1), art / "fresh_sk_6_cid_1.jpg")

    def test_export_reads_artworkd_picks_largest_skips_symlinks_and_handles_force(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path, art_dir = _build_synthetic_artwork_cache(
                root,
                [
                    {
                        "pid": "42C614BF671754E6",
                        "hash": "HASHONE",
                        "kind": 63,
                        "caches": [
                            {"cid": 1, "width": 300.0, "height": 300.0, "ext": "png", "data": TINY_PNG},
                            {"cid": 2, "width": 1200.0, "height": 1200.0, "ext": "jpeg", "data": TINY_JPEG},
                        ],
                    },
                    {
                        "pid": "FFFFFFFFFFFFFF01",
                        "hash": "HASHSYM",
                        "kind": 63,
                        "caches": [
                            {"cid": 1, "width": 600.0, "height": 600.0, "ext": "png", "data": TINY_PNG, "symlink": True},
                        ],
                    },
                    {
                        "pid": "0000000000000042",
                        "hash": "HASHTIFF",
                        "kind": 102,
                        "caches": [
                            {"cid": 1, "width": 320.0, "height": 320.0, "ext": "tiff", "data": TINY_TIFF_LE},
                        ],
                    },
                ],
            )
            out = root / "playlists"
            listing = _listing(
                [
                    ("42C614BF671754E6", "Custom One"),
                    ("FFFFFFFFFFFFFF01", "Symlink Only"),
                    ("0000000000000042", "Tiff Mix"),
                    ("0000000000000099", "No Cover"),
                ]
            )

            stats = playlist_artwork.export_playlist_artwork(
                None,
                out,
                artwork_db=db_path,
                artwork_dir=art_dir,
                lister=lambda _t: (0, listing, ""),
            )
            self.assertEqual(stats["checked"], 4)
            self.assertEqual(stats["saved"], 2)
            self.assertEqual(stats["no_custom_art"], 2)
            self.assertEqual(stats["missing"], 0)
            self.assertEqual(stats["errors"], 0)

            jpg_path = out / f"{playlist_artwork.playlist_artwork_key('Custom One')}.jpg"
            tiff_path = out / f"{playlist_artwork.playlist_artwork_key('Tiff Mix')}.tiff"
            self.assertTrue(jpg_path.is_file())
            self.assertEqual(jpg_path.read_bytes(), TINY_JPEG)
            self.assertTrue(tiff_path.is_file())
            self.assertEqual(tiff_path.read_bytes(), TINY_TIFF_LE)

            # Second run skips already-cached covers.
            stats2 = playlist_artwork.export_playlist_artwork(
                ["Custom One", "Missing Title"],
                out,
                artwork_db=db_path,
                artwork_dir=art_dir,
                lister=lambda _t: (0, listing, ""),
            )
            self.assertEqual(stats2["skipped_existing"], 1)
            self.assertEqual(stats2["missing"], 1)
            self.assertEqual(stats2["checked"], 0)

            # Force overwrites and cleans up stale extension.
            stale_png = out / f"{playlist_artwork.playlist_artwork_key('Custom One')}.png"
            stale_png.write_bytes(TINY_PNG)
            stats3 = playlist_artwork.export_playlist_artwork(
                ["Custom One"],
                out,
                force=True,
                artwork_db=db_path,
                artwork_dir=art_dir,
                lister=lambda _t: (0, listing, ""),
            )
            self.assertEqual(stats3["saved"], 1)
            self.assertTrue(jpg_path.is_file())
            self.assertFalse(stale_png.exists())




if __name__ == "__main__":
    unittest.main()
