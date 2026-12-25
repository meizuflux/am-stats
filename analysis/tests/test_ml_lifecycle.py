#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/ml_lifecycle.py (no personal data)."""

from __future__ import annotations

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from experiments import ml_lifecycle as lc  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402

DAY_MS = 86_400_000


def clock(start_ms: int, end_ms: int, step_days: int = 5) -> list[int]:
    step = step_days * DAY_MS
    values = list(range(start_ms, end_ms + 1, step))
    if values[-1] != end_ms:
        values.append(end_ms)
    return values


def listen(track: str, day: float, duration_ms: int = 60_000, session: int = 1) -> Listen:
    start = int(round(day * DAY_MS))
    return Listen(
        track=track,
        session=session,
        start_ms=start,
        end_ms=start + duration_ms,
        duration_ms=duration_ms,
        autoplay=False,
        shuffle=False,
    )


class KaplanMeierTest(unittest.TestCase):
    def test_known_curve_and_median(self) -> None:
        obs = [(30.0, True), (35.0, True), (40.0, False), (50.0, True), (60.0, False)]
        km = lc.kaplan_meier(obs, horizons=(30.0, 50.0, 100.0))
        self.assertEqual(km["events"], 3)
        self.assertEqual(km["censored"], 2)
        self.assertEqual(km["median_days"], 50.0)
        first = km["horizons"][0]
        self.assertAlmostEqual(first["survival"], 0.8)
        self.assertAlmostEqual(first["survival"], 4 / 5)
        second = km["horizons"][1]
        self.assertAlmostEqual(second["survival"], 0.3)
        self.assertEqual(second["at_risk"], 2)
        self.assertEqual(second["events_by"], 3)
        self.assertAlmostEqual(km["horizons"][2]["censored_by"], 2)
        self.assertTrue(0 <= second["ci_lower"] <= second["survival"] <= second["ci_upper"] <= 1)

    def test_censor_same_time_stays_in_risk_set(self) -> None:
        km = lc.kaplan_meier([(10.0, True), (10.0, False)], horizons=(10.0,))
        self.assertAlmostEqual(km["curve"][0]["survival"], 0.5)
        self.assertEqual(km["curve"][0]["at_risk"], 2)
        self.assertEqual(km["median_days"], 10.0)

    def test_empty_observations(self) -> None:
        km = lc.kaplan_meier([], horizons=(30.0,))
        self.assertEqual(km["events"], 0)
        self.assertIsNone(km["median_days"])
        self.assertEqual(km["horizons"][0]["survival"], 1.0)


class CoverageTest(unittest.TestCase):
    def test_build_coverage_spells(self) -> None:
        self.assertEqual(lc.build_coverage_spells([]), [])
        day = DAY_MS
        self.assertEqual(
            lc.build_coverage_spells([0, 3 * day, 7 * day, 15 * day], gap_days=7),
            [(0, 7 * day), (15 * day, 15 * day)],
        )

    def test_dormancy_event_inside_coverage(self) -> None:
        day = DAY_MS
        spells = [(0, 100 * day)]
        self.assertEqual(
            lc.track_observation([0], spells, data_end_ms=100 * day),
            (30.0, True, "dormancy"),
        )

    def test_play_inside_window_resets_dormancy_clock(self) -> None:
        day = DAY_MS
        spells = [(0, 100 * day)]
        self.assertEqual(
            lc.track_observation([0, 20 * day], spells, data_end_ms=100 * day),
            (50.0, True, "dormancy"),
        )

    def test_later_play_after_earliest_dormancy_does_not_change_event(self) -> None:
        day = DAY_MS
        spells = [(0, 100 * day)]
        self.assertEqual(
            lc.track_observation([0, 40 * day], spells, data_end_ms=100 * day),
            (30.0, True, "dormancy"),
        )

    def test_export_gap_censors_at_spell_end(self) -> None:
        day = DAY_MS
        spells = [(0, 20 * day), (30 * day, 100 * day)]
        self.assertEqual(
            lc.track_observation([0], spells, data_end_ms=100 * day),
            (20.0, False, "coverage_gap"),
        )

    def test_end_of_export_censors(self) -> None:
        day = DAY_MS
        spells = [(0, 12 * day)]
        self.assertEqual(
            lc.track_observation([0], spells, data_end_ms=12 * day),
            (12.0, False, "end_of_export"),
        )

    def test_outside_coverage(self) -> None:
        result = lc.track_observation([50], [(0, 10)], data_end_ms=100)
        self.assertEqual(result, (0.0, False, "outside_coverage"))


class AnalyzeAndCliTest(unittest.TestCase):
    def setUp(self) -> None:
        self.listens = [
            listen("trk_secret_alpha", 0),
            listen("trk_secret_beta", 1),
            listen("trk_secret_beta", 15),
            listen("trk_secret_gamma", 80),
        ]
        self.source_times = clock(0, 100 * DAY_MS)
        self.diag = {
            "selection": {
                "source_segments": 20,
                "reconstructed_plays": 10,
                "eligible_listens": 4,
                "eligible_tracks": 3,
                "excluded_unknown_track": 1,
                "excluded_structural_item_type": 1,
                "excluded_over_24h": 0,
                "excluded_under_30s": 2,
            },
            "conservation": {"segments": 20, "segment_ms": 999, "plays": 10, "play_ms": 999},
            "notes": ["Synthetic selection note."],
        }

    def test_analyze_counts_and_markdown_privacy(self) -> None:
        report = lc.analyze(self.listens, self.source_times, self.diag, dormancy_days=30)
        self.assertEqual(report["cohort"]["tracks"], 3)
        self.assertEqual(report["cohort"]["dormancy_events"], 2)
        self.assertEqual(report["cohort"]["censored"], 1)
        self.assertEqual(report["cohort"]["censored_end_of_export"], 1)
        markdown = lc.render_markdown(report)
        self.assertIn("Kaplan-Meier", markdown)
        self.assertIn("Limitations", markdown)
        self.assertNotIn("trk_secret", markdown)
        summary = lc.format_summary(report)
        self.assertNotIn("trk_secret", summary)
        self.assertIn("events=2", summary)

    def test_coverage_gap_increases_censoring(self) -> None:
        # Remove source activity days 20..35 to split coverage before 30-day mark.
        gapped = [t for t in self.source_times if not (20 * DAY_MS < t < 36 * DAY_MS)]
        report = lc.analyze(self.listens, gapped, self.diag, gap_days=7)
        self.assertGreaterEqual(report["cohort"]["censored_coverage_gap"], 1)
        self.assertGreaterEqual(report["coverage"]["spells"], 2)

    def test_cli_writes_report_and_stdout_is_aggregate_only(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "private" / "ml_lifecycle.md"
            stdout = io.StringIO()
            with mock.patch.object(
                lc.ml_data,
                "load_with_source",
                return_value=(self.listens, self.source_times, self.diag),
            ):
                with contextlib.redirect_stdout(stdout):
                    code = lc.main(["--input", "unused", "--output", str(output)])
            self.assertEqual(code, 0)
            self.assertTrue(output.is_file())
            text = output.read_text(encoding="utf-8")
            self.assertIn("# Song lifecycle", text)
            self.assertNotIn("trk_secret", text)
            self.assertNotIn("trk_secret", stdout.getvalue())
            self.assertIn("ml_lifecycle:", stdout.getvalue())

    def test_cli_missing_input_returns_error_without_traceback(self) -> None:
        stderr = io.StringIO()
        with mock.patch.object(
            lc.ml_data, "load_with_source", side_effect=OSError("missing")
        ):
            with contextlib.redirect_stderr(stderr):
                code = lc.main(["--input", "unused"])
        self.assertEqual(code, 2)
        self.assertIn("ml_lifecycle: error", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
