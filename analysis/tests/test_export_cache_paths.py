#!/usr/bin/env python3
"""Synthetic tests that cached exports are reused across output generation paths.

Every source export, output directory, export cache, and event cache lives in an
isolated temporary directory. No personal data or real local paths are read.
"""

from __future__ import annotations

import contextlib
import csv
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.storage import demo, event_cache, export_cache  # noqa: E402
from amstats.reports import eras, replay  # noqa: E402
from amstats.metrics import song_explorer, statistics_export  # noqa: E402

DAILY_CSV = "Apple Music - Play History Daily Tracks.csv"
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"


class ExportCacheGenerationPathsTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.export_dir = self.root / "export"
        summary = demo.generate_export(self.export_dir, seed=7, scale="small")
        self.activity_dir = Path(summary["activity_dir"])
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

    def _snapshot_output(self, name: str) -> Path:
        return self.root / "data" / "snapshots" / name

    def _append_daily_row(self) -> None:
        path = self.activity_dir / DAILY_CSV
        with path.open("a", encoding="utf-8", newline="") as handle:
            csv.writer(handle).writerow(
                [
                    "US",
                    "990001",
                    "AUDIO",
                    "20250101",
                    "9",
                    "90000",
                    "NATURAL_END_OF_TRACK",
                    "IPHONE",
                    "1",
                    "0",
                    "false",
                    "N/A",
                    "Synthetic Artist - Synthetic Song",
                ]
            )

    def _append_play_activity_row(self) -> None:
        path = self.activity_dir / PLAY_ACTIVITY_CSV
        with path.open("r", encoding="utf-8", newline="") as handle:
            rows = list(csv.reader(handle))
        added = list(rows[1])
        added[0] = "DEMO-EDIT-000001"
        added[4] = "2022-02-14T01:10:00Z"
        added[5] = "2022-02-14T01:11:33Z"
        with path.open("a", encoding="utf-8", newline="") as handle:
            csv.writer(handle).writerow(added)

    def test_replay_reused_across_output_generation_paths(self) -> None:
        out_a = self._snapshot_output("gen-a") / "replay.json"
        out_b = self._snapshot_output("gen-b") / "replay.json"
        cold_stdout = self._run(
            replay.main, ["--input", str(self.export_dir), "--output", str(out_a)]
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("replay")), 1)

        expected_b = (
            replay.format_summary(json.loads(cold_bytes.decode("utf-8")), out_b)
            + "\n"
        )
        self.assertNotEqual(expected_b, cold_stdout)
        with mock.patch.object(
            replay, "build_archive", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                replay.main,
                ["--input", str(self.export_dir), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, expected_b)
        self.assertEqual(len(self._entries("replay")), 1)

    def test_eras_reused_across_output_generation_paths(self) -> None:
        prefix_a = self._snapshot_output("gen-a") / "eras"
        prefix_b = self._snapshot_output("gen-b") / "eras"
        json_a = prefix_a.with_suffix(".json")
        md_a = prefix_a.with_suffix(".md")
        json_b = prefix_b.with_suffix(".json")
        md_b = prefix_b.with_suffix(".md")
        base_args = ["--input", str(self.export_dir), "--skip-sensitivity"]
        cold_stdout = self._run(
            eras.main, base_args + ["--output-prefix", str(prefix_a)]
        )
        cold_json = json_a.read_bytes()
        cold_md = md_a.read_bytes()
        self.assertEqual(len(self._entries("eras")), 1)

        self.assertIn(f"wrote {json_a} and {md_a}", cold_stdout)
        expected_b = cold_stdout.replace(
            f"wrote {json_a} and {md_a}", f"wrote {json_b} and {md_b}"
        )
        with mock.patch.object(
            eras, "run_analysis", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                eras.main, base_args + ["--output-prefix", str(prefix_b)]
            )
        self.assertEqual(json_b.read_bytes(), cold_json)
        self.assertEqual(md_b.read_bytes(), cold_md)
        self.assertEqual(warm_stdout, expected_b)
        self.assertEqual(len(self._entries("eras")), 1)

    def test_statistics_export_reused_across_output_generation_paths(self) -> None:
        out_a = self._snapshot_output("gen-a") / "statistics.json"
        out_b = self._snapshot_output("gen-b") / "statistics.json"
        cold_stdout = self._run(
            statistics_export.main,
            ["--input", str(self.export_dir), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("statistics_export")), 1)

        self.assertNotIn(str(out_a), cold_stdout)
        with mock.patch.object(
            statistics_export,
            "export_statistics",
            side_effect=AssertionError("cache miss"),
        ):
            warm_stdout = self._run(
                statistics_export.main,
                ["--input", str(self.export_dir), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("statistics_export")), 1)

    def test_song_explorer_reused_across_output_generation_paths(self) -> None:
        out_a = self._snapshot_output("gen-a") / "songs.json"
        out_b = self._snapshot_output("gen-b") / "songs.json"
        cold_stdout = self._run(
            song_explorer.main,
            ["--input", str(self.export_dir), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("song_explorer")), 1)

        self.assertNotIn(str(out_a), cold_stdout)
        with mock.patch.object(
            song_explorer, "export_songs", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                song_explorer.main,
                ["--input", str(self.export_dir), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("song_explorer")), 1)



if __name__ == "__main__":
    unittest.main()
