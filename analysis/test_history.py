#!/usr/bin/env python3
"""Unit tests for analysis/history.py using synthetic, non-personal fixtures."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import history  # noqa: E402

HEADER = list(history.REQUIRED_COLUMNS) + [
    "Container Type",
    "Container Origin Type",
]


def make_row(
    *,
    event_id: str = "E1",
    event_type: str = "PLAY_END",
    media_type: str = "AUDIO",
    start: str = "2024-01-01T12:00:00.000Z",
    offset: str = "0",
    duration: str = "60000",
    reason: str = "NATURAL_END_OF_TRACK",
    song: str = "Song A",
    album: str = "Album A",
    media_duration: str = "60000",
    container_type: str = "PLAYLIST",
    container_origin_type: str = "USER_PLAYLIST",
) -> dict[str, str]:
    return {
        "Event Type": event_type,
        "Media Type": media_type,
        "Event Start Timestamp": start,
        "UTC Offset In Seconds": offset,
        "Play Duration Milliseconds": duration,
        "End Reason Type": reason,
        "Event ID": event_id,
        "Song Name": song,
        "Album Name": album,
        "Media Duration In Milliseconds": media_duration,
        "Container Type": container_type,
        "Container Origin Type": container_origin_type,
    }


def write_csv(path: Path, rows: list[dict[str, str]]) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=HEADER)
        writer.writeheader()
        writer.writerows(rows)


class HistoryTestBase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)
        self.csv_path = self.tmp_path / "activity.csv"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def analyze_rows(self, rows: list[dict[str, str]], top_n: int = 20) -> dict:
        write_csv(self.csv_path, rows)
        return history.analyze_csv(self.csv_path, top_n=top_n)


class DurationAndTimeTests(HistoryTestBase):
    def test_summarize_values_quantiles_and_empty(self) -> None:
        summary = history.summarize_values(range(1, 1001))
        self.assertEqual(summary["count"], 1000)
        self.assertEqual(summary["sum_ms"], 500500)
        self.assertEqual(summary["min_ms"], 1)
        self.assertEqual(summary["median_ms"], 500.5)
        self.assertEqual(summary["p90_ms"], 900)
        self.assertEqual(summary["p99_ms"], 990)
        self.assertEqual(summary["p999_ms"], 999)
        self.assertEqual(summary["max_ms"], 1000)
        empty = history.summarize_values([])
        self.assertEqual(empty["count"], 0)
        self.assertIsNone(empty["median_ms"])
        self.assertIsNone(empty["p999_ms"])

    def test_classify_duration_ms_edge_cases(self) -> None:
        cases = {
            None: ("missing", None),
            "": ("missing", None),
            "   ": ("missing", None),
            "0": ("zero", 0),
            "-1": ("negative", -1),
            "-165932": ("negative", -165932),
            "42": ("positive_integer", 42),
            "42.0": ("positive_integer", 42),
            "42.5": ("non_integer", None),
            "NaN": ("non_finite", None),
            "Infinity": ("non_finite", None),
            "-Infinity": ("non_finite", None),
            "abc": ("non_numeric", None),
            "100000000000000000000": ("positive_integer", 10**20),
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(history.classify_duration_ms(raw), expected)

    def test_parse_timestamp_offset_and_midnight_conversion(self) -> None:
        status, dt = history.parse_utc_timestamp("2024-01-01T02:00:00.000Z")
        self.assertEqual(status, "ok")
        self.assertEqual(dt, datetime(2024, 1, 1, 2, 0, 0))

        status, dt2 = history.parse_utc_timestamp("2024-01-01T02:00:00Z")
        self.assertEqual(status, "ok")
        self.assertEqual(dt2, dt)

        self.assertEqual(history.parse_utc_timestamp("")[0], "missing")
        self.assertEqual(history.parse_utc_timestamp("not-a-date")[0], "invalid")
        self.assertEqual(
            history.parse_utc_timestamp("2024-01-01T02:00:00")[0], "invalid"
        )

        self.assertEqual(history.classify_offset(""), ("missing", None))
        self.assertEqual(history.classify_offset("abc"), ("invalid", None))
        self.assertEqual(history.classify_offset("1.5"), ("invalid", None))
        self.assertEqual(history.classify_offset("-14400"), ("valid", -14400))
        self.assertEqual(history.classify_offset("50400"), ("valid", 50400))
        self.assertEqual(history.classify_offset("-50400"), ("valid", -50400))
        self.assertEqual(
            history.classify_offset("50401"), ("out_of_range", 50401)
        )

        # UTC Jan 1 02:00 with -04:00 is local Dec 31 22:00 (previous year/Sunday).
        local = history.to_local_datetime(dt, -14400)
        self.assertEqual(local, datetime(2023, 12, 31, 22, 0, 0))
        self.assertEqual(local.date().isoformat(), "2023-12-31")
        self.assertEqual(local.weekday(), 6)  # Sunday
        self.assertEqual(local.strftime("%A"), "Sunday")

        # UTC Dec 31 23:30 with +08:00 crosses to local Jan 1 07:30 (Monday).
        status, dt_cross = history.parse_utc_timestamp("2023-12-31T23:30:00Z")
        self.assertEqual(status, "ok")
        local_cross = history.to_local_datetime(dt_cross, 28800)
        self.assertEqual(local_cross, datetime(2024, 1, 1, 7, 30, 0))
        self.assertEqual(local_cross.date().isoformat(), "2024-01-01")
        self.assertEqual(local_cross.weekday(), 0)  # Monday

        # Exact local midnight boundary.
        status, dt_mid = history.parse_utc_timestamp("2024-01-01T04:00:00Z")
        self.assertEqual(status, "ok")
        self.assertEqual(
            history.to_local_datetime(dt_mid, -14400),
            datetime(2024, 1, 1, 0, 0, 0),
        )

    def test_midnight_offsets_drive_year_month_weekday_hour_and_active_days(
        self,
    ) -> None:
        rows = [
            make_row(
                event_id="E1",
                start="2024-01-01T02:00:00.000Z",
                offset="-14400",
                duration="60000",
                reason="NATURAL_END_OF_TRACK",
                song="Song A",
                album="Album A",
                media_duration="60000",
            ),
            make_row(
                event_id="E2",
                start="2023-12-31T23:30:00.000Z",
                offset="28800",
                duration="30000",
                reason="TRACK_SKIPPED_FORWARDS",
                song="Song B",
                album="Album B",
                media_duration="30000",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]

        self.assertEqual(rec["qualifying_rows"], 2)
        self.assertEqual(rec["recorded_sum_ms"], 90000)
        self.assertEqual(rec["recorded_hours"], 0.025)
        self.assertEqual(rec["distinct_active_days"], 2)
        self.assertEqual(rec["rows_where_local_date_differs_from_utc_date"], 2)
        self.assertEqual(rec["rows_where_local_year_differs_from_utc_year"], 2)
        self.assertTrue(rec["local_breakdown_denominator"]["reconciles_rows"])
        self.assertTrue(rec["local_breakdown_denominator"]["reconciles_ms"])
        self.assertEqual(rec["local_breakdown_denominator"]["rows"], 2)
        self.assertEqual(rec["local_breakdown_denominator"]["sum_ms"], 90000)

        by_year = rec["by_local_year"]
        self.assertEqual(sorted(by_year), ["2023", "2024"])
        self.assertEqual(by_year["2023"]["sum_ms"], 60000)
        self.assertEqual(by_year["2023"]["rows"], 1)
        self.assertEqual(by_year["2023"]["active_days"], 1)
        self.assertEqual(by_year["2024"]["sum_ms"], 30000)
        self.assertEqual(by_year["2024"]["rows"], 1)
        self.assertEqual(by_year["2024"]["active_days"], 1)

        by_ym = rec["by_year_month"]
        self.assertEqual(sorted(by_ym), ["2023-12", "2024-01"])
        self.assertEqual(by_ym["2023-12"]["sum_ms"], 60000)
        self.assertEqual(by_ym["2024-01"]["sum_ms"], 30000)
        self.assertEqual(by_ym["2023-12"]["active_days"], 1)
        self.assertEqual(by_ym["2024-01"]["active_days"], 1)

        by_month = rec["by_month_of_year"]
        self.assertEqual(len(by_month), 12)
        self.assertEqual(by_month["12"]["sum_ms"], 60000)
        self.assertEqual(by_month["12"]["active_days"], 1)
        self.assertEqual(by_month["01"]["sum_ms"], 30000)
        self.assertEqual(by_month["01"]["active_days"], 1)
        self.assertEqual(
            sum(item["sum_ms"] for item in by_month.values()), 90000
        )

        by_weekday = rec["by_weekday"]
        self.assertEqual(len(by_weekday), 7)
        self.assertEqual(by_weekday["Sunday"]["sum_ms"], 60000)
        self.assertEqual(by_weekday["Sunday"]["active_days"], 1)
        self.assertEqual(by_weekday["Monday"]["sum_ms"], 30000)
        self.assertEqual(by_weekday["Monday"]["active_days"], 1)
        self.assertEqual(sum(item["sum_ms"] for item in by_weekday.values()), 90000)

        by_hour = rec["by_local_hour"]
        self.assertEqual(len(by_hour), 24)
        self.assertEqual(by_hour["22"]["sum_ms"], 60000)
        self.assertEqual(by_hour["22"]["rows"], 1)
        self.assertEqual(by_hour["22"]["active_days"], 1)
        self.assertEqual(by_hour["07"]["sum_ms"], 30000)
        self.assertEqual(by_hour["07"]["rows"], 1)
        self.assertEqual(by_hour["07"]["active_days"], 1)
        self.assertEqual(sum(item["sum_ms"] for item in by_hour.values()), 90000)

        # Date range is UTC for UTC audit and offset-adjusted for local audit.
        dr = result["scope"]["date_range"]
        self.assertEqual(dr["utc"]["min"], "2023-12-31T23:30:00Z")
        self.assertEqual(dr["utc"]["max"], "2024-01-01T02:00:00Z")
        self.assertEqual(dr["local"]["min"], "2023-12-31T22:00:00")
        self.assertEqual(dr["local"]["max"], "2024-01-01T07:30:00")

        coverage = result["scope"]["coverage_by_utc_year"]
        self.assertEqual(sorted(coverage), ["2023", "2024"])
        self.assertEqual(coverage["2023"]["rows"], 1)
        self.assertEqual(coverage["2024"]["rows"], 1)
        self.assertEqual(coverage["2023"]["event_type_counts"], {"PLAY_END": 1})

        self.assertEqual(
            rec["offset_seconds_distribution_qualifying_rows"],
            {"-14400": 1, "28800": 1},
        )
        self.assertEqual(rec["top_song_album_pairs"]["items"][0]["sum_ms"], 60000)
        self.assertEqual(rec["top_song_album_pairs"]["items"][1]["sum_ms"], 30000)

    def test_missing_and_invalid_durations_are_excluded_and_counted(self) -> None:
        durations = ["1000", "0", "-500", "", "12.5", "NaN", "abc"]
        rows = [
            make_row(event_id=f"E{idx}", duration=value, media_duration="2000")
            for idx, value in enumerate(durations, start=1)
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        ap = result["duration_audit"]["audio_play_end"]

        self.assertEqual(ap["rows"], 7)
        self.assertEqual(
            ap["duration_buckets"],
            {
                "positive_integer": 1,
                "zero": 1,
                "negative": 1,
                "missing": 1,
                "non_integer": 1,
                "non_finite": 1,
                "non_numeric": 1,
            },
        )
        self.assertEqual(rec["qualifying_rows"], 1)
        self.assertEqual(rec["recorded_sum_ms"], 1000)
        self.assertEqual(rec["distinct_active_days"], 1)
        self.assertEqual(rec["local_breakdown_denominator"]["rows"], 1)
        self.assertEqual(rec["local_breakdown_denominator"]["sum_ms"], 1000)

        anomalies = ap["anomalies_flagged_separately"]
        self.assertEqual(anomalies["negative_play_duration"]["rows"], 1)
        self.assertEqual(anomalies["negative_play_duration"]["min_ms"], -500)
        self.assertEqual(anomalies["negative_play_duration"]["sum_ms"], -500)
        self.assertEqual(anomalies["zero_play_duration"]["rows"], 1)
        self.assertEqual(anomalies["play_duration_gt_24h"]["rows"], 0)
        self.assertEqual(
            anomalies["play_duration_gt_media_duration"]["rows"], 0
        )

        nonpos = rec["exclusions"]["audio_play_end_non_positive_or_invalid_rows"]
        self.assertEqual(nonpos["rows"], 6)
        self.assertEqual(
            nonpos["by_bucket"],
            {
                "zero": 1,
                "negative": 1,
                "missing": 1,
                "non_integer": 1,
                "non_finite": 1,
                "non_numeric": 1,
            },
        )

    def test_non_play_events_and_non_audio_are_excluded_from_baseline(self) -> None:
        rows = [
            make_row(
                event_id="E1",
                event_type="PLAY_START",
                duration="5000",
                song="Song A",
                album="Album A",
            ),
            make_row(
                event_id="E2",
                event_type="LYRIC_DISPLAY",
                duration="2000",
                song="Song A",
                album="Album A",
            ),
            make_row(
                event_id="E3",
                event_type="PLAY_END",
                media_type="VIDEO",
                duration="3000",
                song="Song A",
                album="Album A",
            ),
            make_row(
                event_id="E4",
                event_type="PLAY_END",
                media_type="AUDIO",
                duration="4000",
                song="Song A",
                album="Album A",
                media_duration="4000",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]

        self.assertEqual(
            result["scope"]["event_type_counts"],
            {"PLAY_END": 2, "PLAY_START": 1, "LYRIC_DISPLAY": 1},
        )
        self.assertEqual(
            result["scope"]["event_media_type_counts"],
            {
                "PLAY_END|AUDIO": 1,
                "PLAY_END|VIDEO": 1,
                "PLAY_START|AUDIO": 1,
                "LYRIC_DISPLAY|AUDIO": 1,
            },
        )
        # Audit-only sum includes all event/media categories.
        self.assertEqual(
            result["duration_audit"]["all_rows"]["positive_integer_sum_ms"],
            14000,
        )
        self.assertEqual(
            result["duration_audit"]["all_rows"]["duration_buckets"][
                "positive_integer"
            ],
            4,
        )

        self.assertEqual(rec["qualifying_rows"], 1)
        self.assertEqual(rec["recorded_sum_ms"], 4000)
        self.assertEqual(rec["distinct_active_days"], 1)
        self.assertEqual(rec["exclusions"]["audio_play_end_rows_total"], 1)
        self.assertEqual(rec["exclusions"]["play_end_non_audio_rows"], 1)
        self.assertEqual(
            rec["exclusions"]["rows_that_are_neither_audio_nor_non_audio_play_end"],
            2,
        )
        self.assertEqual(rec["top_song_album_pairs"]["eligible_rows"], 1)
        self.assertEqual(rec["top_song_album_pairs"]["eligible_sum_ms"], 4000)
        self.assertEqual(
            rec["end_reason_comparison"]["segments"]["completion"][
                "qualifying_rows"
            ],
            1,
        )
        self.assertEqual(
            result["duration_audit"]["non_audio_play_end_rows"], 1
        )


class DuplicateAnomalyPairAndSegmentTests(HistoryTestBase):
    def test_duplicates_are_not_deduped_and_anomalies_flagged(self) -> None:
        duplicate_row = make_row(
            event_id="E1",
            start="2024-01-01T12:00:00Z",
            offset="0",
            duration="1000",
            reason="NATURAL_END_OF_TRACK",
            song="Song A",
            album="Album X",
            media_duration="1000",
        )
        rows = [
            duplicate_row,
            dict(duplicate_row),
            make_row(
                event_id="E2",
                start="2024-01-01T13:00:00Z",
                offset="0",
                duration="90000000",
                reason="PLAYBACK_MANUALLY_PAUSED",
                song="Song A",
                album="Album X",
                media_duration="100000000",
            ),
            make_row(
                event_id="E3",
                start="2024-01-01T14:00:00Z",
                offset="0",
                duration="5000",
                reason="TRACK_SKIPPED_FORWARDS",
                song="Song B",
                album="Album Y",
                media_duration="3000",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        dup = result["duplicates_and_missing"]
        ap = result["duration_audit"]["audio_play_end"]
        anomalies = ap["anomalies_flagged_separately"]

        self.assertEqual(rec["qualifying_rows"], 4)
        self.assertEqual(rec["recorded_sum_ms"], 90_007_000)
        self.assertEqual(rec["distinct_active_days"], 1)

        eid = dup["event_id"]
        self.assertEqual(eid["missing_rows"], 0)
        self.assertEqual(eid["distinct_nonempty_ids"], 3)
        self.assertEqual(eid["duplicate_ids"], 1)
        self.assertEqual(eid["rows_involved_in_duplicate_ids"], 2)
        self.assertEqual(eid["extra_rows_beyond_first"], 1)
        self.assertEqual(eid["max_rows_for_one_id"], 2)

        exact = dup["exact_duplicate_rows"]
        self.assertEqual(exact["extra_duplicate_rows_beyond_first"], 1)
        self.assertEqual(exact["distinct_row_contents"], 3)

        self.assertEqual(anomalies["play_duration_gt_24h"]["rows"], 1)
        self.assertEqual(anomalies["play_duration_gt_24h"]["sum_ms"], 90_000_000)
        self.assertEqual(
            anomalies["play_duration_gt_24h"]["by_end_reason"],
            {"PLAYBACK_MANUALLY_PAUSED": 1},
        )
        self.assertEqual(anomalies["play_duration_gt_7d"]["rows"], 0)
        self.assertEqual(
            anomalies["play_duration_gt_media_duration"]["rows"], 1
        )
        self.assertEqual(
            anomalies["play_duration_gt_media_duration"]["excess_ms"], 2000
        )
        self.assertEqual(
            anomalies["play_duration_gt_media_duration"]["by_end_reason"],
            {"TRACK_SKIPPED_FORWARDS": 1},
        )
        self.assertEqual(anomalies["play_duration_eq_media_duration_rows"], 2)
        self.assertEqual(anomalies["play_duration_lt_media_duration_rows"], 1)

        pairs = rec["top_song_album_pairs"]
        self.assertEqual(pairs["distinct_pairs"], 2)
        self.assertEqual(pairs["items"][0]["sum_ms"], 90_002_000)
        self.assertEqual(pairs["items"][0]["qualifying_rows"], 3)
        self.assertEqual(pairs["items"][1]["sum_ms"], 5000)
        self.assertTrue(pairs["reconciliation"]["eligible_rows_plus_excluded_rows"] == 4)
        self.assertTrue(
            pairs["reconciliation"]["eligible_ms_plus_excluded_ms"]
            == 90_007_000
        )

    def test_top_pairs_exclude_missing_song_or_album_and_rank_by_time(self) -> None:
        rows = [
            make_row(event_id="E1", duration="1000", song="Song A", album="Album X"),
            make_row(event_id="E2", duration="1000", song="Song A", album="Album X"),
            make_row(event_id="E3", duration="1000", song="Song A", album="Album X"),
            make_row(event_id="E4", duration="2500", song="Song B", album="Album X"),
            make_row(event_id="E5", duration="500", song="Song A", album="Album Y"),
            make_row(event_id="E6", duration="4000", song="", album="Album X"),
            make_row(event_id="E7", duration="3000", song="Song C", album=""),
            make_row(event_id="E8", duration="1000", song="   ", album="Album X"),
        ]
        result = self.analyze_rows(rows, top_n=2)
        rec = result["recorded_audio_play_end"]
        pairs = rec["top_song_album_pairs"]

        self.assertEqual(rec["qualifying_rows"], 8)
        self.assertEqual(rec["recorded_sum_ms"], 14000)
        self.assertEqual(pairs["eligible_rows"], 5)
        self.assertEqual(pairs["eligible_sum_ms"], 6000)
        self.assertEqual(pairs["excluded_rows_missing_song_or_album"], 3)
        self.assertEqual(pairs["excluded_sum_ms_missing_song_or_album"], 8000)
        self.assertEqual(pairs["distinct_pairs"], 3)
        self.assertEqual(pairs["limit"], 2)
        self.assertEqual(len(pairs["items"]), 2)

        first, second = pairs["items"]
        self.assertEqual(first["rank"], 1)
        self.assertEqual(first["song"], "Song A")
        self.assertEqual(first["album"], "Album X")
        self.assertEqual(first["sum_ms"], 3000)
        self.assertEqual(first["qualifying_rows"], 3)
        self.assertEqual(first["active_days"], 1)
        self.assertAlmostEqual(
            first["pct_of_total_qualifying_ms"], 3000 / 14000 * 100, places=4
        )
        self.assertAlmostEqual(
            first["pct_of_pair_eligible_ms"], 3000 / 6000 * 100, places=4
        )
        self.assertEqual(second["rank"], 2)
        self.assertEqual(second["song"], "Song B")
        self.assertEqual(second["album"], "Album X")
        self.assertEqual(second["sum_ms"], 2500)
        self.assertEqual(second["qualifying_rows"], 1)
        self.assertTrue(pairs["reconciliation"]["eligible_rows_plus_excluded_rows"] == 8)
        self.assertTrue(pairs["reconciliation"]["eligible_ms_plus_excluded_ms"] == 14000)

    def test_end_reason_segments_and_pause_scrub_comparison(self) -> None:
        rows = [
            make_row(event_id="E1", duration="10000", reason="NATURAL_END_OF_TRACK"),
            make_row(event_id="E2", duration="2000", reason="TRACK_SKIPPED_FORWARDS"),
            make_row(event_id="E3", duration="1000", reason="TRACK_SKIPPED_BACKWARDS"),
            make_row(event_id="E4", duration="3000", reason="PLAYBACK_MANUALLY_PAUSED"),
            make_row(event_id="E5", duration="4000", reason="PLAYBACK_SUSPENDED"),
            make_row(event_id="E6", duration="500", reason="SCRUB_BEGIN"),
            make_row(
                event_id="E7",
                duration="1500",
                reason="MANUALLY_SELECTED_PLAYBACK_OF_A_DIFF_ITEM",
            ),
            make_row(event_id="E8", duration="200", reason="OTHER"),
            make_row(event_id="E9", duration="0", reason="NATURAL_END_OF_TRACK"),
            make_row(event_id="E10", duration="100", reason="UNEXPECTED_REASON"),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        comp = rec["end_reason_comparison"]

        self.assertEqual(rec["qualifying_rows"], 9)
        self.assertEqual(rec["recorded_sum_ms"], 22300)

        exact = comp["by_end_reason"]
        self.assertEqual(exact["NATURAL_END_OF_TRACK"]["total_audio_play_end_rows"], 2)
        self.assertEqual(exact["NATURAL_END_OF_TRACK"]["qualifying_rows"], 1)
        self.assertEqual(
            exact["NATURAL_END_OF_TRACK"]["duration_buckets"]["zero"], 1
        )
        self.assertEqual(exact["NATURAL_END_OF_TRACK"]["sum_ms"], 10000)
        self.assertEqual(exact["UNEXPECTED_REASON"]["sum_ms"], 100)
        self.assertEqual(
            comp["reason_to_segment"]["UNEXPECTED_REASON"], "other"
        )
        self.assertEqual(
            comp["reason_to_segment"]["TRACK_SKIPPED_FORWARDS"], "skips"
        )

        segments = comp["segments"]
        expected = {
            "completion": (2, 1, 10000),
            "skips": (2, 2, 3000),
            "manual_selection": (1, 1, 1500),
            "pause_or_suspend": (2, 2, 7000),
            "scrub": (1, 1, 500),
            "other": (2, 2, 300),
        }
        for name, (total_rows, qual_rows, sum_ms) in expected.items():
            with self.subTest(segment=name):
                seg = segments[name]
                self.assertEqual(seg["total_audio_play_end_rows"], total_rows)
                self.assertEqual(seg["qualifying_rows"], qual_rows)
                self.assertEqual(seg["sum_ms"], sum_ms)
                self.assertEqual(
                    seg["excluded_non_positive_or_invalid_rows"],
                    total_rows - qual_rows,
                )
                self.assertAlmostEqual(
                    seg["pct_of_total_qualifying_ms"],
                    sum_ms / 22300 * 100,
                    places=4,
                )
        self.assertEqual(
            sum(segments[name]["sum_ms"] for name in expected), 22300
        )
        self.assertIn("UNEXPECTED_REASON", segments["other"]["observed_end_reasons"])
        self.assertIn("OTHER", segments["other"]["observed_end_reasons"])

        rollup = comp["pause_or_scrub_rollup"]
        self.assertEqual(rollup["qualifying_rows"], 3)
        self.assertEqual(rollup["sum_ms"], 7500)
        self.assertEqual(rollup["mean_ms"], 2500)
        self.assertEqual(rollup["median_ms"], 3000)
        self.assertAlmostEqual(
            rollup["pct_of_total_qualifying_ms"], 7500 / 22300 * 100, places=4
        )


class ContainerAndSensitivityTests(HistoryTestBase):
    def test_playback_container_context_playlist_origin_and_library_independence(
        self,
    ) -> None:
        rows = [
            make_row(
                event_id="E1",
                duration="1000",
                container_type="PLAYLIST",
                container_origin_type="USER_PLAYLIST",
            ),
            make_row(
                event_id="E2",
                duration="2000",
                container_type="PLAYLIST",
                container_origin_type="EDITORIAL_PLAYLIST",
            ),
            make_row(
                event_id="E3",
                duration="3000",
                container_type="ALBUM",
                container_origin_type="",
            ),
            make_row(
                event_id="E4",
                duration="4000",
                container_type="UNKNOWN",
                container_origin_type="UNKNOWN",
            ),
            make_row(
                event_id="E5",
                duration="500",
                container_type="",
                container_origin_type="",
            ),
            make_row(
                event_id="E6",
                duration="1000",
                container_type="ALBUM",
                container_origin_type="",
            ),
            make_row(
                event_id="E7",
                duration="0",
                container_type="PLAYLIST",
                container_origin_type="USER_PLAYLIST",
            ),
            make_row(
                event_id="E8",
                event_type="PLAY_START",
                duration="9999",
                container_type="PLAYLIST",
                container_origin_type="USER_PLAYLIST",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        pcc = rec["playback_container_context"]

        self.assertEqual(rec["qualifying_rows"], 6)
        self.assertEqual(rec["recorded_sum_ms"], 11500)
        self.assertTrue(rec["library_and_membership_independence"]["historical_listening_retained_independent_of_library_status"])
        self.assertFalse(rec["library_and_membership_independence"]["filters_applied_for_library_status"])
        self.assertFalse(rec["library_and_membership_independence"]["filters_applied_for_playlist_membership_or_references"])
        self.assertFalse(rec["library_and_membership_independence"]["filters_applied_for_favorites"])
        self.assertFalse(rec["library_and_membership_independence"]["library_or_playlist_or_favorites_files_joined"])
        self.assertFalse(rec["library_and_membership_independence"]["membership_required_for_inclusion"])
        self.assertTrue(rec["library_and_membership_independence"]["container_type_is_playback_context_not_membership"])
        self.assertIn("never interpreted as abandonment", rec["library_and_membership_independence"]["note"])

        self.assertTrue(pcc["container_type_column_present"])
        self.assertTrue(pcc["container_origin_type_column_present"])
        self.assertTrue(pcc["historical_listening_retained_independent_of_library"])
        self.assertFalse(pcc["library_membership_required_for_inclusion"])
        self.assertFalse(pcc["filters_applied_for_library_status_playlist_membership_or_favorites"])
        self.assertIn("playlist-origin", pcc["playlist_origin_vs_membership"])
        self.assertIn("not establish current membership", pcc["playlist_origin_vs_membership"])
        self.assertIn("does not establish", pcc["playlist_origin_vs_membership"])
        self.assertGreaterEqual(len(pcc["flags_and_limits"]), 5)
        self.assertTrue(
            any("abandonment" in item and "dislike" in item for item in pcc["flags_and_limits"])
        )
        self.assertIn("not proof", pcc["container_type_interpretation"]["PLAYLIST"])
        self.assertIn("ownership", pcc["container_type_interpretation"]["ALBUM"])
        self.assertIn("retained", pcc["container_type_interpretation"]["UNKNOWN"])
        self.assertIn("retained", pcc["container_type_interpretation"]["(empty)"])
        self.assertIn("FAVORITE_SONGS_PLAYLIST", pcc["container_origin_type_note"])
        self.assertIn("not a library favorite flag", pcc["container_origin_type_note"])

        by_ct = pcc["by_container_type"]
        self.assertEqual(
            sorted(by_ct),
            sorted(["PLAYLIST", "ALBUM", "UNKNOWN", "(empty)"]),
        )
        playlist = by_ct["PLAYLIST"]
        self.assertEqual(playlist["audio_play_end_rows"], 3)
        self.assertEqual(playlist["qualifying_rows"], 2)
        self.assertEqual(playlist["excluded_non_positive_or_invalid_rows"], 1)
        self.assertEqual(playlist["sum_ms"], 3000)
        self.assertAlmostEqual(
            playlist["pct_of_total_qualifying_ms"], 3000 / 11500 * 100, places=4
        )
        self.assertEqual(playlist["mean_ms"], 1500)
        self.assertEqual(playlist["median_ms"], 1500)
        self.assertEqual(playlist["active_days"], 1)

        album = by_ct["ALBUM"]
        self.assertEqual(album["audio_play_end_rows"], 2)
        self.assertEqual(album["qualifying_rows"], 2)
        self.assertEqual(album["sum_ms"], 4000)
        self.assertAlmostEqual(
            album["pct_of_total_qualifying_ms"], 4000 / 11500 * 100, places=4
        )
        self.assertEqual(album["mean_ms"], 2000)
        self.assertEqual(album["median_ms"], 2000)

        unknown = by_ct["UNKNOWN"]
        self.assertEqual(unknown["qualifying_rows"], 1)
        self.assertEqual(unknown["sum_ms"], 4000)
        empty = by_ct["(empty)"]
        self.assertEqual(empty["qualifying_rows"], 1)
        self.assertEqual(empty["sum_ms"], 500)

        recon = pcc["reconciliation"]
        self.assertEqual(recon["by_container_type_qualifying_rows"], 6)
        self.assertEqual(recon["by_container_type_sum_ms"], 11500)
        self.assertEqual(recon["by_container_type_audio_play_end_rows"], 7)
        self.assertTrue(recon["reconciles_qualifying_rows"])
        self.assertTrue(recon["reconciles_sum_ms"])
        self.assertTrue(recon["reconciles_audio_play_end_rows"])

        by_origin = pcc["by_container_origin_type"]
        self.assertIsNotNone(by_origin)
        assert by_origin is not None
        self.assertEqual(sorted(by_origin), sorted(["USER_PLAYLIST", "EDITORIAL_PLAYLIST", "(empty)", "UNKNOWN"]))
        self.assertEqual(by_origin["USER_PLAYLIST"]["audio_play_end_rows"], 2)
        self.assertEqual(by_origin["USER_PLAYLIST"]["qualifying_rows"], 1)
        self.assertEqual(by_origin["USER_PLAYLIST"]["sum_ms"], 1000)
        self.assertEqual(by_origin["EDITORIAL_PLAYLIST"]["sum_ms"], 2000)
        self.assertEqual(by_origin["(empty)"]["qualifying_rows"], 3)
        self.assertEqual(by_origin["(empty)"]["sum_ms"], 4500)
        self.assertEqual(by_origin["UNKNOWN"]["sum_ms"], 4000)
        self.assertEqual(sum(item["sum_ms"] for item in by_origin.values()), 11500)

        report = history.build_markdown_report(result)
        self.assertIn("## 8. Playback container context", report)
        self.assertIn("playlist-origin", report.lower())
        self.assertIn("independent of library status", report)
        self.assertIn("abandonment", report)
        self.assertIn("## 9. Top song+album pairs", report)

    def test_missing_container_columns_keep_all_listening_in_fallback_context(
        self,
    ) -> None:
        row = make_row(event_id="E1", duration="1000")
        minimal_row = {key: row[key] for key in history.REQUIRED_COLUMNS}
        with open(self.csv_path, "w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=list(history.REQUIRED_COLUMNS))
            writer.writeheader()
            writer.writerow(minimal_row)

        result = history.analyze_csv(self.csv_path)
        rec = result["recorded_audio_play_end"]
        pcc = rec["playback_container_context"]
        self.assertEqual(rec["qualifying_rows"], 1)
        self.assertEqual(rec["recorded_sum_ms"], 1000)
        self.assertFalse(pcc["container_type_column_present"])
        self.assertFalse(pcc["container_origin_type_column_present"])
        self.assertIsNone(pcc["by_container_origin_type"])
        self.assertEqual(list(pcc["by_container_type"]), ["(column_missing)"])
        fallback = pcc["by_container_type"]["(column_missing)"]
        self.assertEqual(fallback["qualifying_rows"], 1)
        self.assertEqual(fallback["sum_ms"], 1000)
        self.assertTrue(pcc["reconciliation"]["reconciles_qualifying_rows"])
        self.assertTrue(pcc["reconciliation"]["reconciles_sum_ms"])
        self.assertTrue(rec["library_and_membership_independence"]["historical_listening_retained_independent_of_library_status"])
        report = history.build_markdown_report(result)
        self.assertIn("Container Origin Type column absent", report)

    def test_sensitivity_excluding_gt_24h_checks_peak_hour_without_changing_raw(
        self,
    ) -> None:
        rows = [
            make_row(
                event_id="E1",
                start="2024-01-01T12:00:00Z",
                duration="1000",
                media_duration="1000",
            ),
            make_row(
                event_id="E2",
                start="2024-01-01T13:00:00Z",
                duration="20000",
                media_duration="20000",
            ),
            make_row(
                event_id="E3",
                start="2024-01-01T14:00:00Z",
                duration="90000000",
                media_duration="100000000",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        sens = rec["sensitivity_excluding_gt_24h"]

        # Raw baseline still includes the >24h row and peaks at local hour 14.
        self.assertEqual(rec["qualifying_rows"], 3)
        self.assertEqual(rec["recorded_sum_ms"], 90_021_000)
        self.assertEqual(rec["by_local_hour"]["14"]["sum_ms"], 90_000_000)
        self.assertEqual(rec["by_local_hour"]["14"]["rows"], 1)

        self.assertIn("> 24 hours", sens["question"])
        self.assertEqual(sens["threshold_ms"], 86_400_000)
        self.assertEqual(sens["all_qualifying_gt_24h_rows"], 1)
        self.assertEqual(sens["all_qualifying_gt_24h_sum_ms"], 90_000_000)
        self.assertEqual(sens["local_gt_24h_rows"], 1)
        self.assertEqual(sens["local_gt_24h_sum_ms"], 90_000_000)
        self.assertEqual(sens["raw_total_ms"], 90_021_000)
        self.assertEqual(sens["trimmed_total_ms"], 21_000)
        self.assertEqual(sens["local_raw_total_ms"], 90_021_000)
        self.assertEqual(sens["local_trimmed_total_ms"], 21_000)
        self.assertEqual(sens["raw_peak_local_hour"]["hour"], "14")
        self.assertEqual(sens["raw_peak_local_hour"]["sum_ms"], 90_000_000)
        self.assertEqual(sens["trimmed_peak_local_hour"]["hour"], "13")
        self.assertEqual(sens["trimmed_peak_local_hour"]["sum_ms"], 20_000)
        self.assertTrue(sens["peak_local_hour_changes"])
        self.assertEqual(len(sens["by_local_hour_excluding_gt_24h"]), 24)
        self.assertEqual(sens["by_local_hour_excluding_gt_24h"]["14"]["rows"], 0)
        self.assertEqual(sens["by_local_hour_excluding_gt_24h"]["14"]["sum_ms"], 0)
        self.assertEqual(sens["by_local_hour_excluding_gt_24h"]["13"]["sum_ms"], 20_000)
        self.assertEqual(sens["by_local_hour_excluding_gt_24h"]["12"]["sum_ms"], 1000)
        self.assertAlmostEqual(
            sens["by_local_hour_excluding_gt_24h"]["13"]["pct_of_total_ms"],
            20000 / 21000 * 100,
            places=4,
        )
        self.assertEqual(
            sum(
                info["sum_ms"]
                for info in sens["by_local_hour_excluding_gt_24h"].values()
            ),
            21_000,
        )

        report = history.build_markdown_report(result)
        self.assertIn("Sensitivity check: excluding >24h durations", report)
        self.assertIn("peak local hour changes: **yes**", report)
        self.assertIn("Raw baseline above is unchanged", report)

        # Without a >24h row the sensitivity check reports no peak change.
        normal_result = self.analyze_rows(rows[:2])
        normal_sens = normal_result["recorded_audio_play_end"]["sensitivity_excluding_gt_24h"]
        self.assertEqual(normal_sens["all_qualifying_gt_24h_rows"], 0)
        self.assertEqual(normal_sens["raw_peak_local_hour"]["hour"], "13")
        self.assertEqual(normal_sens["trimmed_peak_local_hour"]["hour"], "13")
        self.assertFalse(normal_sens["peak_local_hour_changes"])
        self.assertEqual(normal_sens["trimmed_total_ms"], 21_000)

    def test_sensitivity_ignores_local_invalid_gt24_for_hour_peak(self) -> None:
        rows = [
            make_row(
                event_id="E1",
                start="2024-01-01T12:00:00Z",
                duration="5000",
                media_duration="5000",
            ),
            make_row(
                event_id="E2",
                start="",
                duration="90000000",
                media_duration="100000000",
                offset="0",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]
        sens = rec["sensitivity_excluding_gt_24h"]
        self.assertEqual(rec["qualifying_rows"], 2)
        self.assertEqual(rec["recorded_sum_ms"], 90_005_000)
        self.assertEqual(sens["all_qualifying_gt_24h_rows"], 1)
        self.assertEqual(sens["local_gt_24h_rows"], 0)
        self.assertEqual(sens["trimmed_total_ms"], 5000)
        self.assertEqual(sens["local_trimmed_total_ms"], 5000)
        self.assertEqual(sens["raw_peak_local_hour"]["hour"], "12")
        self.assertEqual(sens["trimmed_peak_local_hour"]["hour"], "12")
        self.assertFalse(sens["peak_local_hour_changes"])


class LocalExclusionAndCLITests(HistoryTestBase):
    def test_local_breakdown_excludes_missing_or_invalid_timestamp_and_offset(
        self,
    ) -> None:
        rows = [
            make_row(
                event_id="E1",
                start="2024-01-01T12:00:00Z",
                offset="0",
                duration="1000",
            ),
            make_row(
                event_id="E2",
                start="",
                offset="0",
                duration="2000",
            ),
            make_row(
                event_id="E3",
                start="not-a-date",
                offset="0",
                duration="3000",
            ),
            make_row(
                event_id="E4",
                start="2024-01-01T13:00:00Z",
                offset="",
                duration="4000",
            ),
            make_row(
                event_id="E5",
                start="2024-01-01T14:00:00Z",
                offset="0",
                duration="5000",
            ),
            make_row(
                event_id="E6",
                start="2024-01-01T15:00:00Z",
                offset="50401",
                duration="6000",
            ),
            make_row(
                event_id="E7",
                start="2024-01-01T16:00:00Z",
                offset="abc",
                duration="7000",
            ),
        ]
        result = self.analyze_rows(rows)
        rec = result["recorded_audio_play_end"]

        self.assertEqual(rec["qualifying_rows"], 7)
        self.assertEqual(rec["recorded_sum_ms"], 28000)
        self.assertEqual(rec["distinct_active_days"], 1)

        denom = rec["local_breakdown_denominator"]
        self.assertEqual(denom["rows"], 2)
        self.assertEqual(denom["sum_ms"], 6000)
        self.assertEqual(denom["excluded_rows"], 5)
        self.assertEqual(denom["excluded_sum_ms"], 22000)
        self.assertTrue(denom["reconciles_rows"])
        self.assertTrue(denom["reconciles_ms"])
        self.assertEqual(
            denom["excluded_by_reason"]["missing_or_invalid_timestamp"],
            {"rows": 2, "sum_ms": 5000},
        )
        self.assertEqual(
            denom["excluded_by_reason"]["missing_or_invalid_offset"],
            {"rows": 3, "sum_ms": 17000},
        )

        by_hour = rec["by_local_hour"]
        self.assertEqual(by_hour["12"]["rows"], 1)
        self.assertEqual(by_hour["12"]["sum_ms"], 1000)
        self.assertEqual(by_hour["14"]["rows"], 1)
        self.assertEqual(by_hour["14"]["sum_ms"], 5000)
        self.assertEqual(by_hour["12"]["active_days"], 1)
        self.assertEqual(by_hour["14"]["active_days"], 1)
        self.assertEqual(sum(item["sum_ms"] for item in by_hour.values()), 6000)
        self.assertEqual(rec["by_local_year"]["2024"]["sum_ms"], 6000)
        self.assertEqual(rec["by_local_year"]["2024"]["active_days"], 1)

        ts_audit = result["scope"]["date_range"]["timestamp_audit"]
        self.assertEqual(ts_audit["valid_rows"], 5)
        self.assertEqual(ts_audit["missing_rows"], 1)
        self.assertEqual(ts_audit["invalid_rows"], 1)
        self.assertEqual(
            result["scope"]["date_range"]["utc"]["max"], "2024-01-01T16:00:00Z"
        )

        offset = result["scope"]["offset_audit"]
        self.assertEqual(offset["rows_valid"], 4)
        self.assertEqual(offset["rows_missing"], 1)
        self.assertEqual(offset["rows_invalid_non_integer"], 1)
        self.assertEqual(offset["rows_out_of_range"], 1)
        self.assertEqual(
            rec["offset_seconds_distribution_qualifying_rows"], {"0": 4}
        )

        # Pair sums include all qualifying rows; pair active days require local validity.
        pairs = rec["top_song_album_pairs"]
        self.assertEqual(pairs["eligible_rows"], 7)
        self.assertEqual(pairs["eligible_sum_ms"], 28000)
        self.assertEqual(pairs["items"][0]["active_days"], 1)

    def test_find_activity_csv_recursive_and_errors(self) -> None:
        nested = self.tmp_path / "Export Root" / "Some Folder"
        nested.mkdir(parents=True)
        target = nested / "Apple Music Play Activity.csv"
        write_csv(target, [make_row(event_id="E1")])

        self.assertEqual(history.find_activity_csv(self.tmp_path), target)
        self.assertEqual(history.find_activity_csv(target), target)

        with self.assertRaises(history.HistoryError):
            history.find_activity_csv(self.tmp_path / "does-not-exist")
        with self.assertRaises(history.HistoryError):
            history.find_activity_csv(self.tmp_path / "Export Root" / "Some Folder" / "activity.csv")
        empty_dir = self.tmp_path / "Empty"
        empty_dir.mkdir()
        with self.assertRaises(history.HistoryError):
            history.find_activity_csv(empty_dir)

        second = self.tmp_path / "Another" / "Apple Music Play Activity.csv"
        second.parent.mkdir(parents=True)
        write_csv(second, [make_row(event_id="E2")])
        with self.assertRaises(history.HistoryError):
            history.find_activity_csv(self.tmp_path)

    def test_report_and_cli_privacy_and_outputs(self) -> None:
        root = self.tmp_path / "export"
        nested = root / "Extracted" / "Apple Music Activity"
        nested.mkdir(parents=True)
        target = nested / "Apple Music Play Activity.csv"
        rows = [
            make_row(
                event_id="EVENT-SECRET-1",
                event_type="PLAY_END",
                media_type="AUDIO",
                start="2024-01-01T02:00:00Z",
                offset="-14400",
                duration="60000",
                reason="NATURAL_END_OF_TRACK",
                song="Private Song A",
                album="Private Album A",
                media_duration="60000",
            ),
            make_row(
                event_id="EVENT-SECRET-2",
                event_type="PLAY_END",
                media_type="AUDIO",
                start="2024-01-01T12:00:00Z",
                offset="0",
                duration="30000",
                reason="TRACK_SKIPPED_FORWARDS",
                song="Private Song B",
                album="Private Album B",
                media_duration="30000",
            ),
            make_row(
                event_id="EVENT-SECRET-3",
                event_type="PLAY_START",
                media_type="AUDIO",
                start="2024-01-01T12:05:00Z",
                offset="0",
                duration="0",
                reason="",
                song="Private Song C",
                album="Private Album C",
                media_duration="0",
            ),
        ]
        write_csv(target, rows)
        prefix = self.tmp_path / "out" / "history"
        json_path = Path(str(prefix) + ".json")
        md_path = Path(str(prefix) + ".md")

        proc = subprocess.run(
            [
                sys.executable,
                str(Path(history.__file__).resolve()),
                "--input",
                str(root),
                "--output-prefix",
                str(prefix),
                "--top",
                "2",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(json_path.is_file())
        self.assertTrue(md_path.is_file())

        # Console output must stay aggregate-only (no private metadata/records).
        for private_text in (
            "Private Song A",
            "Private Album A",
            "Private Song B",
            "EVENT-SECRET-1",
            "2024-01-01T02:00:00",
        ):
            self.assertNotIn(private_text, proc.stdout)
            self.assertNotIn(private_text, proc.stderr)
        self.assertIn("Qualifying AUDIO PLAY_END rows: 2", proc.stdout)
        self.assertIn("Recorded AUDIO PLAY_END time: 90000 ms", proc.stdout)

        payload = json.loads(json_path.read_text(encoding="utf-8"))
        self.assertEqual(payload["schema_version"], 1)
        rec = payload["recorded_audio_play_end"]
        self.assertEqual(rec["qualifying_rows"], 2)
        self.assertEqual(rec["recorded_sum_ms"], 90000)
        self.assertEqual(rec["distinct_active_days"], 2)
        self.assertEqual(
            [item["song"] for item in rec["top_song_album_pairs"]["items"]],
            ["Private Song A", "Private Song B"],
        )

        report = md_path.read_text(encoding="utf-8")
        self.assertIn("not plays", report.lower())
        self.assertIn("Private Song A", report)
        self.assertIn("exact denominators", report.lower())
        self.assertIn("## 8. Playback container context", report)
        self.assertIn("## 9. Top song+album pairs", report)
        self.assertIn("90,000 ms", report)

    def test_empty_data_rows_still_produce_outputs(self) -> None:
        write_csv(self.csv_path, [])
        result = history.analyze_csv(self.csv_path)
        self.assertEqual(result["source"]["rows_scanned"], 0)
        rec = result["recorded_audio_play_end"]
        self.assertEqual(rec["qualifying_rows"], 0)
        self.assertEqual(rec["recorded_sum_ms"], 0)
        self.assertEqual(rec["distinct_active_days"], 0)
        self.assertEqual(rec["top_song_album_pairs"]["items"], [])
        report = history.build_markdown_report(result)
        self.assertIn("No eligible song+album pairs.", report)

    def test_missing_required_column_raises_clean_error(self) -> None:
        path = self.tmp_path / "bad.csv"
        with open(path, "w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["Event Type", "Media Type"])
            writer.writerow(["PLAY_END", "AUDIO"])
        with self.assertRaises(history.HistoryError) as ctx:
            history.analyze_csv(path)
        self.assertIn("Missing required CSV column", str(ctx.exception))

    def test_main_rejects_negative_top(self) -> None:
        buffer = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(buffer), contextlib.redirect_stderr(err):
            code = history.main(["--input", str(self.tmp_path), "--top", "-1"])
        self.assertEqual(code, 2)
        self.assertEqual(buffer.getvalue(), "")
        self.assertIn("--top must be >= 0", err.getvalue())


if __name__ == "__main__":
    unittest.main()
