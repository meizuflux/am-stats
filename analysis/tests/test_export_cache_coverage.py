#!/usr/bin/env python3
"""Synthetic tests for repeat-import cache coverage of five analytics stages.

Every source export, output generation, export cache, and event cache lives in
an isolated temporary directory. No personal data, real temp/, or analysis/local
files are read.
"""

from __future__ import annotations

import contextlib
import csv
import io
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
from amstats.reports import library_insights  # noqa: E402
from amstats.storage import demo, event_cache, export_cache  # noqa: E402

PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"


def append_play_activity_row(export_dir: Path) -> None:
    path = export_dir / "Apple Music Activity" / PLAY_ACTIVITY_CSV
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        rows = list(csv.reader(handle))
    header = rows[0]
    event_index = header.index("Event Type")
    media_index = header.index("Media Type")
    duration_index = header.index("Play Duration Milliseconds")
    candidate = None
    for row in rows[1:]:
        if len(row) < len(header):
            continue
        if row[event_index].strip() != "PLAY_END":
            continue
        if row[media_index].strip() != "AUDIO":
            continue
        try:
            duration = int(row[duration_index])
        except ValueError:
            continue
        if duration > 0:
            candidate = row
            break
    if candidate is None:
        raise AssertionError("synthetic export has no eligible PLAY_END row")
    with path.open("a", encoding="utf-8", newline="") as handle:
        csv.writer(handle).writerow(candidate)


class ExportCacheCoverageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._class_tmp = tempfile.TemporaryDirectory()
        cls.class_root = Path(cls._class_tmp.name)
        cls.base_export = cls.class_root / "base-export"
        demo.generate_export(cls.base_export, seed=7, scale="small")

    @classmethod
    def tearDownClass(cls) -> None:
        cls._class_tmp.cleanup()

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.cache_root = self.root / "cache"
        self.event_cache_path = self.root / "event-cache" / "events.json.gz"

        patcher = mock.patch.dict(os.environ, {}, clear=False)
        patcher.start()
        self.addCleanup(patcher.stop)
        for name in (
            export_cache.ENV_CACHE,
            export_cache.ENV_REFRESH,
            event_cache.ENV_CACHE,
            event_cache.ENV_REFRESH,
        ):
            os.environ.pop(name, None)
        os.environ[export_cache.ENV_CACHE] = str(self.cache_root)
        os.environ[event_cache.ENV_CACHE] = str(self.event_cache_path)

    def _run(self, main, argv: list[str]) -> str:
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            rc = main(argv)
        self.assertEqual(rc, 0)
        return stdout.getvalue()

    def _entries(self, component: str) -> list[Path]:
        directory = self.cache_root / component
        if not directory.is_dir():
            return []
        return sorted(directory.iterdir())

    def test_library_insights_reused_across_destination_paths(self) -> None:
        out_a = self.root / "gen-a" / "library_insights.json"
        out_b = self.root / "gen-b" / "library_insights.json"
        cold_stdout = self._run(
            library_insights.main,
            ["--input", str(self.base_export), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("library_insights")), 1)
        expected_b = (
            library_insights.format_summary(
                json.loads(cold_bytes.decode("utf-8")), str(out_b)
            )
            + "\n"
        )
        self.assertIn(str(out_a), cold_stdout)
        self.assertNotEqual(expected_b, cold_stdout)

        with mock.patch.object(
            library_insights,
            "build_insights",
            side_effect=AssertionError("cache miss"),
        ):
            warm_stdout = self._run(
                library_insights.main,
                ["--input", str(self.base_export), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, expected_b)
        self.assertEqual(len(self._entries("library_insights")), 1)

