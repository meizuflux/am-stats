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
from amstats.discovery import discovery  # noqa: E402
from amstats.metrics import song_behavior, topography  # noqa: E402
from amstats.reports import insights, library_insights  # noqa: E402
from amstats.storage import demo, event_cache, export_cache  # noqa: E402

PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"


def write_replay_archive(
    path: Path, *, artist_name: str = "Artist A"
) -> None:
    daily = [
        {"date": f"2024-01-{day:02d}", "milliseconds": 60_000, "plays": 1}
        for day in range(1, 32)
    ]
    milliseconds = sum(row["milliseconds"] for row in daily)
    period = {
        "key": "2024-01",
        "firstDay": "2024-01-01",
        "lastDay": "2024-01-31",
        "partial": False,
        "milliseconds": milliseconds,
        "plays": 31,
        "skips": 0,
        "activeDays": 31,
        "artistCount": 2,
        "songCount": 2,
        "streakDays": 31,
        "streakStart": "2024-01-01",
        "streakEnd": "2024-01-31",
        "genreMilliseconds": milliseconds,
        "artists": [
            {"name": artist_name, "milliseconds": 1_200_000, "plays": 20},
            {"name": "Artist B", "milliseconds": 660_000, "plays": 11},
        ],
        "songs": [
            {"name": "Song A", "milliseconds": 1_200_000, "plays": 20},
            {"name": "Song B", "milliseconds": 660_000, "plays": 11},
        ],
        "albums": [
            {"name": "Album A", "milliseconds": 1_200_000, "plays": 20},
            {"name": "Album B", "milliseconds": 660_000, "plays": 11},
        ],
        "genres": [
            {"name": "Pop", "milliseconds": milliseconds, "plays": 31},
        ],
        "daily": daily,
    }
    archive = {
        "schemaVersion": 1,
        "through": "2024-01-31",
        "periods": [period],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(archive, indent=2) + "\n", encoding="utf-8")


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
        cls.base_replay = cls.class_root / "base-replay.json"
        write_replay_archive(cls.base_replay)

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

    def test_song_behavior_reused_across_destination_paths(self) -> None:
        out_a = self.root / "gen-a" / "song_behavior.json"
        out_b = self.root / "gen-b" / "song_behavior.json"
        out_c = self.root / "gen-c" / "song_behavior.json"
        out_d = self.root / "gen-d" / "song_behavior.json"
        cold_stdout = self._run(
            song_behavior.main,
            ["--input", str(self.base_export), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("song_behavior")), 1)
        self.assertNotIn(str(out_a), cold_stdout)

        with mock.patch.object(
            song_behavior, "export_behavior", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                song_behavior.main,
                ["--input", str(self.base_export), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("song_behavior")), 1)
        self.assertEqual(stat.S_IMODE(out_b.stat().st_mode), 0o600)

        # An explicit --play-activity option is part of the key and is reusable.
        play_activity = (
            self.base_export / "Apple Music Activity" / PLAY_ACTIVITY_CSV
        )
        explicit_a = self._run(
            song_behavior.main,
            [
                "--input",
                str(self.base_export),
                "--output",
                str(out_c),
                "--play-activity",
                str(play_activity),
            ],
        )
        self.assertEqual(out_c.read_bytes(), cold_bytes)
        self.assertEqual(explicit_a, cold_stdout)
        self.assertEqual(len(self._entries("song_behavior")), 2)
        with mock.patch.object(
            song_behavior, "export_behavior", side_effect=AssertionError("cache miss")
        ):
            explicit_b = self._run(
                song_behavior.main,
                [
                    "--input",
                    str(self.base_export),
                    "--output",
                    str(out_d),
                    "--play-activity",
                    str(play_activity),
                ],
            )
        self.assertEqual(out_d.read_bytes(), cold_bytes)
        self.assertEqual(explicit_b, cold_stdout)
        self.assertEqual(len(self._entries("song_behavior")), 2)

    def test_topography_reused_across_destination_paths(self) -> None:
        out_a = self.root / "gen-a" / "topography.json"
        out_b = self.root / "gen-b" / "topography.json"
        cold_stdout = self._run(
            topography.main,
            ["--input", str(self.base_export), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("topography")), 1)
        self.assertEqual(cold_stdout, "")

        with mock.patch.object(
            topography, "build_export", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                topography.main,
                ["--input", str(self.base_export), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("topography")), 1)
        self.assertEqual(stat.S_IMODE(out_b.stat().st_mode), 0o600)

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
        self.assertEqual(stat.S_IMODE(out_b.stat().st_mode), 0o600)

    def test_insights_reused_across_input_and_destination_paths(self) -> None:
        replay_a = self.root / "gen-a" / "replay.json"
        replay_b = self.root / "gen-b" / "replay.json"
        replay_a.parent.mkdir(parents=True, exist_ok=True)
        replay_b.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(self.base_replay, replay_a)
        shutil.copyfile(self.base_replay, replay_b)
        out_a = self.root / "gen-a" / "insights.json"
        out_b = self.root / "gen-b" / "insights.json"
        cold_stdout = self._run(
            insights.main,
            ["--input", str(replay_a), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("insights")), 1)
        self.assertNotIn(str(out_a), cold_stdout)

        with mock.patch.object(
            insights, "generate_insights", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                insights.main,
                ["--input", str(replay_b), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("insights")), 1)
        self.assertEqual(stat.S_IMODE(out_b.stat().st_mode), 0o600)

    def test_discovery_reused_across_input_and_destination_paths(self) -> None:
        export_b = self.root / "gen-b-export"
        shutil.copytree(self.base_export, export_b)
        out_a = self.root / "gen-a" / "discovery.json"
        out_b = self.root / "gen-b" / "discovery.json"
        cold_stdout = self._run(
            discovery.main,
            ["--input", str(self.base_export), "--output", str(out_a)],
        )
        cold_bytes = out_a.read_bytes()
        self.assertEqual(len(self._entries("discovery")), 1)
        self.assertNotIn(str(out_a), cold_stdout)

        with mock.patch.object(
            discovery, "export_discovery", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                discovery.main,
                ["--input", str(export_b), "--output", str(out_b)],
            )
        self.assertEqual(out_b.read_bytes(), cold_bytes)
        self.assertEqual(warm_stdout, cold_stdout)
        self.assertEqual(len(self._entries("discovery")), 1)
        self.assertEqual(stat.S_IMODE(out_b.stat().st_mode), 0o600)

    def test_option_changes_still_separate_cache_entries(self) -> None:
        insights_a = self.root / "lib-a" / "library_insights.json"
        insights_b = self.root / "lib-b" / "library_insights.json"
        insights_c = self.root / "lib-c" / "library_insights.json"
        self._run(
            library_insights.main,
            ["--input", str(self.base_export), "--output", str(insights_a)],
        )
        self.assertEqual(len(self._entries("library_insights")), 1)
        self._run(
            library_insights.main,
            [
                "--input",
                str(self.base_export),
                "--output",
                str(insights_b),
                "--top-artists",
                "2",
            ],
        )
        self.assertEqual(len(self._entries("library_insights")), 2)
        with mock.patch.object(
            library_insights,
            "build_insights",
            side_effect=AssertionError("cache miss"),
        ):
            warm_stdout = self._run(
                library_insights.main,
                [
                    "--input",
                    str(self.base_export),
                    "--output",
                    str(insights_c),
                    "--top-artists",
                    "2",
                ],
            )
        self.assertEqual(insights_c.read_bytes(), insights_b.read_bytes())
        self.assertEqual(
            warm_stdout,
            library_insights.format_summary(
                json.loads(insights_b.read_text(encoding="utf-8")),
                str(insights_c),
            )
            + "\n",
        )
        self.assertEqual(len(self._entries("library_insights")), 2)

        discovery_outputs = [
            self.root / f"disc-{index}" / "discovery.json" for index in range(5)
        ]
        base_args = ["--input", str(self.base_export)]
        self._run(
            discovery.main,
            base_args + ["--output", str(discovery_outputs[0])],
        )
        self.assertEqual(len(self._entries("discovery")), 1)
        for index, option in enumerate(
            (["--neighbors", "2"], ["--dimensions", "8"], ["--seed", "1"]),
            start=1,
        ):
            self._run(
                discovery.main,
                base_args
                + ["--output", str(discovery_outputs[index])]
                + option,
            )
            self.assertEqual(len(self._entries("discovery")), index + 1)
        with mock.patch.object(
            discovery, "export_discovery", side_effect=AssertionError("cache miss")
        ):
            warm_stdout = self._run(
                discovery.main,
                base_args
                + ["--output", str(discovery_outputs[4]), "--neighbors", "2"],
            )
        self.assertEqual(
            discovery_outputs[4].read_bytes(),
            discovery_outputs[1].read_bytes(),
        )
        self.assertEqual(len(self._entries("discovery")), 4)
        self.assertNotIn(str(discovery_outputs[1]), warm_stdout)

    def test_source_content_change_invalidates_all_caches(self) -> None:
        gen_a = self.root / "gen-a"
        gen_b = self.root / "gen-b"
        cold_inputs = {
            "song_behavior": [
                "--input",
                str(self.base_export),
                "--output",
                str(gen_a / "song_behavior.json"),
            ],
            "topography": [
                "--input",
                str(self.base_export),
                "--output",
                str(gen_a / "topography.json"),
            ],
            "library_insights": [
                "--input",
                str(self.base_export),
                "--output",
                str(gen_a / "library_insights.json"),
            ],
            "insights": [
                "--input",
                str(self.base_replay),
                "--output",
                str(gen_a / "insights.json"),
            ],
            "discovery": [
                "--input",
                str(self.base_export),
                "--output",
                str(gen_a / "discovery.json"),
            ],
        }
        modules = {
            "song_behavior": (song_behavior.main, song_behavior, "export_behavior"),
            "topography": (topography.main, topography, "build_export"),
            "library_insights": (
                library_insights.main,
                library_insights,
                "build_insights",
            ),
            "insights": (insights.main, insights, "generate_insights"),
            "discovery": (discovery.main, discovery, "export_discovery"),
        }
        outputs = {
            "song_behavior": gen_a / "song_behavior.json",
            "topography": gen_a / "topography.json",
            "library_insights": gen_a / "library_insights.json",
            "insights": gen_a / "insights.json",
            "discovery": gen_a / "discovery.json",
        }
        for component, argv in cold_inputs.items():
            self._run(modules[component][0], argv)
            self.assertEqual(len(self._entries(component)), 1)

        changed_export = self.root / "changed-export"
        shutil.copytree(self.base_export, changed_export)
        append_play_activity_row(changed_export)
        changed_replay = self.root / "changed-replay.json"
        write_replay_archive(changed_replay, artist_name="Changed Artist")

        changed_inputs = {
            "song_behavior": [
                "--input",
                str(changed_export),
                "--output",
                str(gen_b / "song_behavior.json"),
            ],
            "topography": [
                "--input",
                str(changed_export),
                "--output",
                str(gen_b / "topography.json"),
            ],
            "library_insights": [
                "--input",
                str(changed_export),
                "--output",
                str(gen_b / "library_insights.json"),
            ],
            "insights": [
                "--input",
                str(changed_replay),
                "--output",
                str(gen_b / "insights.json"),
            ],
            "discovery": [
                "--input",
                str(changed_export),
                "--output",
                str(gen_b / "discovery.json"),
            ],
        }
        changed_outputs = {
            "song_behavior": gen_b / "song_behavior.json",
            "topography": gen_b / "topography.json",
            "library_insights": gen_b / "library_insights.json",
            "insights": gen_b / "insights.json",
            "discovery": gen_b / "discovery.json",
        }
        patchers = [
            mock.patch.object(
                module, function, wraps=getattr(module, function)
            )
            for _main, module, function in modules.values()
        ]
        mocks = [patcher.start() for patcher in patchers]
        try:
            for component, argv in changed_inputs.items():
                self._run(modules[component][0], argv)
        finally:
            for patcher in reversed(patchers):
                patcher.stop()
        for compute in mocks:
            compute.assert_called_once()
        for component in modules:
            self.assertEqual(len(self._entries(component)), 2)
        for component in (
            "song_behavior",
            "topography",
            "library_insights",
            "insights",
        ):
            self.assertNotEqual(
                changed_outputs[component].read_bytes(),
                outputs[component].read_bytes(),
            )

    def test_disabled_cache_recomputes_all_stages(self) -> None:
        cases = [
            (
                "song_behavior",
                song_behavior.main,
                song_behavior,
                "export_behavior",
                [
                    "--input",
                    str(self.base_export),
                ],
            ),
            (
                "topography",
                topography.main,
                topography,
                "build_export",
                [
                    "--input",
                    str(self.base_export),
                ],
            ),
            (
                "library_insights",
                library_insights.main,
                library_insights,
                "build_insights",
                [
                    "--input",
                    str(self.base_export),
                ],
            ),
            (
                "insights",
                insights.main,
                insights,
                "generate_insights",
                [
                    "--input",
                    str(self.base_replay),
                ],
            ),
            (
                "discovery",
                discovery.main,
                discovery,
                "export_discovery",
                [
                    "--input",
                    str(self.base_export),
                ],
            ),
        ]
        for component, main, module, function, base_args in cases:
            out_a = self.root / f"{component}-a" / f"{component}.json"
            out_b = self.root / f"{component}-b" / f"{component}.json"
            self._run(main, base_args + ["--output", str(out_a)])
            self.assertEqual(len(self._entries(component)), 1)
            with mock.patch.dict(
                os.environ, {export_cache.ENV_CACHE: "off"}, clear=False
            ), mock.patch.object(
                module, function, wraps=getattr(module, function)
            ) as compute:
                self._run(main, base_args + ["--output", str(out_b)])
            compute.assert_called_once()
            if component != "discovery":
                self.assertEqual(out_b.read_bytes(), out_a.read_bytes())
            else:
                # Fresh SVD fits on this vocabulary can vary slightly; the
                # contract here is that disabling the cache recomputes.
                self.assertEqual(
                    json.loads(out_b.read_text(encoding="utf-8"))["schemaVersion"],
                    1,
                )
            self.assertEqual(len(self._entries(component)), 1)


if __name__ == "__main__":
    unittest.main()
