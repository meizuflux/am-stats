#!/usr/bin/env python3
"""Synthetic tests for amstats.discovery.artist_artwork (no live ITLibrary)."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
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

from amstats.discovery import artist_artwork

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
        CREATE TABLE ZSOURCEINFO (Z_PK INTEGER PRIMARY KEY, ZKIND INTEGER, ZURL VARCHAR, ZIMAGEINFO INTEGER);
        CREATE TABLE ZIMAGEINFO (Z_PK INTEGER PRIMARY KEY, ZHASHSTRING VARCHAR, ZKIND INTEGER);
        CREATE TABLE ZCACHEITEM (Z_PK INTEGER PRIMARY KEY, ZIMAGEINFO INTEGER, ZCACHEID INTEGER, ZWIDTH FLOAT, ZHEIGHT FLOAT);
        """
    )
    for idx, entry in enumerate(entries, start=1):
        signed = artist_artwork.decimal_persistent_id_to_signed_int64(entry["pid"])
        assert signed is not None
        con.execute("INSERT INTO ZIMAGEINFO VALUES (?, ?, ?)", (idx, entry["hash"], entry["kind"]))
        con.execute("INSERT INTO ZSOURCEINFO VALUES (?, ?, ?, ?)", (idx, entry["kind"], entry.get("url"), idx))
        con.execute("INSERT INTO ZDATABASEITEMINFO VALUES (?, ?, ?)", (idx, signed, idx))
        con.execute("INSERT INTO ZCACHEITEM VALUES (?, ?, ?, ?, ?)", (idx, idx, 1, 520.0, 520.0))
        (art_dir / f"{entry['hash']}_sk_{entry['kind']}_cid_1.{entry['ext']}").write_bytes(entry["data"])
    con.commit()
    con.close()
    return db_path, art_dir


class ArtistArtworkTests(unittest.TestCase):
    def test_artist_key_matches_artwork_key_v1(self):
        expected = hashlib.sha256(b"artwork-key-v1\x1fartist\x1fartist one").hexdigest()
        self.assertEqual(artist_artwork.artist_artwork_key("  Artist   ONE "), expected)
        self.assertEqual(artist_artwork.artist_artwork_key("   "), "")

    def test_decimal_persistent_id_to_signed_int64(self):
        self.assertEqual(
            artist_artwork.decimal_persistent_id_to_signed_int64("3928459403416836308"),
            3928459403416836308,
        )
        self.assertEqual(
            artist_artwork.decimal_persistent_id_to_signed_int64("16084290243665107785"),
            16084290243665107785 - (1 << 64),
        )
        self.assertIsNone(artist_artwork.decimal_persistent_id_to_signed_int64("abc"))
        self.assertIsNone(artist_artwork.decimal_persistent_id_to_signed_int64("²"))

    def test_exports_sk45_prefers_amc_and_is_aggregate_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db_path, art_dir = _build_synthetic_db(
                root,
                [
                    {
                        "pid": "100",
                        "hash": "ALBUMHASH",
                        "kind": 12,
                        "url": "https://is1-ssl.mzstatic.com/image/thumb/Music221/a",
                        "ext": "png",
                        "data": TINY_PNG,
                    },
                    {
                        "pid": "200",
                        "hash": "AMCHASH",
                        "kind": 45,
                        "url": "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/b",
                        "ext": "jpeg",
                        "data": TINY_JPEG,
                    },
                ],
            )
            out = root / "artists"
            listing = json.dumps([["100", "Track Only Artist"], ["200", "SecretArtistXYZ"], ["300", "Missing"]])
            stdout = io.StringIO()
            with unittest.mock.patch.object(
                artist_artwork, "default_artist_lister", return_value=(0, listing, "")
            ), contextlib.redirect_stdout(stdout):
                code = artist_artwork.main(
                    ["--output-dir", str(out), "--artwork-db", str(db_path), "--artwork-dir", str(art_dir)]
                )
            self.assertEqual(code, 0)
            self.assertNotIn("SecretArtistXYZ", stdout.getvalue())
            self.assertIn("saved=1", stdout.getvalue())
            self.assertIn("no_portrait=2", stdout.getvalue())
            saved = out / f"{artist_artwork.artist_artwork_key('SecretArtistXYZ')}.jpg"
            self.assertTrue(saved.is_file())
            self.assertEqual(stat.S_IMODE(saved.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
