#!/usr/bin/env python3
"""Synthetic unit tests for analysis/cooccurrence.py.

No real export reads, no network, no personal data. Fixtures are synthetic
sessions with planted/null co-occurrence, gaps, >24 h anomalies, unknown
attribution, and playback-mode variation.
"""

from __future__ import annotations

import json
import sys
import unittest
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.metrics import cooccurrence  # noqa: E402

DAY_MS = 86_400_000
HOUR_MS = 3_600_000


def _ms(date_iso: str, hour: int = 0, minute: int = 0) -> int:
    dt = datetime.fromisoformat(date_iso).replace(tzinfo=timezone.utc)
    return int(dt.timestamp() * 1000) + hour * HOUR_MS + minute * 60_000


def _event(
    row: int,
    start_ms: int,
    *,
    track: str | None = "trk_a",
    artist: str | None = "Artist A",
    context: str | None = "Library",
    duration_ms: int = 1_000,
    offset_s: int = 0,
    autoplay: bool | None = False,
    shuffle: bool | None = False,
    end_reason: str = "NATURAL_END_OF_TRACK",
) -> SimpleNamespace:
    return SimpleNamespace(
        row=row,
        start_ms=start_ms,
        duration_ms=duration_ms,
        offset_s=offset_s,
        device="dev_fixture",
        track=track,
        context=context,
        end_reason=end_reason,
        genre="Rock",
        artist=artist,
        shuffle=shuffle,
        autoplay=autoplay,
        crossfade=False,
    )


def _day_sessions(
    date_iso: str,
    sessions: list[list[tuple[str, str, str]]],
    *,
    row_start: int = 1,
    autoplay: bool = False,
    shuffle: bool = False,
    contexts: list[str] | None = None,
) -> tuple[list[SimpleNamespace], int]:
    """sessions: list of [(track, artist, context_label), ...]."""

    events: list[SimpleNamespace] = []
    row = row_start
    for sidx, session in enumerate(sessions):
        start = _ms(date_iso, hour=sidx % 23, minute=(sidx // 23) * 5)
        cursor = start
        for tidx, (track, artist, context) in enumerate(session):
            events.append(
                _event(
                    row,
                    cursor,
                    track=track,
                    artist=artist,
                    context=context,
                    autoplay=autoplay,
                    shuffle=shuffle,
                )
            )
            row += 1
            cursor += 1_000
    return events, row


class CooccurrenceTests(unittest.TestCase):
    def test_validation_and_partial_artifacts(self) -> None:
        evs = [_event(1, _ms("2025-01-01"), duration_ms=1000)]
        val = cooccurrence.validate_events(evs, expected_segments=1, expected_ms=1000)
        self.assertTrue(val["segments_match"])
        self.assertTrue(val["recorded_ms_match"])
        self.assertEqual(val["segments"], 1)
        self.assertEqual(val["recorded_ms"], 1000)

    def test_null_no_replication_and_expected_controls_popularity_size(self) -> None:
        items = ["A", "B", "C", "D", "E", "F"]
        pairs = [(items[i], items[j]) for i in range(len(items)) for j in range(i + 1, len(items))]
        dates = ["2025-06-28", "2025-06-29", "2025-06-30", "2025-07-01", "2025-07-02"]
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in dates:
            sessions = [[(f"trk_{a}", a, "Library"), (f"trk_{b}", b, "Library")] for a, b in pairs]
            chunk, row = _day_sessions(date_iso, sessions, row_start=row)
            events.extend(chunk)
        result = cooccurrence.analyze_events(events, expected_segments=len(events), expected_ms=sum(e.duration_ms for e in events))
        net = result["networks"]["artist"]
        self.assertEqual(net["coverage_counts"]["evaluated_pairs"], 15)
        self.assertEqual(net["discovery"]["selected"], 0)
        self.assertEqual(net["discovery"]["confirmed"], 0)
        for edge in net["edges"]["ranked_top"]:
            self.assertLess(edge["log2_effect"], 0.5)
            self.assertAlmostEqual(edge["observed"], 5)
            self.assertGreater(edge["expected"], 4.0)
        # Session-size / popularity expected formula: 5 presences each, C_d = 1/29.
        self.assertAlmostEqual(net["edges"]["ranked_top"][0]["expected"], 125.0 / 29.0, places=6)

    def test_planted_signal_discovered_confirmed_and_contexts(self) -> None:
        dates = [f"2025-06-{d:02d}" for d in range(10, 15)] + [f"2025-08-{d:02d}" for d in range(1, 6)]
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in dates:
            sessions = [
                [("trk_p", "Artist P", "PLAYLIST: Focus"), ("trk_q", "Artist Q", "PLAYLIST: Focus")],
                [("trk_r", "Artist R", "Library"), ("trk_s", "Artist S", "Library")],
                [("trk_t", "Artist T", "PLAYLIST: Focus"), ("trk_u", "Artist U", "PLAYLIST: Focus")],
                [("trk_p", "Artist P", "PLAYLIST: Focus"), ("trk_q", "Artist Q", "PLAYLIST: Focus")],
            ]
            chunk, row = _day_sessions(date_iso, sessions, row_start=row)
            events.extend(chunk)
        result = cooccurrence.analyze_events(events, expected_segments=len(events), expected_ms=sum(e.duration_ms for e in events))
        net = result["networks"]["artist"]
        self.assertGreaterEqual(net["discovery"]["selected"], 1)
        self.assertGreaterEqual(net["discovery"]["confirmed"], 1)
        confirmed = {tuple(e["pair"]): e for e in net["discovery"]["confirmed_top"]}
        self.assertIn(("Artist P", "Artist Q"), confirmed)
        edge = confirmed[("Artist P", "Artist Q")]
        self.assertGreater(edge["log2_effect"], 1.0)
        self.assertLessEqual(edge["replication_q"], 0.05)
        self.assertGreater(edge["replication"]["log2_effect"], 0.0)
        self.assertGreater(edge["contexts"]["same_context"], 0)
        self.assertGreater(edge["contexts"]["playlist_context"], 0)
        self.assertGreater(edge["replication"]["days"], 0)
        self.assertGreaterEqual(result["networks"]["track"]["discovery"]["confirmed"], 1)
        md = cooccurrence.render_markdown(result)
        self.assertIn("Pre-specified rules", md)
        self.assertIn("Limitations", md)
        self.assertIn("Chronologically confirmed artist pairs", md)
        json.dumps(result)
        for edge in result["networks"]["track"]["edges"]["ranked_top"]:
            label_a, label_b = edge["pair"]
            self.assertFalse(label_a.startswith("trk_") and len(label_a) > 20)
        self.assertNotIn("_selected_pairs", result["networks"]["artist"])

    def test_gap_sensitivity_keeps_long_gaps_unobserved(self) -> None:
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in ["2025-01-01", "2025-01-02", "2025-01-03"]:
            start = _ms(date_iso, hour=0)
            events.append(_event(row, start, track="trk_x", artist="Artist X"))
            events.append(_event(row + 1, start + 1_000 + 20 * 60_000, track="trk_y", artist="Artist Y"))
            row += 2
        focus = [("Artist X", "Artist Y")]
        r30 = cooccurrence.build_play_records(events, gap_minutes=30)
        r15 = cooccurrence.build_play_records(events, gap_minutes=15)
        net30 = cooccurrence.run_network(r30, "artist", focus_pairs=focus, focus_only=True)
        net15 = cooccurrence.run_network(r15, "artist", focus_pairs=focus, focus_only=True)
        key = ("Artist X", "Artist Y")
        self.assertEqual(net30["_focus"][key]["observed"], 3)
        self.assertEqual(net30["_focus"][key]["days"], 3)
        self.assertEqual(net15["_focus"][key]["observed"], 0)
        self.assertEqual(net15["_focus"][key]["days"], 0)
        self.assertEqual(len({p.session_id for p in cooccurrence.sessions_module.reconstruct(events, gap_minutes=30, stitch_seconds=30)}), 3)
        self.assertEqual(len({p.session_id for p in cooccurrence.sessions_module.reconstruct(events, gap_minutes=15, stitch_seconds=30)}), 6)

    def test_repeat_day_support_requirement(self) -> None:
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in ["2025-01-01", "2025-01-02"]:
            sessions = [
                [("trk_a", "Artist A", "Library"), ("trk_b", "Artist B", "Library")],
                [("trk_a", "Artist A", "Library"), ("trk_b", "Artist B", "Library")],
            ]
            chunk, row = _day_sessions(date_iso, sessions, row_start=row)
            events.extend(chunk)
        records = cooccurrence.build_play_records(events, gap_minutes=30)
        strict = cooccurrence.run_network(records, "artist")
        self.assertEqual(strict["coverage_counts"]["candidate_pool"], 1)
        self.assertEqual(strict["coverage_counts"]["evaluated_pairs"], 0)
        relaxed = cooccurrence.run_network(records, "artist", min_days=2)
        self.assertEqual(relaxed["coverage_counts"]["evaluated_pairs"], 1)
        self.assertEqual(relaxed["edges"]["evaluated"], 1)

    def test_anomaly_unknown_attribution_and_mode_exclusions(self) -> None:
        events = [
            _event(1, _ms("2025-01-01", hour=0), track="trk_a", artist="Artist A"),
            _event(2, _ms("2025-01-01", hour=1), track="trk_b", artist=None),
            _event(3, _ms("2025-01-01", hour=2), track=None, artist="Artist A"),
            _event(4, _ms("2025-01-01", hour=3), track="trk_c", artist="Artist C", duration_ms=DAY_MS + 1),
            _event(5, _ms("2025-01-01", hour=4), track="trk_d", artist="Artist D", autoplay=True),
        ]
        result = cooccurrence.analyze_events(
            events,
            expected_segments=5,
            expected_ms=sum(e.duration_ms for e in events),
            run_sensitivity=False,
        )
        cov = result["coverage"]
        self.assertTrue(result["validation"]["segments_match"])
        self.assertEqual(cov["over_24h_plays"], 1)
        self.assertEqual(cov["over_24h_ms"], DAY_MS + 1)
        self.assertEqual(cov["unknown_track_plays"], 1)
        self.assertEqual(cov["unknown_artist_plays"], 1)
        self.assertEqual(cov["mode_counts"]["AUTO_OFF"]["plays"], 3)
        artist_net = result["networks"]["artist"]
        track_net = result["networks"]["track"]
        self.assertEqual(artist_net["coverage"]["eligible_plays"], 2)
        self.assertEqual(artist_net["coverage"]["unknown_item"], 1)
        self.assertEqual(artist_net["coverage"]["excluded_over_24h"], 1)
        self.assertEqual(track_net["coverage"]["eligible_plays"], 2)
        self.assertEqual(track_net["coverage"]["unknown_item"], 1)
        self.assertEqual(track_net["coverage"]["excluded_over_24h"], 1)

    def test_discovery_selected_without_replication_is_not_confirmed(self) -> None:
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in ["2025-01-01", "2025-01-02", "2025-01-03", "2025-01-04"]:
            sessions = [
                [("trk_p", "Artist P", "Library"), ("trk_q", "Artist Q", "Library")],
                [("trk_p", "Artist P", "Library"), ("trk_q", "Artist Q", "Library")],
            ]
            chunk, row = _day_sessions(date_iso, sessions, row_start=row)
            events.extend(chunk)
        # Replication days contain only unrelated isolated plays.
        for hij, date_iso in enumerate(["2025-09-01", "2025-09-02"]):
            events.append(_event(row, _ms(date_iso, hour=hij), track="trk_z", artist="Artist Z"))
            row += 1
        result = cooccurrence.analyze_events(
            events,
            expected_segments=len(events),
            expected_ms=sum(e.duration_ms for e in events),
            run_sensitivity=False,
        )
        net = result["networks"]["artist"]
        selected_pairs = [tuple(e["pair"]) for e in net["edges"]["ranked_top"]]
        self.assertIn(("Artist P", "Artist Q"), selected_pairs)
        self.assertGreaterEqual(net["discovery"]["selected"], 1)
        self.assertEqual(net["discovery"]["confirmed"], 0)
        self.assertGreaterEqual(net["discovery"]["replication_summary"].get("no_replication_cooccurrence", 0), 1)
        self.assertEqual(net["discovery"]["selected_not_confirmed_count"], net["discovery"]["selected"])

    def test_replication_summary_classifies_zero_cooccurrence_mutually_exclusively(self) -> None:
        events: list[SimpleNamespace] = []
        row = 1
        for date_iso in ["2025-01-01", "2025-01-02", "2025-01-03", "2025-01-04"]:
            sessions = [
                [("trk_p", "Artist P", "Library"), ("trk_q", "Artist Q", "Library")],
                [("trk_p", "Artist P", "Library"), ("trk_q", "Artist Q", "Library")],
                [("trk_r", "Artist R", "Library"), ("trk_s", "Artist S", "Library")],
                [("trk_t", "Artist T", "Library"), ("trk_u", "Artist U", "Library")],
            ]
            chunk, row = _day_sessions(date_iso, sessions, row_start=row)
            events.extend(chunk)
        events.append(_event(row, _ms("2025-09-01", hour=0), track="trk_z", artist="Artist Z"))
        result = cooccurrence.analyze_events(
            events,
            expected_segments=len(events),
            expected_ms=sum(e.duration_ms for e in events),
            run_sensitivity=False,
        )
        discovery = result["networks"]["artist"]["discovery"]
        summary = discovery["replication_summary"]
        self.assertGreaterEqual(discovery["selected"], 1)
        self.assertEqual(summary.get("no_replication_cooccurrence"), discovery["selected"])
        self.assertEqual(summary.get("opposite_direction", 0), 0)
        self.assertEqual(summary.get("insufficient_replication_support", 0), 0)
        self.assertEqual(summary.get("not_confirmed", 0), 0)
        self.assertEqual(summary.get("confirmed", 0), 0)
        self.assertEqual(sum(summary.values()), discovery["selected"])

    def test_bh_adjustment_controls_multiplicity(self) -> None:
        q = cooccurrence._bh_adjust([("a", 0.01), ("b", 0.04), ("c", 0.2)])
        self.assertAlmostEqual(q["a"], 0.03)
        self.assertAlmostEqual(q["b"], 0.06)
        self.assertAlmostEqual(q["c"], 0.2)
        self.assertEqual(cooccurrence._bh_adjust([]), {})

    def test_pair_stats_separates_effect_from_frequency(self) -> None:
        item_day_i = {0: 2}
        item_day_j = {0: 1}
        day_c = {0: 0.2}
        day_period = {0: "discovery"}
        stats = cooccurrence._pair_stats(
            item_day_i, item_day_j, day_c, {0: 1}, day_period, None
        )
        self.assertAlmostEqual(stats["expected"], 0.4)
        self.assertEqual(stats["sessions"], 1)
        self.assertEqual(stats["days"], 1)
        self.assertGreater(stats["log2_effect"], 0)
        self.assertEqual(stats["eligible_days"], 1)
