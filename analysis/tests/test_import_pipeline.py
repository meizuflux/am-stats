#!/usr/bin/env python3

from __future__ import annotations

import contextlib
import csv
import datetime as dt
import io
import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

import duckdb

_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats import import_pipeline, pipeline_stages  # noqa: E402
from amstats.identity import reconcile  # noqa: E402
from amstats.ingestion import library  # noqa: E402
from amstats.metrics import song_explorer  # noqa: E402
from amstats.reports import dashboard, library_insights  # noqa: E402
from amstats.storage import demo, event_cache, export_cache  # noqa: E402
from tests import test_dashboard  # noqa: E402
from tests import test_events  # noqa: E402


def read_events(path: Path) -> list[dict]:
    return [
        json.loads(line)
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]


def make_zip_from_directory(directory: Path, destination: Path) -> Path:
    with zipfile.ZipFile(destination, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(directory.rglob("*")):
            if path.is_file():
                archive.write(path, path.relative_to(directory).as_posix())
    return destination


class UnifiedPipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._class_tmp = tempfile.TemporaryDirectory(prefix="amstats-pipeline-tests-")
        cls.class_root = Path(cls._class_tmp.name)
        cls.export = cls.class_root / "export"
        cls.fixture_summary = demo.generate_export(
            cls.export, seed=demo.DEFAULT_SEED, scale="demo"
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls._class_tmp.cleanup()

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="amstats-pipeline-case-")
        self.root = Path(self._tmp.name)
        self.cache = self.root / "cache"
        self.event_cache = self.root / "event-cache.json.gz"
        patcher = mock.patch.dict(
            os.environ,
            {
                export_cache.ENV_CACHE: str(self.cache),
                event_cache.ENV_CACHE: str(self.event_cache),
            },
            clear=False,
        )
        patcher.start()
        self.addCleanup(patcher.stop)
        os.environ.pop(export_cache.ENV_REFRESH, None)
        os.environ.pop(event_cache.ENV_REFRESH, None)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def run_core(self, *, input_path: Path | None = None, name: str = "gen", **kwargs):
        output = self.root / name
        progress = self.root / f"{name}.jsonl"
        rc = import_pipeline.run_pipeline(
            input_path=input_path or self.export,
            output_dir=output,
            profile=kwargs.pop("profile", "core"),
            enable_stages=kwargs.pop("enable_stages", ()),
            progress_jsonl=str(progress),
            **kwargs,
        )
        return rc, output, read_events(progress), progress

    def test_core_pipeline_emits_v1_jsonl_and_bulk_stages_duckdb(self) -> None:
        rc, output, events, progress_path = self.run_core()
        self.assertEqual(rc, 0)
        self.assertTrue(progress_path.is_file())
        expected_types = {"plan", "phase", "progress", "stage", "log", "complete", "error"}
        for event in events:
            self.assertEqual(event["v"], 1)
            self.assertIn(event["type"], expected_types)
            self.assertIsInstance(event["tsMs"], int)
            self.assertGreaterEqual(event["tsMs"], 0)

        plan = events[0]
        self.assertEqual(plan["type"], "plan")
        self.assertEqual(plan["mode"], "core")
        self.assertEqual(plan["phases"], ["prepare", "read", "merge", "build"])
        self.assertEqual(
            {stage["id"] for stage in plan["stages"]},
            {stage.id for stage in pipeline_stages.STAGES},
        )
        enabled = {stage["id"] for stage in plan["stages"] if stage["enabled"]}
        self.assertEqual(enabled, {"preflight", "reconcile", "songs", "library_insights"})
        for stage in plan["stages"]:
            if stage["id"] in pipeline_stages.WIP_SUMMARY_ORDER:
                self.assertEqual(stage["tier"], "wip")
                self.assertFalse(stage["enabled"])

        phases = [event["phase"] for event in events if event["type"] == "phase"]
        for phase in ("prepare", "read", "merge", "build"):
            self.assertIn(phase, phases)
        stage_events = [event for event in events if event["type"] == "stage"]
        for stage_id in ("preflight", "reconcile", "songs", "library_insights"):
            statuses = [event["status"] for event in stage_events if event["stage"] == stage_id]
            self.assertIn("started", statuses)
            self.assertIn("done", statuses)
        self.assertNotIn("error", {event["type"] for event in events})

        complete = events[-1]
        self.assertEqual(complete["type"], "complete")
        summary = complete["summary"]
        self.assertGreater(summary["totalMilliseconds"], 0)
        self.assertIsInstance(summary["totalHours"], int)
        self.assertEqual(
            summary["totalHours"],
            int(round(summary["totalMilliseconds"] / 3_600_000)),
        )
        self.assertGreater(summary["distinctArtists"], 0)
        self.assertGreater(summary["distinctSongs"], 0)
        self.assertGreater(summary["distinctDays"], 0)
        self.assertRegex(summary["startDate"], r"^\d{4}-\d{2}-\d{2}$")
        self.assertRegex(summary["endDate"], r"^\d{4}-\d{2}-\d{2}$")
        read_ticks = [
            event
            for event in events
            if event["type"] == "progress"
            and event.get("metric", {}).get("label") == "records read"
        ]
        self.assertTrue(read_ticks)
        totals = [
            event["metric"].get("total")
            for event in read_ticks
            if "total" in event.get("metric", {})
        ]
        self.assertTrue(totals)
        self.assertTrue(all(isinstance(total, int) and total > 0 for total in totals))
        fractions = [event["fraction"] for event in read_ticks]
        self.assertEqual(fractions, sorted(fractions))
        self.assertEqual(summary["skippedStages"], [])
        self.assertEqual(
            summary["disabledWipStages"],
            ["eras", "replay", "insights", "statistics", "song_behavior", "topography", "discovery"],
        )

        self.assertTrue((output / "listening.duckdb").is_file())
        self.assertTrue((output / "reconciliation.json").is_file())

        # Progress JSONL contains aggregate counts and enum ids only, no paths.
        text = progress_path.read_text(encoding="utf-8")
        self.assertNotIn(str(self.export), text)
        self.assertNotIn(str(output), text)
        self.assertNotIn(str(self.root), text)
        self.assertNotIn("Apple Music Activity", text)

        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as con:
            tables = {
                row[0]
                for row in con.execute(
                    "SELECT table_name FROM information_schema.tables "
                    "WHERE table_schema = 'main'"
                ).fetchall()
            }
            for table in (
                "metadata",
                "activity_duration",
                "daily_song_plays",
                "day_detail",
                "day_play_coverage",
                "songs_metadata",
                "songs_catalog",
                "songs_monthly",
                "library_summary",
                "library_playlist_summary",
                "library_listening_summary",
                "library_stream_months",
            ):
                self.assertIn(table, tables)
            self.assertEqual(
                con.execute(
                    "SELECT value FROM metadata WHERE key = 'schema_version'"
                ).fetchone(),
                ("1",),
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM songs_monthly").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT tracks FROM library_summary").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM day_detail").fetchone()[0], 0
            )
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM day_play_coverage").fetchone()[0], 1
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM activity_duration").fetchone()[0], 0
            )

    def test_warm_pipeline_uses_streamed_cache_without_reparsing(self) -> None:
        cold_rc, cold_out, cold_events, _ = self.run_core(name="cold")
        self.assertEqual(cold_rc, 0)
        self.assertEqual(cold_events[-1]["summary"]["cacheHits"], 0)

        with (
            mock.patch.object(
                reconcile, "load_candidates", side_effect=AssertionError("recomputed")
            ),
            mock.patch.object(
                dashboard, "analyze_export", side_effect=AssertionError("reparsed CSV")
            ),
            mock.patch.object(
                song_explorer, "build_songs", side_effect=AssertionError("recomputed songs")
            ),
            mock.patch.object(
                library_insights,
                "build_insights",
                side_effect=AssertionError("recomputed library"),
            ),
        ):
            warm_rc, warm_out, warm_events, _ = self.run_core(name="warm")
        self.assertEqual(warm_rc, 0)
        done = {
            event["stage"]: event.get("cached")
            for event in warm_events
            if event["type"] == "stage" and event["status"] == "done"
        }
        self.assertTrue(done["reconcile"])
        self.assertTrue(done["songs"])
        self.assertTrue(done["library_insights"])
        self.assertGreaterEqual(warm_events[-1]["summary"]["cacheHits"], 3)

        for path in sorted(cold_out.iterdir()):
            if path.name == "reconciliation.json":
                continue
            self.assertEqual(
                path.read_bytes(),
                (warm_out / path.name).read_bytes(),
                path.name,
            )

    def test_warm_pipeline_reuses_cache_when_supplement_path_changes(self) -> None:
        snapshot_a = self.root / "snapshots" / "uuid-a" / "music-library-temporary.json"
        snapshot_b = self.root / "snapshots" / "uuid-b" / "music-library-temporary.json"
        payload = json.dumps({"schemaVersion": 1, "tracks": []})
        snapshot_a.parent.mkdir(parents=True, exist_ok=True)
        snapshot_b.parent.mkdir(parents=True, exist_ok=True)
        snapshot_a.write_text(payload, encoding="utf-8")
        snapshot_b.write_text(payload, encoding="utf-8")

        cold_rc, cold_out, cold_events, _ = self.run_core(
            name="cold-music", music_library=snapshot_a
        )
        self.assertEqual(cold_rc, 0)
        self.assertEqual(cold_events[-1]["summary"]["cacheHits"], 0)
        with (
            mock.patch.object(
                reconcile, "load_candidates", side_effect=AssertionError("recomputed")
            ),
            mock.patch.object(
                dashboard, "analyze_export", side_effect=AssertionError("reparsed CSV")
            ),
            mock.patch.object(
                song_explorer, "build_songs", side_effect=AssertionError("recomputed songs")
            ),
            mock.patch.object(
                library_insights,
                "build_insights",
                side_effect=AssertionError("recomputed library"),
            ),
        ):
            warm_rc, warm_out, warm_events, _ = self.run_core(
                name="warm-music", music_library=snapshot_b
            )
        self.assertEqual(warm_rc, 0)
        self.assertGreaterEqual(warm_events[-1]["summary"]["cacheHits"], 3)
        for path in sorted(cold_out.iterdir()):
            if path.name == "reconciliation.json":
                continue
            self.assertEqual(
                path.read_bytes(),
                (warm_out / path.name).read_bytes(),
                path.name,
            )

    def test_corrupt_export_cache_entries_recompute_transparently(self) -> None:
        cold_rc, _, _, _ = self.run_core(name="cold-corrupt")
        self.assertEqual(cold_rc, 0)
        manifests = list(self.cache.rglob("manifest.json"))
        self.assertGreaterEqual(len(manifests), 3)
        for manifest in manifests:
            entry = manifest.parent
            for gz in entry.glob("*.gz"):
                gz.write_bytes(b"corrupt cache bytes")
            manifest.write_text("{not json", encoding="utf-8")

        rc, output, events, _ = self.run_core(name="warm-corrupt")
        self.assertEqual(rc, 0)
        self.assertEqual(events[-1]["summary"]["cacheHits"], 0)
        self.assertTrue((output / "listening.duckdb").is_file())
        self.assertTrue((output / "reconciliation.json").is_file())
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as con:
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM activity_duration").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM day_detail").fetchone()[0], 0
            )

    def test_zip_archive_input_and_safe_extraction_guards(self) -> None:
        zip_path = make_zip_from_directory(self.export, self.root / "export.zip")
        before = set(Path(tempfile.gettempdir()).glob("amstats-export-*"))
        rc, output, events, _ = self.run_core(input_path=zip_path, name="zip-gen")
        self.assertEqual(rc, 0)
        self.assertTrue((output / "listening.duckdb").is_file())
        self.assertEqual(events[-1]["type"], "complete")
        after = set(Path(tempfile.gettempdir()).glob("amstats-export-*"))
        self.assertEqual(after - before, set(), "ZIP extraction temp dir leaked")

        # Zip-slip traversal is rejected and leaves no outside file.
        traversal = self.root / "traversal.zip"
        escaped = self.root / "escaped.txt"
        with zipfile.ZipFile(traversal, "w") as archive:
            archive.writestr("../escaped.txt", "should not exist")
        with self.assertRaises(import_pipeline.PipelineError) as ctx:
            import_pipeline.extract_export_zip(traversal)
        self.assertEqual(ctx.exception.code, "invalid_zip_archive")
        self.assertFalse(escaped.exists())

        # Symlink members are rejected.
        symlink_zip = self.root / "symlink.zip"
        info = zipfile.ZipInfo("link")
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        with zipfile.ZipFile(symlink_zip, "w") as archive:
            archive.writestr(info, "/etc/passwd")
        with self.assertRaises(import_pipeline.PipelineError) as ctx:
            import_pipeline.extract_export_zip(symlink_zip)
        self.assertEqual(ctx.exception.code, "invalid_zip_archive")

        # Size-bomb and member-count guards.
        small_zip = self.root / "small.zip"
        with zipfile.ZipFile(small_zip, "w") as archive:
            archive.writestr("a.bin", b"x" * 64)
        with self.assertRaises(import_pipeline.PipelineError):
            import_pipeline.extract_export_zip(small_zip, max_total_bytes=8)
        with self.assertRaises(import_pipeline.PipelineError):
            import_pipeline.extract_export_zip(small_zip, max_members=0)

        # Truncated/corrupt archive produces a structured recoverable error.
        corrupt = self.root / "corrupt.zip"
        corrupt.write_bytes(b"PK\x03\x04truncated")
        rc_bad, _, bad_events, _ = self.run_core(input_path=corrupt, name="corrupt-gen")
        self.assertEqual(rc_bad, 2)
        error = next(event for event in bad_events if event["type"] == "error")
        self.assertEqual(error["code"], "invalid_zip_archive")
        self.assertTrue(error["recoverable"])

    def test_extract_export_zip_preserves_member_timestamps(self) -> None:
        archive_path = self.root / "timestamps.zip"
        info = zipfile.ZipInfo("sample.txt", date_time=(2020, 1, 2, 3, 4, 6))
        with zipfile.ZipFile(archive_path, "w") as archive:
            archive.writestr(info, "synthetic")
        expected = dt.datetime(
            2020, 1, 2, 3, 4, 6, tzinfo=dt.timezone.utc
        ).timestamp()
        extracted = import_pipeline.extract_export_zip(archive_path)
        try:
            member = extracted / "sample.txt"
            self.assertAlmostEqual(member.stat().st_mtime, expected, delta=1.0)
            first_mtime = member.stat().st_mtime_ns
        finally:
            shutil.rmtree(extracted, ignore_errors=True)
        extracted_again = import_pipeline.extract_export_zip(archive_path)
        try:
            self.assertEqual(
                (extracted_again / "sample.txt").stat().st_mtime_ns,
                first_mtime,
            )
        finally:
            shutil.rmtree(extracted_again, ignore_errors=True)

    def test_zip_reimport_hits_export_cache_across_stages(self) -> None:
        zip_path = make_zip_from_directory(self.export, self.root / "reimport.zip")
        cold_rc, _, cold_events, _ = self.run_core(
            input_path=zip_path, name="zip-cold"
        )
        self.assertEqual(cold_rc, 0)
        self.assertEqual(cold_events[-1]["summary"]["cacheHits"], 0)
        with (
            mock.patch.object(
                reconcile, "load_candidates", side_effect=AssertionError("recomputed")
            ),
            mock.patch.object(
                dashboard, "analyze_export", side_effect=AssertionError("reparsed CSV")
            ),
            mock.patch.object(
                song_explorer, "build_songs", side_effect=AssertionError("recomputed songs")
            ),
            mock.patch.object(
                library_insights,
                "build_insights",
                side_effect=AssertionError("recomputed library"),
            ),
        ):
            warm_rc, _, warm_events, _ = self.run_core(
                input_path=zip_path, name="zip-warm"
            )
        self.assertEqual(warm_rc, 0)
        done = {
            event["stage"]: event.get("cached")
            for event in warm_events
            if event["type"] == "stage" and event["status"] == "done"
        }
        self.assertTrue(done["reconcile"])
        self.assertTrue(done["songs"])
        self.assertTrue(done["library_insights"])
        self.assertGreaterEqual(warm_events[-1]["summary"]["cacheHits"], 3)

    def test_unified_stat_digest_matches_export_cache_fingerprint(self) -> None:
        activity = self.root / "digest-export" / "Apple Music Activity"
        activity.mkdir(parents=True)
        (activity / library.PLAY_ACTIVITY_CSV).write_text("header\n", encoding="utf-8")
        (activity / library.TRACKS_ZIP).write_bytes(b"synthetic tracks")
        inputs = [
            ("play_activity", activity / library.PLAY_ACTIVITY_CSV),
            ("tracks", activity / library.TRACKS_ZIP),
            ("playlists", activity / library.PLAYLISTS_ZIP),
            ("daily_tracks", activity / library.DAILY_TRACKS_CSV),
        ]
        digests = import_pipeline._collect_source_digests(activity)
        self.assertEqual(
            reconcile._fingerprint_inputs_with_file_hashes(inputs, digests),
            export_cache.fingerprint_inputs(inputs),
        )

    def test_shared_csv_loaders_accept_crlf_and_reject_malformed(self) -> None:
        try:
            import polars  # noqa: F401
        except ImportError:
            self.skipTest("polars unavailable")
        activity = self.root / "crlf-export" / "Apple Music Activity"
        activity.mkdir(parents=True)
        activity_header = list(dashboard.REQUIRED_COLUMNS) + [
            "Media Duration In Milliseconds",
            "Item Type",
        ]
        activity_row = {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-10T10:00:00Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "1000",
            "Song Name": "Synthetic Song",
            "Album Name": "Synthetic Album",
            "Media Duration In Milliseconds": "2000",
            "Item Type": "STREAM",
        }
        activity_csv = activity / library.PLAY_ACTIVITY_CSV
        activity_csv.write_bytes(
            (
                ",".join(activity_header)
                + "\r\n"
                + ",".join(activity_row[name] for name in activity_header)
                + "\r\n"
            ).encode("utf-8")
        )
        frame = import_pipeline._load_shared_activity_frame(activity_csv)
        self.assertIsNotNone(frame)
        self.assertEqual(frame.height, 1)

        daily_header = [
            "Media type",
            "Track Description",
            "Date Played",
            "Play Count",
            "Skip Count",
            "Play Duration Milliseconds",
            "Track Identifier",
        ]
        daily_csv = activity / library.DAILY_TRACKS_CSV
        daily_csv.write_bytes(
            (
                ",".join(daily_header)
                + "\r\n"
                + "AUDIO,Artist - Song,20250110,1,0,1000,1\r\n"
            ).encode("utf-8")
        )
        daily_frame = import_pipeline._load_shared_daily_frame(daily_csv)
        self.assertIsNotNone(daily_frame)
        self.assertEqual(daily_frame.height, 1)

        malformed = activity / "malformed.csv"
        malformed.write_bytes(
            b"Event Type,Event Type\r\nPLAY_END,PLAY_END\r\n"
        )
        self.assertIsNone(import_pipeline._load_shared_activity_frame(malformed))
        self.assertIsNone(import_pipeline._load_shared_daily_frame(malformed))

    def test_progress_uses_weighted_pacing_and_emits_extraction_build_ticks(self) -> None:
        zip_path = make_zip_from_directory(self.export, self.root / "progress.zip")
        rc, _, events, _ = self.run_core(input_path=zip_path, name="progress-gen")
        self.assertEqual(rc, 0)
        progress = [event for event in events if event["type"] == "progress"]
        self.assertTrue(progress)
        overalls = [event["overallFraction"] for event in progress]
        self.assertEqual(overalls, sorted(overalls))
        preflight = [
            event for event in progress if event.get("stage") == "preflight"
        ]
        self.assertTrue(preflight)
        self.assertLessEqual(max(e["overallFraction"] for e in preflight), 0.051)
        self.assertTrue(
            any(
                e.get("metric", {}).get("label") == "files extracted"
                for e in preflight
            )
        )
        done_by_stage = {
            e["stage"]: e["overallFraction"]
            for e in progress
            if e.get("fraction") == 1.0 and e.get("stage") in {
                "reconcile",
                "songs",
                "library_insights",
            }
        }
        self.assertAlmostEqual(done_by_stage["reconcile"], 0.70, delta=0.01)
        self.assertAlmostEqual(done_by_stage["songs"], 0.82, delta=0.01)
        self.assertAlmostEqual(done_by_stage["library_insights"], 0.90, delta=0.01)
        build = [
            event for event in progress if event.get("stage") == "staged_database"
        ]
        self.assertTrue(build)
        self.assertGreaterEqual(min(e["overallFraction"] for e in build), 0.899)
        self.assertLessEqual(max(e["overallFraction"] for e in build), 0.999)
        build_log_indexes = [
            index
            for index, event in enumerate(events)
            if event.get("type") == "log"
            and event.get("stage") == "staged_database"
        ]
        final_progress_indexes = [
            index
            for index, event in enumerate(events)
            if event.get("type") == "progress"
            and event.get("overallFraction", 0) >= 0.999
        ]
        self.assertTrue(build_log_indexes)
        self.assertTrue(final_progress_indexes)
        self.assertGreater(max(final_progress_indexes), max(build_log_indexes))

    def test_missing_required_files_emit_structured_errors(self) -> None:
        empty = self.root / "empty-export"
        empty.mkdir()
        rc, _, events, _ = self.run_core(input_path=empty, name="empty-gen")
        self.assertEqual(rc, 2)
        error = events[-1]
        self.assertEqual(error["type"], "error")
        self.assertEqual(error["code"], "missing_play_activity")
        self.assertEqual(error["phase"], "prepare")
        self.assertEqual(error["stage"], "preflight")
        self.assertTrue(error["recoverable"])
        self.assertIn("Apple Music Play Activity.csv", error["message"])
        self.assertIn("Missing:", error["details"])
        self.assertTrue(
            any(
                event.get("type") == "stage"
                and event.get("stage") == "preflight"
                and event.get("status") == "failed"
                for event in events
            )
        )

        only_play = self.root / "only-play"
        activity = only_play / "Apple Music Activity"
        activity.mkdir(parents=True)
        (activity / library.PLAY_ACTIVITY_CSV).write_text("Event Type\n", encoding="utf-8")
        rc_tracks, _, tracks_events, _ = self.run_core(
            input_path=only_play, name="tracks-gen"
        )
        self.assertEqual(rc_tracks, 2)
        tracks_error = next(e for e in tracks_events if e["type"] == "error")
        self.assertEqual(tracks_error["code"], "missing_library_tracks")

        rc_missing, _, missing_events, _ = self.run_core(
            input_path=self.root / "does-not-exist.zip", name="missing-gen"
        )
        self.assertEqual(rc_missing, 2)
        self.assertEqual(
            next(e for e in missing_events if e["type"] == "error")["code"],
            "missing_export_input",
        )

    def test_missing_optional_export_files_degrade_gracefully(self) -> None:
        export_copy = self.root / "partial-export"
        shutil.copytree(self.export, export_copy)
        activity = export_copy / "Apple Music Activity"
        for name in (
            library.DAILY_TRACKS_CSV,
            library.PLAYLISTS_ZIP,
            "Apple Music Library Import Tracks.json.zip",
            "Apple Music Library Import Playlists.json.zip",
            "Apple Music Library Albums.json.zip",
            "Apple Music Library Artists.json.zip",
            "Apple Music Library Activity.json.zip",
            "Apple Music - Favorites.csv",
        ):
            path = activity / name
            if path.exists():
                path.unlink()
        rc, output, events, _ = self.run_core(input_path=export_copy, name="partial-gen")
        self.assertEqual(rc, 0)
        self.assertNotIn("error", {event["type"] for event in events})
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as con:
            self.assertEqual(
                con.execute("SELECT COUNT(*) FROM songs_catalog").fetchone()[0], 0
            )
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            songs_through = con.execute(
                "SELECT through::VARCHAR FROM songs_metadata"
            ).fetchone()
            self.assertEqual(songs_through, (metadata["activity_end_date"],))
            coverage = con.execute(
                "SELECT available, unavailable_reason FROM day_play_coverage"
            ).fetchall()
            self.assertEqual(len(coverage), 1)
            self.assertFalse(coverage[0][0])
            self.assertEqual(coverage[0][1], "missing_file")
        # library_insights either completes with limitations or is skipped cleanly.
        stage_status = {
            event["status"]
            for event in events
            if event.get("type") == "stage" and event.get("stage") == "library_insights"
        }
        self.assertTrue(stage_status <= {"started", "done", "skipped"})
        self.assertTrue("skipped" in stage_status or (output / "listening.duckdb").is_file())

    def test_enable_stage_adds_single_wip_stage_without_rewiring(self) -> None:
        rc, output, events, _ = self.run_core(
            name="stats-gen", enable_stages=["statistics"]
        )
        self.assertEqual(rc, 0)
        self.assertTrue((output / "statistics.json").is_file())
        self.assertFalse((output / "eras.json").exists())
        summary = events[-1]["summary"]
        self.assertNotIn("statistics", summary["disabledWipStages"])
        self.assertIn("eras", summary["disabledWipStages"])
        plan = events[0]
        enabled = {stage["id"] for stage in plan["stages"] if stage["enabled"]}
        self.assertIn("statistics", enabled)


class StageRegistryTests(unittest.TestCase):
    def test_core_full_and_enable_stage_selection(self) -> None:
        core = pipeline_stages.resolve_stages("core")
        self.assertEqual(
            [stage.id for stage in core],
            ["preflight", "reconcile", "songs", "library_insights"],
        )
        full = pipeline_stages.resolve_stages("full")
        self.assertEqual(
            {stage.id for stage in full},
            {stage.id for stage in pipeline_stages.STAGES},
        )
        self.assertEqual(
            {stage.id for stage in pipeline_stages.STAGES if stage.tier == "wip"},
            set(pipeline_stages.WIP_SUMMARY_ORDER),
        )
        enabled = pipeline_stages.resolve_stages("core", ["eras"])
        self.assertEqual(
            [stage.id for stage in enabled],
            ["preflight", "reconcile", "songs", "library_insights", "eras"],
        )
        with self.assertRaises(pipeline_stages.UnknownStageError):
            pipeline_stages.resolve_stages("core", ["not-a-stage"])
        plan = pipeline_stages.plan_stages("core", ["statistics"])
        statistics = next(item for item in plan if item["id"] == "statistics")
        self.assertTrue(statistics["enabled"])
        self.assertEqual(statistics["tier"], "wip")
        self.assertIn("duckdb_writer", {field.name for field in pipeline_stages.Stage.__dataclass_fields__.values()})


class FailsafeTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="amstats-failsafe-")
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _minimal_export(self, rows: list[dict[str, str]]) -> Path:
        export = self.root / "export"
        activity = export / "Apple Music Activity"
        activity.mkdir(parents=True, exist_ok=True)
        test_dashboard.write_json_zip(
            activity / library.TRACKS_ZIP,
            [
                {
                    "Title": "Alpha Song",
                    "Album": "Album One",
                    "Artist": "Artist A",
                    "Genre": "Rock",
                }
            ],
        )
        test_dashboard.write_rows(activity / library.PLAY_ACTIVITY_CSV, rows)
        (activity / library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")
        return export

    def test_dashboard_malformed_inputs_and_single_or_zero_row_exports(self) -> None:
        row = test_dashboard.make_row()

        # Single valid row export works end-to-end through reconciliation.
        export = self._minimal_export([row])
        payload, report = dashboard.analyze_export(export)
        self.assertEqual(len(payload["rows"]), 1)
        self.assertEqual(report["includedRows"], 1)
        out_dir = self.root / "reconcile-out"
        out_dir.mkdir()
        result = reconcile.run_reconciliation(
            export,
            out_dir / "reconciliation.json",
            dashboard_output_path=out_dir / "dashboard.json",
            days_output_path=out_dir / "days.json",
            database_output_path=out_dir / "listening.duckdb",
        )
        self.assertTrue((out_dir / "dashboard.json").is_file())
        self.assertEqual(result["dashboardSummary"]["conservation"]["rowsAfter"], 1)

        # Zero-row export raises the safe DashboardError, never ZeroDivisionError.
        zero_export = self._minimal_export([])
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(zero_export)

        # Negative, non-numeric, non-finite and absurdly large durations are excluded.
        edge_rows = [
            row,
            test_dashboard.make_row(duration="-500"),
            test_dashboard.make_row(duration="abc"),
            test_dashboard.make_row(duration="NaN"),
            test_dashboard.make_row(duration="1" + "0" * 40),
        ]
        edge_export = self._minimal_export(edge_rows)
        edge_payload, edge_report = dashboard.analyze_export(edge_export)
        self.assertEqual(
            sum(item["milliseconds"] for item in edge_payload["rows"]), 1000
        )
        self.assertEqual(edge_report["includedRows"], 1)
        self.assertEqual(edge_report["excludedDurationByCategory"]["negative"], 1)
        self.assertEqual(edge_report["excludedDurationByCategory"]["non_numeric"], 1)
        self.assertEqual(edge_report["excludedDurationByCategory"]["non_finite"], 2)

        # NUL bytes and BOM-encoded CSV headers are tolerated safely.
        nul_export = self._minimal_export([test_dashboard.make_row(song="Alpha\x00Song")])
        csv_path = nul_export / "Apple Music Activity" / library.PLAY_ACTIVITY_CSV
        csv_path.write_bytes(b"\xef\xbb\xbf" + csv_path.read_bytes())
        nul_payload, _ = dashboard.analyze_export(nul_export)
        self.assertEqual(len(nul_payload["rows"]), 1)

        # Non-UTF8 bytes and truncated CSV rows yield safe DashboardError/exclusion.
        bad_export = self._minimal_export([row])
        bad_csv = bad_export / "Apple Music Activity" / library.PLAY_ACTIVITY_CSV
        bad_csv.write_bytes(
            (",".join(test_dashboard.HEADER) + "\n").encode("utf-8")
            + b"PLAY_END,AUDIO,2024-01-01T12:00:00Z,0,1000,,Alpha Song,Album One\n"
            + b"PLAY_END,AUDIO,2024-01-01T12:00:00Z,0,1000,,B\xffd Song,Album One\n"
        )
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(bad_export)

        truncated_export = self._minimal_export([row])
        truncated_csv = truncated_export / "Apple Music Activity" / library.PLAY_ACTIVITY_CSV
        truncated_csv.write_text(
            ",".join(test_dashboard.HEADER) + "\n"
            "PLAY_END,AUDIO,2024-01-01T12:00:00Z\n",
            encoding="utf-8",
        )
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(truncated_export)

        # Renamed/missing required columns fail safely.
        missing_column_export = self._minimal_export([row])
        missing_csv = missing_column_export / "Apple Music Activity" / library.PLAY_ACTIVITY_CSV
        header = [name for name in test_dashboard.HEADER if name != "Song Name"]
        fields = [row.get(name, "") for name in test_dashboard.HEADER if name != "Song Name"]
        missing_csv.write_text(
            ",".join(header) + "\n" + ",".join(fields) + "\n", encoding="utf-8"
        )
        with self.assertRaises(dashboard.DashboardError) as ctx:
            dashboard.analyze_export(missing_column_export)
        self.assertIn("Missing required CSV column", str(ctx.exception))

        # Bad/malformed tracks ZIP fails safely.
        bad_zip_export = self._minimal_export([row])
        (bad_zip_export / "Apple Music Activity" / library.TRACKS_ZIP).write_bytes(
            b"not a zip archive"
        )
        with self.assertRaises(dashboard.DashboardError):
            dashboard.analyze_export(bad_zip_export)

    def test_songs_missing_columns_and_corrupt_event_cache_fallback(self) -> None:
        export = self._minimal_export([])
        daily = export / "Apple Music Activity" / library.DAILY_TRACKS_CSV
        daily.write_text(
            "Track Identifier,Media type,Date Played\n1,AUDIO,20240101\n",
            encoding="utf-8",
        )
        output = self.root / "songs.json"
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr), contextlib.redirect_stdout(io.StringIO()):
            rc = song_explorer.main(
                ["--input", str(export), "--output", str(output)]
            )
        self.assertEqual(rc, 1)
        self.assertFalse(output.exists())
        self.assertIn("missing required column", stderr.getvalue())

        # Corrupt event-cache entries transparently recompute from the source.
        cached_export = test_events.write_export(
            self.root / "event-export", [test_events.make_row()]
        )
        event_export = cached_export / "Apple Music Activity"
        cache_path = self.root / "events.json.gz"
        expected = event_cache.load_events(event_export, cache_path=cache_path)
        self.assertTrue(cache_path.is_file())
        cache_path.write_bytes(b"corrupt event cache")
        recomputed = event_cache.load_events(event_export, cache_path=cache_path)
        self.assertEqual(len(recomputed), len(expected))
        self.assertTrue(event_cache.cache_info(event_export, cache_path=cache_path)["valid"])

        # Corrupt export_cache metadata is a transparent miss.
        source = self.root / "source.bin"
        source.write_bytes(b"source")
        key = export_cache.compute_key(
            "failsafe",
            1,
            inputs=[("source", source)],
            options={},
            modules=[],
        )
        self.assertTrue(
            export_cache.store_cached(
                "failsafe", 1, key, {"out": b"bytes"}, root=self.root / "export-cache"
            )
        )
        manifest = self.root / "export-cache" / "failsafe" / key / "manifest.json"
        manifest.write_text("{corrupt", encoding="utf-8")
        self.assertIsNone(
            export_cache.load_cached(
                "failsafe", 1, key, ["out"], root=self.root / "export-cache"
            )
        )


class PerformanceRegressionTests(unittest.TestCase):

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_shared_candidates_reused_without_global_stale_cache(self) -> None:
        from amstats.ingestion import recording_sources

        # Supplied candidate inputs must never return stale results from a
        # previous call with different inputs.
        isolated = self.root / "isolated"
        isolated.mkdir()
        (isolated / "Apple Music Library Tracks.json").write_text("[]", encoding="utf-8")
        first = recording_sources.load_candidates(
            isolated,
            tracks=[{"Title": "Song A", "Artist": "Artist A", "Track Duration": 120000}],
        )
        second = recording_sources.load_candidates(isolated, tracks=[])
        self.assertEqual(len(first), 1)
        self.assertEqual(len(second), 0)

        # Within a single pipeline run, reconcile's parsed export candidates
        # are shared with song_catalog.enrich_songs via _SharedSources.
        export = test_events.write_export(
            self.root / "export",
            [test_events.make_row()],
        )
        activity = export / "Apple Music Activity"
        daily = activity / library.DAILY_TRACKS_CSV
        daily.write_text(
            "Track Identifier,Track Description,Media type,Date Played,"
            "Play Count,Skip Count,Play Duration Milliseconds\n"
            "1,Artist 1 - Track 1,AUDIO,20240101,1,0,120000\n",
            encoding="utf-8",
        )
        env = {"AM_STATS_EXPORT_CACHE": str(self.root / "cache")}
        with (
            mock.patch.dict(os.environ, env, clear=False),
            mock.patch.object(
                recording_sources,
                "load_candidates",
                wraps=recording_sources.load_candidates,
            ) as spy,
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=self.root / "out",
                progress_jsonl=str(self.root / "progress.jsonl"),
            )
        self.assertEqual(rc, 0)
        self.assertEqual(spy.call_count, 1)

    def test_warm_cache_uses_manifest_summary_and_falls_back_without_it(self) -> None:
        export = test_events.write_export(
            self.root / "export",
            [test_events.make_row()],
        )
        activity = export / "Apple Music Activity"
        daily = activity / library.DAILY_TRACKS_CSV
        daily.write_text(
            "Track Identifier,Track Description,Media type,Date Played,"
            "Play Count,Skip Count,Play Duration Milliseconds\n"
            "1,Artist 1 - Track 1,AUDIO,20240101,1,0,120000\n",
            encoding="utf-8",
        )
        cache_root = self.root / "cache"
        env = {"AM_STATS_EXPORT_CACHE": str(cache_root)}

        def read_complete(progress_path: Path) -> dict:
            events = [
                json.loads(line)
                for line in progress_path.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            return [event for event in events if event["type"] == "complete"][-1]["summary"]

        with mock.patch.dict(os.environ, env, clear=False):
            p_cold = self.root / "cold.jsonl"
            p_warm = self.root / "warm.jsonl"
            self.assertEqual(
                import_pipeline.run_pipeline(
                    input_path=export,
                    output_dir=self.root / "out-cold",
                    progress_jsonl=str(p_cold),
                ),
                0,
            )
            cold_summary = read_complete(p_cold)
            self.assertEqual(cold_summary["cacheHits"], 0)

            reconcile_manifest_paths = list((cache_root / "reconcile").rglob("manifest.json"))
            songs_manifest_paths = list((cache_root / "song_explorer").rglob("manifest.json"))
            self.assertEqual(len(reconcile_manifest_paths), 1)
            self.assertEqual(len(songs_manifest_paths), 1)
            reconcile_manifest = json.loads(
                reconcile_manifest_paths[0].read_text(encoding="utf-8")
            )
            songs_manifest = json.loads(
                songs_manifest_paths[0].read_text(encoding="utf-8")
            )
            self.assertIn("summary", reconcile_manifest)
            self.assertIn("distinctSongs", songs_manifest.get("summary", {}))

            self.assertEqual(
                import_pipeline.run_pipeline(
                    input_path=export,
                    output_dir=self.root / "out-warm",
                    progress_jsonl=str(p_warm),
                ),
                0,
            )
            warm_summary = read_complete(p_warm)
            self.assertEqual(warm_summary["cacheHits"], 3)
            for field in (
                "totalMilliseconds",
                "distinctArtists",
                "distinctSongs",
                "distinctDays",
                "startDate",
                "endDate",
            ):
                self.assertEqual(warm_summary[field], cold_summary[field])

    def test_pipeline_shares_supplemental_itunes_candidates_with_songs_catalog(
        self,
    ) -> None:
        import duckdb

        export = test_events.write_export(
            self.root / "export",
            [test_events.make_row()],
        )
        activity = export / "Apple Music Activity"
        daily = activity / library.DAILY_TRACKS_CSV
        daily.write_text(
            "Track Identifier,Track Description,Media type,Date Played,"
            "Play Count,Skip Count,Play Duration Milliseconds\n"
            "1,Artist 1 - Track 1,AUDIO,20240101,1,0,120000\n"
            "9090,Remote Artist - Remote Song,AUDIO,20240102,2,0,360000\n",
            encoding="utf-8",
        )
        itunes_cache = self.root / "itunes-cache.json"
        itunes_cache.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "provider": "itunes-lookup",
                    "entries": {
                        "itunes-lookup:us:9090": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "9090",
                            "status": "ok",
                            "attributes": {
                                "trackId": "9090",
                                "trackName": "Remote Song",
                                "artistName": "Remote Artist",
                                "collectionName": "Remote Album",
                                "primaryGenreName": "Electronic",
                                "trackTimeMillis": 180000,
                                "country": "USA",
                                "kind": "song",
                            },
                        }
                    },
                }
            ),
            encoding="utf-8",
        )
        cache_root = self.root / "cache"
        env = {"AM_STATS_EXPORT_CACHE": str(cache_root)}
        out_dir = self.root / "out-itunes"
        with mock.patch.dict(os.environ, env, clear=False):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=out_dir,
                itunes_cache=itunes_cache,
                progress_jsonl=str(self.root / "itunes.jsonl"),
            )
        self.assertEqual(rc, 0)
        con = duckdb.connect(str(out_dir / "listening.duckdb"), read_only=True)
        try:
            row = con.execute(
                "SELECT album_title, genre, catalog_id, identity_status, metadata_source "
                "FROM songs_catalog WHERE id = '9090'"
            ).fetchone()
        finally:
            con.close()
        self.assertEqual(
            row,
            ("Remote Album", "Electronic", "9090", "probable", "itunes_lookup_us"),
        )


if __name__ == "__main__":
    unittest.main()
