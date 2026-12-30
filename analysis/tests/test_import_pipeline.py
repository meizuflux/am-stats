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
from amstats.ingestion import library  # noqa: E402
from amstats.storage import demo, export_cache  # noqa: E402
from experiments import event_cache  # noqa: E402

_DASHBOARD_HEADER = [
    "Event Type", "Media Type", "Event Start Timestamp", "UTC Offset In Seconds",
    "Play Duration Milliseconds", "Media Duration In Milliseconds", "Song Name",
    "Album Name", "Item Type",
]


def _write_json_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def _write_rows(path: Path, rows: list[dict[str, str]]) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=_DASHBOARD_HEADER)
        writer.writeheader()
        writer.writerows(rows)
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


def _run_pipeline_isolated(
    *,
    input_path: Path,
    output: Path,
    progress: Path,
    cache_root: Path,
    event_cache_path: Path,
    **kwargs,
) -> tuple[int, list[dict]]:
    env = {
        export_cache.ENV_CACHE: str(cache_root),
        event_cache.ENV_CACHE: str(event_cache_path),
    }
    with mock.patch.dict(os.environ, env, clear=False):
        os.environ.pop(export_cache.ENV_REFRESH, None)
        os.environ.pop(event_cache.ENV_REFRESH, None)
        rc = import_pipeline.run_pipeline(
            input_path=input_path,
            output_dir=output,
            progress_jsonl=str(progress),
            **kwargs,
        )
    return rc, read_events(progress)


class UnifiedPipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._class_tmp = tempfile.TemporaryDirectory(prefix="amstats-pipeline-tests-")
        cls.class_root = Path(cls._class_tmp.name)
        cls.export = cls.class_root / "export"
        cls.fixture_summary = demo.generate_export(
            cls.export, seed=demo.DEFAULT_SEED, scale="small"
        )
        cls.shared_cache = cls.class_root / "shared-cache"
        cls.zip_cache = cls.class_root / "zip-cache"
        cls.zip_path = make_zip_from_directory(
            cls.export, cls.class_root / "shared-export.zip"
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls._class_tmp.cleanup()

    @classmethod
    def shared_cold(cls):
        if not hasattr(cls, "_shared_cold"):
            output = cls.class_root / "cold-out"
            progress = cls.class_root / "cold.jsonl"
            rc, events = _run_pipeline_isolated(
                input_path=cls.export,
                output=output,
                progress=progress,
                cache_root=cls.shared_cache,
                event_cache_path=cls.class_root / "cold-event-cache.json.gz",
                snapshot_id="snap-test-001",
            )
            cls._shared_cold = (rc, output, events, progress)
        return cls._shared_cold

    @classmethod
    def shared_zip(cls):
        if not hasattr(cls, "_shared_zip"):
            output = cls.class_root / "zip-out"
            progress = cls.class_root / "zip.jsonl"
            with tempfile.TemporaryDirectory(prefix="amstats-zip-tmp-") as private_tmp:
                with mock.patch.object(tempfile, "tempdir", private_tmp):
                    before = set(Path(private_tmp).glob("amstats-export-*"))
                    rc, events = _run_pipeline_isolated(
                        input_path=cls.zip_path,
                        output=output,
                        progress=progress,
                        cache_root=cls.zip_cache,
                        event_cache_path=cls.class_root / "zip-event-cache.json.gz",
                    )
                    after = set(Path(private_tmp).glob("amstats-export-*"))
                    cls.zip_leaked_dirs = sorted(str(p) for p in (after - before))
            cls._shared_zip = (rc, output, events, progress)
        return cls._shared_zip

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

    def run_core(
        self,
        *,
        input_path: Path | None = None,
        name: str = "gen",
        cache_root: Path | None = None,
        **kwargs,
    ):
        output = self.root / name
        progress = self.root / f"{name}.jsonl"
        env = {}
        if cache_root is not None:
            env[export_cache.ENV_CACHE] = str(cache_root)
        with mock.patch.dict(os.environ, env, clear=False):
            rc = import_pipeline.run_pipeline(
                input_path=input_path or self.export,
                output_dir=output,
                progress_jsonl=str(progress),
                **kwargs,
            )
        return rc, output, read_events(progress), progress

    def test_core_pipeline_emits_v1_jsonl_and_bulk_stages_duckdb(self) -> None:
        rc, output, events, progress_path = self.shared_cold()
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

        self.assertTrue((output / "listening.duckdb").is_file())
        self.assertFalse((output / "reconciliation.json").exists())

        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as con:
            rows = con.execute(
                "SELECT table_name, table_type FROM information_schema.tables "
                "WHERE table_schema = 'main'"
            ).fetchall()
            tables = {name for name, kind in rows if kind == "BASE TABLE"}
            views = {name for name, kind in rows if kind == "VIEW"}
            for table in import_pipeline.REQUIRED_V2_TABLES:
                self.assertIn(table, tables)
            for view in import_pipeline.REQUIRED_V2_VIEWS:
                self.assertIn(view, views)
            for legacy in import_pipeline.FORBIDDEN_V1_TABLES:
                self.assertNotIn(legacy, tables | views)
            for table in (
                "library_summary",
                "library_playlist_summary",
                "library_listening_summary",
                "library_stream_months",
            ):
                self.assertIn(table, tables)
            metadata = dict(con.execute("SELECT key, value FROM metadata").fetchall())
            self.assertEqual(metadata["schema_version"], "2")
            self.assertEqual(metadata["snapshot_id"], "snap-test-001")
            self.assertEqual(metadata["resolver_version"], "1")
            self.assertIn(metadata["library_playback_available"], ("0", "1"))
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM v_songs_catalog").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM v_song_months").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT tracks FROM library_summary").fetchone()[0], 0
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM v_day_detail_events").fetchone()[0], 0
            )
            self.assertTrue(
                con.execute("SELECT daily_available FROM v_coverage_bounds").fetchone()[0]
            )
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM activity_events").fetchone()[0], 0
            )

    def test_zip_archive_input_and_safe_extraction_guards(self) -> None:
        rc, output, events, _ = self.shared_zip()
        self.assertEqual(rc, 0)
        self.assertTrue((output / "listening.duckdb").is_file())
        self.assertEqual(events[-1]["type"], "complete")
        self.assertEqual(self.zip_leaked_dirs, [], "ZIP extraction temp dir leaked")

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

    def test_progress_uses_weighted_pacing_and_emits_extraction_build_ticks(self) -> None:
        rc, _, events, _ = self.shared_zip()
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

    def test_nested_wrapper_zip_extraction_and_cumulative_byte_guard(self) -> None:
        # Wrap the export zip inside an outer wrapper zip (Apple privacy export shape).
        wrapper_zip = self.root / "wrapper.zip"
        with zipfile.ZipFile(wrapper_zip, "w", compression=zipfile.ZIP_DEFLATED) as outer:
            outer.write(self.zip_path, "Privacy Part 1/Apple_Media_Services.zip")
        extracted = import_pipeline.extract_export_zip(wrapper_zip)
        try:
            inspection = import_pipeline.inspect_export(extracted)
            self.assertEqual(inspection["missingRequired"], [])
            # .json.zip archives must remain intact (not recursively extracted).
            self.assertTrue(
                (inspection["activity_dir"] / library.TRACKS_ZIP).is_file()
            )
            # Nested wrapper zip file should be cleaned up after extraction.
            self.assertFalse(
                (extracted / "Privacy Part 1" / "Apple_Media_Services.zip").exists()
            )
        finally:
            shutil.rmtree(extracted, ignore_errors=True)

        # Depth limit stops recursion past max_depth (depth 2 extracted, depth 3 left alone).
        d3 = self.root / "d3.zip"
        with zipfile.ZipFile(d3, "w") as z:
            z.writestr("deep.txt", b"ok")
        d2 = self.root / "d2.zip"
        with zipfile.ZipFile(d2, "w") as z:
            z.write(d3, "d3.zip")
        d1 = self.root / "d1.zip"
        with zipfile.ZipFile(d1, "w") as z:
            z.write(d2, "d2.zip")
        d0 = self.root / "d0.zip"
        with zipfile.ZipFile(d0, "w") as z:
            z.write(d1, "d1.zip")
        extracted_d = import_pipeline.extract_export_zip(d0, max_depth=2)
        try:
            self.assertTrue((extracted_d / "d1" / "d2" / "d3.zip").is_file())
            self.assertFalse((extracted_d / "d1" / "d2" / "d3" / "deep.txt").exists())
        finally:
            shutil.rmtree(extracted_d, ignore_errors=True)

        # Malicious zip-slip inside a nested wrapper zip is rejected.
        bad_inner = self.root / "bad-inner.zip"
        with zipfile.ZipFile(bad_inner, "w") as z:
            z.writestr("../escape.txt", b"nope")
        bad_outer = self.root / "bad-outer.zip"
        with zipfile.ZipFile(bad_outer, "w") as z:
            z.write(bad_inner, "nested.zip")
        with self.assertRaises(import_pipeline.PipelineError) as ctx:
            import_pipeline.extract_export_zip(bad_outer)
        self.assertEqual(ctx.exception.code, "invalid_zip_archive")

        # Cumulative actual-bytes guard catches multiple members whose spoofed
        # declared sizes are 0 but whose combined written bytes exceed max_total_bytes.
        multi = self.root / "multi.zip"
        with zipfile.ZipFile(multi, "w") as z:
            z.writestr("one.bin", b"a" * 6)
            z.writestr("two.bin", b"b" * 6)

        real_zipfile = zipfile.ZipFile

        class SpoofedSizeZipFile(real_zipfile):
            def infolist(self):
                infos = super().infolist()
                for info in infos:
                    info.file_size = 0
                return infos

        with mock.patch.object(import_pipeline.zipfile, "ZipFile", SpoofedSizeZipFile):
            with self.assertRaises(import_pipeline.PipelineError) as ctx:
                import_pipeline.extract_export_zip(multi, max_total_bytes=10)
        self.assertEqual(ctx.exception.code, "invalid_zip_archive")

        # Cumulative member-count guard spans nested archives.
        with self.assertRaises(import_pipeline.PipelineError) as ctx:
            import_pipeline.extract_export_zip(bad_outer, max_members=1)
        self.assertEqual(ctx.exception.code, "invalid_zip_archive")

    def test_exit_code_2_without_progress_jsonl_writes_safe_stderr(self) -> None:
        empty = self.root / "empty-stderr"
        empty.mkdir()
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            rc = import_pipeline.run_pipeline(
                input_path=empty,
                output_dir=self.root / "out-stderr",
                progress_jsonl=None,
            )
        self.assertEqual(rc, 2)
        text = stderr.getvalue()
        self.assertIn("missing_play_activity", text)
        self.assertIn("Apple Music Play Activity.csv", text)

        # Unexpected exception details must NOT leak raw paths/messages to stderr.
        from amstats.storage import facts

        stderr_exc = io.StringIO()
        secret_path = "/Users/example/private-song-title"
        with (
            contextlib.redirect_stderr(stderr_exc),
            mock.patch.object(
                facts, "build", side_effect=RuntimeError(f"boom {secret_path}")
            ),
        ):
            rc_exc = import_pipeline.run_pipeline(
                input_path=self.export,
                output_dir=self.root / "out-stderr-exc",
                progress_jsonl=None,
            )
        self.assertEqual(rc_exc, 2)
        exc_text = stderr_exc.getvalue()
        self.assertIn("reconcile_failed", exc_text)
        self.assertIn("RuntimeError", exc_text)
        self.assertNotIn(secret_path, exc_text)

    def test_reconcile_forwards_facts_progress_milestones(self) -> None:
        from amstats.storage import facts

        real_build = facts.build

        def fake_build(con, root, snapshot_id, **kwargs):
            cb = kwargs.get("progress")
            self.assertIsNotNone(cb, "import_pipeline must pass progress= to facts.build")
            cb("ingest:activity", 0.25, "ingesting activity")
            cb("resolve:recordings", 0.65, "grouping recordings")
            cb("reconcile", 0.95, "checking invariants")
            return real_build(con, root, snapshot_id, **kwargs)

        with mock.patch.object(facts, "build", side_effect=fake_build):
            rc, _output, events, _progress = self.run_core(name="progress-cb-gen")
        self.assertEqual(rc, 0)
        reconcile_logs = [
            e["message"]
            for e in events
            if e.get("type") == "log" and e.get("stage") == "reconcile"
        ]
        self.assertTrue(any("ingest:activity" in msg for msg in reconcile_logs))
        self.assertTrue(any("resolve:recordings" in msg for msg in reconcile_logs))
        self.assertTrue(any("reconcile:" in msg for msg in reconcile_logs))
        reconcile_progress = [
            e
            for e in events
            if e.get("type") == "progress" and e.get("stage") == "reconcile"
        ]
        overalls = [e["overallFraction"] for e in reconcile_progress]
        self.assertEqual(overalls, sorted(overalls))
        self.assertGreaterEqual(len(reconcile_progress), 4)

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
            # In v2, library tracks stay in v_songs_catalog even when Daily Tracks is missing;
            # daily counters remain NULL and v_songs_through reports unavailable/NULL.
            self.assertGreater(
                con.execute("SELECT COUNT(*) FROM v_songs_catalog").fetchone()[0], 0
            )
            self.assertEqual(
                con.execute("SELECT COUNT(plays), COUNT(skips), COUNT(reported_ms) FROM v_songs_catalog").fetchone(),
                (0, 0, 0),
            )
            through = con.execute(
                "SELECT daily_available, daily_through_day, daily_source_availability "
                "FROM v_songs_through"
            ).fetchone()
            self.assertEqual(through, (False, None, "missing"))
            bounds = con.execute(
                "SELECT activity_available, daily_available FROM v_coverage_bounds"
            ).fetchone()
            self.assertEqual(bounds, (True, False))
        # library_insights either completes with limitations or is skipped cleanly.
        stage_status = {
            event["status"]
            for event in events
            if event.get("type") == "stage" and event.get("stage") == "library_insights"
        }
        self.assertTrue(stage_status <= {"started", "done", "skipped"})
        self.assertTrue("skipped" in stage_status or (output / "listening.duckdb").is_file())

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
        _write_json_zip(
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
        _write_rows(activity / library.PLAY_ACTIVITY_CSV, rows)
        (activity / library.DAILY_TRACKS_CSV).write_text("", encoding="utf-8")
        return export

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

        # In v2, import_pipeline invokes facts.build once directly (no legacy
        # reconcile/song_catalog recording_sources.load_candidates pass).
        from amstats.storage import facts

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
            mock.patch.object(facts, "build", wraps=facts.build) as spy,
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=self.root / "out",
                progress_jsonl=str(self.root / "progress.jsonl"),
            )
        self.assertEqual(rc, 0)
        self.assertEqual(spy.call_count, 1)

    def test_warm_pipeline_preserves_summary_without_stage_cache(self) -> None:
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
            self.assertEqual(list((cache_root / "reconcile").rglob("manifest.json")), [])

            self.assertEqual(
                import_pipeline.run_pipeline(
                    input_path=export,
                    output_dir=self.root / "out-warm",
                    progress_jsonl=str(p_warm),
                ),
                0,
            )
            warm_summary = read_complete(p_warm)
            self.assertEqual(warm_summary["cacheHits"], 0)
            for field in (
                "totalMilliseconds",
                "distinctArtists",
                "distinctSongs",
                "distinctDays",
                "startDate",
                "endDate",
            ):
                self.assertEqual(warm_summary[field], cold_summary[field])

    def test_v2_pipeline_records_supplemental_itunes_evidence(self) -> None:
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
        out_dir = self.root / "out-itunes"
        rc = import_pipeline.run_pipeline(
            input_path=export,
            output_dir=out_dir,
            itunes_cache=itunes_cache,
            progress_jsonl=str(self.root / "itunes.jsonl"),
        )
        self.assertEqual(rc, 0)
        con = duckdb.connect(str(out_dir / "listening.duckdb"), read_only=True)
        try:
            src = con.execute(
                "SELECT availability, date_rule, rows_seen FROM sources "
                "WHERE source_kind = 'itunes_lookup_us'"
            ).fetchone()
            self.assertEqual(src, ("available", "evidence_only", 1))
            obs = con.execute(
                "SELECT title, artist, album, genre FROM observations o "
                "JOIN source_rows r USING(row_id) JOIN sources s USING(source_id) "
                "WHERE s.source_kind = 'itunes_lookup_us'"
            ).fetchone()
            self.assertEqual(obs, ("Remote Song", "Remote Artist", "Remote Album", "Electronic"))
        finally:
            con.close()

    def test_completion_summary_counts_listened_artists_and_songs_not_unplayed_library(self) -> None:
        # test_events.write_export writes 5 library tracks across 3 artists,
        # while the single Play Activity row only plays "Alpha" by "Artist One".
        export = test_events.write_export(
            self.root / "export-unplayed",
            [test_events.make_row()],
        )
        act_dir = export / "Apple Music Activity"
        with zipfile.ZipFile(act_dir / import_pipeline.ARTISTS_ZIP, "w") as archive:
            archive.writestr(
                "Apple Music Library Artists.json",
                json.dumps(
                    [
                        {"Artist Identifier": 1, "Artist Name": "Artist One"},
                        {"Artist Identifier": 2, "Artist Name": "Artist Two"},
                        {"Artist Identifier": 3, "Artist Name": "Artist Zero"},
                    ]
                ),
            )
        out_dir = self.root / "gen-listened-only"
        progress = self.root / "gen-listened-only.jsonl"
        rc = import_pipeline.run_pipeline(
            input_path=export,
            output_dir=out_dir,
            progress_jsonl=str(progress),
        )
        self.assertEqual(rc, 0)
        events = read_events(progress)
        summary = [event for event in events if event["type"] == "complete"][-1]["summary"]
        self.assertEqual(summary["distinctArtists"], 1)
        self.assertEqual(summary["distinctSongs"], 1)


if __name__ == "__main__":
    unittest.main()
