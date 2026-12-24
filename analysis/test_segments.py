#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/segments.py (no personal data)."""

from __future__ import annotations

import contextlib
import csv
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import segments  # noqa: E402

FIELDS = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "Event End Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "End Reason Type",
    "Device Identifier",
    "Device Type",
    "Transition Type",
    "User's Transition Type",
]


def make_row(
    *,
    start: str = "2025-01-01T00:00:00Z",
    end: str = "",
    offset: str = "3600",
    play_ms: str = "3600000",
    media_ms: str = "3000000",
    reason: str = "NATURAL_END_OF_TRACK",
    device_id: str = "devA",
    device_type: str = "IPHONE",
    transition: str = "",
    user_transition: str = "",
    event_type: str = "PLAY_END",
    media_type: str = "AUDIO",
) -> dict[str, str]:
    return {
        "Event Type": event_type,
        "Media Type": media_type,
        "Event Start Timestamp": start,
        "Event End Timestamp": end,
        "UTC Offset In Seconds": offset,
        "Play Duration Milliseconds": play_ms,
        "Media Duration In Milliseconds": media_ms,
        "End Reason Type": reason,
        "Device Identifier": device_id,
        "Device Type": device_type,
        "Transition Type": transition,
        "User's Transition Type": user_transition,
    }


def write_fixture(directory: str, rows: list[dict[str, str]]) -> Path:
    path = Path(directory) / "Apple Music Play Activity.csv"
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    return path


class IntervalHelpersTest(unittest.TestCase):
    def test_overlapping_intervals_merge_and_report_overlap(self) -> None:
        intervals = [(0, 1000), (500, 1500), (2000, 3000)]
        self.assertEqual(segments.merge_intervals(intervals), [(0, 1500), (2000, 3000)])
        self.assertEqual(segments.recorded_ms(intervals), 3000)
        self.assertEqual(segments.union_ms(intervals), 2500)
        self.assertEqual(segments.overlap_ms(intervals), 500)
        self.assertEqual(segments.coverage_gaps(segments.merge_intervals(intervals)), [500])

    def test_touching_intervals_merge_without_overlap(self) -> None:
        intervals = [(0, 1000), (1000, 2000)]
        self.assertEqual(segments.merge_intervals(intervals), [(0, 2000)])
        self.assertEqual(segments.union_ms(intervals), 2000)
        self.assertEqual(segments.overlap_ms(intervals), 0)
        self.assertEqual(segments.coverage_gaps(segments.merge_intervals(intervals)), [])

    def test_zero_and_negative_intervals_ignored(self) -> None:
        self.assertIsNone(segments.make_interval(100, 0))
        self.assertIsNone(segments.make_interval(100, -5))
        self.assertEqual(segments.make_interval(100, 50), (100, 150))
        self.assertEqual(segments.merge_intervals([(0, 0), (10, 5), (20, 30)]), [(20, 30)])

    def test_invalid_duration_classes_are_rejected(self) -> None:
        for raw in ("", None, "0", "-1", "1.5", "NaN", "inf", "abc"):
            self.assertIsNone(segments.valid_duration_ms(raw), raw)
        self.assertEqual(segments.valid_duration_ms(" 1234 "), 1234)

    def test_local_hour_respects_signed_offsets(self) -> None:
        utc_ms = segments.utc_datetime_to_ms(segments.datetime(2025, 1, 1, 0, 0, 0))
        self.assertEqual(segments.local_hour_from_ms(utc_ms, 3600), 1)
        self.assertEqual(segments.local_hour_from_ms(utc_ms, -5 * 3600), 19)
        self.assertEqual(segments.local_hour_from_ms(utc_ms, 5 * 3600 + 1800), 5)
        self.assertEqual(segments.local_hour_from_ms(utc_ms, 14 * 3600), 14)

    def test_split_chunks_boundaries_are_half_open(self) -> None:
        hour = segments.HOUR_MS
        minute = 60_000
        base = segments.utc_datetime_to_ms(segments.datetime(2025, 1, 1, 0, 0, 0))
        # Ending exactly on an hour boundary stays in the starting hour.
        self.assertEqual(segments.split_local_hour_chunks(base, hour, 0), [(0, hour)])
        self.assertEqual(
            segments.split_local_hour_chunks(base, hour, 3600), [(1, hour)]
        )
        # A span ending at local midnight does not touch hour 0 of the next day.
        start_23 = base + 23 * hour
        self.assertEqual(
            segments.split_local_hour_chunks(start_23, hour, 0), [(23, hour)]
        )
        # Crossing local midnight splits according to half-open hour buckets.
        start_2230 = base + 22 * hour + 30 * minute
        self.assertEqual(
            segments.split_local_hour_chunks(start_2230, 2 * hour, 0),
            [(22, 30 * minute), (23, hour), (0, 30 * minute)],
        )
        # Offsets with minutes shift the local boundary without losing duration.
        utc_1830 = base + 18 * hour + 30 * minute
        self.assertEqual(
            segments.split_local_hour_chunks(utc_1830, hour, 5 * 3600 + 1800),
            [(0, hour)],
        )
        # Negative offsets and an event crossing local midnight.
        start_utc_0300 = base + 3 * hour
        self.assertEqual(
            segments.split_local_hour_chunks(start_utc_0300, 2 * hour, -5 * 3600),
            [(22, hour), (23, hour)],
        )

    def test_split_multi_day_conserves_duration(self) -> None:
        hour = segments.HOUR_MS
        base = segments.utc_datetime_to_ms(segments.datetime(2025, 1, 1, 0, 0, 0))
        chunks = segments.split_local_hour_chunks(base, 25 * hour, 0)
        self.assertEqual(sum(ms for _, ms in chunks), 25 * hour)
        by_hour = {hour_index: 0 for hour_index in range(24)}
        for hour_index, ms in chunks:
            by_hour[hour_index] += ms
        self.assertEqual(by_hour[0], 2 * hour)
        for hour_index in range(1, 24):
            self.assertEqual(by_hour[hour_index], hour)
        self.assertEqual(len(chunks), 25)
        self.assertEqual(segments.split_local_hour_chunks(base, 0, 0), [])
        self.assertEqual(segments.split_local_hour_chunks(base, -1000, 0), [])

    def test_gap_summary_thresholds(self) -> None:
        day = segments.DAY_MS
        gaps = [day, 2 * day, 8 * day, 31 * day]
        summary = segments.summarize_gaps(gaps)
        self.assertEqual(summary["gap_count"], 4)
        self.assertEqual(summary["gap_total_ms"], sum(gaps))
        self.assertEqual(summary["gap_max_ms"], 31 * day)
        self.assertEqual(summary["gaps_over_24h"], 3)
        self.assertEqual(summary["gaps_over_7d"], 2)
        self.assertEqual(summary["gaps_over_30d"], 1)


class AnalyzeSyntheticTest(unittest.TestCase):
    def build_rows(self) -> list[dict[str, str]]:
        return [
            make_row(
                start="2025-01-01T00:00:00Z",
                end="2025-01-01T01:00:00Z",
                offset="3600",
                play_ms="3600000",
                media_ms="3000000",
                reason="NATURAL_END_OF_TRACK",
                device_id="devA",
            ),
            make_row(
                start="2025-01-01T00:30:00Z",
                end="2025-01-01T00:40:00Z",
                offset="3600",
                play_ms="600000",
                media_ms="600000",
                reason="NATURAL_END_OF_TRACK",
                device_id="devA",
                transition="Legacy Crossfade",
            ),
            make_row(
                start="2025-01-01T01:00:00Z",
                end="2025-01-01T01:10:00Z",
                offset="3600",
                play_ms="600000",
                media_ms="300000",
                reason="MANUALLY_SELECTED_PLAYBACK_OF_A_DIFF_ITEM",
                device_id="devB",
                transition="Legacy Crossfade",
            ),
            make_row(
                start="2025-01-01T01:05:00Z",
                end="2025-01-01T01:10:00Z",
                offset="3600",
                play_ms="300000",
                media_ms="100000",
                reason="SCRUB_BEGIN",
                device_id="devA",
            ),
            make_row(
                start="2025-01-03T00:00:00Z",
                end="2025-01-04T01:00:00Z",
                offset="0",
                play_ms="90000000",
                media_ms="1000",
                reason="PLAYBACK_MANUALLY_PAUSED",
                device_id="devB",
            ),
            # Invalid duration classes: none enter baseline or events.
            make_row(play_ms="0"),
            make_row(play_ms="-100"),
            make_row(play_ms=""),
            make_row(play_ms="1.5"),
            make_row(play_ms="NaN"),
            make_row(play_ms="abc"),
            # Invalid offset: positive duration counts in baseline but not intervals.
            make_row(start="2025-01-05T00:00:00Z", offset="bad", play_ms="120000"),
            # Ignored event/media types.
            make_row(start="2025-01-05T01:00:00Z", play_ms="600000", event_type="PLAY_START"),
            make_row(start="2025-01-05T01:00:00Z", play_ms="600000", media_type="VIDEO"),
            make_row(start="2025-01-05T01:00:00Z", play_ms="600000", event_type="PLAY_END", media_type="VIDEO"),
        ]

    def test_end_to_end_aggregates(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = write_fixture(directory, self.build_rows())
            result = segments.analyze_csv(path)

        inp = result["input"]
        self.assertEqual(inp["rows_scanned"], 15)
        self.assertEqual(inp["audio_play_end_rows"], 12)
        self.assertEqual(inp["positive_rows"], 6)
        self.assertEqual(inp["positive_sum_ms"], 95_220_000)
        self.assertEqual(inp["invalid_time_rows"], 1)
        self.assertEqual(inp["invalid_time_ms"], 120_000)
        self.assertEqual(
            inp["duration_buckets"],
            {
                "positive_integer": 6,
                "zero": 1,
                "negative": 1,
                "missing": 1,
                "non_integer": 1,
                "non_finite": 1,
                "non_numeric": 1,
            },
        )
        self.assertEqual(inp["end_timestamp_status"], {"exact_match": 5})
        self.assertAlmostEqual(inp["end_timestamp_mean_abs_diff_ms"], 0.0)

        overall = result["overall"]
        self.assertEqual(overall["events"], 5)
        self.assertEqual(overall["recorded_ms"], 95_100_000)
        self.assertEqual(overall["union_ms"], 94_200_000)
        self.assertEqual(overall["overlap_ms"], 900_000)
        # Touching r1/r3 merge into one global block; r2/r4 are inside it.
        self.assertEqual(overall["gap_count"], 1)
        self.assertEqual(overall["gap_max_ms"], 168_600_000)
        self.assertEqual(overall["gaps_over_24h"], 1)

        # Per-device aliases hide raw identifiers; devB has more recorded time.
        aliases = {d["alias"]: d for d in result["devices"]}
        self.assertEqual(len(aliases), 2)
        self.assertEqual(aliases["D01"]["recorded_ms"], 90_600_000)
        self.assertEqual(aliases["D01"]["union_ms"], 90_600_000)
        self.assertEqual(aliases["D02"]["recorded_ms"], 4_500_000)
        self.assertEqual(aliases["D02"]["union_ms"], 3_900_000)
        self.assertEqual(aliases["D02"]["overlap_ms"], 600_000)
        self.assertEqual(result["sum_device_union_ms"], 94_500_000)
        self.assertEqual(result["cross_device_overlap_ms"], 300_000)
        self.assertNotIn("devA", repr(result))
        self.assertNotIn("devB", repr(result))

        self.assertEqual(result["gt24"]["events"], 1)
        self.assertEqual(result["gt24"]["recorded_ms"], 90_000_000)
        self.assertEqual(result["gt24"]["overlap_ms_with_others"], 0)
        self.assertEqual(result["scrub"]["events"], 1)
        self.assertEqual(result["scrub"]["recorded_ms"], 300_000)

        self.assertEqual(result["sensitivity"]["all_events"]["union_ms"], 94_200_000)
        self.assertEqual(result["sensitivity"]["exclude_over_24h"]["union_ms"], 4_200_000)
        self.assertEqual(result["sensitivity"]["exclude_scrub"]["overlap_ms"], 600_000)
        self.assertEqual(
            result["sensitivity"]["exclude_scrub_and_over_24h"]["union_ms"], 4_200_000
        )

        over = result["overruns"]
        self.assertEqual(over["events"], 4)
        self.assertEqual(over["excess_ms"], 91_099_000)
        self.assertEqual(over["crossfade_events"], 1)
        self.assertEqual(over["crossfade_excess_ms"], 300_000)
        self.assertEqual(over["ordinary_events"], 3)
        self.assertEqual(over["ordinary_excess_ms"], 90_799_000)
        self.assertEqual(result["crossfade"]["marked_totals"]["events"], 2)
        self.assertEqual(result["crossfade"]["marked_totals"]["recorded_ms"], 1_200_000)

        sve = result["start_vs_end_hour"]
        self.assertEqual(sve["shifted_rows"], 2)
        self.assertEqual(sve["shifted_ms"], 93_600_000)
        self.assertEqual(sve["start_hour_events"][0], 1)
        self.assertEqual(sve["start_hour_events"][1], 2)
        self.assertEqual(sve["start_hour_events"][2], 2)
        self.assertEqual(sve["peak_start_hour"], 0)
        self.assertEqual(sve["peak_end_hour"], 1)
        self.assertEqual(sve["peak_split_hour"], 1)
        self.assertEqual(
            sve["split_hour_ms"][:3], [7_200_000, 7_800_000, 4_500_000]
        )
        for hour in range(3, 24):
            self.assertEqual(sve["split_hour_ms"][hour], 3_600_000)
        self.assertEqual(sum(sve["split_hour_ms"]), 95_100_000)
        self.assertEqual(sve["raw_split_conservation"]["delta_ms"], 0)
        # Excluding the single 25 h event leaves the four short events.
        self.assertEqual(sum(sve["trimmed_start_hour_ms"]), 5_100_000)
        self.assertEqual(sum(sve["trimmed_end_hour_ms"]), 5_100_000)
        self.assertEqual(sum(sve["trimmed_split_hour_ms"]), 5_100_000)
        self.assertEqual(
            sve["trimmed_split_hour_ms"][:3], [0, 4_200_000, 900_000]
        )
        self.assertEqual(sve["trimmed_peak_start_hour"], 1)
        self.assertEqual(sve["trimmed_peak_end_hour"], 2)
        self.assertEqual(sve["trimmed_peak_split_hour"], 1)
        self.assertEqual(sve["trimmed_split_conservation"]["recorded_ms"], 5_100_000)
        self.assertEqual(sve["trimmed_split_conservation"]["delta_ms"], 0)

        markdown = segments.render_markdown(result)
        self.assertIn("Preliminary segment data-quality check", markdown)
        self.assertIn("D01", markdown)
        self.assertNotIn("devA", markdown)
        self.assertNotIn("devB", markdown)

    def test_blank_device_identifier_is_named_group(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = write_fixture(
                directory,
                [
                    make_row(
                        start="2025-02-01T00:00:00Z",
                        end="2025-02-01T00:10:00Z",
                        offset="0",
                        play_ms="600000",
                        media_ms="600000",
                        device_id="",
                        device_type="",
                    )
                ],
            )
            result = segments.analyze_csv(path)
        self.assertEqual(len(result["devices"]), 1)
        self.assertTrue(result["devices"][0]["missing_identifier"])
        self.assertIn("UNKNOWN", result["devices"][0]["types"])
        self.assertEqual(result["devices"][0]["alias"], "D01")

    def test_cli_prints_aggregates_only_and_writes_report(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = write_fixture(directory, self.build_rows())
            out = Path(directory) / "private" / "segments.md"
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                code = segments.main(["--input", str(path), "--output", str(out)])
            self.assertEqual(code, 0)
            self.assertTrue(out.is_file())
            printed = stdout.getvalue()
            self.assertIn("segments: events=5", printed)
            self.assertNotIn("devA", printed)
            self.assertNotIn("devB", printed)
            self.assertNotIn("Synthetic", printed)
            self.assertIn("Preliminary segment data-quality check", out.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
