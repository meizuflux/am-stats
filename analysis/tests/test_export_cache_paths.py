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

    def test_source_content_edit_invalidates_all_caches_and_updates_outputs(
        self,
    ) -> None:
        gen_a = self._snapshot_output("gen-a")
        gen_b = self._snapshot_output("gen-b")
        replay_a = gen_a / "replay.json"
        replay_b = gen_b / "replay.json"
        eras_prefix_a = gen_a / "eras"
        eras_prefix_b = gen_b / "eras"
        stats_a = gen_a / "statistics.json"
        stats_b = gen_b / "statistics.json"
        songs_a = gen_a / "songs.json"
        songs_b = gen_b / "songs.json"

        self._run(
            replay.main, ["--input", str(self.export_dir), "--output", str(replay_a)]
        )
        self._run(
            eras.main,
            [
                "--input",
                str(self.export_dir),
                "--output-prefix",
                str(eras_prefix_a),
                "--skip-sensitivity",
            ],
        )
        self._run(
            statistics_export.main,
            ["--input", str(self.export_dir), "--output", str(stats_a)],
        )
        self._run(
            song_explorer.main,
            ["--input", str(self.export_dir), "--output", str(songs_a)],
        )
        for component in ("replay", "eras", "statistics_export", "song_explorer"):
            self.assertEqual(len(self._entries(component)), 1)

        self._append_daily_row()
        self._append_play_activity_row()

        with (
            mock.patch.object(
                replay, "build_archive", wraps=replay.build_archive
            ) as replay_compute,
            mock.patch.object(
                eras, "run_analysis", wraps=eras.run_analysis
            ) as eras_compute,
            mock.patch.object(
                statistics_export,
                "export_statistics",
                wraps=statistics_export.export_statistics,
            ) as stats_compute,
            mock.patch.object(
                song_explorer, "export_songs", wraps=song_explorer.export_songs
            ) as songs_compute,
        ):
            self._run(
                replay.main,
                ["--input", str(self.export_dir), "--output", str(replay_b)],
            )
            self._run(
                eras.main,
                [
                    "--input",
                    str(self.export_dir),
                    "--output-prefix",
                    str(eras_prefix_b),
                    "--skip-sensitivity",
                ],
            )
            self._run(
                statistics_export.main,
                ["--input", str(self.export_dir), "--output", str(stats_b)],
            )
            self._run(
                song_explorer.main,
                ["--input", str(self.export_dir), "--output", str(songs_b)],
            )

        for compute in (replay_compute, eras_compute, stats_compute, songs_compute):
            compute.assert_called_once()
        for component in ("replay", "eras", "statistics_export", "song_explorer"):
            self.assertEqual(len(self._entries(component)), 2)
        self.assertNotEqual(replay_b.read_bytes(), replay_a.read_bytes())
        self.assertNotEqual(
            eras_prefix_b.with_suffix(".json").read_bytes(),
            eras_prefix_a.with_suffix(".json").read_bytes(),
        )
        self.assertNotEqual(stats_b.read_bytes(), stats_a.read_bytes())
        self.assertNotEqual(songs_b.read_bytes(), songs_a.read_bytes())

    def test_option_changes_still_separate_cache_entries(self) -> None:
        gen_a = self._snapshot_output("gen-a")
        gen_b = self._snapshot_output("gen-b")
        gen_c = self._snapshot_output("gen-c")

        # Statistics: --weekdays is content-affecting and not merged with plain.
        stats_plain = gen_a / "statistics.json"
        stats_weekdays = gen_b / "statistics.json"
        stats_weekdays_cached = gen_c / "statistics.json"
        self._run(
            statistics_export.main,
            ["--input", str(self.export_dir), "--output", str(stats_plain)],
        )
        self._run(
            statistics_export.main,
            [
                "--input",
                str(self.export_dir),
                "--output",
                str(stats_weekdays),
                "--weekdays",
            ],
        )
        self.assertEqual(len(self._entries("statistics_export")), 2)
        self.assertNotEqual(stats_weekdays.read_bytes(), stats_plain.read_bytes())
        with mock.patch.object(
            statistics_export,
            "export_statistics",
            side_effect=AssertionError("cache miss"),
        ):
            self._run(
                statistics_export.main,
                [
                    "--input",
                    str(self.export_dir),
                    "--output",
                    str(stats_weekdays_cached),
                    "--weekdays",
                ],
            )
        self.assertEqual(
            stats_weekdays_cached.read_bytes(), stats_weekdays.read_bytes()
        )
        self.assertEqual(len(self._entries("statistics_export")), 2)

        # Eras: --strict-baseline is content-affecting and not merged with normal.
        normal_prefix = gen_a / "eras"
        strict_prefix = gen_b / "eras"
        strict_prefix_cached = gen_c / "eras"
        base_args = ["--input", str(self.export_dir), "--skip-sensitivity"]
        self._run(eras.main, base_args + ["--output-prefix", str(normal_prefix)])
        self.assertEqual(len(self._entries("eras")), 1)

        events = event_cache.load_events(self.export_dir)
        total_ms = sum(s.duration_ms for s in events)
        real_baseline = eras.validate_baseline

        def matching_baseline(segment_list):
            return real_baseline(
                segment_list,
                expected_segments=len(events),
                expected_recorded_ms=total_ms,
            )

        with mock.patch.object(
            eras, "validate_baseline", side_effect=matching_baseline
        ):
            self._run(
                eras.main,
                base_args
                + ["--output-prefix", str(strict_prefix), "--strict-baseline"],
            )
        strict_json = strict_prefix.with_suffix(".json").read_bytes()
        self.assertEqual(
            json.loads(strict_json.decode("utf-8"))["validation"]["mode"],
            "baseline",
        )
        self.assertEqual(len(self._entries("eras")), 2)

        with mock.patch.object(
            eras, "run_analysis", side_effect=AssertionError("cache miss")
        ):
            cached_stdout = self._run(
                eras.main,
                base_args
                + [
                    "--output-prefix",
                    str(strict_prefix_cached),
                    "--strict-baseline",
                ],
            )
        self.assertEqual(
            strict_prefix_cached.with_suffix(".json").read_bytes(), strict_json
        )
        self.assertEqual(len(self._entries("eras")), 2)
        self.assertIn(
            f"wrote {strict_prefix_cached.with_suffix('.json')} and "
            f"{strict_prefix_cached.with_suffix('.md')}",
            cached_stdout,
        )

    def test_disabled_cache_recomputes(self) -> None:
        gen_a = self._snapshot_output("gen-a")
        gen_b = self._snapshot_output("gen-b")

        replay_a = gen_a / "replay.json"
        replay_b = gen_b / "replay.json"
        self._run(
            replay.main, ["--input", str(self.export_dir), "--output", str(replay_a)]
        )
        with mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: "off"}, clear=False
        ), mock.patch.object(
            replay, "build_archive", wraps=replay.build_archive
        ) as compute:
            self._run(
                replay.main,
                ["--input", str(self.export_dir), "--output", str(replay_b)],
            )
        compute.assert_called_once()
        self.assertEqual(replay_b.read_bytes(), replay_a.read_bytes())

        eras_prefix_a = gen_a / "eras"
        eras_prefix_b = gen_b / "eras"
        eras_args = ["--input", str(self.export_dir), "--skip-sensitivity"]
        self._run(eras.main, eras_args + ["--output-prefix", str(eras_prefix_a)])
        with mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: "off"}, clear=False
        ), mock.patch.object(
            eras, "run_analysis", wraps=eras.run_analysis
        ) as compute:
            self._run(eras.main, eras_args + ["--output-prefix", str(eras_prefix_b)])
        compute.assert_called_once()
        self.assertEqual(
            eras_prefix_b.with_suffix(".json").read_bytes(),
            eras_prefix_a.with_suffix(".json").read_bytes(),
        )

        stats_a = gen_a / "statistics.json"
        stats_b = gen_b / "statistics.json"
        self._run(
            statistics_export.main,
            ["--input", str(self.export_dir), "--output", str(stats_a)],
        )
        with mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: "off"}, clear=False
        ), mock.patch.object(
            statistics_export,
            "export_statistics",
            wraps=statistics_export.export_statistics,
        ) as compute:
            self._run(
                statistics_export.main,
                ["--input", str(self.export_dir), "--output", str(stats_b)],
            )
        compute.assert_called_once()
        self.assertEqual(stats_b.read_bytes(), stats_a.read_bytes())

        songs_a = gen_a / "songs.json"
        songs_b = gen_b / "songs.json"
        self._run(
            song_explorer.main,
            ["--input", str(self.export_dir), "--output", str(songs_a)],
        )
        with mock.patch.dict(
            os.environ, {export_cache.ENV_CACHE: "off"}, clear=False
        ), mock.patch.object(
            song_explorer, "export_songs", wraps=song_explorer.export_songs
        ) as compute:
            self._run(
                song_explorer.main,
                ["--input", str(self.export_dir), "--output", str(songs_b)],
            )
        compute.assert_called_once()
        self.assertEqual(songs_b.read_bytes(), songs_a.read_bytes())


if __name__ == "__main__":
    unittest.main()
