#!/usr/bin/env python3
"""Synthetic tests for private_io helpers, representative writers, and privacy checks."""

from __future__ import annotations

import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import privacy_check  # noqa: E402
import private_io  # noqa: E402
import cooccurrence  # noqa: E402
import dashboard  # noqa: E402
import enrichment  # noqa: E402
import era_check  # noqa: E402
import eras  # noqa: E402
import events  # noqa: E402
import insights  # noqa: E402
import local_recovery  # noqa: E402
import ml_benchmark  # noqa: E402
import ml_lifecycle  # noqa: E402
import noncatalog_audit  # noqa: E402
import replay  # noqa: E402
import replication_audit  # noqa: E402
import segments  # noqa: E402
import sessions  # noqa: E402
import statistics_export  # noqa: E402


def _mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


class PrivateIOTests(unittest.TestCase):
    def test_write_json_atomic_private_file_and_new_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "fresh" / "nested" / "out.json"
            written = private_io.write_json_atomic(target, {"name": "Årtist"})
            self.assertEqual(written, target)
            self.assertEqual(
                json.loads(target.read_text(encoding="utf-8")),
                {"name": "Årtist"},
            )
            self.assertEqual(_mode(target), 0o600)
            self.assertEqual(_mode(target.parent), 0o700)
            self.assertEqual(_mode(target.parent.parent), 0o700)

    def test_existing_file_mode_is_tightened_and_atomic_replace_keeps_content(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "shared"
            directory.mkdir()
            os.chmod(directory, 0o755)
            target = directory / "report.md"
            target.write_text("old", encoding="utf-8")
            os.chmod(target, 0o644)
            private_io.write_text_atomic(target, "new\n")
            self.assertEqual(target.read_text(encoding="utf-8"), "new\n")
            self.assertEqual(_mode(target), 0o600)
            # Pre-existing shared parent outside analysis/local is untouched.
            self.assertEqual(_mode(directory), 0o755)
            self.assertEqual([p.name for p in directory.iterdir()], ["report.md"])

    def test_refuses_symlink_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            real = directory / "real.txt"
            real.write_text("keep", encoding="utf-8")
            link = directory / "link.txt"
            link.symlink_to(real)
            with self.assertRaises(OSError):
                private_io.write_text_atomic(link, "changed")
            self.assertTrue(link.is_symlink())
            self.assertEqual(real.read_text(encoding="utf-8"), "keep")

    def test_failed_serialization_cleans_temp_and_preserves_target(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "out"
            directory.mkdir()
            target = directory / "data.json"
            target.write_text("original", encoding="utf-8")
            with self.assertRaises(TypeError):
                private_io.write_json_atomic(target, {"bad": {1, 2}})
            self.assertEqual(target.read_text(encoding="utf-8"), "original")
            self.assertEqual([p.name for p in directory.iterdir()], ["data.json"])

    def test_representative_writers_create_0600_files_and_0700_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            cases = [
                ("dashboard", lambda p: dashboard.write_json_atomic(p, {"ok": True})),
                ("enrichment", lambda p: enrichment.write_json_atomic(p, {"ok": True})),
                ("insights", lambda p: insights.write_atomic_json(p, {"ok": True})),
                ("local_recovery", lambda p: local_recovery.write_json_atomic(p, {"ok": True})),
                ("noncatalog", lambda p: noncatalog_audit._write_json_atomic(p, {"ok": True})),
                ("replay", lambda p: replay.write_json_atomic(p, {"ok": True})),
                ("statistics", lambda p: statistics_export.write_json_atomic(p, {"ok": True})),
                ("ml_benchmark", lambda p: ml_benchmark.write_report({"ok": True}, p)),
                ("eras", lambda p: eras._atomic_write(p, "# ok\n")),
                ("events", lambda p: events.write_atomic(p, "# ok\n")),
                ("sessions", lambda p: sessions._atomic_write(p, "# ok\n")),
                ("segments", lambda p: segments.write_atomic(p, "# ok\n")),
                ("cooccurrence", lambda p: cooccurrence._atomic_write(p, "# ok\n")),
                ("replication", lambda p: replication_audit._atomic_write(p, "# ok\n")),
                ("era_check", lambda p: era_check.write_atomic(p, "# ok\n")),
                ("ml_lifecycle", lambda p: ml_lifecycle.write_atomic(p, "# ok\n")),
            ]
            for name, writer in cases:
                with self.subTest(writer=name):
                    target = base / name / "nested" / "out.txt"
                    writer(target)
                    self.assertTrue(target.is_file())
                    self.assertEqual(_mode(target), 0o600)
                    self.assertEqual(_mode(target.parent), 0o700)


class PrivacyHelperTests(unittest.TestCase):
    def test_scan_text_detects_dynamic_home_and_secret_without_literal_values(self) -> None:
        home = "/Us" + "ers/alice/project"
        token = "gh" + "p_" + ("A" * 24)
        counts = privacy_check.scan_text(f"path {home}\nkey {token}\n")
        self.assertEqual(counts.get("home_path"), 1)
        self.assertEqual(counts.get("secret_pattern"), 1)
        self.assertEqual(privacy_check.scan_text("plain documentation text"), {})


class RepositoryPrivacyTests(unittest.TestCase):
    def test_repository_privacy_check_passes(self) -> None:
        result = privacy_check.run_checks()
        self.assertEqual(
            result["total_findings"],
            0,
            msg=f"aggregate rule findings: {result['rules']}",
        )
        self.assertGreater(result["destination_count"], 0)
        self.assertGreater(result["writers_checked"], 0)


if __name__ == "__main__":
    unittest.main()
