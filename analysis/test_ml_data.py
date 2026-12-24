#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/ml_data.py (no personal data)."""

from __future__ import annotations

import sys
import unittest
from dataclasses import dataclass
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ml_data  # noqa: E402


@dataclass
class FakeEvent:
    row: int
    start_ms: int
    duration_ms: int
    track: str | None = "trk_a"
    device: str | None = "dev_a"
    context: str | None = "LIBRARY"
    end_reason: str = "NATURAL_END_OF_TRACK"
    shuffle: bool | None = False
    autoplay: bool | None = False
    crossfade: bool = False
    item_type: str | None = "CATALOG_TRACK"

    @property
    def start_ms_end(self) -> int:
        return self.start_ms + self.duration_ms


def ev(row: int, start_ms: int, duration_ms: int = 60_000, **kwargs) -> FakeEvent:
    return FakeEvent(row=row, start_ms=start_ms, duration_ms=duration_ms, **kwargs)


class MlDataSelectionTest(unittest.TestCase):
    def test_filters_and_orders_eligible_listens(self) -> None:
        events = [
            ev(6, 9_000_000, 30_000, track="trk_ok"),  # exact 30 s boundary
            ev(1, 1_000_000, 70_000, track="trk_b", autoplay=True, shuffle=None),
            ev(2, 2_000_000, 20_000, track="trk_short"),
            ev(3, 3_000_000, 60_000, track=None),
            ev(4, 4_000_000, 60_000, track="trk_stream", item_type="STREAM"),
            ev(5, 5_000_000, 90_000, track="trk_long", item_type="TIMED_METADATA_PING"),
            ev(7, 7_000_000, 86_400_001, track="trk_over24"),
            ev(8, 8_000_000, 60_000, track="trk_agg", item_type="AGGREGATE_NON_CATALOG_PLAY_TIME"),
            ev(9, 10_000_000, 45_000, track="trk_b"),
        ]
        with mock.patch.object(ml_data.events_module, "load_events", return_value=events):
            listens, source_times, diagnostics = ml_data.load_with_source(Path("unused"))

        self.assertEqual([item.track for item in listens], ["trk_b", "trk_ok", "trk_b"])
        self.assertEqual([item.start_ms for item in listens], sorted(i.start_ms for i in listens))
        first = listens[0]
        self.assertEqual(first.end_ms, 1_070_000)
        self.assertEqual(first.duration_ms, 70_000)
        self.assertIs(first.autoplay, True)
        self.assertIsNone(first.shuffle)
        sel = diagnostics["selection"]
        self.assertEqual(sel["eligible_listens"], 3)
        self.assertEqual(sel["eligible_tracks"], 2)
        self.assertEqual(sel["excluded_unknown_track"], 1)
        self.assertEqual(sel["excluded_structural_item_type"], 3)
        self.assertEqual(sel["excluded_over_24h"], 1)
        self.assertEqual(sel["excluded_under_30s"], 1)
        self.assertEqual(sel["source_segments"], len(events))
        self.assertEqual(diagnostics["conservation"]["segments"], len(events))
        self.assertEqual(diagnostics["conservation"]["segment_ms"], diagnostics["conservation"]["play_ms"])
        self.assertTrue(source_times)
        self.assertEqual(source_times, sorted(source_times))

    def test_reconstructed_play_over_24h_is_excluded(self) -> None:
        # Two 13 h continuation segments stitch into one play over 24 h.
        segment_ms = 13 * 3_600_000
        events = [
            ev(1, 0, segment_ms, end_reason="PAUSE"),
            ev(2, segment_ms + 1_000, segment_ms, end_reason="PAUSE"),
        ]
        with mock.patch.object(ml_data.events_module, "load_events", return_value=events):
            listens, _source, diag = ml_data.load_with_source(Path("unused"))
        self.assertEqual(listens, [])
        self.assertEqual(diag["selection"]["excluded_over_24h"], 1)
        self.assertEqual(diag["conservation"]["plays"], 1)
        self.assertEqual(diag["conservation"]["play_ms"], 2 * segment_ms)

    def test_stitched_play_keeps_sum_and_latest_end(self) -> None:
        events = [
            ev(1, 10_000, 20_000, end_reason="PAUSE", track="trk_s"),
            ev(2, 31_000, 30_000, end_reason="NATURAL_END_OF_TRACK", track="trk_s"),
        ]
        with mock.patch.object(ml_data.events_module, "load_events", return_value=events):
            listens = ml_data.load(Path("unused"))
        self.assertEqual(len(listens), 1)
        listen = listens[0]
        self.assertEqual(listen.start_ms, 10_000)
        self.assertEqual(listen.duration_ms, 50_000)
        self.assertEqual(listen.end_ms, 61_000)

    def test_conservation_failure_raises_before_filtering(self) -> None:
        events = [ev(1, 0, 60_000, track="trk_a"), ev(1, 100_000, 60_000, track="trk_a")]
        with mock.patch.object(ml_data.events_module, "load_events", return_value=events):
            with self.assertRaises(ml_data.DatasetError):
                ml_data.load(Path("unused"))

    def test_selection_notes_are_present(self) -> None:
        notes = " ".join(ml_data.selection_notes()).lower()
        self.assertIn("conservation", notes)
        self.assertIn("30,000", notes)
        self.assertIn("library membership", notes)


if __name__ == "__main__":
    unittest.main()
