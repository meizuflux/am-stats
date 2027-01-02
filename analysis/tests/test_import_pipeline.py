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
import threading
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
from amstats.storage import demo  # noqa: E402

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
    **kwargs,
) -> tuple[int, list[dict]]:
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
        cls.zip_path = make_zip_from_directory(
            cls.export, cls.class_root / "shared-export.zip"
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls._class_tmp.cleanup()

    @classmethod
    def shared_cold(cls):
        if not hasattr(cls, "_shared_cold"):
            from amstats.storage import facts

            output = cls.class_root / "cold-out"
            progress = cls.class_root / "cold.jsonl"
            opened_targets: list[str] = []
            saw_progress_cb: list[bool] = []
            real_connect = duckdb.connect
            real_build = facts.build

            def tracking_connect(database=":memory:", *args, **kwargs):
                opened_targets.append(str(database))
                return real_connect(database, *args, **kwargs)

            def spy_build(con, root, snapshot_id, **kwargs):
                cb = kwargs.get("progress")
                saw_progress_cb.append(cb is not None)
                if cb is not None:
                    cb("ingest:activity", 0.25, "ingesting activity")
                    cb("resolve:recordings", 0.65, "grouping recordings")
                    cb("reconcile", 0.95, "checking invariants")
                return real_build(con, root, snapshot_id, **kwargs)

            with (
                mock.patch.object(duckdb, "connect", side_effect=tracking_connect),
                mock.patch.object(facts, "build", side_effect=spy_build),
            ):
                rc, events = _run_pipeline_isolated(
                    input_path=cls.export,
                    output=output,
                    progress=progress,
                    snapshot_id="snap-test-001",
                )
            cls._shared_cold = (rc, output, events, progress)
            cls._shared_cold_spy = (opened_targets, saw_progress_cb)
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
                    )
                    after = set(Path(private_tmp).glob("amstats-export-*"))
                    cls.zip_leaked_dirs = sorted(str(p) for p in (after - before))
            cls._shared_zip = (rc, output, events, progress)
        return cls._shared_zip

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="amstats-pipeline-case-")
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def run_core(
        self,
        *,
        input_path: Path | None = None,
        name: str = "gen",
        **kwargs,
    ):
        output = self.root / name
        progress = self.root / f"{name}.jsonl"
        rc = import_pipeline.run_pipeline(
            input_path=input_path or self.export,
            output_dir=output,
            progress_jsonl=str(progress),
            **kwargs,
        )
        return rc, output, read_events(progress), progress

    def test_export_mirror_links_play_activity_to_events(self) -> None:
        _, output, _, _ = self.shared_cold()
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as db:
            linked, mirrored, total = db.execute("""
                SELECT count(*), sum(e.play_duration_milliseconds), sum(a.duration_ms)
                FROM activity_events a JOIN export_play_activity e ON e.row_id = a.event_id""").fetchone()
            self.assertEqual((linked, mirrored),
                             db.execute("SELECT count(*), sum(duration_ms) FROM activity_events").fetchone())
            self.assertEqual(mirrored, total)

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
            # Bulk tables ship without key indexes; the small ones views.sql relies on keep theirs.
            indexed = {row[0] for row in con.execute(
                "SELECT DISTINCT table_name FROM duckdb_constraints() "
                "WHERE constraint_type IN ('PRIMARY KEY', 'UNIQUE', 'FOREIGN KEY')"
            ).fetchall()}
            self.assertEqual(indexed, {"metadata", "sources", "coverage", "coverage_evidence"})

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

    def test_complementary_archives_supply_one_export(self) -> None:
        folder = test_events.write_export(self.root / "split", [test_events.make_row()])
        tracks = folder / "Apple Music Activity" / library.TRACKS_ZIP
        second = self.root / "library.zip"
        with zipfile.ZipFile(second, "w") as archive:
            archive.write(tracks, "different/wrapper/" + tracks.name)
        tracks.unlink()
        first = make_zip_from_directory(folder, self.root / "plays.zip")
        rc, output, _, _ = self.run_core(input_path=first, additional_inputs=[second])
        self.assertEqual(rc, 0)
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM activity_events").fetchone(), (1,))
        rc, _, events, _ = self.run_core(input_path=first, additional_inputs=[second, second], name="duplicate")
        self.assertEqual(rc, 2)
        self.assertEqual(events[-1]["message"], "please only import one export")

    def test_complementary_archives_preserve_evidence_files_and_identifier_titles(self) -> None:
        folder = test_events.write_export(self.root / "split-evidence", [test_events.make_row()])
        activity_dir = folder / "Apple Music Activity"
        tph = activity_dir / "Apple Music - Track Play History.csv"
        tph.write_text("Track Name,Last Played Date,Is User Initiated\nArtist A - Song A,1700000000000,true\n", encoding="utf-8")
        rpt = activity_dir / "Apple Music - Recently Played Tracks.csv"
        rpt.write_text("Track Description,Total plays\nArtist A - Song A,1\n", encoding="utf-8")
        cd = activity_dir / "Apple Music - Container Details.csv"
        cd.write_text("Container Description,Container Type\nArtist A - Album A,ALBUM\n", encoding="utf-8")
        playlists_zip = activity_dir / library.PLAYLISTS_ZIP
        with zipfile.ZipFile(playlists_zip, "w") as archive:
            archive.writestr(
                "Apple Music Library Playlists.json",
                json.dumps([{"Container Identifier": "11", "Public Playlist Identifier": "pl.pub"}]),
            )
        id_zip = activity_dir / "Identifier Information.json.zip"
        with zipfile.ZipFile(id_zip, "w") as archive:
            archive.writestr("Identifier Information.json", json.dumps([{"Identifier": "pl.pub", "Title": "Apple Mix"}]))
        sub_csv = activity_dir / "Subscription State Life Cycle.csv"
        sub_csv.write_text(
            "Product Type,Subscription State,Subscription State Start Time\n"
            "Apple Music,Active,2024-01-01T00:00:00Z\n",
            encoding="utf-8",
        )
        tracks = activity_dir / library.TRACKS_ZIP
        second = self.root / "library-part.zip"
        with zipfile.ZipFile(second, "w") as archive:
            archive.write(tracks, "part2/" + tracks.name)
            archive.write(cd, "part2/" + cd.name)
            archive.write(rpt, "part2/" + rpt.name)
        third = self.root / "identifiers-and-sub.zip"
        with zipfile.ZipFile(third, "w") as archive:
            archive.write(id_zip, "part3/" + id_zip.name)
            archive.write(sub_csv, "part3/" + sub_csv.name)
        for moved in (tracks, cd, rpt, id_zip, sub_csv):
            moved.unlink()
        first = make_zip_from_directory(folder, self.root / "plays-part.zip")
        rc, output, _, _ = self.run_core(
            input_path=first, additional_inputs=[second, third], name="split-evidence-out"
        )
        self.assertEqual(rc, 0)
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as db:
            avail = dict(db.execute("SELECT source_kind, availability FROM sources").fetchall())
            self.assertEqual(avail.get("track_play_history"), "available")
            self.assertEqual(avail.get("recently_played_tracks"), "available")
            self.assertEqual(avail.get("container_details_album"), "available")
            linked = db.execute("SELECT count(row_id) FROM export_track_play_history").fetchone()[0]
            self.assertEqual(linked, 1)
            resolved_title = db.execute(
                "SELECT title FROM playlists WHERE public_ref = 'pl.pub'"
            ).fetchone()
            self.assertEqual(resolved_title, ("Apple Mix",))
            sub_rows = db.execute("SELECT count(*) FROM export_subscription_states").fetchone()[0]
            self.assertEqual(sub_rows, 1)
        self.assertEqual(list(output.glob(".amstats-export-*")), [])

    def test_phase_transitions_emit_done_before_next_active(self) -> None:
        rc, _, events, _ = self.shared_cold()
        self.assertEqual(rc, 0)
        phase_events = [(e["phase"], e.get("status")) for e in events if e["type"] == "phase"]
        for completed in ("prepare", "read", "merge", "build"):
            self.assertIn((completed, "active"), phase_events)
            self.assertIn((completed, "done"), phase_events)
            self.assertLess(phase_events.index((completed, "active")), phase_events.index((completed, "done")))
        self.assertLess(phase_events.index(("prepare", "done")), phase_events.index(("read", "active")))
        self.assertLess(phase_events.index(("read", "done")), phase_events.index(("merge", "active")))
        self.assertLess(phase_events.index(("merge", "done")), phase_events.index(("build", "active")))

    def test_multiple_complete_exports_rejected_in_folder_and_zip(self) -> None:
        folder = self.root / "multiple"
        test_events.write_export(folder / "one", [test_events.make_row()], daily=False)
        test_events.write_export(folder / "two", [test_events.make_row()])
        archive = make_zip_from_directory(folder, self.root / "multiple.zip")
        for source in (folder, archive):
            with self.subTest(source=source.name):
                rc, output, events, _ = self.run_core(input_path=source, name=source.name + "-gen")
                self.assertEqual(rc, 2)
                self.assertEqual(events[-1]["stage"], "preflight")
                self.assertEqual(events[-1]["message"], "please only import one export")
                self.assertFalse((output / "listening.duckdb").exists())

    def test_only_complete_export_supplies_facts_and_mirror(self) -> None:
        folder = self.root / "mixed"
        partial = test_events.write_export(folder / "a", [test_events.make_row()])
        (partial / "Apple Music Activity" / library.TRACKS_ZIP).unlink()
        test_events.write_export(folder / "b", [
            test_events.make_row(**{"Play Duration Milliseconds": "750"})
        ], daily=False)
        rc, output, _, _ = self.run_core(input_path=folder)
        self.assertEqual(rc, 0)
        with duckdb.connect(str(output / "listening.duckdb"), read_only=True) as db:
            self.assertEqual(db.execute("SELECT duration_ms FROM activity_events").fetchall(), [(750,)])
            self.assertEqual(db.execute("SELECT play_duration_milliseconds FROM export_play_activity").fetchall(), [(750,)])
            self.assertEqual(db.execute("SELECT count(*) FROM export_daily_tracks").fetchone(), (0,))

    def test_unreadable_library_preserves_previous_database(self) -> None:
        folder = test_events.write_export(self.root / "broken", [test_events.make_row()])
        tracks = folder / "Apple Music Activity" / library.TRACKS_ZIP
        output = self.root / "gen"
        output.mkdir()
        database = output / "listening.duckdb"
        database.write_bytes(b"previous")
        tracks.write_bytes(b"broken zip")
        archive = make_zip_from_directory(folder, self.root / "broken.zip")
        _write_json_zip(tracks, {"invalid": "expected an array"})
        for source in (folder, archive):
            with self.subTest(source=source.name):
                rc, _, events, _ = self.run_core(input_path=source)
                self.assertEqual(rc, 2)
                self.assertEqual(events[-1]["code"], "unreadable_library_tracks")
                self.assertIn(library.TRACKS_ZIP, events[-1]["message"])
                self.assertTrue(events[-1]["recoverable"])
                self.assertEqual(database.read_bytes(), b"previous")
                self.assertEqual(list(output.glob(".listening-*")), [])

    def test_damaged_compressed_tracks_report_a_library_error(self) -> None:
        folder = test_events.write_export(self.root / "damaged", [test_events.make_row()])
        tracks = folder / "Apple Music Activity" / library.TRACKS_ZIP
        _write_json_zip(tracks, [])
        # Keep the ZIP directory intact but invalidate the first DEFLATE block.
        data = bytearray(tracks.read_bytes())
        data[30 + len(tracks.stem)] = 0xff
        tracks.write_bytes(data)
        rc, _, events, _ = self.run_core(input_path=folder)
        self.assertEqual(rc, 2)
        self.assertEqual(events[-1]["code"], "unreadable_library_tracks")
        self.assertNotIn("Traceback", events[-1]["details"])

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
        rc, _output, events, _progress = self.shared_cold()
        _opened_targets, saw_progress_cb = self._shared_cold_spy
        self.assertEqual(rc, 0)
        self.assertEqual(saw_progress_cb, [True], "import_pipeline must pass progress= to facts.build once")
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

    def test_staged_db_uses_single_connection_and_single_build(self) -> None:
        rc, _output, _events, _progress = self.shared_cold()
        opened_targets, saw_progress_cb = self._shared_cold_spy
        self.assertEqual(rc, 0)
        self.assertEqual(len(saw_progress_cb), 1)
        staged_opens = [
            path
            for path in opened_targets
            if ".listening-" in Path(path).name
        ]
        self.assertEqual(len(staged_opens), 1)

    def test_missing_optional_export_files_degrade_gracefully(self) -> None:
        export_copy = test_events.write_export(
            self.root / "partial-export",
            [test_events.make_row()],
            daily=False,
        )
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

    def test_optional_library_insights_failure_skips_and_rolls_back_cleanly(self) -> None:
        from amstats.reports import library_insights

        export = test_events.write_export(
            self.root / "export-opt-skip",
            [test_events.make_row()],
        )

        def failing_library_write(connection, _report=None):
            connection.execute("CREATE OR REPLACE TABLE library_summary (id INTEGER)")
            raise RuntimeError("synthetic library_insights failure")

        out_dir = self.root / "out-opt-skip"
        progress = self.root / "opt-skip.jsonl"
        with mock.patch.object(
            library_insights, "write_library_staged", side_effect=failing_library_write
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=out_dir,
                progress_jsonl=str(progress),
            )
        self.assertEqual(rc, 0)
        events = read_events(progress)
        self.assertNotIn("error", {event["type"] for event in events})
        lib_events = [
            event
            for event in events
            if event.get("type") == "stage" and event.get("stage") == "library_insights"
        ]
        self.assertEqual([event["status"] for event in lib_events], ["started", "skipped"])
        self.assertEqual(lib_events[-1].get("reasonCode"), "error")
        complete = [event for event in events if event["type"] == "complete"][-1]
        self.assertEqual(complete["summary"]["skippedStages"], ["library_insights"])
        with duckdb.connect(str(out_dir / "listening.duckdb"), read_only=True) as con:
            tables = {
                row[0]
                for row in con.execute(
                    "SELECT table_name FROM information_schema.tables WHERE table_schema = 'main'"
                ).fetchall()
            }
            self.assertNotIn("library_summary", tables)
            self.assertIn("activity_events", tables)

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

    def test_repeat_pipeline_runs_preserve_summary(self) -> None:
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

        def read_complete(progress_path: Path) -> dict:
            events = [
                json.loads(line)
                for line in progress_path.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
            return [event for event in events if event["type"] == "complete"][-1]["summary"]

        p_first = self.root / "first.jsonl"
        p_second = self.root / "second.jsonl"
        self.assertEqual(
            import_pipeline.run_pipeline(
                input_path=export,
                output_dir=self.root / "out-first",
                progress_jsonl=str(p_first),
            ),
            0,
        )
        first_summary = read_complete(p_first)
        self.assertNotIn("cacheHits", first_summary)

        self.assertEqual(
            import_pipeline.run_pipeline(
                input_path=export,
                output_dir=self.root / "out-second",
                progress_jsonl=str(p_second),
            ),
            0,
        )
        second_summary = read_complete(p_second)
        for field in (
            "totalMilliseconds",
            "distinctArtists",
            "distinctSongs",
            "distinctDays",
            "startDate",
            "endDate",
        ):
            self.assertEqual(second_summary[field], first_summary[field])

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

    def test_artwork_thread_start_failure_is_optional(self) -> None:
        export = test_events.write_export(self.root / "no-worker", [test_events.make_row()])
        progress = self.root / "progress.jsonl"
        with mock.patch.object(threading.Thread, "start", side_effect=RuntimeError("cannot start thread")):
            rc = import_pipeline.run_pipeline(
                input_path=export, output_dir=self.root / "out", artwork_dir=self.root / "art",
                progress_jsonl=str(progress),
            )
        events = read_events(progress)
        self.assertEqual(rc, 0)
        self.assertTrue(any(event.get("level") == "warn" for event in events))
        self.assertEqual(events[-1]["type"], "complete")

    def test_artwork_starts_only_after_preflight_and_overlaps_core(self) -> None:
        from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

        export = test_events.write_export(
            self.root / "export-overlap", [test_events.make_row()]
        )
        artwork_root = self.root / "overlap-artwork"
        out_dir = self.root / "gen-overlap"
        progress = self.root / "gen-overlap.jsonl"
        preflight_done = threading.Event()
        core_started = threading.Event()
        preflight_seen: list[bool] = []
        artwork_started = threading.Event()

        def fake_library(_output_dir: Path, **_kwargs):
            preflight_seen.append(preflight_done.is_set())
            artwork_started.set()
            core_started.wait(timeout=2.0)
            return {
                "tracks": 1, "matched": 1, "entries": 1, "cloned": 0,
                "existing_kept": 1, "keys_indexed": 1, "errors": 0,
                "artwork_db_missing": False,
            }

        def fake_playlists(_titles, _output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_custom_art": 0, "missing": 0, "errors": 0,
                "permission_denied": False, "artwork_db_missing": False,
            }

        def fake_artists(_output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_portrait": 0, "errors": 0, "artwork_db_missing": False,
            }

        real_preflight = import_pipeline._STAGE_RUNNERS["preflight"]
        real_reconcile = import_pipeline._STAGE_RUNNERS["reconcile"]

        def preflight_wrapper(ctx):
            result = real_preflight(ctx)
            preflight_done.set()
            return result

        def reconcile_wrapper(ctx):
            core_started.set()
            return real_reconcile(ctx)

        with (
            mock.patch.dict(
                import_pipeline._STAGE_RUNNERS,
                {"preflight": preflight_wrapper, "reconcile": reconcile_wrapper},
            ),
            mock.patch.object(library_artwork, "export_library_artwork", side_effect=fake_library),
            mock.patch.object(playlist_artwork, "export_playlist_artwork", side_effect=fake_playlists),
            mock.patch.object(artist_artwork, "export_artist_artwork", side_effect=fake_artists),
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=out_dir,
                artwork_dir=artwork_root,
                progress_jsonl=str(progress),
            )

        self.assertEqual(rc, 0)
        self.assertEqual(preflight_seen, [True])
        self.assertTrue(artwork_started.is_set())
        self.assertTrue(core_started.is_set())
        events = read_events(progress)
        self.assertEqual(events[-1]["type"], "complete")

    def test_artwork_does_not_start_when_preflight_fails(self) -> None:
        from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

        empty = self.root / "empty-artwork-export"
        empty.mkdir()
        artwork_root = self.root / "should-not-exist-artwork"
        progress = self.root / "empty-artwork.jsonl"
        with (
            mock.patch.object(
                library_artwork, "export_library_artwork",
                side_effect=AssertionError("artwork must not start before preflight"),
            ),
            mock.patch.object(
                playlist_artwork, "export_playlist_artwork",
                side_effect=AssertionError("artwork must not start before preflight"),
            ),
            mock.patch.object(
                artist_artwork, "export_artist_artwork",
                side_effect=AssertionError("artwork must not start before preflight"),
            ),
        ):
            rc = import_pipeline.run_pipeline(
                input_path=empty,
                output_dir=self.root / "empty-artwork-out",
                artwork_dir=artwork_root,
                progress_jsonl=str(progress),
            )
        self.assertEqual(rc, 2)
        events = read_events(progress)
        self.assertEqual(events[-1]["type"], "error")
        self.assertFalse(artwork_root.exists())

    def test_overlapped_artwork_progress_is_monotonic_and_has_no_output_after_terminal(self) -> None:
        from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

        export = test_events.write_export(
            self.root / "export-progress-overlap", [test_events.make_row()]
        )
        artwork_root = self.root / "progress-overlap-artwork"
        out_dir = self.root / "gen-progress-overlap"
        progress = self.root / "gen-progress-overlap.jsonl"

        def fake_library(_output_dir: Path, **_kwargs):
            import time as _time
            _time.sleep(0.05)
            return {
                "tracks": 1, "matched": 1, "entries": 1, "cloned": 0,
                "existing_kept": 1, "keys_indexed": 1, "errors": 0,
                "artwork_db_missing": False,
            }

        def fake_playlists(_titles, _output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_custom_art": 0, "missing": 0, "errors": 0,
                "permission_denied": False, "artwork_db_missing": False,
            }

        def fake_artists(_output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_portrait": 0, "errors": 0, "artwork_db_missing": False,
            }

        with (
            mock.patch.object(library_artwork, "export_library_artwork", side_effect=fake_library),
            mock.patch.object(playlist_artwork, "export_playlist_artwork", side_effect=fake_playlists),
            mock.patch.object(artist_artwork, "export_artist_artwork", side_effect=fake_artists),
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=out_dir,
                artwork_dir=artwork_root,
                progress_jsonl=str(progress),
            )

        self.assertEqual(rc, 0)
        events = read_events(progress)
        order = ["prepare", "read", "merge", "build", "ready"]
        ranks = [order.index(e["phase"]) for e in events if e.get("phase") in order]
        self.assertEqual(ranks, sorted(ranks))
        self.assertEqual(events[-1]["type"], "complete")
        self.assertEqual(
            sum(1 for e in events if e["type"] in ("complete", "error")), 1
        )
        statuses = {
            stage_id: [
                e["status"] for e in events
                if e.get("type") == "stage" and e.get("stage") == stage_id
            ]
            for stage_id in ("library_artwork", "playlist_artwork", "artist_artwork")
        }
        self.assertEqual(statuses["library_artwork"], ["started", "done"])
        self.assertEqual(statuses["playlist_artwork"], ["started", "done"])
        self.assertEqual(statuses["artist_artwork"], ["started", "done"])

    def test_failed_core_stops_joins_artwork_before_terminal_error(self) -> None:
        from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

        export = test_events.write_export(
            self.root / "export-failure-overlap", [test_events.make_row()]
        )
        artwork_root = self.root / "failure-overlap-artwork"
        progress = self.root / "failure-overlap.jsonl"
        core_failed = threading.Event()
        saw_core_failure: list[bool] = []
        artwork_finished = threading.Event()

        def fake_library(_output_dir: Path, **_kwargs):
            saw_core_failure.append(core_failed.wait(timeout=0.5))
            artwork_finished.set()
            return {
                "tracks": 1, "matched": 1, "entries": 1, "cloned": 0,
                "existing_kept": 1, "keys_indexed": 1, "errors": 0,
                "artwork_db_missing": False,
            }

        def fake_playlists(_titles, _output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_custom_art": 0, "missing": 0, "errors": 0,
                "permission_denied": False, "artwork_db_missing": False,
            }

        def fake_artists(_output_dir: Path, **_kwargs):
            return {
                "checked": 0, "saved": 0, "skipped_existing": 0,
                "no_portrait": 0, "errors": 0, "artwork_db_missing": False,
            }

        def failing_reconcile(_ctx):
            core_failed.set()
            raise RuntimeError("synthetic core failure")

        with (
            mock.patch.dict(import_pipeline._STAGE_RUNNERS, {"reconcile": failing_reconcile}),
            mock.patch.object(library_artwork, "export_library_artwork", side_effect=fake_library),
            mock.patch.object(playlist_artwork, "export_playlist_artwork", side_effect=fake_playlists),
            mock.patch.object(artist_artwork, "export_artist_artwork", side_effect=fake_artists),
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=self.root / "gen-failure-overlap",
                artwork_dir=artwork_root,
                progress_jsonl=str(progress),
            )

        self.assertEqual(rc, 2)
        self.assertEqual(saw_core_failure, [True])
        self.assertTrue(artwork_finished.is_set())
        events = read_events(progress)
        self.assertEqual(events[-1]["type"], "error")
        self.assertEqual(sum(1 for e in events if e["type"] in ("complete", "error")), 1)

    def test_artwork_dir_runs_all_three_in_process_and_tolerates_failures(self) -> None:
        from amstats.artwork import artist_artwork, library_artwork, playlist_artwork

        export = test_events.write_export(
            self.root / "export-artwork",
            [test_events.make_row()],
        )
        artwork_root = self.root / "private-artwork-root"
        out_dir = self.root / "gen-artwork"
        progress = self.root / "gen-artwork.jsonl"
        seen_dirs: dict[str, Path] = {}

        def fake_library(output_dir: Path, **_kwargs):
            seen_dirs["library"] = output_dir
            return {
                "tracks": 10,
                "matched": 8,
                "entries": 5,
                "cloned": 2,
                "existing_kept": 3,
                "keys_indexed": 12,
                "errors": 0,
                "artwork_db_missing": False,
            }

        def fake_playlists(titles, output_dir: Path, **_kwargs):
            self.assertIsNone(titles)
            seen_dirs["playlists"] = output_dir
            return {
                "checked": 1,
                "saved": 0,
                "skipped_existing": 0,
                "no_custom_art": 0,
                "missing": 0,
                "errors": 1,
                "permission_denied": True,
                "artwork_db_missing": False,
            }

        def fake_artists(output_dir: Path, **_kwargs):
            seen_dirs["artists"] = output_dir
            raise RuntimeError(f"boom {artwork_root}/secret-artist")

        with (
            mock.patch.object(library_artwork, "export_library_artwork", side_effect=fake_library),
            mock.patch.object(playlist_artwork, "export_playlist_artwork", side_effect=fake_playlists),
            mock.patch.object(artist_artwork, "export_artist_artwork", side_effect=fake_artists),
        ):
            rc = import_pipeline.run_pipeline(
                input_path=export,
                output_dir=out_dir,
                artwork_dir=artwork_root,
                progress_jsonl=str(progress),
            )

        self.assertEqual(rc, 0)
        resolved_root = artwork_root.resolve()
        self.assertEqual(
            seen_dirs,
            {
                "library": resolved_root,
                "playlists": resolved_root / "playlists",
                "artists": resolved_root / "artists",
            },
        )
        events = read_events(progress)
        self.assertNotIn("error", {event["type"] for event in events})
        # No raw paths or exception details leaked in JSONL progress stream.
        raw_jsonl = progress.read_text(encoding="utf-8")
        self.assertNotIn("private-artwork-root", raw_jsonl)
        self.assertNotIn("secret-artist", raw_jsonl)

        statuses = {
            stage_id: [
                event["status"]
                for event in events
                if event.get("type") == "stage" and event.get("stage") == stage_id
            ]
            for stage_id in ("library_artwork", "playlist_artwork", "artist_artwork")
        }
        self.assertEqual(
            statuses,
            {
                "library_artwork": ["started", "done"],
                "playlist_artwork": ["started", "skipped"],
                "artist_artwork": ["started", "skipped"],
            },
        )
        skipped_reasons = {
            event["stage"]: event.get("reasonCode")
            for event in events
            if event.get("type") == "stage" and event.get("status") == "skipped"
        }
        self.assertEqual(
            skipped_reasons,
            {
                "playlist_artwork": "missing_optional_file",
                "artist_artwork": "missing_optional_file",
            },
        )
        overalls = [
            event["overallFraction"] for event in events if event.get("type") == "progress"
        ]
        self.assertEqual(overalls, sorted(overalls))
        self.assertEqual(events[-1]["type"], "complete")
        self.assertTrue((out_dir / "listening.duckdb").is_file())

    def test_reconcile_uses_default_checkpoint_threshold_and_preloads_click_activity(self) -> None:
        from amstats.storage import export_tables, facts

        with tempfile.TemporaryDirectory(prefix="amstats-reconcile-ckpt-") as td:
            export_dir = Path(td) / "export"
            demo.generate_export(export_dir, seed=demo.DEFAULT_SEED, scale="small")
            out_dir = Path(td) / "out"
            progress = Path(td) / "progress.jsonl"
            executed_sql: list[str] = []
            preload_calls: list[Path] = []
            load_preloaded: list[object] = []
            real_connect = duckdb.connect
            real_preload = export_tables.preload_click_activity
            real_load = export_tables.load

            class RecordingConnection:
                def __init__(self, conn):
                    self._conn = conn

                def execute(self, sql, *args, **kwargs):
                    executed_sql.append(str(sql))
                    return self._conn.execute(sql, *args, **kwargs)

                def __getattr__(self, name):
                    return getattr(self._conn, name)

            def recording_connect(database=":memory:", *args, **kwargs):
                return RecordingConnection(real_connect(database, *args, **kwargs))

            @contextlib.contextmanager
            def spy_preload(db, root):
                preload_calls.append(Path(root))
                raw = db._conn if isinstance(db, RecordingConnection) else db
                with real_preload(raw, root) as preloaded:
                    yield preloaded

            def spy_load(db, root, shared=None, preloaded=None):
                load_preloaded.append(preloaded)
                return real_load(db, root, shared=shared, preloaded=preloaded)

            with (
                mock.patch.object(duckdb, "connect", side_effect=recording_connect),
                mock.patch.object(export_tables, "preload_click_activity", side_effect=spy_preload),
                mock.patch.object(export_tables, "load", side_effect=spy_load),
            ):
                rc, _ = _run_pipeline_isolated(
                    input_path=export_dir,
                    output=out_dir,
                    progress=progress,
                )

            self.assertEqual(rc, 0)
            self.assertFalse(any("checkpoint_threshold" in sql.lower() for sql in executed_sql))
            self.assertEqual(len(preload_calls), 1)
            self.assertEqual(len(load_preloaded), 1)
            self.assertIsInstance(load_preloaded[0], dict)


if __name__ == "__main__":
    unittest.main()
