#!/usr/bin/env python3

from __future__ import annotations

import csv
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.eligibility import (  # noqa: E402
    AUDIO_PLAY_END, NON_AUDIO_PLAY_END, OTHER_EVENT,
    classify_play_activity_row, is_audio_play_end,
)
from amstats.ingestion import library  # noqa: E402
from amstats.metrics import topography  # noqa: E402
from amstats.reports import dashboard  # noqa: E402

HEADER = [
    "Event Type", "Media Type", "Event Start Timestamp", "Event End Timestamp",
    "UTC Offset In Seconds", "Play Duration Milliseconds", "Source Type",
    "Device Type", "Device OS Name", "Client Platform",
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


def write_rows(path: Path, rows: list[dict[str, str]]) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=HEADER)
        writer.writeheader()
        writer.writerows(rows)


def mixed_activity_rows() -> list[dict[str, str]]:
    return [
        make_row(duration="60000", device_type="IPHONE"),
        make_row(
            start="2024-01-02T03:00:00Z", offset="-14400",
            duration="42000", device_type="MACINTOSH",
        ),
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
            write_rows(csv_path, mixed_activity_rows())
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


class SyntheticParityTests(unittest.TestCase):
    def test_synthetic_eligibility_parity_with_dashboard(self) -> None:
        rows = [
            make_row(start="2024-03-01T12:00:00Z", duration="60000"),
            make_row(start="2024-03-01T13:00:00Z", duration="1000.0"),
            make_row(start="2024-03-01T14:00:00Z", offset="abc", duration="2000"),
            make_row(start="2024-03-01T15:00:00Z", offset="50401", duration="3000"),
            make_row(start="2024-03-01T16:00:00Z", offset="", duration="4000"),
            make_row(start="2024-03-01T17:00:00Z", duration="1500.5"),
            make_row(start="", duration="5000"),
            make_row(start="2024-03-01T19:00:00", duration="7000"),
        ]
        end_only = make_row(start="", duration="6000")
        end_only["Event End Timestamp"] = "2024-03-01T18:00:00Z"
        rows.append(end_only)
        expected_valid = [
            row for row in rows
            if library.parse_duration_ms(row["Play Duration Milliseconds"])[0] is not None
            and dashboard.parse_local_event_start(
                row["Event Start Timestamp"], row["UTC Offset In Seconds"]
            )[0] is not None
        ]
        self.assertEqual(len(expected_valid), 2)
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = Path(tmp) / "activity.csv"
            write_rows(csv_path, rows)
            payload = topography.build_export(csv_path)
        self.assertEqual(payload["totalRowsRead"], len(rows))
        self.assertEqual(payload["validRows"], len(expected_valid))
        self.assertEqual(payload["totalMs"], 61000)
        self.assertEqual(payload["byHour"][12], 60000)
        self.assertEqual(payload["byHour"][13], 1000)
        self.assertEqual(sum(payload["byHour"]), 61000)
        self.assertEqual(payload["throughDate"], "2024-03-01")

    def test_main_writes_private_atomic_json(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            csv_path = root / "activity.csv"
            write_rows(csv_path, [make_row(duration="1000")])
            output_path = root / "nested" / "topography.json"
            self.assertEqual(
                topography.main(["--input", str(csv_path), "--output", str(output_path)]),
                0,
            )
            self.assertEqual(output_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(output_path.parent.stat().st_mode & 0o777, 0o700)
            payload = json.loads(output_path.read_text(encoding="utf-8"))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["totalMs"], 1000)

    def test_missing_required_headers_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = Path(tmp) / "bad.csv"
            csv_path.write_text("WrongColumn\nfoo\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                topography.build_export(csv_path)


if __name__ == "__main__":
    unittest.main()
