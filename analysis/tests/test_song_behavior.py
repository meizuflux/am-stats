#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/song_behavior.py (no private data)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.metrics import song_behavior  # noqa: E402

DAILY_FIELDS = [
    "Track Identifier", "Media type", "Date Played", "Hours",
    "Play Duration Milliseconds", "End Reason Type", "Play Count",
    "Skip Count", "Track Description",
]
PLAY_FIELDS = [
    "Event Type", "Media Type", "Event Start Timestamp", "UTC Offset In Seconds",
    "Play Duration Milliseconds", "Media Duration In Milliseconds",
    "End Reason Type", "Repeat Play", "Song Name", "Album Name",
]


def daily_row(**overrides: str) -> dict[str, str]:
    base = {
        "Track Identifier": "t1",
        "Media type": "AUDIO",
        "Date Played": "20240101",
        "Hours": "8, 9",
        "Play Duration Milliseconds": "180000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Play Count": "1",
        "Skip Count": "0",
        "Track Description": "Alpha - Song One",
    }
    base.update(overrides)
    return base


def play_row(**overrides: str) -> dict[str, str]:
    base = {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Event Start Timestamp": "2024-01-01T12:00:00Z",
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": "180000",
        "Media Duration In Milliseconds": "200000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Repeat Play": "true",
        "Song Name": "Song One",
        "Album Name": "Album One",
    }
    base.update(overrides)
    return base


def write_csv(path: Path, fields: list[str], rows: list[dict[str, str]]) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)
    return path


class SongBehaviorTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def fixture(self, daily: list[dict[str, str]], play: list[dict[str, str]] | None = None):
        export = self.root / "export"
        write_csv(export / "Apple Music Activity" / song_behavior.CSV_NAME, DAILY_FIELDS, daily)
        if play is not None:
            write_csv(export / "Apple Music Activity" / song_behavior.PLAY_ACTIVITY_NAME, PLAY_FIELDS, play)
        return export

    def test_summary_heatmap_hours_and_play_activity_matching(self) -> None:
        daily = [
            daily_row(**{"Date Played": "20231231", "Play Count": "2", "Skip Count": "1", "Hours": "8, 9"}),
            daily_row(**{"Date Played": "20240101", "Play Count": "12", "Skip Count": "4", "Hours": "9, 23"}),
            daily_row(**{"Date Played": "20240201", "Play Count": "10", "Skip Count": "1", "Hours": "8"}),
            daily_row(**{"Track Identifier": "t2", "Track Description": "Beta - Song Two", "Date Played": "20240101", "Play Count": "3", "Skip Count": "0", "Hours": ""}),
            daily_row(**{"Track Identifier": "t3", "Track Description": "Unsplit Label", "Date Played": "20240101", "Play Count": "1", "Skip Count": "0"}),
            daily_row(**{"Track Identifier": "t9", "Track Description": "Apple Music 1", "Play Count": "5"}),
            daily_row(**{"Track Identifier": "t8", "Media type": "VIDEO"}),
            daily_row(**{"Track Identifier": "t7", "Date Played": "20240230"}),
        ]
        play = [
            play_row(**{"Event Start Timestamp": f"2024-01-01T12:{minute:02d}:00Z", "Repeat Play": "true" if minute % 2 == 0 else "false"})
            for minute in range(12)
        ] + [
            play_row(**{"End Reason Type": "TRACK_SKIPPED_BACKWARDS", "Repeat Play": "false"}),
        ]
        export = self.fixture(daily, play)
        payload, stats = song_behavior.build_behavior(export)

        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["through"], "2024-02-01")
        self.assertTrue(payload["playActivity"]["available"])
        self.assertIn("definitions", payload)
        by_id = {song["id"]: song for song in payload["songs"]}
        self.assertEqual(set(by_id), {"t1", "t2", "t3"})
        one = by_id["t1"]
        summary = one["summary"]
        self.assertEqual(summary["totalPlays"], 24)
        self.assertEqual(summary["totalSkips"], 6)
        self.assertEqual(summary["attempts"], 30)
        self.assertAlmostEqual(summary["skipRate"], 0.2)
        self.assertEqual(summary["repeatPlays"], 1 + 11 + 9)
        self.assertEqual(summary["repeatDays"], 3)
        self.assertEqual(summary["activeDays"], 3)
        self.assertEqual(summary["firstDay"], "2023-12-31")
        self.assertEqual(summary["lastDay"], "2024-02-01")
        self.assertEqual(summary["naturalEndDays"], 3)
        self.assertEqual(summary["completionEvidenceDays"], 3)
        self.assertEqual(summary["naturalEndDayRate"], 1.0)
        self.assertEqual(summary["confidence"], "medium")
        self.assertEqual(summary["playActivity"]["segments"], 13)
        self.assertEqual(summary["playActivity"]["naturalEndSegments"], 12)
        self.assertEqual(summary["playActivity"]["skippedBackwardSegments"], 1)
        self.assertEqual(summary["playActivity"]["repeatPlaySegments"], 6)
        self.assertAlmostEqual(summary["playActivity"]["averageListenShare"], 0.9)
        self.assertEqual([cell["month"] for cell in one["months"]], ["2023-12", "2024-01", "2024-02"])
        self.assertEqual(one["months"][1]["repeatPlays"], 11)
        self.assertEqual(one["months"][1]["plays"], 12)
        self.assertEqual(one["hours"], {"8": 2, "9": 2, "23": 1})
        self.assertNotIn("hours", by_id["t2"])
        # Unsplit description still gets Daily Tracks behavior but no inferred artist.
        self.assertEqual(by_id["t3"]["summary"]["totalPlays"], 1)
        self.assertIsNone(by_id["t3"]["summary"]["playActivity"])
        # Outlier categories are populated deterministically with sample sizes.
        self.assertEqual(len(payload["outliers"]["mostSkipped"]), 1)
        self.assertEqual(payload["outliers"]["mostSkipped"][0]["attempts"], 30)
        self.assertEqual(len(payload["outliers"]["mostReplayed"]), 1)
        self.assertEqual(payload["outliers"]["heldToEnd"][0]["segments"], 13)
        self.assertEqual(payload["outliers"]["skipBacks"], [])
        self.assertEqual(stats["songs"], 3)
        self.assertEqual(stats["songsWithRepeats"], 2)

    def test_average_listen_share_uses_only_rows_with_media_duration(self) -> None:
        daily = [daily_row(**{"Play Count": "1"})]
        play = [
            play_row(**{"Play Duration Milliseconds": "180000", "Media Duration In Milliseconds": "200000"}),
            play_row(**{"Event Start Timestamp": "2024-01-01T12:05:00Z", "Play Duration Milliseconds": "500000", "Media Duration In Milliseconds": ""}),
            play_row(**{"Event Start Timestamp": "2024-01-01T12:10:00Z", "Play Duration Milliseconds": "400000", "Media Duration In Milliseconds": "0"}),
        ]
        export = self.fixture(daily, play)
        payload, _stats = song_behavior.build_behavior(export)
        activity = payload["songs"][0]["summary"]["playActivity"]
        self.assertEqual(activity["segments"], 3)
        self.assertAlmostEqual(activity["averageListenShare"], 0.9)
        self.assertLessEqual(activity["averageListenShare"], 1.0)

    def test_month_truncation_keeps_most_recent_months(self) -> None:
        daily = []
        for index in range(250):
            year = 2000 + index // 12
            month = index % 12 + 1
            daily.append(daily_row(**{"Date Played": f"{year:04d}{month:02d}01"}))
        export = self.fixture(daily, None)
        payload, stats = song_behavior.build_behavior(export)
        song = payload["songs"][0]
        self.assertTrue(song["monthsTruncated"])
        self.assertEqual(len(song["months"]), 240)
        self.assertEqual(song["months"][0]["month"], "2000-11")
        self.assertEqual(song["months"][-1]["month"], "2020-10")
        months = [cell["month"] for cell in song["months"]]
        self.assertEqual(months, sorted(months))
        self.assertNotIn("2000-01", months)
        self.assertEqual(stats["monthCells"], 240)
        self.assertEqual(song["summary"]["totalPlays"], 250)
        self.assertEqual(song["summary"]["activeDays"], 250)

    def test_active_days_and_end_reasons_count_distinct_song_days(self) -> None:
        daily = [
            daily_row(**{"Date Played": "20240101"}),
            daily_row(**{"Date Played": "20240101"}),
            daily_row(**{"Date Played": "20240102", "End Reason Type": "TRACK_SKIPPED_FORWARDS"}),
            daily_row(**{
                "Date Played": "20240103",
                "Play Count": "0",
                "Skip Count": "0",
                "Play Duration Milliseconds": "0",
                "End Reason Type": "",
            }),
        ]
        export = self.fixture(daily, None)
        payload, _stats = song_behavior.build_behavior(export)
        song = payload["songs"][0]
        summary = song["summary"]
        self.assertEqual(summary["activeDays"], 2)
        self.assertEqual(summary["naturalEndDays"], 1)
        self.assertEqual(summary["completionEvidenceDays"], 2)
        self.assertAlmostEqual(summary["naturalEndDayRate"], 0.5)
        self.assertEqual(song["months"][0]["naturalEndDays"], 1)

    def test_missing_play_activity_is_honest_and_thresholds_gate_outliers(self) -> None:
        daily = [
            daily_row(**{"Play Count": "4", "Skip Count": "2", "End Reason Type": ""}),
        ]
        export = self.fixture(daily, None)
        payload, stats = song_behavior.build_behavior(export)
        self.assertFalse(payload["playActivity"]["available"])
        self.assertEqual(payload["playActivity"]["unavailableReason"], "missing_file")
        song = payload["songs"][0]
        self.assertIsNone(song["summary"]["playActivity"])
        self.assertIsNone(song["summary"]["naturalEndDayRate"])
        self.assertEqual(song["summary"]["confidence"], "low")
        for category in ("mostSkipped", "mostReplayed", "heldToEnd", "skipBacks", "recentShifts"):
            self.assertEqual(payload["outliers"][category], [], category)
        self.assertEqual(stats["playActivityAvailable"], 0)

    def test_colliding_ids_and_cli_aggregate_only(self) -> None:
        daily = [
            daily_row(**{"Track Description": "Alpha - One"}),
            daily_row(**{"Track Description": "Beta - Two", "Play Count": "2"}),
            daily_row(**{"Track Identifier": "t2", "Track Description": "Gamma - Three", "Play Count": "1"}),
            daily_row(**{"Track Identifier": "", "Track Description": "Delta - Four"}),
        ]
        export = self.fixture(daily, [])
        out = self.root / "out" / "song_behavior.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = song_behavior.main(["--input", str(export), "--output", str(out)])
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        for sensitive in ("Alpha", "One", "Beta", "Two", "t1", "t2"):
            self.assertNotIn(sensitive, stdout.getvalue())
        payload = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual([song["id"] for song in payload["songs"]], ["t2"])
        self.assertIn("song_behavior:", stdout.getvalue())
        # Empty Daily Tracks fails cleanly without raw values.
        write_csv(export / "Apple Music Activity" / song_behavior.CSV_NAME, DAILY_FIELDS, [])
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            self.assertEqual(song_behavior.main(["--input", str(export), "--output", str(out)]), 1)
        self.assertIn("No included AUDIO", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
