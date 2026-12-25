#!/usr/bin/env python3
"""Robustness/CLI error-handling regression tests (synthetic fixtures only)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(THIS_DIR))
from tests import test_dashboard  # noqa: E402
from tests import test_events  # noqa: E402
from tests import test_history  # noqa: E402
from tests import test_reconcile  # noqa: E402
from tests import test_replay  # noqa: E402
from tests import test_song_explorer  # noqa: E402


_CLI_MODULES = {
    "dashboard.py": "amstats.reports.dashboard",
    "eras.py": "amstats.reports.eras",
    "history.py": "amstats.metrics.history",
    "insights.py": "amstats.reports.insights",
    "reconcile.py": "amstats.identity.reconcile",
    "replay.py": "amstats.reports.replay",
    "song_explorer.py": "amstats.metrics.song_explorer",
    "statistics_export.py": "amstats.metrics.statistics_export",
}


def run_cli(name: str, *args: str) -> subprocess.CompletedProcess[str]:
    import os

    env = os.environ.copy()
    existing_pp = env.get("PYTHONPATH", "")
    env["PYTHONPATH"] = f"{THIS_DIR}{os.pathsep}{existing_pp}" if existing_pp else str(THIS_DIR)
    module = _CLI_MODULES[name]
    return subprocess.run(
        [sys.executable, "-m", module, *args],
        env=env,
        capture_output=True,
        text=True,
    )


def leftover_temps(*directories: Path) -> list[str]:
    found: list[str] = []
    for directory in directories:
        if directory.is_dir():
            found.extend(
                path.name
                for path in directory.iterdir()
                if path.name.endswith(".tmp")
            )
    return found


def write_bad_utf8_daily(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    header = list(test_song_explorer.FIELDS)
    with path.open("wb") as handle:
        handle.write((",".join(header) + "\n").encode("utf-8"))
        row = test_song_explorer.make_row()
        fields = [str(row.get(name, "")) for name in header]
        fields[header.index("Track Description")] = "Secret Artist - S\ufffdong"
        line = ",".join(fields).replace("\ufffd", "\xff")
        handle.write((line + "\n").encode("latin-1"))


def write_huge_cell_daily(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    header = list(test_song_explorer.FIELDS)
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=header)
        writer.writeheader()
        row = test_song_explorer.make_row()
        row["Track Description"] = "Secret Artist - " + ("X" * 140000)
        writer.writerow(row)


class ErasRobustnessTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_missing_input_is_safe_exit_2(self) -> None:
        stderr = io.StringIO()
        result = run_cli(
            "eras.py",
            "--input", str(self.root / "does-not-exist"),
            "--output-prefix", str(self.root / "out" / "eras"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("eras: "), result.stderr)
        self.assertFalse((self.root / "out").exists())

    def test_non_zip_tracks_and_empty_play_activity_are_safe_exit_2(self) -> None:
        bad_zip_root = self.root / "bad-zip"
        export = test_events.write_export(bad_zip_root, [test_events.make_row()])
        (export / "Apple Music Activity" / "Apple Music Library Tracks.json.zip").write_text(
            "not a zip", encoding="utf-8"
        )
        result = run_cli(
            "eras.py",
            "--input", str(export),
            "--output-prefix", str(self.root / "out1" / "eras"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("eras: "), result.stderr)
        self.assertFalse((self.root / "out1").exists())

        empty_play = test_events.write_export(
            self.root / "empty-play", [test_events.make_row()]
        )
        (empty_play / "Apple Music Activity" / "Apple Music Play Activity.csv").write_text(
            "", encoding="utf-8"
        )
        result = run_cli(
            "eras.py",
            "--input", str(empty_play),
            "--output-prefix", str(self.root / "out2" / "eras"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("eras: "), result.stderr)
        self.assertFalse((self.root / "out2").exists())

    def test_output_directory_does_not_leave_partial_json(self) -> None:
        export = test_events.write_export(self.root / "valid", [test_events.make_row()])
        out_dir = self.root / "out"
        out_dir.mkdir()
        (out_dir / "eras.md").mkdir()
        result = run_cli(
            "eras.py",
            "--input", str(export),
            "--output-prefix", str(out_dir / "eras"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((out_dir / "eras.json").exists())
        self.assertEqual(leftover_temps(out_dir), [])
        self.assertEqual(sorted(p.name for p in out_dir.iterdir()), ["eras.md"])


class HistoryRobustnessTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_bad_utf8_csv_is_safe_exit_2(self) -> None:
        csv_path = self.root / "badutf8.csv"
        csv_path.parent.mkdir(parents=True, exist_ok=True)
        with csv_path.open("wb") as handle:
            handle.write((",".join(test_history.HEADER) + "\n").encode("utf-8"))
            row = test_history.make_row(song="S\ufffdong")
            fields = [str(row.get(name, "")) for name in test_history.HEADER]
            line = ",".join(fields).replace("\ufffd", "\xff")
            handle.write((line + "\n").encode("latin-1"))
        result = run_cli(
            "history.py",
            "--input", str(csv_path),
            "--output-prefix", str(self.root / "out" / "history"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("Error: "), result.stderr)
        self.assertFalse((self.root / "out").exists())

    def test_huge_integer_is_safe_without_traceback(self) -> None:
        csv_path = self.root / "huge.csv"
        test_history.write_csv(
            csv_path,
            [test_history.make_row(duration="1" + "0" * 500)],
        )
        result = run_cli(
            "history.py",
            "--input", str(csv_path),
            "--output-prefix", str(self.root / "out" / "history"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("Error: "), result.stderr)
        self.assertFalse((self.root / "out").exists())

    def test_markdown_output_directory_leaves_no_json(self) -> None:
        csv_path = self.root / "valid.csv"
        test_history.write_csv(csv_path, [test_history.make_row()])
        out = self.root / "out"
        out.mkdir()
        (out / "history.md").mkdir()
        result = run_cli(
            "history.py",
            "--input", str(csv_path),
            "--output-prefix", str(out / "history"),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((out / "history.json").exists())
        self.assertEqual(leftover_temps(out), [])
        self.assertEqual(sorted(p.name for p in out.iterdir()), ["history.md"])


class DailyCsvCliRobustnessTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _check(self, script: str, prefix: str, csv_path: Path, out: Path) -> None:
        result = run_cli(script, "--input", str(csv_path), "--output", str(out))
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith(prefix), result.stderr)
        self.assertFalse(out.exists())
        if out.parent.exists():
            self.assertEqual(leftover_temps(out.parent), [])

    def test_statistics_export_bad_utf8_and_huge_cell(self) -> None:
        bad = self.root / "badutf8.csv"
        write_bad_utf8_daily(bad)
        self._check(
            "statistics_export.py", "statistics_export error: ", bad,
            self.root / "out1" / "statistics.json",
        )
        huge = self.root / "huge.csv"
        write_huge_cell_daily(huge)
        self._check(
            "statistics_export.py", "statistics_export error: ", huge,
            self.root / "out2" / "statistics.json",
        )

    def test_song_explorer_bad_utf8_and_huge_cell(self) -> None:
        bad = self.root / "badutf8.csv"
        write_bad_utf8_daily(bad)
        self._check(
            "song_explorer.py", "song_explorer error: ", bad,
            self.root / "out1" / "songs.json",
        )
        huge = self.root / "huge.csv"
        write_huge_cell_daily(huge)
        self._check(
            "song_explorer.py", "song_explorer error: ", huge,
            self.root / "out2" / "songs.json",
        )


class InsightsReplayRobustnessTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_insights_bad_utf8_is_safe_exit_2(self) -> None:
        source = self.root / "replay.json"
        source.write_bytes(
            b'{"schemaVersion":1,"through":"2025-01-31","periods":"\xff"}'
        )
        out = self.root / "out" / "insights.json"
        result = run_cli("insights.py", "--input", str(source), "--output", str(out))
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("error: "), result.stderr)
        self.assertFalse(out.exists())

    def test_replay_deeply_nested_library_json_is_safe_exit_1(self) -> None:
        activity = test_replay.write_fixture(self.root / "export")
        deep = "[" * 20000 + "]" * 20000
        with zipfile.ZipFile(activity / "Apple Music Library Tracks.json.zip", "w") as archive:
            archive.writestr("Apple Music Library Tracks.json", deep)
        out = self.root / "out" / "replay.json"
        result = run_cli("replay.py", "--input", str(activity), "--output", str(out))
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("Traceback", result.stderr)
        self.assertTrue(result.stderr.startswith("replay.py: error: "), result.stderr)
        self.assertFalse(out.exists())


class MultiOutputAtomicityTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_dashboard_failed_report_leaves_no_dashboard_output(self) -> None:
        fixture, _ = test_dashboard.build_fixture(self.root / "dash")
        out_dir = self.root / "out"
        out_dir.mkdir()
        blocked_report = out_dir / "report.json"
        blocked_report.mkdir()
        result = run_cli(
            "dashboard.py",
            "--input", str(fixture),
            "--output", str(out_dir / "dashboard.json"),
            "--report", str(blocked_report),
        )
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((out_dir / "dashboard.json").exists())
        self.assertEqual(leftover_temps(out_dir), [])
        self.assertEqual(
            sorted(p.name for p in out_dir.iterdir()), ["report.json"]
        )

    def test_dashboard_failed_days_output_leaves_no_outputs(self) -> None:
        fixture, _ = test_dashboard.build_fixture(self.root / "dash")
        out_dir = self.root / "out"
        out_dir.mkdir()
        blocked_days = out_dir / "days.json"
        blocked_days.mkdir()
        result = run_cli(
            "dashboard.py",
            "--input", str(fixture),
            "--output", str(out_dir / "dashboard.json"),
            "--days-output", str(blocked_days),
        )
        self.assertEqual(result.returncode, 1)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((out_dir / "dashboard.json").exists())
        self.assertFalse((out_dir / "dashboard-report.json").exists())
        self.assertEqual(leftover_temps(out_dir), [])
        self.assertEqual(
            sorted(p.name for p in out_dir.iterdir()), ["days.json"]
        )

    def test_reconcile_failed_dashboard_output_leaves_no_overlay(self) -> None:
        fixture = test_reconcile.build_fixture(self.root / "recon")
        out_dir = self.root / "out"
        out_dir.mkdir()
        blocked_dash = out_dir / "dash.json"
        blocked_dash.mkdir()
        result = run_cli(
            "reconcile.py",
            "--input", str(fixture),
            "--output", str(out_dir / "recon.json"),
            "--dashboard-output", str(blocked_dash),
        )
        self.assertEqual(result.returncode, 2)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((out_dir / "recon.json").exists())
        self.assertFalse((out_dir / "dash-report.json").exists())
        self.assertEqual(leftover_temps(out_dir), [])
        self.assertEqual(sorted(p.name for p in out_dir.iterdir()), ["dash.json"])


if __name__ == "__main__":
    unittest.main()
