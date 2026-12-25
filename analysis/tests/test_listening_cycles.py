#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/listening_cycles.py (no personal data)."""

from __future__ import annotations

import json
import math
import random
import sys
import tempfile
import unittest
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.metrics import listening_cycles as lc  # noqa: E402

HOUR_MS = 3_600_000
DAY_MS = 86_400_000
BASE_MONDAY = date(2025, 1, 6)


@dataclass
class FakeEvent:
    row: int
    start_ms: int
    duration_ms: int
    offset_s: int = 0
    device: str | None = "dev_a"
    track: str | None = "trk_x"
    context: str | None = "LIBRARY"
    end_reason: str = "NATURAL_END"
    genre: str | None = "Rock"
    artist: str | None = "Artist"
    shuffle: bool | None = False
    autoplay: bool | None = False
    crossfade: bool = False


def utc_ms(d: date, hour: int = 0, minute: int = 0) -> int:
    dt = datetime(d.year, d.month, d.day, hour, minute, tzinfo=timezone.utc)
    return int(dt.timestamp() * 1000)


def make_event(row: int, when_ms: int, *, track: str | None, duration_ms: int = 70_000,
               autoplay: bool | None = False, shuffle: bool | None = False,
               end_reason: str = "NATURAL_END", device: str | None = "dev_a") -> FakeEvent:
    return FakeEvent(
        row=row, start_ms=when_ms, duration_ms=duration_ms, track=track,
        autoplay=autoplay, shuffle=shuffle, end_reason=end_reason, device=device,
    )


def clock_events(start: date, end: date, row_start: int = 0) -> tuple[list[FakeEvent], int]:
    """Substantial-below activity clock every 6h: keeps observed spells continuous."""
    events: list[FakeEvent] = []
    row = row_start
    t = utc_ms(start, 0, 0)
    stop = utc_ms(end, 0, 0) + DAY_MS
    while t <= stop:
        events.append(make_event(row, t, track="trk_clock", duration_ms=1_000))
        row += 1
        t += 6 * HOUR_MS
    return events, row


def event_time(week_index: int, offset_hours: float) -> int:
    base = utc_ms(BASE_MONDAY, 0, 0) + week_index * 7 * DAY_MS
    return base + int(offset_hours * HOUR_MS)


def build_fatigue_events(*, seed: int = 7, tracks: int = 70, weeks: int = 12,
                         effect_early: float = 0.0, effect_late: float = 0.0) -> list[FakeEvent]:
    """Markov weekly plays; burst label alters next-week count when planted."""
    rng = random.Random(seed)
    clock, row = clock_events(BASE_MONDAY - timedelta(days=3), BASE_MONDAY + timedelta(days=7 * (weeks + 2)))
    events = list(clock)
    base = 3.0
    for t_idx in range(tracks):
        track = f"trk_{t_idx:064x}"
        current = max(1, min(6, int(round(base + rng.uniform(-2, 2)))))
        prev_burst = False
        burst_history: list[bool] = []
        for w in range(weeks):
            if w > 0:
                effect = effect_early if w <= weeks // 2 else effect_late
                shift = -2.1 if prev_burst else 0.0
                target = base + 0.35 * (current - base) + shift * (effect / 2.1) + rng.gauss(0, 1.15)
                current = max(1, min(6, int(round(target))))
            # Burst label independent of outcome given current count; balance counts >=4.
            if current >= 4:
                burst = rng.random() < 0.5
            else:
                burst = False
            if burst:
                # First two plays within 12h, remaining later but still marked.
                offsets = [0.0, 4.0, 30.0, 55.0, 80.0, 105.0][:current]
            else:
                # Consecutive spacing >= 26h -> no 24h two-play window.
                offsets = [0.0, 28.0, 56.0, 84.0, 112.0, 140.0][:current]
            for h in offsets:
                events.append(make_event(row, event_time(w, h), track=track))
                row += 1
            prev_burst = burst
            burst_history.append(burst)
    return events


def build_rediscovery_events(*, seed: int = 11, n_per_arm: int = 35) -> list[FakeEvent]:
    """Tracks with observed dormancy windows; burst origins return more often."""
    rng = random.Random(seed)
    # Timeline: 200 days continuous clock, all origins in days 5..70, observation to day 200.
    start = date(2025, 1, 6)
    clock, row = clock_events(start, start + timedelta(days=280))
    events = list(clock)
    origin_base = utc_ms(start, 12, 0)
    for arm in ("burst", "nonburst"):
        for i in range(n_per_arm):
            track = f"trk_{arm}_{i:040x}"
            origin_day = 5 + 2 * (i % 50)
            origin = origin_base + origin_day * DAY_MS
            warmup = origin - 5 * DAY_MS
            events.append(make_event(row, warmup, track=track))
            row += 1
            if arm == "burst":
                partner = origin - 2 * HOUR_MS
                events.append(make_event(row, partner, track=track))
                row += 1
                prob = 0.8
            else:
                prob = 0.2
            events.append(make_event(row, origin, track=track))
            row += 1
            if rng.random() < prob:
                events.append(make_event(row, origin + 40 * DAY_MS, track=track))
                row += 1
    events.sort(key=lambda e: (e.start_ms, e.row))
    for idx, e in enumerate(events):
        e.row = idx
    return events


def small_cfg(**overrides) -> lc.ListeningConfig:
    defaults = dict(
        bootstrap_replicates=90,
        permutation_replicates=90,
        min_treated=12,
        min_comparison=12,
        min_strata=2,
        min_comparison_cell=2,
        min_coverage=0.5,
    )
    defaults.update(overrides)
    return lc.ListeningConfig(**defaults)


class HelperTests(unittest.TestCase):
    def test_adjust_pvalues_and_wilson(self) -> None:
        self.assertEqual(lc.adjust_pvalues([0.01, 0.04, None, 0.03], "bh"), (0.03, 0.04, None, 0.04))
        by = lc.adjust_pvalues([0.01, 0.04], "by")
        self.assertTrue(all(v is not None and v >= p for v, p in zip(by, [0.01, 0.04])))
        with self.assertRaises(ValueError):
            lc.adjust_pvalues([0.1], "bad")
        w = lc._wilson(5, 10)
        self.assertAlmostEqual(w["rate"], 0.5)
        self.assertLess(w["ci_low"], 0.5)
        self.assertGreater(w["ci_high"], 0.5)
        self.assertIsNone(lc._wilson(0, 0)["rate"])

    def test_config_validation(self) -> None:
        with self.assertRaises(ValueError):
            lc.ListeningConfig(min_duration_ms=0)
        with self.assertRaises(ValueError):
            lc.ListeningConfig(bootstrap_replicates=5)
        with self.assertRaises(ValueError):
            lc.ListeningConfig(confidence=1.0)
        with self.assertRaises(ValueError):
            lc.ListeningConfig(adjust_method="none")

    def test_activity_covers_gaps_and_active_window(self) -> None:
        day = DAY_MS
        act = lc.Activity([0, day, 2 * day, 2 * day + 1, 3 * day, 80 * day, 81 * day], gap_ms=7 * day)
        self.assertEqual(len(act.spell_starts), 2)
        self.assertTrue(act.observed_window(0, 3 * day))
        self.assertFalse(act.covers(3 * day, 4 * day))
        self.assertFalse(act.covers(2 * day, 80 * day))
        self.assertTrue(act.observed_window(80 * day, 81 * day))
        self.assertFalse(act.active_between(3 * day + 1, 4 * day - 1))

    def test_burst_detection_flags_close_repeats(self) -> None:
        cfg = lc.ListeningConfig()
        plays = [
            lc.PlayRec("trk_a", event_time(0, 0), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01"),
            lc.PlayRec("trk_a", event_time(0, 4), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01"),
            lc.PlayRec("trk_a", event_time(0, 40), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01"),
            lc.PlayRec("trk_a", event_time(0, 90), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01"),
            lc.PlayRec("trk_a", event_time(0, 93), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01"),
        ]
        marked, sizes = lc.burst_indices(plays, cfg)
        self.assertEqual(sizes, [2, 2])
        self.assertEqual(marked, {0, 1, 3, 4})
        marked3, sizes3 = lc.burst_indices(plays, cfg, burst_min_plays=3)
        self.assertEqual(sizes3, [])
        self.assertEqual(marked3, set())


    def test_burst_detection_marks_chained_overlapping_windows(self) -> None:
        cfg = lc.ListeningConfig()
        plays = [
            lc.PlayRec("trk_a", event_time(0, hour), 70_000, False, False, False, BASE_MONDAY, utc_ms(BASE_MONDAY), "2025Q1", "2025-01")
            for hour in (0, 20, 40)
        ]
        marked, sizes = lc.burst_indices(plays, cfg)
        self.assertEqual(marked, {0, 1, 2})
        self.assertEqual(sizes, [3])
        marked3, sizes3 = lc.burst_indices(plays, cfg, burst_min_plays=3)
        self.assertEqual(marked3, set())
        self.assertEqual(sizes3, [])


class FiltersAndCoverageTests(unittest.TestCase):
    def test_conservative_filters_modes_over24_and_threshold(self) -> None:
        start = BASE_MONDAY
        events, row = clock_events(start, start + timedelta(days=20))
        t = utc_ms(start + timedelta(days=3), 12, 0)
        events.extend([
            make_event(row + 0, t, track="trk_a", duration_ms=70_000, autoplay=False),
            make_event(row + 1, t + DAY_MS, track="trk_b", duration_ms=70_000, autoplay=True),
            make_event(row + 2, t + 2 * DAY_MS, track="trk_c", duration_ms=40_000, autoplay=False),
            make_event(row + 3, t + 3 * DAY_MS, track="trk_d", duration_ms=25 * HOUR_MS, autoplay=False),
            make_event(row + 4, t + 4 * DAY_MS, track=None, duration_ms=70_000, autoplay=False),
            make_event(row + 5, t + 5 * DAY_MS, track="trk_f", duration_ms=70_000, autoplay=None, shuffle=None),
        ])
        cfg = small_cfg()
        report = lc.analyze_events(events, cfg, run_sensitivity=True)
        cov = report["coverage"]
        self.assertEqual(cov["track_missing"]["events"], 1)
        self.assertEqual(cov["over_24h_events"], 1)
        primary_tracks = {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, mode="autoplay_off")}
        self.assertEqual(primary_tracks, {"trk_a"})
        self.assertEqual(report["primary"]["plays"], 1)
        sens = report["sensitivity"]
        self.assertIn("trk_c", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, min_duration_ms=30_000)})
        self.assertNotIn("trk_c", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, min_duration_ms=120_000)})
        self.assertGreater(sens["over_24h_included"]["plays"], report["primary"]["plays"])
        self.assertIn("trk_b", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, mode="autoplay_on")})
        self.assertIn("trk_f", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, mode="all_modes")})
        self.assertNotIn("trk_f", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, mode="known_mode")})
        self.assertNotIn("trk_f", {p.track for p in lc.filter_plays(lc.build_plays(events), cfg, mode="autoplay_off")})
        self.assertTrue(report["reconciliation"]["play_duration_conserved"])
        summary = lc.format_summary(report)
        self.assertNotIn("trk_", summary)
        self.assertIn("segments_match", summary)


class GapsAndCensoringTests(unittest.TestCase):
    def test_long_gaps_are_unobserved_not_zero_outcomes(self) -> None:
        start = BASE_MONDAY
        gap_start_day = 10
        # Activity spell 1: days 0..12; long 60-day gap; spell 2: days 72..120.
        points = [utc_ms(start + timedelta(days=d), 12, 0) for d in range(0, 13)]
        points += [utc_ms(start + timedelta(days=d), 12, 0) for d in range(72, 121)]
        activity = lc.Activity(points, 7 * DAY_MS)
        self.assertEqual(len(activity.spell_starts), 2)
        self.assertEqual(len(activity.gaps_ms), 1)
        self.assertGreater(activity.gaps_ms[0], 30 * DAY_MS)

        # Track plays in week 1 (next week crosses gap) and week 11 (inside second spell).
        p1 = lc.PlayRec("trk_gap", utc_ms(start + timedelta(days=1), 12, 0), 70_000, False, False, False,
                        start + timedelta(days=1), utc_ms(start), "2025Q1", "2025-02")
        p2 = lc.PlayRec("trk_gap", utc_ms(start + timedelta(days=73), 12, 0), 70_000, False, False, False,
                        start + timedelta(days=73), utc_ms(start + timedelta(days=70)), "2025Q1", "2025-03")
        episodes, stats = lc.weekly_episodes({"trk_gap": [p1, p2]}, activity, lc.ListeningConfig())
        # Week of p1 has next week unobserved across the gap; week of p2 has previous week unobserved.
        self.assertEqual(episodes, [])
        self.assertGreater(stats["skipped_unobserved_window"], 0)

        # Return opportunity for p1 target crosses gap -> excluded, not counted as failure.
        records, rstats = lc.return_opportunities({"trk_gap": [p1, p2]}, activity, lc.ListeningConfig())
        self.assertTrue(all(r.origin_ms != p1.start_ms for r in records))
        self.assertGreater(rstats["excluded_unobserved_window"], 0)

    def test_discovery_right_censoring_and_opportunity(self) -> None:
        start = BASE_MONDAY
        activity = lc.Activity([utc_ms(start + timedelta(days=d), 12, 0) for d in range(0, 30)], 7 * DAY_MS)
        p_early = lc.PlayRec("trk_e", utc_ms(start, 12, 0), 70_000, False, False, False, start, utc_ms(start), "2025Q1", "2025-01")
        p_repeat = lc.PlayRec("trk_e", utc_ms(start + timedelta(days=2), 12, 0), 70_000, False, False, False,
                              start + timedelta(days=2), utc_ms(start), "2025Q1", "2025-01")
        p_late = lc.PlayRec("trk_l", utc_ms(start + timedelta(days=28), 12, 0), 70_000, False, False, False,
                            start + timedelta(days=28), utc_ms(start + timedelta(days=28)), "2025Q1", "2025-01")
        tracks = {"trk_e": [p_early, p_repeat], "trk_l": [p_late]}
        records, stats = lc.discovery_records(tracks, activity, lc.ListeningConfig())
        self.assertEqual(stats["eligible"], 1)
        self.assertEqual(stats["converted"], 1)
        self.assertEqual(stats["excluded_right_censored"], 1)
        self.assertEqual(len(records), 1)


class FatigueInferenceTests(unittest.TestCase):
    def test_null_has_no_detected_fatigue_and_regression_to_mean_controlled(self) -> None:
        events = build_fatigue_events(seed=7, tracks=70, weeks=12, effect_early=0.0, effect_late=0.0)
        cfg = small_cfg()
        report = lc.analyze_events(events, cfg, run_sensitivity=False)
        res = report["primary"]["fatigue"]["matched"]["outcomes"]["next_plays"]
        self.assertTrue(res["supported"])
        self.assertLess(abs(res["effect"]), 0.45)
        self.assertIsNotNone(res["ci_low"])
        self.assertLessEqual(res["ci_low"], 0.0)
        self.assertGreaterEqual(res["ci_high"], 0.0)
        # Multiple testing metadata exists even when p-values unsupported.
        self.assertIn("multiple_testing", report)

    def test_planted_fatigue_signal_replicates_chronologically(self) -> None:
        events = build_fatigue_events(seed=9, tracks=70, weeks=14, effect_early=2.1, effect_late=2.1)
        report = lc.analyze_events(events, small_cfg(), run_sensitivity=False)
        fatigue = report["primary"]["fatigue"]["matched"]["outcomes"]
        res = fatigue["next_plays"]
        self.assertTrue(res["supported"])
        self.assertLess(res["effect"], -0.5)
        self.assertLess(res["ci_high"], 0.0)
        self.assertLess(res["p_value"], 0.05)
        rep = report["primary"]["chronological_replication"]["fatigue_matched"]
        self.assertTrue(rep["replicated"])
        self.assertLess(rep["early"]["outcomes"]["next_plays"]["effect"], 0.0)
        self.assertLess(rep["late"]["outcomes"]["next_plays"]["effect"], 0.0)

    def test_planted_signal_one_half_fails_chronological_replication(self) -> None:
        events = build_fatigue_events(seed=13, tracks=70, weeks=14, effect_early=2.1, effect_late=0.0)
        report = lc.analyze_events(events, small_cfg(), run_sensitivity=False)
        rep = report["primary"]["chronological_replication"]["fatigue_matched"]
        self.assertFalse(rep["replicated"])

    def test_sensitivity_thresholds_change_counts(self) -> None:
        events = build_fatigue_events(seed=15, tracks=25, weeks=8, effect_early=2.1, effect_late=2.1)
        report = lc.analyze_events(events, small_cfg(), run_sensitivity=True)
        sens = report["sensitivity"]
        self.assertEqual(set(sens["duration_thresholds"]), {"30000", "60000", "120000"})
        self.assertLess(sens["duration_thresholds"]["120000"]["plays"],
                        sens["duration_thresholds"]["30000"]["plays"])
        self.assertEqual(set(sens["intense_min_week_plays"]), {"3", "4", "5"})
        self.assertEqual(set(sens["rediscovery_days"]), {"14", "30", "60"})
        self.assertIn("autoplay_off", sens["modes"])
        self.assertIn("all_modes", sens["modes"])
        self.assertIn("known_genre_artist", sens["known_attribution_only"])
        md = lc.render_markdown(report)
        self.assertIn("known_attribution_only", md)
        self.assertIn("Unsupported confirmatory failure cases", md)


class RediscoveryTests(unittest.TestCase):
    def test_planted_return_after_burst_signal_with_calendar_controls(self) -> None:
        events = build_rediscovery_events(seed=11, n_per_arm=35)
        report = lc.analyze_events(events, small_cfg(), run_sensitivity=False)
        ret = report["primary"]["rediscovery"]
        self.assertEqual(ret["return_rate"]["eligible"] > 0, True)
        assoc = ret["burst_association"]
        self.assertTrue(assoc["supported"])
        self.assertGreater(assoc["effect"], 0.2)
        self.assertGreater(assoc["ci_low"], 0.0)
        self.assertGreater(assoc["p_value"], 0.0)
        self.assertIn("by_quarter", ret["return_rate"])
        # Chronological replication effect is evaluated in both halves.
        rep = report["primary"]["chronological_replication"]["rediscovery_return_after_burst"]
        self.assertIn("early", rep)
        self.assertIn("late", rep)
        self.assertIn("replicated", rep)


class ReportSafetyTests(unittest.TestCase):
    def test_private_reports_and_aggregate_stdout(self) -> None:
        events = build_fatigue_events(seed=7, tracks=12, weeks=6, effect_early=2.1, effect_late=2.1)
        report = lc.analyze_events(events, small_cfg(), run_sensitivity=False)
        summary = lc.format_summary(report)
        self.assertNotIn("trk_", summary)
        self.assertNotIn("2025-01-06", summary)
        with tempfile.TemporaryDirectory() as tmp:
            md_path, json_path = lc.write_reports(report, tmp)
            self.assertTrue(md_path.is_file() and json_path.is_file())
            payload = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(payload["module"], "listening_cycles")
            markdown = md_path.read_text(encoding="utf-8")
            self.assertIn("Private Listening Cycles Report", markdown)
            self.assertNotIn("NoneType", markdown)
            # JSON serialization rejects NaN/inf.
            self.assertNotIn("NaN", json_path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
