#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/diurnal.py (no personal data)."""

from __future__ import annotations

import sys
import unittest
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import diurnal  # noqa: E402

MONDAY = date(2025, 1, 6)


def week_rows(start_monday: date, n_weeks: int, profile) -> list[diurnal.Observation]:
    """One representative day per ISO week; profile(hour) -> (genre, weight) rows."""
    rows: list[diurnal.Observation] = []
    for offset in range(n_weeks):
        day = start_monday + timedelta(days=7 * offset)
        for hour in range(24):
            for genre, weight in profile(hour):
                if weight:
                    rows.append((day, hour, genre, weight))
    return rows


def balanced_profile(genres=("G1", "G2", "G3", "G4", "G5"), per_genre=20, unknown=20):
    def profile(hour: int):
        del hour
        return [(genre, per_genre) for genre in genres] + [(None, unknown)]

    return profile


class InputAndSelectionTests(unittest.TestCase):
    def test_top_genres_training_exposure_only_and_tie_break(self) -> None:
        rows: list[diurnal.Observation] = [
            (MONDAY, 0, "G1", 100),
            (MONDAY, 1, "G2", 90),
            (MONDAY, 2, "G3", 80),
            (MONDAY, 3, "G4", 70),
            (MONDAY, 4, "G5", 60),
            (MONDAY, 5, "G6", 50),
            (MONDAY, 6, None, 1000),
            (MONDAY, 7, "Zero", 0),
        ]
        self.assertEqual(
            diurnal.select_top_genres(rows), ("G1", "G2", "G3", "G4", "G5")
        )
        ties: list[diurnal.Observation] = [
            (MONDAY, 0, "Beta", 10),
            (MONDAY, 0, "Alpha", 10),
            (MONDAY, 0, "Gamma", 10),
        ]
        self.assertEqual(diurnal.select_top_genres(ties, top_n=2), ("Alpha", "Beta"))
        self.assertEqual(diurnal.select_top_genres([]), ())

    def test_validation_rejects_bad_inputs(self) -> None:
        bad_rows = [
            [(datetime(2025, 1, 1), 0, "A", 1)],
            [(MONDAY, 24, "A", 1)],
            [(MONDAY, -1, "A", 1)],
            [(MONDAY, 0, "", 1)],
            [(MONDAY, 0, "A", -1)],
            [(MONDAY, 0, "A", True)],
            [(MONDAY, 0, "A")],
        ]
        for rows in bad_rows:
            with self.assertRaises(ValueError):
                diurnal.select_top_genres(rows)
        with self.assertRaises(ValueError):
            diurnal.fit([(MONDAY, 0, "A", 0)])
        with self.assertRaises(ValueError):
            diurnal.DiurnalConfig(bootstrap_replicates=5)
        with self.assertRaises(ValueError):
            diurnal.DiurnalConfig(adjust_method="bonferroni")

    def test_hourly_shares_keep_known_and_unknown_denominators_separate(self) -> None:
        rows: list[diurnal.Observation] = [
            (MONDAY, 0, "G1", 30),
            (MONDAY, 0, "G2", 10),
            (MONDAY, 0, None, 100),
            (MONDAY, 1, "G1", 5),
        ]
        config = diurnal.DiurnalConfig(
            min_hour_known=20,
            min_supported_weeks=1,
            min_supported_months=1,
            bootstrap_replicates=20,
        )
        result = diurnal.fit(rows, config)
        self.assertEqual(result.selected_genres, ("G1", "G2"))
        hour0 = result.hourly[0]
        self.assertTrue(hour0.supported)
        self.assertEqual(hour0.known_weight, 40)
        self.assertEqual(hour0.unknown_weight, 100)
        self.assertEqual(hour0.total_weight, 140)
        self.assertAlmostEqual(hour0.unknown_share, 100 / 140)
        self.assertAlmostEqual(hour0.known_coverage, 40 / 140)
        self.assertAlmostEqual(hour0.shares["G1"], 0.75)
        self.assertAlmostEqual(hour0.shares["G2"], 0.25)

        # Sparse known cell: shares suppressed, unknown share still computable.
        hour1 = result.hourly[1]
        self.assertFalse(hour1.supported)
        self.assertEqual(hour1.shares, {})
        self.assertAlmostEqual(hour1.unknown_share, 0.0)
        empty = result.hourly[2]
        self.assertFalse(empty.supported)
        self.assertIsNone(empty.unknown_share)


class NullSignalTests(unittest.TestCase):
    def test_balanced_null_yields_zero_contrasts_and_unit_pvalues(self) -> None:
        rows = week_rows(MONDAY, 8, balanced_profile())
        config = diurnal.DiurnalConfig(bootstrap_replicates=120, seed=7)
        result = diurnal.fit(rows, config)
        self.assertEqual(result.selected_genres, ("G1", "G2", "G3", "G4", "G5"))
        self.assertEqual(result.week_blocks, 8)
        self.assertEqual(len(result.hourly), 24)
        for hour in result.hourly:
            self.assertTrue(hour.supported)
            self.assertAlmostEqual(hour.unknown_share, 20 / 120)
            for genre in result.selected_genres:
                self.assertAlmostEqual(hour.shares[genre], 0.2)

        self.assertEqual(len(result.contrasts), 20)
        self.assertEqual(result.family_size, 20)
        for contrast in result.contrasts:
            self.assertTrue(contrast.supported)
            self.assertAlmostEqual(contrast.estimate, 0.0, places=12)
            self.assertAlmostEqual(contrast.ci_low, 0.0, places=12)
            self.assertAlmostEqual(contrast.ci_high, 0.0, places=12)
            self.assertEqual(contrast.p_value, 1.0)
            self.assertEqual(contrast.p_adjusted, 1.0)
            self.assertGreaterEqual(contrast.bootstrap_valid, 110)
            self.assertLessEqual(contrast.bootstrap_valid, 120)
            self.assertIsNone(contrast.reason)

    def test_same_seed_reproduces_exact_result(self) -> None:
        rows = week_rows(MONDAY, 8, balanced_profile())
        config = diurnal.DiurnalConfig(bootstrap_replicates=30, seed=99)
        self.assertEqual(diurnal.fit(rows, config), diurnal.fit(rows, config))


class MonthAdjustmentTests(unittest.TestCase):
    def test_within_month_common_support_removes_calendar_confounding(self) -> None:
        rows: list[diurnal.Observation] = []
        # January: share(A)=0.2 in both arms, exposure concentrated in bin 0.
        for week in range(4):
            day = date(2025, 1, 6) + timedelta(days=7 * week)
            for hour in range(6):
                rows.extend([(day, hour, "A", 20), (day, hour, "B", 80)])
            rows.extend([(day, 6, "A", 2), (day, 6, "B", 8)])
        # February: share(A)=0.8 in both arms, exposure concentrated in rest.
        for week in range(4):
            day = date(2025, 2, 3) + timedelta(days=7 * week)
            for hour in range(6):
                rows.extend([(day, hour, "A", 8), (day, hour, "B", 2)])
            for hour in range(6, 24):
                rows.extend([(day, hour, "A", 80), (day, hour, "B", 20)])

        config = diurnal.DiurnalConfig(bootstrap_replicates=80, seed=11)
        result = diurnal.fit(rows, config)
        focus = [c for c in result.contrasts if c.genre == "A" and c.bin_index == 0][0]
        self.assertTrue(focus.supported)
        self.assertEqual(focus.supported_months, ("2025-01", "2025-02"))
        self.assertAlmostEqual(focus.estimate or 0.0, 0.0, places=12)
        self.assertAlmostEqual(focus.ci_low or 0.0, 0.0, places=12)
        self.assertAlmostEqual(focus.ci_high or 0.0, 0.0, places=12)
        self.assertEqual(focus.p_value, 1.0)
        # Pooled shares would differ strongly without month adjustment.
        pooled_bin = (480 + 192) / (2400 + 240)
        pooled_rest = (8 + 5760) / (40 + 7200)
        self.assertGreater(abs(pooled_bin - pooled_rest), 0.5)


class PlantedSignalAndReplicationTests(unittest.TestCase):
    @staticmethod
    def signal_profile(focus_bin: float, focus_other: float):
        def profile(hour: int):
            focus = focus_bin if 6 <= hour < 12 else focus_other
            remainder = 1.0 - focus
            weights = [
                round(100 * focus),
                round(100 * remainder * 0.30),
                round(100 * remainder * 0.25),
                round(100 * remainder * 0.25),
                round(100 * remainder * 0.20),
            ]
            names = ("Focus", "Pop", "Rock", "Jazz", "Classical")
            return list(zip(names, weights)) + [(None, 10)]

        return profile

    def test_planted_six_hour_signal_and_chronological_replication(self) -> None:
        train_rows = week_rows(
            MONDAY, 16, self.signal_profile(focus_bin=0.60, focus_other=0.05)
        )
        test_start = MONDAY + timedelta(days=7 * 20)
        test_rows = week_rows(
            test_start, 12, self.signal_profile(focus_bin=0.55, focus_other=0.08)
        )
        config = diurnal.DiurnalConfig(bootstrap_replicates=1000, seed=12345)

        train_only = diurnal.fit(train_rows, config)
        self.assertEqual(
            set(train_only.selected_genres),
            {"Classical", "Focus", "Jazz", "Pop", "Rock"},
        )
        trained = {
            (c.genre, c.bin_index): c for c in train_only.contrasts
        }
        focus_bin1 = trained[("Focus", 1)]
        self.assertTrue(focus_bin1.supported)
        self.assertGreater(focus_bin1.estimate or 0.0, 0.4)
        self.assertGreater(focus_bin1.ci_low or 0.0, 0.3)
        self.assertLess(focus_bin1.ci_high or 1.0, 0.8)
        self.assertLessEqual(focus_bin1.p_adjusted or 1.0, 0.05)
        self.assertLess(trained[("Focus", 0)].estimate or 0.0, 0.0)

        rep = diurnal.replicate(train_rows, test_rows, config)
        self.assertEqual(rep.train, train_only)
        self.assertEqual(rep.train.selected_genres, rep.test.selected_genres)
        self.assertEqual(rep.test.seed, config.seed + 1)
        focus_rep = [
            row for row in rep.rows if row.genre == "Focus" and row.bin_index == 1
        ][0]
        self.assertTrue(focus_rep.train_supported)
        self.assertTrue(focus_rep.test_supported)
        self.assertTrue(focus_rep.same_sign)
        self.assertTrue(focus_rep.replicated)
        self.assertGreater(focus_rep.test_estimate or 0.0, 0.3)
        self.assertLessEqual(focus_rep.test_p_adjusted or 1.0, 0.05)
        self.assertGreaterEqual(rep.replicated, 1)
        self.assertGreaterEqual(rep.evaluable, 1)

    def test_future_only_genre_never_enters_frozen_panel(self) -> None:
        train_rows = week_rows(
            MONDAY, 8, balanced_profile(genres=("A", "B", "C", "D", "E"))
        )
        test_start = date(2025, 3, 3)

        def test_profile(hour: int):
            del hour
            return [
                ("A", 10),
                ("B", 10),
                ("C", 10),
                ("D", 10),
                ("E", 10),
                ("FutureGenre", 500),
                (None, 5),
            ]

        test_rows = week_rows(test_start, 8, test_profile)
        config = diurnal.DiurnalConfig(
            bootstrap_replicates=40,
            seed=3,
            min_supported_months=1,
        )
        rep = diurnal.replicate(train_rows, test_rows, config)
        self.assertEqual(rep.train.selected_genres, ("A", "B", "C", "D", "E"))
        self.assertEqual(rep.test.selected_genres, rep.train.selected_genres)
        self.assertNotIn("FutureGenre", rep.test.selected_genres)
        self.assertIn("FutureGenre", rep.test.other_known_genres)
        self.assertNotIn(
            "FutureGenre", {contrast.genre for contrast in rep.test.contrasts}
        )
        # Had test been used for selection, the future genre would dominate.
        self.assertEqual(diurnal.fit(test_rows, config).selected_genres[0], "FutureGenre")
        hour = rep.test.hourly[0]
        self.assertTrue(hour.supported)
        self.assertEqual(hour.other_known_weight, 500 * 8)


class SupportGuardTests(unittest.TestCase):
    def test_sparse_gaps_suppress_shares_and_contrasts(self) -> None:
        rows: list[diurnal.Observation] = [
            (MONDAY, 0, "G1", 5),
            (MONDAY, 0, None, 15),
            (MONDAY, 1, "G1", 20),
        ]
        config = diurnal.DiurnalConfig(
            min_hour_known=10,
            min_supported_weeks=1,
            min_supported_months=1,
            bootstrap_replicates=20,
        )
        result = diurnal.fit(rows, config)
        self.assertFalse(result.hourly[0].supported)
        self.assertEqual(result.hourly[0].shares, {})
        self.assertAlmostEqual(result.hourly[0].unknown_share, 0.75)
        self.assertTrue(result.hourly[1].supported)
        self.assertFalse(result.hourly[2].supported)
        self.assertIsNone(result.hourly[2].unknown_share)
        for contrast in result.contrasts:
            self.assertFalse(contrast.supported)
            self.assertIsNone(contrast.estimate)
            self.assertIsNone(contrast.ci_low)
            self.assertIsNone(contrast.p_value)
            self.assertIsNone(contrast.p_adjusted)
            self.assertIsNotNone(contrast.reason)

    def test_insufficient_months_block_contrasts(self) -> None:
        # Four weeks in one calendar month: weekly guard passes, month guard fails.
        rows = week_rows(MONDAY, 4, balanced_profile())
        config = diurnal.DiurnalConfig(
            min_supported_months=2,
            min_supported_weeks=4,
            bootstrap_replicates=20,
        )
        result = diurnal.fit(rows, config)
        self.assertEqual(result.week_blocks, 4)
        self.assertTrue(all(hour.supported for hour in result.hourly))
        self.assertEqual(result.family_size, 0)
        for contrast in result.contrasts:
            self.assertFalse(contrast.supported)
            self.assertIsNone(contrast.estimate)
            self.assertIn("common-support months", contrast.reason or "")

    def test_insufficient_week_blocks_block_contrasts(self) -> None:
        rows = week_rows(MONDAY, 1, balanced_profile())
        config = diurnal.DiurnalConfig(bootstrap_replicates=20)
        result = diurnal.fit(rows, config)
        self.assertEqual(result.family_size, 0)
        self.assertTrue(all(not c.supported for c in result.contrasts))
        self.assertIn("insufficient week blocks", result.contrasts[0].reason or "")


class BootstrapAndMultiplicityTests(unittest.TestCase):
    def test_week_block_bootstrap_seed_order_and_variation(self) -> None:
        rows: list[diurnal.Observation] = []
        for week in range(12):
            day = MONDAY + timedelta(days=7 * week)
            boost = 30 if week % 3 == 0 else 5
            for hour in range(24):
                focus = 10 + (boost if 6 <= hour < 12 else 0)
                rows.append((day, hour, "Focus", focus))
                rows.append((day, hour, "Rest", 100 - focus))
        config = diurnal.DiurnalConfig(bootstrap_replicates=80, seed=42)
        first = diurnal.fit(rows, config)
        second = diurnal.fit(rows, config)
        self.assertEqual(first, second)
        reversed_result = diurnal.fit(list(reversed(rows)), config)
        self.assertEqual(first.contrasts, reversed_result.contrasts)
        different_seed = diurnal.fit(
            rows, diurnal.DiurnalConfig(bootstrap_replicates=80, seed=43)
        )
        differing = [
            (a, b)
            for a, b in zip(first.contrasts, different_seed.contrasts)
            if (a.ci_low, a.ci_high, a.p_value) != (b.ci_low, b.ci_high, b.p_value)
        ]
        self.assertTrue(differing)
        for contrast in first.contrasts:
            self.assertGreaterEqual(contrast.bootstrap_valid, 5)

    def test_adjust_pvalues_bh_and_by(self) -> None:
        p_values = [0.01, 0.04, 0.03, None, 0.5]
        bh = diurnal.adjust_pvalues(p_values, "bh")
        self.assertIsNone(bh[3])
        self.assertAlmostEqual(bh[0] or 0.0, 0.01 * 4)
        self.assertAlmostEqual(bh[1] or 0.0, 0.04 * 4 / 3)
        self.assertAlmostEqual(bh[2] or 0.0, 0.04 * 4 / 3)
        self.assertAlmostEqual(bh[4] or 0.0, 0.5)
        harmonic = 1.0 + 1.0 / 2.0 + 1.0 / 3.0 + 1.0 / 4.0
        by = diurnal.adjust_pvalues(p_values, "by")
        self.assertAlmostEqual(by[0] or 0.0, 0.01 * 4 * harmonic)
        self.assertAlmostEqual(by[1] or 0.0, 0.04 * 4 * harmonic / 3)
        self.assertAlmostEqual(by[2] or 0.0, 0.04 * 4 * harmonic / 3)
        self.assertEqual(by[4], 1.0)
        self.assertEqual(diurnal.adjust_pvalues([None, None]), (None, None))
        with self.assertRaises(ValueError):
            diurnal.adjust_pvalues([0.5], "holm")
        with self.assertRaises(ValueError):
            diurnal.adjust_pvalues([1.2])


class ChronologicalSplitTests(unittest.TestCase):
    def test_split_and_disjoint_chronology_errors(self) -> None:
        rows = week_rows(MONDAY, 8, balanced_profile())
        cutoff = date(2025, 2, 3)
        train, test = diurnal.chronological_split(rows, cutoff)
        self.assertTrue(train and test)
        self.assertTrue(all(row[0] < cutoff for row in train))
        self.assertTrue(all(row[0] >= cutoff for row in test))
        config = diurnal.DiurnalConfig(
            bootstrap_replicates=20,
            seed=5,
            min_supported_months=1,
        )
        rep = diurnal.replicate(train, test, config)
        self.assertEqual(rep.train.selected_genres, rep.test.selected_genres)

        # Same ISO week across train/test is rejected even with different dates.
        with self.assertRaisesRegex(ValueError, "share ISO week"):
            diurnal.replicate(
                [(date(2025, 1, 6), 0, "A", 100)],
                [(date(2025, 1, 8), 0, "A", 100)],
                config,
            )
        # Reversed chronology is rejected.
        with self.assertRaisesRegex(ValueError, "precede"):
            diurnal.replicate(
                [(date(2025, 1, 13), 0, "A", 100)],
                [(date(2025, 1, 6), 0, "A", 100)],
                config,
            )
        # Mid-week cutoff splits an ISO week; replicate rejects it.
        mixed = [
            (date(2025, 1, 6), 0, "A", 100),
            (date(2025, 1, 8), 0, "A", 100),
            (date(2025, 1, 13), 0, "A", 100),
        ]
        mid_train, mid_test = diurnal.chronological_split(mixed, date(2025, 1, 8))
        self.assertTrue(mid_train and mid_test)
        with self.assertRaisesRegex(ValueError, "share ISO week"):
            diurnal.replicate(mid_train, mid_test, config)


if __name__ == "__main__":
    unittest.main()
