#!/usr/bin/env python3
"""Synthetic-only tests for analysis/demo.py and its offline pipeline runner."""

from __future__ import annotations

import contextlib
import csv
import datetime as dt
import hashlib
import io
import json
import os
import re
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import demo  # noqa: E402

ACTIVITY = demo.ACTIVITY_DIR_NAME
REAL_ARTIST_DENYLIST = {
    "Taylor Swift",
    "Drake",
    "The Beatles",
    "Beyonce",
    "Beyoncé",
    "Radiohead",
    "Kendrick Lamar",
    "Billie Eilish",
    "Coldplay",
    "Miles Davis",
}
ISRC_RE = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
RADIO = {"Apple Music 1", "Beats 1", "Apple Music Chill", "Apple Music Country", "Apple Music Radio", "Apple Music TV"}


def export_tree_hashes(root: Path) -> dict[str, str]:
    hashes: dict[str, str] = {}
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        hashes[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return hashes


def read_zip_json(path: Path):
    with zipfile.ZipFile(path) as archive:
        members = [m for m in archive.namelist() if m.endswith(".json")]
        if not members:
            raise AssertionError(f"no JSON member in {path.name}")
        return json.loads(archive.read(members[0]).decode("utf-8"))


class DemoFullExportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls._tmp.name)
        cls.export_a = cls.root / "demo-a" / "export"
        cls.summary = demo.generate_export(cls.export_a, seed=demo.DEFAULT_SEED, scale="demo")
        cls.activity = cls.export_a / ACTIVITY
        cls.tracks = read_zip_json(cls.activity / demo.TRACKS_ZIP)
        cls.playlists = read_zip_json(cls.activity / demo.PLAYLISTS_ZIP)
        cls.import_tracks = read_zip_json(cls.activity / demo.IMPORT_TRACKS_ZIP)
        cls.import_playlists = read_zip_json(cls.activity / demo.IMPORT_PLAYLISTS_ZIP)
        cls.albums = read_zip_json(cls.activity / demo.ALBUMS_ZIP)
        cls.artists = read_zip_json(cls.activity / demo.ARTISTS_ZIP)
        cls.library_activity = read_zip_json(cls.activity / demo.ACTIVITY_ZIP)
        with open(cls.activity / demo.PLAY_ACTIVITY_CSV, encoding="utf-8", newline="") as handle:
            cls.play_rows = list(csv.DictReader(handle))
            cls.play_header = list(cls.play_rows[0].keys()) if cls.play_rows else []
        with open(cls.activity / demo.DAILY_CSV, encoding="utf-8", newline="") as handle:
            cls.daily_rows = list(csv.DictReader(handle))
            cls.daily_header = list(cls.daily_rows[0].keys()) if cls.daily_rows else []
        with open(cls.activity / demo.FAVORITES_CSV, encoding="utf-8", newline="") as handle:
            cls.favorite_rows = list(csv.DictReader(handle))

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def test_all_export_files_present_and_valid(self) -> None:
        expected = [
            demo.PLAY_ACTIVITY_CSV,
            demo.DAILY_CSV,
            demo.TRACKS_ZIP,
            demo.PLAYLISTS_ZIP,
            demo.IMPORT_TRACKS_ZIP,
            demo.IMPORT_PLAYLISTS_ZIP,
            demo.ALBUMS_ZIP,
            demo.ARTISTS_ZIP,
            demo.ACTIVITY_ZIP,
            demo.FAVORITES_CSV,
        ]
        for name in expected:
            self.assertTrue((self.activity / name).is_file(), name)
        for path in (demo.TRACKS_ZIP, demo.PLAYLISTS_ZIP, demo.IMPORT_TRACKS_ZIP, demo.IMPORT_PLAYLISTS_ZIP, demo.ALBUMS_ZIP, demo.ARTISTS_ZIP, demo.ACTIVITY_ZIP):
            with zipfile.ZipFile(self.activity / path) as archive:
                inner = archive.namelist()
            self.assertEqual(inner, [path[: -len(".zip")]])
            payload = read_zip_json(self.activity / path)
            self.assertIsInstance(payload, list)
            self.assertGreater(len(payload), 0, path)
        self.assertTrue((self.export_a / demo.MARKER_NAME).is_file())

    def test_deterministic_for_same_seed_and_differs_for_other_seed(self) -> None:
        hashes_a = export_tree_hashes(self.export_a)
        export_b = self.root / "demo-b" / "export"
        demo.generate_export(export_b, seed=demo.DEFAULT_SEED, scale="demo")
        hashes_b = export_tree_hashes(export_b)
        self.assertEqual(hashes_a, hashes_b)
        other = self.root / "other-seed" / "export"
        demo.generate_export(other, seed=demo.DEFAULT_SEED + 1, scale="demo")
        hashes_other = export_tree_hashes(other)
        play_key = str(Path(ACTIVITY) / demo.PLAY_ACTIVITY_CSV)
        daily_key = str(Path(ACTIVITY) / demo.DAILY_CSV)
        self.assertTrue(play_key in hashes_a)
        self.assertNotEqual(hashes_a[play_key], hashes_other[play_key])
        self.assertNotEqual(hashes_a[daily_key], hashes_other[daily_key])





    def test_safety_guards(self) -> None:
        # Refuse real export / real local output locations.
        with self.assertRaises(demo.DemoError):
            demo.validate_output_path(demo.REPO_ROOT / "temp" / "synthetic-demo", "output directory")
        with self.assertRaises(demo.DemoError):
            demo.validate_output_path(demo.REPO_ROOT / "analysis" / "local" / "dashboard.json", "data directory")
        with self.assertRaises(demo.DemoError):
            demo.validate_output_path(demo.REPO_ROOT / "analysis" / "local" / "other-demo", "data directory")
        # Refuse to overwrite an unmarked directory without --clean.
        manual = self.root / "manual-dir"
        manual.mkdir()
        (manual / "keep.txt").write_text("keep", encoding="utf-8")
        with self.assertRaises(demo.DemoError):
            demo.generate_export(manual, scale="small")
        self.assertTrue((manual / "keep.txt").is_file())



class DemoSmallPipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        import duckdb
        from amstats.storage import facts

        cls._tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls._tmp.name)
        cls.export_dir = cls.root / "shared-export"
        cls.summary = demo.generate_export(cls.export_dir, seed=41, scale="small")
        cls.data_dir = cls.root / "shared-data"
        cls.data_dir.mkdir()
        con = duckdb.connect(str(cls.data_dir / "listening.duckdb"))
        try:
            cls.facts_report = facts.build(
                con, cls.export_dir, "demo-v2", resolve=True, utc_end=True
            )
        finally:
            con.close()

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def test_small_pipeline_core_and_output_conservation(self) -> None:
        self.assertEqual(self.summary["scale"], "small")
        self.assertLess(self.summary["play_activity_rows"], 2000)
        with tempfile.TemporaryDirectory() as tmp:
            data_dir = Path(tmp) / "data"
            results = demo.run_pipeline(self.export_dir, data_dir)
            self.assertEqual([r["name"] for r in results], ["import"])
            self.assertTrue((data_dir / "listening.duckdb").is_file())
            import duckdb
            con = duckdb.connect(str(data_dir / "listening.duckdb"), read_only=True)
            try:
                metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
                self.assertEqual(metadata["schema_version"], "2")
                detail_count, _detail_ms = con.execute(
                    "SELECT COUNT(*), CAST(SUM(duration_ms) AS BIGINT) FROM v_day_detail_events"
                ).fetchone()
                self.assertGreater(detail_count, 0)
                bounds = con.execute(
                    "SELECT daily_available, daily_through_day FROM v_coverage_bounds"
                ).fetchone()
                self.assertTrue(bounds[0])
                self.assertIsNotNone(bounds[1])
                songs_count = con.execute("SELECT COUNT(*) FROM v_songs_catalog").fetchone()[0]
                self.assertGreater(songs_count, 0)
                self.assertGreater(
                    con.execute("SELECT tracks FROM library_summary").fetchone()[0], 0
                )
            finally:
                con.close()

    def test_small_export_ingests_into_v2_facts_without_unreadable_sources(self) -> None:
        import duckdb

        report = self.facts_report
        self.assertFalse(
            [kind for kind, info in report["sources"].items() if info["availability"] == "unreadable"]
        )
        self.assertTrue(
            all(info["availability"] in ("available", "partial") for info in report["sources"].values())
        )
        con = duckdb.connect(str(self.data_dir / "listening.duckdb"), read_only=True)
        try:
            self.assertGreater(con.execute("SELECT COUNT(*) FROM albums").fetchone()[0], 0)
            self.assertGreater(con.execute("SELECT COUNT(*) FROM artists").fetchone()[0], 0)
            self.assertGreater(con.execute("SELECT COUNT(*) FROM favorites").fetchone()[0], 0)
            self.assertGreater(
                con.execute(
                    "SELECT COUNT(*) FROM library_items WHERE item_kind='album' "
                    "AND library_ref IS NOT NULL AND catalog_refs IS NOT NULL AND added_day IS NOT NULL"
                ).fetchone()[0],
                0,
            )
            self.assertGreater(
                con.execute(
                    "SELECT COUNT(*) FROM library_items WHERE item_kind='artist' "
                    "AND library_ref IS NOT NULL AND catalog_refs IS NOT NULL AND added_day IS NOT NULL"
                ).fetchone()[0],
                0,
            )
            favorite_total, linked_total = con.execute(
                "SELECT COUNT(*), COUNT(track_id) FROM favorites"
            ).fetchone()
            self.assertGreater(favorite_total, 0)
            self.assertGreater(linked_total, 0)
        finally:
            con.close()


    def test_clean_replaces_only_target_directory(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            export_dir = root / "export"
            data_dir = root / "data"
            (data_dir).mkdir()
            (data_dir / "stale.txt").write_text("old", encoding="utf-8")
            demo.generate_export(export_dir, seed=7, scale="small", clean=True)
            with self.assertRaises(demo.DemoError):
                demo.run_pipeline(export_dir, data_dir)
            self.assertTrue((data_dir / "stale.txt").is_file())
            sink = io.StringIO()
            with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
                rc = demo.main(
                    [
                        "--output-dir", str(export_dir),
                        "--data-dir", str(data_dir),
                        "--scale", "small",
                        "--no-pipeline",
                        "--clean",
                        "--seed", "7",
                    ]
                )
            self.assertEqual(rc, 0)
            self.assertFalse(data_dir.exists())
            self.assertTrue((export_dir / demo.MARKER_NAME).is_file())


if __name__ == "__main__":
    unittest.main()
