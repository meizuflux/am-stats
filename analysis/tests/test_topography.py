#!/usr/bin/env python3
"""Focused tests for topography AUDIO PLAY_END eligibility and aggregates."""

from __future__ import annotations

import csv
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.eligibility import (  # noqa: E402
    AUDIO_PLAY_END, NON_AUDIO_PLAY_END, OTHER_EVENT,
    classify_play_activity_row, is_audio_play_end,
)
from amstats.metrics import topography  # noqa: E402

HEADER = [
    "Event Type", "Media Type", "Event Start Timestamp", "UTC Offset In Seconds",
    "Play Duration Milliseconds", "Source Type", "Device Type",
    "Device OS Name", "Client Platform",
]


def make_row(
    *,
    event: str = "PLAY_END",
    media: str = "AUDIO",
    start: str = "2024-01-01T12:00:00Z",
    offset: str = "0",
    duration: str = "60000",
    source_type: str = "",
    device_type: str = "",
) -> dict[str, str]:
    return {
        "Event Type": event, "Media Type": media, "Event Start Timestamp": start,
        "UTC Offset In Seconds": offset, "Play Duration Milliseconds": duration,
        "Source Type": source_type, "Device Type": device_type,
        "Device OS Name": "", "Client Platform": "",
    }


def mixed_activity_rows() -> list[dict[str, str]]:
    return [
        # Monday 12:00 local, iPhone.
        make_row(duration="60000", device_type="IPHONE"),
        # Tuesday 03:00 UTC offset -4h -> Monday 23:00 local, Mac.
        make_row(
            start="2024-01-02T03:00:00Z", offset="-14400",
            duration="42000", device_type="MACINTOSH",
        ),
        # Tuesday 12:00 local, Web source.
        make_row(start="2024-01-02T12:00:00Z", duration="30000", source_type="WEB_APP"),
        # Lyric, video and non-PLAY_END rows are never eligible.
        make_row(
            event="LYRIC_DISPLAY", start="2030-01-01T01:00:00Z",
            duration="999999", device_type="IPHONE",
        ),
        make_row(
            media="VIDEO", start="2030-01-02T02:00:00Z",
            duration="888888", device_type="IPAD",
        ),
        make_row(
            event="PLAY_START", start="2030-01-03T03:00:00Z",
            duration="777777", device_type="IPAD",
        ),
        # Eligible AUDIO PLAY_END rows still require positive duration and date.
        make_row(start="2031-01-01T00:00:00Z", duration="0", device_type="IPHONE"),
        make_row(start="2031-01-01T00:00:00Z", duration="abc", device_type="IPHONE"),
        make_row(start="", duration="5000", device_type="IPHONE"),
        make_row(start="not-a-date", duration="5000", device_type="IPHONE"),
    ]


class EligibilityHelperTests(unittest.TestCase):
    def test_audio_play_end_classification(self) -> None:
        self.assertEqual(classify_play_activity_row("PLAY_END", "AUDIO"), AUDIO_PLAY_END)
        self.assertTrue(is_audio_play_end(" PLAY_END ", "AUDIO "))
        self.assertEqual(
            classify_play_activity_row("PLAY_END", "VIDEO"), NON_AUDIO_PLAY_END
        )
        self.assertFalse(is_audio_play_end("PLAY_END", "VIDEO"))
        self.assertEqual(
            classify_play_activity_row("LYRIC_DISPLAY", "AUDIO"), OTHER_EVENT
        )
        self.assertEqual(classify_play_activity_row(None, None), OTHER_EVENT)
        self.assertFalse(is_audio_play_end("play_end", "AUDIO"))


class TopographyEligibilityTests(unittest.TestCase):
    def test_mixed_lyric_video_music_fixture(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = Path(tmp) / "activity.csv"
            with open(csv_path, "w", encoding="utf-8", newline="") as handle:
                writer = csv.DictWriter(handle, fieldnames=HEADER)
                writer.writeheader()
                writer.writerows(mixed_activity_rows())
            payload = topography.build_export(csv_path)

        self.assertEqual(payload["totalRowsRead"], 10)
        self.assertEqual(payload["validRows"], 3)
        self.assertEqual(payload["totalMs"], 132000)
        self.assertEqual(payload["throughDate"], "2024-01-02")
        expected_by_hour = [0] * 24
        expected_by_hour[12] = 90000
        expected_by_hour[23] = 42000
        self.assertEqual(payload["byHour"], expected_by_hour)
        self.assertEqual(payload["byWeekday"], [102000, 30000, 0, 0, 0, 0, 0])
        self.assertEqual(payload["byWeekdayHour"][0][12], 60000)
        self.assertEqual(payload["byWeekdayHour"][0][23], 42000)
        self.assertEqual(payload["byWeekdayHour"][1][12], 30000)
        self.assertEqual(payload["byMonthHour"][0][12], 90000)
        self.assertEqual(payload["byMonthHour"][0][23], 42000)
        self.assertEqual(list(payload["byYear"]), ["2024"])
        self.assertEqual(payload["byYear"]["2024"]["totalMs"], 132000)

        streaks = payload["streaks"]
        self.assertEqual(streaks["activeDays"], 2)
        self.assertEqual(streaks["currentStreak"], 2)
        self.assertEqual(streaks["longestStreak"], 2)
        self.assertEqual(streaks["longestStreakStart"], "2024-01-01")
        self.assertEqual(streaks["longestStreakEnd"], "2024-01-02")

        environment = payload["environment"]
        self.assertEqual(
            [entry["label"] for entry in environment], ["iPhone", "Mac", "Web"]
        )
        self.assertEqual([entry["ms"] for entry in environment], [60000, 42000, 30000])
        for entry, ms in zip(environment, (60000, 42000, 30000)):
            self.assertAlmostEqual(entry["share"], ms / 132000)
        self.assertEqual(
            payload["peaks"],
            {
                "peakHour": 12, "peakWeekday": 0, "peakMonth": 0,
                "peakMonthHour": {"month": 0, "hour": 12, "ms": 90000},
            },
        )


if __name__ == "__main__":
    unittest.main()
