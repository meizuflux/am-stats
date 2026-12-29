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
        cls.export_b = cls.root / "demo-b" / "export"
        cls.summary = demo.generate_export(cls.export_a, seed=demo.DEFAULT_SEED, scale="demo")
        demo.generate_export(cls.export_b, seed=demo.DEFAULT_SEED, scale="demo")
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
        hashes_b = export_tree_hashes(self.export_b)
        self.assertEqual(hashes_a, hashes_b)
        other = self.root / "other-seed" / "export"
        demo.generate_export(other, seed=demo.DEFAULT_SEED + 1, scale="demo")
        hashes_other = export_tree_hashes(other)
        play_key = str(Path(ACTIVITY) / demo.PLAY_ACTIVITY_CSV)
        daily_key = str(Path(ACTIVITY) / demo.DAILY_CSV)
        self.assertTrue(play_key in hashes_a)
        self.assertNotEqual(hashes_a[play_key], hashes_other[play_key])
        self.assertNotEqual(hashes_a[daily_key], hashes_other[daily_key])

    def test_play_activity_schema_and_edge_cases(self) -> None:
        self.assertTrue(set(demo.PLAY_HEADER).issubset(self.play_header))
        self.assertIn("Artist Name", self.play_header)
        self.assertIn("Container Artist Name", self.play_header)
        self.assertTrue(
            any(row["Artist Name"] and row["Artist Name"] == row["Container Artist Name"] for row in self.play_rows)
        )
        self.assertGreaterEqual(len(self.play_rows), 10_000)
        self.assertLessEqual(len(self.play_rows), 25_000)
        events = {row["Event Type"] for row in self.play_rows}
        self.assertIn("PLAY_END", events)
        self.assertIn("PLAY_START", events)
        item_types = {row["Item Type"] for row in self.play_rows}
        self.assertTrue({"ITUNES_STORE_CONTENT", "AGGREGATE_NON_CATALOG_PLAY_TIME", "STREAM"} <= item_types)
        media_types = {row["Media Type"] for row in self.play_rows}
        self.assertIn("AUDIO", media_types)
        self.assertIn("VIDEO", media_types)
        end_reasons = {row["End Reason Type"] for row in self.play_rows}
        self.assertIn("NATURAL_END_OF_TRACK", end_reasons)
        self.assertIn("SCRUB_BEGIN", end_reasons)
        self.assertIn("PLAYBACK_MANUALLY_PAUSED", end_reasons)
        transitions = [row for row in self.play_rows if "crossfade" in (row["Transition Type"] + row["User's Transition Type"]).lower()]
        self.assertGreater(len(transitions), 0)
        long_plays = [row for row in self.play_rows if row["Media Type"] == "AUDIO" and row["Event Type"] == "PLAY_END" and row["Play Duration Milliseconds"].isdigit() and int(row["Play Duration Milliseconds"]) > 86_400_000]
        self.assertEqual(len(long_plays), 1)
        positive = [
            row
            for row in self.play_rows
            if row["Media Type"] == "AUDIO"
            and row["Event Type"] == "PLAY_END"
            and row["Play Duration Milliseconds"].isdigit()
            and int(row["Play Duration Milliseconds"]) > 0
        ]
        self.assertGreater(len(positive), 1000)
        timestamp_re = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
        for row in self.play_rows[:500]:
            self.assertRegex(row["Event Start Timestamp"], timestamp_re)
            offset = int(row["UTC Offset In Seconds"])
            self.assertLessEqual(abs(offset), 14 * 3600)
            self.assertTrue(row["Event ID"].startswith("DEMO-"))
        # Missing/unassigned metadata and non-library catalog rows.
        self.assertTrue(any(row["Item Type"] == "ITUNES_STORE_CONTENT" and not row["Container Artist Name"] for row in positive))
        self.assertTrue(any(row["Item Type"] == "ITUNES_STORE_CONTENT" and not row["Song Name"] and not row["Album Name"] for row in self.play_rows))
        self.assertTrue(any(row["Item Type"] == "AGGREGATE_NON_CATALOG_PLAY_TIME" and row["Container Artist Name"] == "" for row in self.play_rows))

    def test_daily_tracks_schema_years_gaps_and_radio_exclusion(self) -> None:
        self.assertTrue(set(demo.DAILY_HEADER).issubset(self.daily_header))
        self.assertGreater(len(self.daily_rows), 1000)
        dates = []
        radio_rows = 0
        video_rows = 0
        unassigned_rows = 0
        for row in self.daily_rows:
            self.assertRegex(row["Date Played"], r"^\d{8}$")
            day = dt.datetime.strptime(row["Date Played"], "%Y%m%d").date()
            self.assertEqual(row["Country"], "US")
            if row["Track Description"] in RADIO:
                radio_rows += 1
                continue
            if row["Media type"] == "VIDEO":
                video_rows += 1
                continue
            self.assertEqual(row["Media type"], "AUDIO")
            if " - " not in row["Track Description"]:
                unassigned_rows += 1
            dates.append(day)
        self.assertGreater(radio_rows, 0)
        self.assertEqual(video_rows, 2)
        self.assertGreater(unassigned_rows, 0)
        self.assertGreater(len(dates) - unassigned_rows, 100)
        self.assertEqual({day.year for day in dates}, {2022, 2023, 2024, 2025})
        self.assertGreaterEqual(max(dates), dt.date(2025, 3, 1))
        self.assertLess(max(dates), dt.date(2025, 4, 1))
        for start, end in demo.ERA_GAPS:
            self.assertFalse(any(start <= day <= end for day in dates))
        unique_days = sorted(set(dates))
        best = streak = 1
        for prev, cur in zip(unique_days, unique_days[1:]):
            streak = streak + 1 if (cur - prev).days == 1 else 1
            best = max(best, streak)
        self.assertGreaterEqual(best, 14)
        # Distinct weekday/weekend rhythm in hourly distribution.
        weekday_hours = set()
        weekend_hours = set()
        for row in self.daily_rows:
            if row["Track Description"] in RADIO or row["Media type"] != "AUDIO":
                continue
            day = dt.datetime.strptime(row["Date Played"], "%Y%m%d").date()
            hours = {int(part.strip()) for part in row["Hours"].split(",") if part.strip()}
            if day.weekday() < 5:
                weekday_hours |= hours
            else:
                weekend_hours |= hours
        self.assertTrue(any(9 <= h <= 16 for h in weekend_hours))
        self.assertTrue(any(18 <= h <= 23 for h in weekday_hours))

    def test_library_catalog_counts_metadata_and_no_real_names(self) -> None:
        songs = [row for row in self.tracks if row["Content Type"] == "Song"]
        artist_names = {row["Artist"] for row in songs if row["Artist"] and row["Artist"] not in ("Unknown Artist",)}
        titles = {row["Title"] for row in songs}
        genres = {row["Genre"] for row in songs if row["Genre"] and row["Genre"] != "Unknown Genre"}
        self.assertTrue(25 <= len(artist_names) <= 40, len(artist_names))
        self.assertTrue(80 <= len(titles) <= 160, len(titles))
        self.assertTrue(20 <= len(artist_names) <= 40)
        self.assertTrue(10 <= len(genres) <= 15, len(genres))
        self.assertGreaterEqual(len(self.tracks), 200)
        self.assertTrue(any(row["Artist"] == "" for row in songs))
        self.assertTrue(any(not row["Genre"] for row in songs))
        self.assertTrue(any(row["Genre"] == "Unknown Genre" for row in songs))
        self.assertTrue(any(row["Content Type"] == "Music Video" for row in self.tracks))
        # Same title on multiple albums / editions.
        title_counts: dict[str, set[str]] = {}
        for row in songs:
            title_counts.setdefault(row["Title"], set()).add(row["Album"])
        self.assertTrue(any(len(albums) > 1 for albums in title_counts.values()))
        # Dates added across years, favorites, playlist-only flags, blank artwork.
        added_years = {row["Date Added To Library"][:4] for row in self.tracks}
        self.assertGreaterEqual(len(added_years), 3)
        self.assertTrue(any(row["Favorite Status - Track"] is True for row in self.tracks))
        self.assertTrue(any(row["Playlist Only Track"] is None for row in self.tracks))
        self.assertTrue(any(row["Artwork File"] == "" and row["Artwork URL"] == "" for row in self.tracks))
        self.assertTrue(any(row["Track Play Count"] > 0 for row in self.tracks))
        # Fictional names only.
        joined = " ".join(row["Title"] + " " + row["Artist"] + " " + row["Album"] for row in songs).lower()
        self.assertNotIn("lorem ipsum", joined)
        self.assertFalse(artist_names & REAL_ARTIST_DENYLIST)
        self.assertTrue(artist_names.issubset(set(demo.ARTIST_NAMES)))
        # Long titles/artists for layout testing.
        self.assertTrue(any(len(row["Title"]) >= 40 for row in songs))
        self.assertTrue(any(len(row["Artist"]) >= 40 for row in songs))

    def test_playlists_imports_albums_artists_activity_favorites(self) -> None:
        self.assertTrue(8 <= len(self.playlists) <= 12, len(self.playlists))
        folders = [p for p in self.playlists if p["Container Type"] == "Folder"]
        self.assertGreaterEqual(len(folders), 1)
        types = {p["Container Type"] for p in self.playlists}
        self.assertTrue({"Folder", "Playlist", "Smart Playlist", "Subscribed Playlist"} <= types)
        container_ids = {p["Container Identifier"] for p in self.playlists}
        track_ids = {row["Track Identifier"] for row in self.tracks}
        referenced = 0
        for playlist in self.playlists:
            parent = playlist.get("Parent Container Identifier")
            if parent is not None:
                self.assertIn(parent, container_ids)
            items = playlist.get("Playlist Item Identifiers")
            if items:
                referenced += 1
                for item in items:
                    self.assertIn(item, track_ids)
        self.assertGreaterEqual(referenced, 8)
        self.assertTrue(any(p["Is Favorite"] for p in self.playlists))
        self.assertTrue(any(p["Shared"] for p in self.playlists))
        self.assertTrue(any("Recent" in p["Title"] for p in self.playlists))
        self.assertGreaterEqual(len(self.import_tracks), 3)
        for row in self.import_tracks:
            self.assertRegex(row["ISRC ID"], ISRC_RE)
            self.assertIsInstance(row["Track Duration"], str)
            self.assertTrue(row["Track Duration"].isdigit())
        self.assertGreaterEqual(len(self.import_playlists), 1)
        self.assertGreaterEqual(len(self.albums), 30)
        self.assertGreaterEqual(len(self.artists), 25)
        for album in self.albums:
            for field in ("Album ID", "Title", "Artist Name", "Date Created In Library", "Catalog Identifiers - Album"):
                self.assertIn(field, album)
            self.assertIsInstance(album["Catalog Identifiers - Album"], list)
        for artist in self.artists:
            for field in ("Artist Identifier", "Artist Name", "Date Created In Library", "Catalog Identifiers - Artist"):
                self.assertIn(field, artist)
            self.assertIsInstance(artist["Catalog Identifiers - Artist"], list)
        self.assertGreaterEqual(len(self.library_activity), 20)
        activity_types = {tx["Transaction Type"] for tx in self.library_activity}
        self.assertIn("addItems", activity_types)
        self.assertIn("deleteItems", activity_types)
        transaction_years = {tx["Transaction Date"][:4] for tx in self.library_activity}
        self.assertGreaterEqual(len(transaction_years), 3)
        self.assertGreater(len(self.favorite_rows), 0)
        self.assertEqual(list(self.favorite_rows[0].keys()), demo.FAVORITES_HEADER)
        song_tracks = [row for row in self.tracks if row["Content Type"] == "Song"]
        track_refs = {str(row["Apple Music Track Identifier"]) for row in song_tracks}
        descriptions = {f"{row['Artist']} - {row['Title']}" for row in song_tracks if row["Artist"]}
        for favorite in self.favorite_rows:
            self.assertEqual(favorite["Favorite Type"], "Song")
            self.assertTrue(favorite["Preference"])
            self.assertTrue(favorite["Last Modified"])
            self.assertIn(favorite["Item Reference"], track_refs)
            self.assertIn(favorite["Item Description"], descriptions)

    def test_private_permissions_and_safety_guards(self) -> None:
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(os.stat(self.export_a).st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(os.stat(self.activity).st_mode), 0o700)
            for path in self.activity.iterdir():
                if path.is_file():
                    self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600, path.name)
        self.assertEqual(stat.S_IMODE(os.stat(self.export_a).st_mode), 0o700)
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

    def test_cli_returns_error_for_unsafe_path(self) -> None:
        sink = io.StringIO()
        with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
            rc = demo.main(
                [
                    "--output-dir",
                    str(demo.REPO_ROOT / "temp" / "synthetic-demo-should-not-exist"),
                    "--no-pipeline",
                ]
            )
        self.assertEqual(rc, 2)
        self.assertFalse((demo.REPO_ROOT / "temp" / "synthetic-demo-should-not-exist").exists())


class DemoSmallPipelineTests(unittest.TestCase):
    def test_small_pipeline_core_and_output_conservation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            export_dir = root / "export"
            data_dir = root / "data"
            summary = demo.generate_export(export_dir, seed=41, scale="small")
            self.assertEqual(summary["scale"], "small")
            self.assertLess(summary["play_activity_rows"], 2000)
            discovery_available = demo._ml_available()
            results = demo.run_pipeline(export_dir, data_dir, skip_discovery=not discovery_available)
            names = {r["name"] for r in results}
            self.assertTrue(
                {"import", "replay", "insights", "statistics", "song_behavior", "eras"}
                <= names
            )
            for filename in (
                "reconciliation.json",
                "listening.duckdb",
                "replay.json",
                "insights.json",
                "statistics.json",
                "song_behavior.json",
                "eras.json",
                "eras.md",
            ):
                self.assertTrue((data_dir / filename).is_file(), filename)
            if discovery_available:
                self.assertTrue((data_dir / "discovery.json").is_file())

            replay = json.loads((data_dir / "replay.json").read_text(encoding="utf-8"))
            insights = json.loads((data_dir / "insights.json").read_text(encoding="utf-8"))
            statistics = json.loads((data_dir / "statistics.json").read_text(encoding="utf-8"))
            eras = json.loads((data_dir / "eras.json").read_text(encoding="utf-8"))
            self.assertEqual(replay["schemaVersion"], 1)
            self.assertEqual(statistics["schemaVersion"], 1)
            import duckdb

            con = duckdb.connect(str(data_dir / "listening.duckdb"), read_only=True)
            try:
                metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
                self.assertEqual(metadata["schema_version"], "1")
                detail_count, detail_ms = con.execute(
                    "SELECT COUNT(*), CAST(SUM(milliseconds) AS BIGINT) FROM day_detail"
                ).fetchone()
                self.assertGreater(detail_count, 0)
                self.assertEqual(str(detail_ms), metadata["activity_total_ms"])
                coverage = con.execute(
                    "SELECT available, through, matched_day_rows, unmatched_day_rows, "
                    "ambiguous_keys, unavailable_reason FROM day_play_coverage"
                ).fetchall()
                self.assertEqual(len(coverage), 1)
                self.assertTrue(coverage[0][0])
                self.assertEqual(coverage[0][2] + coverage[0][3], detail_count)
                self.assertIsNotNone(coverage[0][1])
                songs_count = con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone()[0]
                self.assertGreater(songs_count, 0)
                self.assertEqual(
                    con.execute("SELECT schema_version FROM songs_metadata").fetchone(),
                    (1,),
                )
                self.assertGreater(
                    con.execute("SELECT tracks FROM library_summary").fetchone()[0], 0
                )
                song_ms = con.execute(
                    "SELECT CAST(SUM(milliseconds) AS BIGINT) FROM songs_monthly"
                ).fetchone()[0]
            finally:
                con.close()
            dashboard_ms = int(detail_ms)
            self.assertGreater(len(statistics["periods"]), 1)
            self.assertGreater(len(replay["periods"]), 1)
            self.assertTrue(insights["insights"])
            self.assertGreaterEqual(eras["primary"]["era_count"], 1)
            if discovery_available:
                discovery = json.loads((data_dir / "discovery.json").read_text(encoding="utf-8"))
                self.assertEqual(discovery["schemaVersion"], 1)
                self.assertTrue(discovery["tracks"])
            # Daily-track statistics conservation against the generated CSV.
            with open(export_dir / ACTIVITY / demo.DAILY_CSV, encoding="utf-8", newline="") as handle:
                daily_rows = list(csv.DictReader(handle))
            expected_ms = 0
            for row in daily_rows:
                if row["Media type"] != "AUDIO":
                    continue
                if row["Track Description"] in RADIO:
                    continue
                duration = row["Play Duration Milliseconds"]
                if not duration.isdigit():
                    continue
                expected_ms += int(duration)
            all_stats = next(period for period in statistics["periods"] if period["key"] == "all")
            self.assertEqual(all_stats["milliseconds"], expected_ms)
            # Song explorer monthly sums conserve the same filtered total.
            self.assertEqual(song_ms, expected_ms)
            stat_years = {p["key"]: p for p in statistics["periods"] if len(p["key"]) == 4}
            replay_years = {p["key"]: p for p in replay["periods"] if len(p["key"]) == 4}
            self.assertEqual(set(stat_years), set(replay_years))
            for year, period in stat_years.items():
                self.assertEqual(period["milliseconds"], replay_years[year]["milliseconds"])
            self.assertEqual(stat_years["2024"]["firstDay"], "2024-01-01")
            if os.name == "posix":
                self.assertEqual(stat.S_IMODE(os.stat(data_dir).st_mode), 0o700)
                for path in data_dir.iterdir():
                    if path.is_file():
                        self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o600, path.name)

    def test_small_export_ingests_into_v2_facts_without_unreadable_sources(self) -> None:
        import duckdb
        from amstats.storage import facts

        with tempfile.TemporaryDirectory() as tmp:
            export_dir = Path(tmp) / "export"
            demo.generate_export(export_dir, seed=41, scale="small")
            con = duckdb.connect()
            try:
                report = facts.build(con, export_dir, "demo-v2", resolve=True, utc_end=True)
                self.assertFalse(
                    [kind for kind, info in report["sources"].items() if info["availability"] == "unreadable"]
                )
                self.assertTrue(
                    all(info["availability"] in ("available", "partial") for info in report["sources"].values())
                )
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

    def test_summarize_outputs_reads_v2_database(self) -> None:
        import duckdb
        from amstats.storage import facts

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            export_dir = root / "export"
            data_dir = root / "data"
            data_dir.mkdir()
            demo.generate_export(export_dir, seed=41, scale="small")
            con = duckdb.connect(str(data_dir / "listening.duckdb"))
            try:
                facts.build(con, export_dir, "demo-v2", resolve=True, utc_end=True)
            finally:
                con.close()
            summary = demo.summarize_outputs(data_dir)
            self.assertGreater(summary["day_detail_rows"], 0)
            self.assertGreater(summary["days"], 0)
            self.assertGreater(summary["songs"], 0)
            self.assertTrue(summary["dashboard_end_date"])

    def test_clean_replaces_only_target_directory(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            export_dir = root / "export"
            data_dir = root / "data"
            (data_dir).mkdir()
            (data_dir / "stale.txt").write_text("old", encoding="utf-8")
            demo.generate_export(export_dir, seed=7, scale="small", clean=True)
            with self.assertRaises(demo.DemoError):
                demo.run_pipeline(export_dir, data_dir, skip_discovery=True)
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
