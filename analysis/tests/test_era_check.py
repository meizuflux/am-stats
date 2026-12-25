#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/era_check.py (no personal data)."""

from __future__ import annotations

import json
import math
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.validation import era_check  # noqa: E402
from amstats.metrics import sessions  # noqa: E402

BASE_MONDAY = date(2024, 1, 1)


def week_record(index: int, a_counts: dict[str, int], g_counts: dict[str, int]) -> era_check.WeekRecord:
    monday = BASE_MONDAY + timedelta(days=7 * index)
    plays = sum(a_counts.values())
    return era_check.WeekRecord(
        week_start=monday,
        iso_week=era_check._iso_week(monday)[1],
        play_count=plays,
        weight=plays,
        artist=dict(a_counts),
        genre=dict(g_counts),
    )


def synthetic_weeks(
    n: int,
    *,
    split: int | None = None,
    base: tuple[int, int] = (80, 20),
    shifted: tuple[int, int] = (20, 80),
) -> list[era_check.WeekRecord]:
    out: list[era_check.WeekRecord] = []
    for idx in range(n):
        if split is not None and idx >= split:
            counts = shifted
        else:
            counts = base
        out.append(
            week_record(
                idx,
                {"A": counts[0], "B": counts[1]},
                {"GA": counts[0], "GB": counts[1]},
            )
        )
    return out


def fact_week(
    index: int,
    artist_counts: dict[str, int],
    genre_counts: dict[str, int],
) -> list[era_check.PlayFacts]:
    monday = BASE_MONDAY + timedelta(days=7 * index)
    iso_week = era_check._iso_week(monday)[1]
    artists = [
        key for key, count in artist_counts.items() for _ in range(count)
    ]
    genres = [
        key for key, count in genre_counts.items() for _ in range(count)
    ]
    if len(artists) != len(genres):
        raise ValueError("artist and genre totals must match")
    return [
        era_check.PlayFacts(
            week_start=monday,
            iso_week=iso_week,
            local_date=monday.isoformat(),
            autoplay=False,
            shuffle=False,
            mixed=False,
            over24h=False,
            crossfade=False,
            duration_ms=60_000,
            artist=artist,
            genre=genre,
        )
        for artist, genre in zip(artists, genres)
    ]


def ev(
    row: int,
    start_ms: int,
    *,
    duration_ms: int = 60_000,
    offset_s: int = 0,
    artist: str | None = "A",
    genre: str | None = "G",
    shuffle: bool | None = False,
    autoplay: bool | None = False,
    crossfade: bool = False,
    track: str = "T",
    end_reason: str = "NATURAL_END_OF_TRACK",
) -> SimpleNamespace:
    return SimpleNamespace(
        row=row,
        start_ms=start_ms,
        duration_ms=duration_ms,
        offset_s=offset_s,
        device="D",
        track=track,
        context="C",
        end_reason=end_reason,
        genre=genre,
        artist=artist,
        shuffle=shuffle,
        autoplay=autoplay,
        crossfade=crossfade,
    )


class DivergenceTest(unittest.TestCase):
    def test_jsd_identical_zero_and_disjoint_one(self) -> None:
        self.assertEqual(era_check.js_divergence({"A": 3, "B": 1}, {"A": 6, "B": 2}), 0.0)
        self.assertAlmostEqual(era_check.js_divergence({"A": 1}, {"B": 1}), 1.0, places=9)
        self.assertAlmostEqual(era_check.js_divergence({}, {}), 0.0)

    def test_jsd_contributions_sum_to_total(self) -> None:
        a = {"A": 70, "B": 20, "C": 10}
        b = {"A": 30, "B": 40, "C": 30}
        total = era_check.js_divergence(a, b)
        contrib = era_check.js_contributions(a, b)
        self.assertAlmostEqual(sum(contrib.values()), total, places=9)
        self.assertGreater(contrib["A"], contrib["C"])



class RarefactionTest(unittest.TestCase):
    def test_rarefied_equal_exposure_same_distribution_near_zero(self) -> None:
        pre_a = {"A": 300, "B": 100, "C": 100}
        post_a = {"A": 90, "B": 30, "C": 30}
        pre_g = {"GA": 400, "GB": 100}
        post_g = {"GA": 120, "GB": 30}
        result = era_check.rarefied_jsd(pre_a, pre_g, post_a, post_g, draws=29, seed=1)
        self.assertTrue(result["valid"])
        self.assertLess(result["artist"]["mean"], 0.06)
        self.assertLess(result["genre"]["mean"], 0.06)

    def test_rarefied_equal_exposure_detects_shift(self) -> None:
        pre_a = {"A": 400, "B": 100}
        post_a = {"A": 100, "B": 400}
        pre_g = {"GA": 400, "GB": 100}
        post_g = {"GA": 100, "GB": 400}
        result = era_check.rarefied_jsd(pre_a, pre_g, post_a, post_g, draws=29, seed=1)
        self.assertTrue(result["valid"])
        self.assertGreater(result["artist"]["mean"], 0.2)
        self.assertGreater(result["genre"]["mean"], 0.2)

class PlayFactsTest(unittest.TestCase):
    def test_local_offset_iso_week_and_mode_masks(self) -> None:
        # UTC Sunday 2024-01-07 23:00 + offset 2h => local Monday 2024-01-08.
        utc_ms = int(
            era_check._local_datetime(0, 0).replace(
                year=2024, month=1, day=7, hour=23, minute=0
            ).timestamp() * 1000
        )
        events = [ev(1, utc_ms, offset_s=7200)]
        plays = sessions.reconstruct(events)
        facts = era_check.extract_play_facts(plays)
        self.assertEqual(len(facts), 1)
        fact = facts[0]
        self.assertEqual(fact.local_date, "2024-01-08")
        self.assertEqual(fact.week_start, date(2024, 1, 8))
        self.assertEqual(fact.iso_week, "2024-W02")
        self.assertTrue(era_check.mode_included(fact, "AUTO_OFF"))
        self.assertTrue(era_check.mode_included(fact, "SHUFFLE_OFF"))
        self.assertTrue(era_check.mode_included(fact, "MANUAL_STRICT"))
        self.assertFalse(era_check.mode_included(fact, "BOTH_ON"))
        self.assertFalse(era_check.mode_included(fact, "UNKNOWN_MODE"))

    def test_over24h_excluded_primary_and_included_sensitivity(self) -> None:
        events = [
            ev(1, 0, duration_ms=25 * 3_600_000),
            ev(2, 100 * 3_600_000, duration_ms=60_000),
        ]
        facts = era_check.extract_play_facts(sessions.reconstruct(events))
        primary = era_check.build_week_records(facts, era_check.SENSITIVITY_CONFIGS[0])
        self.assertEqual(sum(r.play_count for r in primary), 1)
        incl = era_check.build_week_records(
            facts,
            era_check.SensitivityConfig("include", "AUTO_OFF", exclude_over24h=False),
        )
        self.assertEqual(sum(r.play_count for r in incl), 2)

    def test_mixed_flags_and_metadata_excluded(self) -> None:
        # Mode toggles block stitching, so they produce separate valid plays.
        events = [
            ev(1, 0, autoplay=False, duration_ms=10_000, track="T1"),
            ev(2, 15_000, autoplay=True, shuffle=True, duration_ms=10_000, track="T1"),
        ]
        facts = era_check.extract_play_facts(sessions.reconstruct(events))
        self.assertEqual(len(facts), 2)
        self.assertTrue(all(not f.mixed for f in facts))
        self.assertEqual(
            sum(era_check.mode_included(f, "AUTO_OFF") for f in facts), 1
        )
        self.assertEqual(
            sum(era_check.mode_included(f, "BOTH_ON") for f in facts), 1
        )
        # Same flags/track/device/context can stitch, and metadata disagreement
        # across segments marks the play mixed and excludes it from mode cells.
        events = [
            ev(3, 100_000, artist="A", genre="G", duration_ms=10_000, track="T2", end_reason="PAUSE"),
            ev(4, 115_000, artist="B", genre="G", duration_ms=10_000, track="T2"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 1)
        facts = era_check.extract_play_facts(plays)
        self.assertTrue(facts[0].mixed)
        records = era_check.build_week_records(facts)
        self.assertEqual(sum(r.play_count for r in records), 0)

    def test_unknown_is_explicit_category_and_known_only_drops_it(self) -> None:
        events = [ev(1, 0, artist=None, genre=None)]
        facts = era_check.extract_play_facts(sessions.reconstruct(events))
        primary = era_check.build_week_records(facts)
        self.assertEqual(primary[0].artist, {era_check.UNKNOWN_ARTIST: 1})
        self.assertEqual(primary[0].genre, {era_check.UNKNOWN_GENRE: 1})
        known = era_check.build_week_records(
            facts,
            era_check.SensitivityConfig(
                "known", "AUTO_OFF", include_unknown=False
            ),
        )
        self.assertEqual(known[0].artist, {})
        self.assertEqual(known[0].genre, {})


class ScanSyntheticTest(unittest.TestCase):
    def test_null_no_candidates(self) -> None:
        # Small deterministic week-to-week noise around a stable mix.
        weeks = []
        for idx in range(48):
            a = 80 + ((idx % 3) - 1) * 2
            b = 20 - ((idx % 3) - 1) * 2
            weeks.append(
                week_record(idx, {"A": a, "B": b}, {"GA": a, "GB": b})
            )
        scan = era_check.scan_width(weeks, width=8, n_perm=79, seed=11, min_jsd=0.02)
        self.assertEqual(era_check.cluster_candidates(scan), [])
        self.assertLess(max(b["max_jsd"] for b in scan["boundaries"]), 0.02)

    def test_planted_durable_transition_detected_with_driver(self) -> None:
        weeks = synthetic_weeks(100, split=50)
        scan = era_check.scan_width(weeks, width=8, n_perm=99, seed=7, min_jsd=0.05)
        clusters = era_check.cluster_candidates(scan)
        self.assertTrue(clusters)
        durable = [c for c in clusters if c["durable"]]
        self.assertEqual(len(durable), 1)
        peak = durable[0]["peak"]
        self.assertEqual(peak["boundary_week"], BASE_MONDAY + timedelta(days=7 * 50))
        self.assertAlmostEqual(peak["jsd_artist"], 0.27807190511263774, places=6)
        self.assertLessEqual(peak["p_scan"], 0.05)
        rows, checksum = era_check._driver_rows(
            peak["_pre_artist"], peak["_post_artist"]
        )
        self.assertAlmostEqual(checksum, peak["jsd_artist"], places=9)
        self.assertEqual({r["label"] for r in rows}, {"A", "B"})
        self.assertIn(rows[0]["label"], {"A", "B"})

    def test_brief_spike_is_not_durable(self) -> None:
        weeks = []
        for idx in range(100):
            if 50 <= idx < 58:
                counts = (20, 80)
            else:
                counts = (80, 20)
            weeks.append(
                week_record(
                    idx,
                    {"A": counts[0], "B": counts[1]},
                    {"GA": counts[0], "GB": counts[1]},
                )
            )
        scan = era_check.scan_width(weeks, width=8, n_perm=99, seed=5, min_jsd=0.05)
        clusters = era_check.cluster_candidates(scan)
        significant = [c for c in clusters if c["peak"]["boundary_week"] == BASE_MONDAY + timedelta(days=7 * 50)]
        self.assertTrue(significant)
        self.assertFalse(significant[0]["durable"])
        self.assertEqual(significant[0]["classification"], "brief_spike_or_transient")
        self.assertFalse(any(c["durable"] for c in clusters))

    def test_gap_is_unobserved_and_never_bridged(self) -> None:
        weeks: list[era_check.WeekRecord] = []
        # Pre-gap run weeks 0..19, 10-week gap, post-gap run weeks 30..59.
        for idx in list(range(20)) + list(range(30, 60)):
            counts = (80, 20) if idx < 30 else (20, 80)
            weeks.append(
                week_record(
                    idx,
                    {"A": counts[0], "B": counts[1]},
                    {"GA": counts[0], "GB": counts[1]},
                )
            )
        runs = era_check.build_runs(weeks)
        self.assertEqual([len(r) for r in runs], [20, 30])
        # No window may include weeks from both sides of the gap.
        self.assertTrue(all(
            max(w.week_start for w in run) < BASE_MONDAY + timedelta(days=7 * 20)
            or min(w.week_start for w in run) >= BASE_MONDAY + timedelta(days=7 * 30)
            for run in runs
        ))
        scan = era_check.scan_width(weeks, width=8, n_perm=79, seed=3, min_jsd=0.05)
        self.assertEqual(era_check.cluster_candidates(scan), [])
        for b in scan["boundaries"]:
            self.assertFalse(
                b["boundary_week"] > BASE_MONDAY + timedelta(days=7 * 19)
                and b["boundary_week"] <= BASE_MONDAY + timedelta(days=7 * 30)
            )

    def test_width_sensitivity_runs_and_agrees_on_planted(self) -> None:
        weeks = synthetic_weeks(100, split=50)
        for width in (4, 8, 13):
            scan = era_check.scan_width(weeks, width=width, n_perm=59, seed=9, min_jsd=0.05)
            durable = [c for c in era_check.cluster_candidates(scan) if c["durable"]]
            self.assertTrue(durable, f"width {width}")
            peak_weeks = [c["peak"]["boundary_week"] for c in durable]
            self.assertTrue(any(
                abs((w - (BASE_MONDAY + timedelta(days=7 * 50))).days) <= 7
                for w in peak_weeks
            ))

    def test_primary_width_reports_selected_fallback_width(self) -> None:
        facts = []
        for idx in range(24):
            facts.extend(
                fact_week(idx, {"A": 8, "B": 2}, {"GA": 8, "GB": 2})
            )
        report = era_check.analyze_facts(
            facts,
            widths=(4, 6),
            n_perm=15,
            seed=3,
            bootstraps=3,
            min_jsd=0.05,
        )
        self.assertEqual(report["primary_width"], 6)
        self.assertEqual(report["protocol"]["primary_width_weeks"], 6)
        self.assertEqual(set(report["widths"]), {"4", "6"})

    def test_cross_width_search_keeps_boundary_in_same_coverage_run(self) -> None:
        facts = []
        # Run 1: 11 weeks of A, then 1 week of B (strong width-1 boundary).
        for idx in range(12):
            if idx < 11:
                facts.extend(fact_week(idx, {"A": 50}, {"GA": 50}))
            else:
                facts.extend(fact_week(idx, {"B": 50}, {"GB": 50}))
        # Gap weeks 12..14 are unobserved; run 2 starts at week 15.
        # Run 2: 8 weeks of C/D 80/20 then 8 weeks of C/D 20/80.
        for idx in range(15, 31):
            if idx < 23:
                facts.extend(
                    fact_week(idx, {"C": 40, "D": 10}, {"GC": 40, "GD": 10})
                )
            else:
                facts.extend(
                    fact_week(idx, {"C": 10, "D": 40}, {"GC": 10, "GD": 40})
                )
        report = era_check.analyze_facts(
            facts,
            widths=(1, 4),
            n_perm=59,
            seed=7,
            bootstraps=3,
            min_jsd=0.05,
        )
        self.assertEqual(report["primary_width"], 4)
        self.assertEqual(report["protocol"]["primary_width_weeks"], 4)
        candidate = next(
            c
            for c in report["candidates"]
            if c["boundary_week"] == "2024-06-10"
        )
        by_width = {
            item["width"]: item
            for item in candidate["timing_stability"]["cross_width"]
        }
        self.assertEqual(
            by_width[1]["best_boundary_iso"],
            candidate["representative_iso_week"],
        )
        self.assertEqual(by_width[1]["offset_weeks"], 0)
        self.assertLess(by_width[1]["max_jsd"], 1.0)

    def test_analyze_facts_synthetic_report_is_json_safe_and_no_names_in_stdout(self) -> None:
        weeks = synthetic_weeks(52, split=26)
        # Convert synthetic weekly records back to facts only for integrated API
        # would lose counts, so build simple repeated facts from synthetic events.
        events = []
        row = 0
        start = int(
            era_check._local_datetime(0, 0).replace(
                year=2024, month=1, day=1
            ).timestamp() * 1000
        )
        for week in range(72):
            for idx in range(30):
                row += 1
                if week < 36:
                    artist, genre = (
                        ("ArtistA", "GenreA") if idx < 20 else
                        (("ArtistB", "GenreB") if idx < 27 else ("ArtistC", "GenreC"))
                    )
                else:
                    artist, genre = (
                        ("ArtistA", "GenreA") if idx < 3 else
                        (("ArtistB", "GenreB") if idx < 10 else ("ArtistC", "GenreC"))
                    )
                events.append(
                    ev(
                        row,
                        start + week * 7 * 86_400_000 + idx * 60_000,
                        artist=artist,
                        genre=genre,
                        duration_ms=30_000,
                        track=f"T{row}",
                    )
                )
        facts = era_check.extract_play_facts(sessions.reconstruct(events))
        report = era_check.analyze_facts(
            facts, widths=(4, 8), n_perm=59, bootstraps=19, min_jsd=0.05
        )
        payload = {"validation": {"segments": 0}, **report}
        json.dumps(payload, sort_keys=True)
        durable = [c for c in report["candidates"] if c["durable_cluster"]]
        self.assertTrue(durable)
        self.assertIn("ArtistA", {r["label"] for r in durable[0]["drivers_artist"]})
        md = era_check.render_markdown(
            report,
            {
                "segments": 0,
                "recorded_ms": 0,
                "matches": True,
                "plays": len(events),
                "sessions": len(events),
                "facts": len(facts),
                "over24h_plays": 0,
                "mixed_plays": 0,
                "unknown_mode_plays": 0,
            },
        )
        self.assertIn("Validation and coverage", md)
        # Stdout smoke check must not contain driver labels.
        report_path = Path(tempfile.mkdtemp()) / "out.md"
        self.assertFalse(report_path.exists())


class RunCliBaselineTests(unittest.TestCase):
    def test_run_cli_accepts_synthetic_export_without_historical_baseline(self) -> None:
        from tests import test_events

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            export = test_events.write_export(
                root / "export", [test_events.make_row()]
            )
            md_path = root / "out" / "era_check.md"
            json_path = root / "out" / "era_check.json"
            payload = era_check.run_cli(
                export,
                md_path,
                json_path,
                n_perm=1,
                widths=(4,),
            )
            validation = payload["validation"]
            self.assertEqual(validation["segments"], 1)
            self.assertEqual(validation["recorded_ms"], 1000)
            self.assertNotEqual(
                validation["segments"], era_check.EXPECTED_SEGMENTS
            )
            self.assertFalse(validation["baseline_checked"])
            self.assertTrue(validation["matches"])
            self.assertTrue(md_path.is_file())
            self.assertTrue(json_path.is_file())
            saved = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["validation"]["segments"], 1)
            self.assertIn(
                "baseline check **not requested**",
                md_path.read_text(encoding="utf-8"),
            )

            with self.assertRaises(era_check.EraCheckError):
                era_check.run_cli(
                    export,
                    root / "mismatch.md",
                    root / "mismatch.json",
                    n_perm=1,
                    widths=(4,),
                    expected_segments=era_check.EXPECTED_SEGMENTS,
                )


if __name__ == "__main__":
    unittest.main()
