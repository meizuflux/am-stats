#!/usr/bin/env python3
"""Synthetic tests for private_io helpers, representative writers, and privacy checks."""

from __future__ import annotations

import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.validation import privacy_check  # noqa: E402
from amstats.storage import private_io  # noqa: E402
from amstats.metrics import cooccurrence  # noqa: E402
from amstats.reports import dashboard  # noqa: E402
from amstats.identity import enrichment  # noqa: E402
from amstats.validation import era_check  # noqa: E402
from amstats.reports import eras  # noqa: E402
from amstats.ingestion import events  # noqa: E402
from amstats.reports import insights  # noqa: E402
from amstats.reports import local_recovery  # noqa: E402
from experiments import ml_benchmark  # noqa: E402
from experiments import ml_lifecycle  # noqa: E402
from amstats.validation import identity_audit  # noqa: E402
from amstats.validation import noncatalog_audit  # noqa: E402
from amstats.validation import replay_reconciliation  # noqa: E402
from amstats.validation import song_audit  # noqa: E402
from amstats.storage import facts  # noqa: E402
from amstats.reports import replay  # noqa: E402
from experiments import replication_audit  # noqa: E402
from amstats.ingestion import segments  # noqa: E402
from amstats.metrics import sessions  # noqa: E402
from amstats.metrics import statistics_export  # noqa: E402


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

    def test_write_outputs_atomic_restores_existing_files_on_partial_failure(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "out"
            directory.mkdir()
            existing_a = directory / "a.txt"
            new_b = directory / "b.txt"
            existing_c = directory / "c.txt"
            new_d = directory / "d.txt"
            existing_a.write_text("old-a", encoding="utf-8")
            existing_c.write_text("old-c", encoding="utf-8")
            original_replace = os.replace
            failed = False

            def fail_on_c(src, dst):
                nonlocal failed
                if (
                    Path(dst) == existing_c
                    and str(src).endswith(".tmp")
                    and not failed
                ):
                    failed = True
                    raise OSError("simulated replace failure")
                return original_replace(src, dst)

            with mock.patch.object(
                private_io.os, "replace", side_effect=fail_on_c
            ):
                with self.assertRaises(OSError):
                    private_io.write_outputs_atomic(
                        [
                            (existing_a, "new-a"),
                            (new_b, "new-b"),
                            (existing_c, "new-c"),
                            (new_d, "new-d"),
                        ]
                    )
            self.assertEqual(existing_a.read_text(encoding="utf-8"), "old-a")
            self.assertFalse(new_b.exists())
            self.assertEqual(existing_c.read_text(encoding="utf-8"), "old-c")
            self.assertFalse(new_d.exists())
            self.assertEqual(
                sorted(p.name for p in directory.iterdir()),
                ["a.txt", "c.txt"],
            )

    def test_representative_writers_create_0600_files_and_0700_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            cases = [
                ("dashboard", lambda p: dashboard.write_json_atomic(p, {"ok": True})),
                ("enrichment", lambda p: enrichment.write_json_atomic(p, {"ok": True})),
                ("insights", lambda p: insights.write_atomic_json(p, {"ok": True})),
                ("local_recovery", lambda p: local_recovery.write_json_atomic(p, {"ok": True})),
                ("identity_audit", lambda p: identity_audit.private_io.write_json_atomic(p, {"ok": True})),
                ("facts", lambda p: facts.private_io.write_json_atomic(p, {"ok": True})),
                ("song_audit", lambda p: song_audit.private_io.write_json_atomic(p, {"ok": True})),
                ("replay_reconciliation", lambda p: replay_reconciliation.private_io.write_json_atomic(p, {"ok": True})),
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

    def test_audit_reports_are_registered_private_outputs(self) -> None:
        self.assertEqual(identity_audit.DEFAULT_REPORT.name, "identity-audit.json")
        self.assertEqual(identity_audit.DEFAULT_REPORT.parent.name, "local")
        self.assertEqual(identity_audit.DEFAULT_REPORT, identity_audit.LOCAL / "identity-audit.json")
        names = {
            "identity-audit.json",
            "facts-audit.json",
            "resolution-audit.json",
            "song-audit.json",
        }
        self.assertTrue(names <= privacy_check._PRIVATE_OUTPUT_NAMES)
        findings = privacy_check.check_tracked_paths(Path("/nonexistent"), sorted(names))
        self.assertEqual(findings, {"private_output_name": len(names)})


class PrivacyWriterRootTests(unittest.TestCase):
    def test_writer_permissions_use_modules_from_alternate_root(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            alternate_root = Path(tmp)
            alternate_analysis = alternate_root / "analysis"
            alternate_analysis.mkdir()
            repo_analysis = Path(__file__).resolve().parent.parent
            for source in sorted(repo_analysis.rglob("*.py")):
                rel = source.relative_to(repo_analysis)
                if any(part in {"tests", "local", ".venv", "__pycache__"} for part in rel.parts):
                    continue
                if source.name.startswith("test_"):
                    continue
                target = alternate_analysis / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, target)
            private_io_source = alternate_analysis / "amstats" / "storage" / "private_io.py"
            text = private_io_source.read_text(encoding="utf-8")
            self.assertIn("PRIVATE_FILE_MODE = 0o600", text)
            private_io_source.write_text(
                text.replace(
                    "PRIVATE_FILE_MODE = 0o600",
                    "PRIVATE_FILE_MODE = 0o644",
                    1,
                ),
                encoding="utf-8",
            )
            failures, checked = privacy_check.check_writer_permissions(
                alternate_root
            )
            self.assertEqual(checked, 15)
            self.assertGreater(failures.get("writer_file_mode", 0), 0)
            self.assertFalse(
                any(rule.startswith("writer_error_") for rule in failures),
                msg=f"alternate writer errors: {failures}",
            )
            # Repository modules remain loaded and unchanged after the isolated check.
            self.assertEqual(private_io.PRIVATE_FILE_MODE, 0o600)
            self.assertEqual(sys.modules["amstats.storage.private_io"], private_io)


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
