#!/usr/bin/env python3
"""Synthetic tests for recording metadata wiring across songs, DB, and pipeline."""

from __future__ import annotations

import contextlib
import io
import json
import os
import sys
import tempfile
import types
import unittest
import zipfile
from pathlib import Path
from unittest import mock

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import duckdb  # noqa: E402

from amstats import import_pipeline  # noqa: E402
from amstats.metrics import song_explorer  # noqa: E402
from amstats.storage import demo, duckdb_songs, export_cache  # noqa: E402
from tests import test_song_explorer  # noqa: E402

METADATA_FIELDS = (
    ("recordingKey", "recording_key", "VARCHAR"),
    ("isrc", "isrc", "VARCHAR"),
    ("albumTitle", "album_title", "VARCHAR"),
    ("genre", "genre", "VARCHAR"),
    ("durationMS", "duration_ms", "BIGINT"),
    ("catalogID", "catalog_id", "VARCHAR"),
    ("identityStatus", "identity_status", "VARCHAR"),
    ("metadataSource", "metadata_source", "VARCHAR"),
)


def make_metadata_report() -> dict:
    return {
        "schemaVersion": 1,
        "through": "2025-02-02",
        "songs": [
            {
                "id": "t1",
                "title": "Song One",
                "artist": "Alpha",
                "months": [
                    {"month": "2025-01", "plays": 5, "skips": 1, "milliseconds": 4200},
                    {"month": "2025-02", "plays": 0, "skips": 2, "milliseconds": 0},
                ],
                "recordingKey": "USAAA2600001",
                "isrc": "USAAA2600001",
                "albumTitle": "Album One",
                "genre": "Pop",
                "durationMS": 210000,
                "catalogID": "1001",
                "identityStatus": "confirmed",
                "metadataSource": "library_tracks",
            },
            {
                "id": "t2",
                "title": "Song Two",
                "artist": "Beta",
                "months": [
                    {"month": "2025-01", "plays": 1, "skips": 0, "milliseconds": 500},
                ],
                "identityStatus": "unresolved",
            },
            {
                "id": "t3",
                "title": "Untitled Label",
                "artist": None,
                "months": [],
            },
        ],
    }


def write_zip(path: Path, payload: object) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("data.json", json.dumps(payload))
    return path


def write_daily_csv(path: Path, rows: list[dict[str, str]]) -> Path:
    return test_song_explorer.write_csv(path, rows)


def make_fake_song_catalog(*, mutate=None) -> types.ModuleType:
    module = types.ModuleType("amstats.identity.song_catalog")
    module.__file__ = __file__
    calls: list[tuple[Path, list[dict]]] = []

    def enrich_songs(input_root: Path, songs: list[dict]) -> None:
        calls.append((Path(input_root), [dict(song) for song in songs]))
        for song in songs:
            if mutate is not None:
                mutate(input_root, song)
            else:
                song.update(
                    {
                        "recordingKey": f"isrc:{song['id']}",
                        "isrc": "USAAA2600001",
                        "albumTitle": "Album One",
                        "genre": "Pop",
                        "durationMS": 123000,
                        "catalogID": "1001",
                        "identityStatus": "confirmed",
                        "metadataSource": "library_tracks",
                    }
                )

    module.enrich_songs = enrich_songs
    module.calls = calls
    return module


class DuckDbSongsMetadataTests(unittest.TestCase):
    def setUp(self):
        self.con = duckdb.connect()
        self.addCleanup(self.con.close)

    def catalog_columns(self) -> dict[str, str]:
        return dict(
            self.con.execute(
                "SELECT column_name, data_type FROM information_schema.columns "
                "WHERE table_name = 'songs_catalog'"
            ).fetchall()
        )

    def test_schema_columns_and_roundtrip_for_empty_and_populated_reports(self):
        # Old populated schema is replaced with the extended nullable schema.
        self.con.execute(
            "CREATE TABLE songs_catalog (id VARCHAR PRIMARY KEY, position INTEGER, "
            "title VARCHAR NOT NULL, artist VARCHAR)"
        )
        self.con.execute("INSERT INTO songs_catalog VALUES ('old', 0, 'Old', NULL)")
        duckdb_songs.write_songs(
            self.con, {"schemaVersion": 1, "through": None, "songs": []}
        )
        columns = self.catalog_columns()
        for _key, column, dtype in METADATA_FIELDS:
            self.assertEqual(columns.get(column), dtype, column)
        nullable = dict(
            self.con.execute(
                "SELECT column_name, is_nullable FROM information_schema.columns "
                "WHERE table_name = 'songs_catalog'"
            ).fetchall()
        )
        for _key, column, _dtype in METADATA_FIELDS:
            self.assertEqual(nullable[column], "YES", column)
        self.assertEqual(
            self.con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone(), (0,)
        )

        report = make_metadata_report()
        duckdb_songs.write_songs(self.con, report)
        rows = self.con.execute(
            "SELECT id, position, title, artist, recording_key, isrc, album_title, "
            "genre, duration_ms, catalog_id, identity_status, metadata_source "
            "FROM songs_catalog ORDER BY position"
        ).fetchall()
        self.assertEqual(
            rows,
            [
                (
                    "t1", 0, "Song One", "Alpha", "USAAA2600001", "USAAA2600001",
                    "Album One", "Pop", 210000, "1001", "confirmed", "library_tracks",
                ),
                (
                    "t2", 1, "Song Two", "Beta", None, None, None, None, None,
                    None, "unresolved", None,
                ),
                ("t3", 2, "Untitled Label", None, None, None, None, None, None,
                 None, None, None),
            ],
        )
        # Exact counters are unchanged by metadata columns.
        totals = self.con.execute(
            "SELECT song_id, SUM(plays), SUM(skips), SUM(milliseconds) "
            "FROM songs_monthly GROUP BY song_id ORDER BY song_id"
        ).fetchall()
        self.assertEqual(totals, [("t1", 5, 3, 4200), ("t2", 1, 0, 500)])
        self.assertEqual(
            self.con.execute(
                "SELECT COUNT(*), SUM(plays), SUM(skips), SUM(milliseconds) "
                "FROM songs_monthly"
            ).fetchone(),
            (3, 6, 3, 4700),
        )

        # Writing an empty report again keeps the extended schema and clears rows.
        duckdb_songs.write_songs(
            self.con, {"schemaVersion": 1, "through": None, "songs": []}
        )
        self.assertEqual(set(self.catalog_columns()), set(columns))
        self.assertEqual(
            self.con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone(), (0,)
        )


class SongExplorerMetadataTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.export = self.root / "export"
        self.activity = self.export / "Apple Music Activity"
        self.csv = write_daily_csv(
            self.activity / song_explorer.CSV_NAME,
            [
                test_song_explorer.make_row(),
                test_song_explorer.make_row(
                    **{
                        "Track Identifier": "t2",
                        "Track Description": "Beta - Song Two",
                        "Date Played": "20250103",
                        "Play Count": "2",
                    }
                ),
            ],
        )
        self.play_activity = self.activity / "Apple Music Play Activity.csv"
        self.play_activity.write_text("v1\n", encoding="utf-8")
        patcher = mock.patch.dict(os.environ, {}, clear=False)
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop(export_cache.ENV_CACHE, None)
        os.environ.pop(export_cache.ENV_REFRESH, None)
        os.environ[export_cache.ENV_CACHE] = str(self.root / "cache")

    def test_export_enriches_once_and_preserves_metadata_and_counters(self):
        fake = make_fake_song_catalog()
        output = self.root / "out" / "songs.json"
        with mock.patch.dict(
            sys.modules, {"amstats.identity.song_catalog": fake}
        ):
            destination, stats = song_explorer.export_songs(self.export, output)
        self.assertEqual(destination, output)
        self.assertEqual(len(fake.calls), 1)
        call_root, before = fake.calls[0]
        self.assertEqual(call_root, self.export)
        self.assertEqual(len(before), 2)
        payload = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(stats["songs"], 2)
        self.assertEqual(stats["months"], 2)
        for song in payload["songs"]:
            self.assertEqual(song["recordingKey"], f"isrc:{song['id']}")
            self.assertEqual(song["isrc"], "USAAA2600001")
            self.assertEqual(song["albumTitle"], "Album One")
            self.assertEqual(song["genre"], "Pop")
            self.assertEqual(song["durationMS"], 123000)
            self.assertEqual(song["catalogID"], "1001")
            self.assertEqual(song["identityStatus"], "confirmed")
            self.assertEqual(song["metadataSource"], "library_tracks")
        self.assertEqual(
            sum(m["plays"] for s in payload["songs"] for m in s["months"]), 3
        )
        # Mutating enrichment never changes the exact monthly counters.
        self.assertEqual(
            {
                (s["id"], m["month"]): (m["plays"], m["skips"], m["milliseconds"])
                for s in payload["songs"]
                for m in s["months"]
            },
            {
                ("t1", "2025-01"): (1, 0, 1000),
                ("t2", "2025-01"): (2, 0, 1000),
            },
        )

    def test_cli_cache_reuses_enriched_metadata_without_reenrichment(self):
        fake = make_fake_song_catalog()
        first = self.root / "gen-a" / "songs.json"
        second = self.root / "gen-b" / "songs.json"
        with mock.patch.dict(
            sys.modules, {"amstats.identity.song_catalog": fake}
        ), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                song_explorer.main(
                    ["--input", str(self.export), "--output", str(first)]
                ),
                0,
            )
            self.assertEqual(
                song_explorer.main(
                    ["--input", str(self.export), "--output", str(second)]
                ),
                0,
            )
        self.assertEqual(len(fake.calls), 1)
        self.assertEqual(first.read_bytes(), second.read_bytes())
        payload = json.loads(second.read_text(encoding="utf-8"))
        self.assertTrue(all("recordingKey" in song for song in payload["songs"]))

    def test_identity_source_change_invalidates_song_cache(self):
        def mutate(input_root: Path, song: dict) -> None:
            source = Path(input_root) / "Apple Music Activity" / "Apple Music Play Activity.csv"
            song.update(
                {
                    "recordingKey": None,
                    "isrc": None,
                    "albumTitle": None,
                    "genre": None,
                    "durationMS": None,
                    "catalogID": None,
                    "identityStatus": "unresolved",
                    "metadataSource": source.read_text(encoding="utf-8").strip(),
                }
            )

        fake = make_fake_song_catalog(mutate=mutate)
        first = self.root / "gen-a" / "songs.json"
        second = self.root / "gen-b" / "songs.json"
        with mock.patch.dict(
            sys.modules, {"amstats.identity.song_catalog": fake}
        ), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                song_explorer.main(["--input", str(self.export), "--output", str(first)]),
                0,
            )
            self.play_activity.write_text("v2\n", encoding="utf-8")
            self.assertEqual(
                song_explorer.main(["--input", str(self.export), "--output", str(second)]),
                0,
            )
        self.assertEqual(len(fake.calls), 2)
        self.assertEqual(
            json.loads(first.read_text(encoding="utf-8"))["songs"][0]["metadataSource"],
            "v1",
        )
        self.assertEqual(
            json.loads(second.read_text(encoding="utf-8"))["songs"][0]["metadataSource"],
            "v2",
        )

    def test_missing_identity_module_is_tolerated_without_stub_output(self):
        output = self.root / "out" / "songs.json"
        with mock.patch.dict(
            sys.modules, {"amstats.identity.song_catalog": None}
        ):
            destination, stats = song_explorer.export_songs(self.export, output)
        self.assertEqual(destination, output)
        payload = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(stats["songs"], 2)
        for song in payload["songs"]:
            self.assertEqual(set(song), {"id", "title", "artist", "months"})


class PipelineMetadataIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._class_tmp = tempfile.TemporaryDirectory()
        cls.class_root = Path(cls._class_tmp.name)
        cls.export = cls.class_root / "export"
        demo.generate_export(cls.export, seed=demo.DEFAULT_SEED, scale="small")

    @classmethod
    def tearDownClass(cls):
        cls._class_tmp.cleanup()

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.cache = self.root / "cache"
        patcher = mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: str(self.cache)}, clear=False
        )
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop(export_cache.ENV_REFRESH, None)

    def run_pipeline(self, name: str):
        output = self.root / name
        progress = self.root / f"{name}.jsonl"
        rc = import_pipeline.run_pipeline(
            input_path=self.export,
            output_dir=output,
            profile="core",
            progress_jsonl=str(progress),
        )
        return rc, output

    def test_real_export_preserves_distinct_catalog_ids_for_one_recording(self):
        from tests import test_song_catalog_identity as fixtures

        self.export = self.root / "real-pipeline"
        demo.generate_export(self.export, seed=demo.DEFAULT_SEED, scale="small")
        daily = next(self.export.rglob(song_explorer.CSV_NAME))
        write_daily_csv(daily, [
            test_song_explorer.make_row(**{
                "Track Identifier": str(track_id),
                "Track Description": "Synthetic Artist - Synthetic Song",
                "Play Count": str(plays),
            }) for track_id, plays in [(1001, 3), (1002, 5)]
        ])
        for name, rows in [
            (fixtures.TRACKS, [fixtures.library_row(apple=i) for i in (1001, 1002)]),
            (fixtures.IMPORTS, [fixtures.import_row(matched_id=i) for i in (1001, 1002)]),
        ]:
            write_zip(next(self.export.rglob(name), daily.parent / name), rows)
        rc, output = self.run_pipeline("recordings")
        self.assertEqual(rc, 0)
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as con:
            rows = con.execute("""
                SELECT id, catalog_id, recording_key, identity_status, plays
                FROM songs_catalog JOIN songs_monthly ON song_id = id ORDER BY id
            """).fetchall()
        self.assertEqual(rows, [
            (str(i), str(i), fixtures.ISRC_A, "confirmed", plays)
            for i, plays in [(1001, 3), (1002, 5)]
        ])

    def test_pipeline_enriches_once_before_db_staging_and_preserves_cached_metadata(self):
        observed = {}

        def mutate(input_root: Path, song: dict) -> None:
            if "db_exists" not in observed:
                observed["db_exists"] = (self.root / "cold" / "listening.duckdb").exists()
            song.update(
                {
                    "recordingKey": None,
                    "isrc": None,
                    "albumTitle": f"Album {song['id']}",
                    "genre": "Pop",
                    "durationMS": 180000,
                    "catalogID": None,
                    "identityStatus": "probable",
                    "metadataSource": "synthetic_fixture",
                }
            )

        fake = make_fake_song_catalog(mutate=mutate)
        with mock.patch.dict(
            sys.modules, {"amstats.identity.song_catalog": fake}
        ):
            rc, cold = self.run_pipeline("cold")
            self.assertEqual(rc, 0)
            self.assertEqual(len(fake.calls), 1)
            self.assertFalse(observed["db_exists"])
            with mock.patch.object(
                song_explorer,
                "build_songs",
                side_effect=AssertionError("recomputed songs"),
            ):
                rc, warm = self.run_pipeline("warm")
            self.assertEqual(rc, 0)
            # Warm cache reuses the already enriched songs payload.
            self.assertEqual(len(fake.calls), 1)

        for output in (cold, warm):
            with duckdb.connect(
                str(output / "listening.duckdb"), read_only=True
            ) as con:
                rows = con.execute(
                    "SELECT id, album_title, genre, duration_ms, identity_status, "
                    "metadata_source, recording_key, isrc, catalog_id "
                    "FROM songs_catalog ORDER BY position"
                ).fetchall()
                self.assertTrue(rows)
                for row in rows:
                    self.assertEqual(row[1], f"Album {row[0]}")
                    self.assertEqual(row[2], "Pop")
                    self.assertEqual(row[3], 180000)
                    self.assertEqual(row[4], "probable")
                    self.assertEqual(row[5], "synthetic_fixture")
                    self.assertIsNone(row[6])
                    self.assertIsNone(row[7])
                    self.assertIsNone(row[8])
                self.assertGreater(
                    con.execute("SELECT COUNT(*) FROM songs_monthly").fetchone()[0], 0
                )
        with duckdb.connect(str(cold / "listening.duckdb"), read_only=True) as con:
            cold_monthly = con.execute(
                "SELECT song_id, month, plays, skips, milliseconds "
                "FROM songs_monthly ORDER BY song_id, month"
            ).fetchall()
        with duckdb.connect(str(warm / "listening.duckdb"), read_only=True) as con:
            warm_monthly = con.execute(
                "SELECT song_id, month, plays, skips, milliseconds "
                "FROM songs_monthly ORDER BY song_id, month"
            ).fetchall()
        self.assertEqual(cold_monthly, warm_monthly)


if __name__ == "__main__":
    unittest.main()
