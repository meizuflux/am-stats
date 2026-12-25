#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/inference.py (no personal data)."""

from __future__ import annotations

import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.metrics import inference  # noqa: E402

_OMIT = object()
HOUR_MS = 3_600_000


def utc_ms(year: int, month: int, day: int, hour: int = 0, minute: int = 0) -> int:
    return int(
        datetime(year, month, day, hour, minute, tzinfo=timezone.utc).timestamp()
        * 1000
    )


def ev(
    row: int,
    start_ms: int,
    duration_ms: int,
    *,
    track: str | None = "T1",
    device: str | None = "D1",
    context: str | None = "PLAYLIST",
    end_reason: str = "PAUSE",
    shuffle: bool | None = False,
    autoplay: bool | None = False,
    crossfade: bool = False,
    offset_s: int = 0,
    genre: str | None = "G1",
    artist: str | None = "A1",
    item_type: object = "ITUNES_STORE_CONTENT",
):
    values = dict(
        row=row,
        start_ms=start_ms,
        duration_ms=duration_ms,
        offset_s=offset_s,
        device=device,
        track=track,
        context=context,
        end_reason=end_reason,
        genre=genre,
        artist=artist,
        shuffle=shuffle,
        autoplay=autoplay,
        crossfade=crossfade,
    )
    if item_type is not _OMIT:
        values["item_type"] = item_type
    return SimpleNamespace(**values)


def make_play(
    local_date: date,
    hour: int,
    genre: str | None,
    *,
    duration_ms: int = 180_000,
    shuffle: bool | None = False,
    autoplay: bool | None = False,
    mode_consistent: bool = True,
    genre_consistent: bool = True,
    union_ms: int | None = None,
    crossfade: bool = False,
    over_24h: bool = False,
    structural: bool | None = False,
    offset_s: int = 0,
    completed: bool = True,
    session_id: int = 1,
    end_hour: int | None = None,
    row_count: int = 1,
) -> inference.PlayRecord:
    local_start = (
        (local_date - date(1970, 1, 1)).days * 86_400_000
        + hour * HOUR_MS
    )
    local_end = local_start + duration_ms
    end_hour_value = (
        (local_end // HOUR_MS) % 24 if end_hour is None else end_hour
    )
    return inference.PlayRecord(
        session_id=session_id,
        start_ms=local_start - offset_s * 1000,
        end_ms=local_end - offset_s * 1000,
        local_start_ms=local_start,
        local_end_ms=local_end,
        start_date=local_date,
        month=f"{local_date.year:04d}-{local_date.month:02d}",
        week=inference._iso_week(local_date),
        start_hour=hour,
        end_hour=end_hour_value,
        segments_local=((local_start, duration_ms),),
        duration_recorded_ms=duration_ms,
        duration_union_ms=duration_ms if union_ms is None else union_ms,
        genre=genre,
        artist=None,
        genre_consistent=genre_consistent,
        mode_consistent=mode_consistent,
        shuffle=shuffle,
        autoplay=autoplay,
        context=None,
        end_reason="NATURAL_END_OF_TRACK" if completed else "PAUSE",
        completed=completed,
        crossfade=crossfade,
        over_24h=over_24h,
        valid_offset=True,
        item_type="ITUNES_STORE_CONTENT",
        structural=structural,
        row_count=row_count,
    )


def balanced_observations(weeks: list[date], *, panel=("A", "B", "C", "D", "E")):
    rows = []
    for week_day in weeks:
        iso = week_day.isocalendar()
        week = (iso[0], iso[1])
        month = f"{week_day.year:04d}-{week_day.month:02d}"
        for bin_index in range(4):
            for genre in panel:
                rows.append((month, week, bin_index, genre, 20.0))
            rows.append((month, week, bin_index, None, 20.0))
    return rows


class GateAndLoaderTests(unittest.TestCase):
    def test_gate_pass_and_fail_on_item_type(self) -> None:
        start = utc_ms(2024, 1, 1, 0, 0)
        events = [ev(0, start, 180_000)]
        plays = inference.build_plays(events)
        passed = inference.check_gates(events, plays)
        self.assertTrue(passed.interface_pass)
        self.assertTrue(passed.structural_gate_pass)
        self.assertFalse(passed.blocked)
        self.assertEqual(passed.structural_events_known, 0)

        no_item = [ev(0, start, 180_000, item_type=_OMIT)]
        plays_no = inference.build_plays(no_item)
        blocked = inference.check_gates(no_item, plays_no)
        self.assertTrue(blocked.interface_pass)
        self.assertFalse(blocked.structural_gate_pass)
        self.assertTrue(blocked.blocked)
        self.assertEqual(blocked.item_type_missing_events, 1)
        self.assertIn("Item Type", blocked.reasons[0])

        for structural_type in (
            "AGGREGATE_NON_CATALOG_PLAY_TIME",
            "STREAM",
            "TIMED_METADATA_PING",
        ):
            structural = [ev(0, start, 180_000, item_type=structural_type)]
            plays_structural = inference.build_plays(structural)
            gate = inference.check_gates(structural, plays_structural)
            self.assertTrue(gate.structural_gate_pass)
            self.assertEqual(gate.structural_events_known, 1)
            self.assertTrue(plays_structural[0].structural)
            excluded = inference.filter_plays(
                plays_structural, exclude_structural=True
            )
            included = inference.filter_plays(
                plays_structural, exclude_structural=False
            )
            self.assertEqual(len(excluded), 0)
            self.assertEqual(len(included), 1)

    def test_build_plays_offset_stitch_and_global_union(self) -> None:
        # 04:00 UTC with -5 h offset -> local 23:00 previous day.
        start = utc_ms(2024, 1, 1, 4, 0)
        events = [
            ev(
                0, start, 300_000, end_reason="PAUSE", offset_s=-5 * 3600,
                genre="G1", track="T1",
            ),
            ev(
                1, start + 310_000, 200_000, end_reason="NATURAL_END_OF_TRACK",
                offset_s=-5 * 3600, genre="G1", track="T1",
            ),
            # Different track overlapping previous play; union trims overlap.
            ev(
                2, start + 400_000, 400_000, end_reason="NATURAL_END_OF_TRACK",
                offset_s=-5 * 3600, genre="G2", track="T2",
            ),
        ]
        plays = inference.build_plays(events)
        self.assertEqual(len(plays), 2)
        first = plays[0]
        self.assertEqual(first.row_count, 2)
        self.assertEqual(first.start_date, date(2023, 12, 31))
        self.assertEqual(first.start_hour, 23)
        self.assertEqual(first.month, "2023-12")
        self.assertEqual(first.genre, "G1")
        self.assertTrue(inference.play_matches_mode(first, "AUTO_OFF"))
        self.assertTrue(inference.play_matches_mode(first, "MANUAL_STRICT"))
        # Global union: first play covers 0..510k; second 400k..800k trims
        # to 290k => total union 790k, recorded sum 900k.
        recorded = sum(play.duration_recorded_ms for play in plays)
        union = sum(play.duration_union_ms for play in plays)
        self.assertEqual(recorded, 900_000)
        self.assertEqual(union, 790_000)
        self.assertEqual(plays[1].duration_union_ms, 290_000)
        gate = inference.check_gates(events, plays)
        self.assertTrue(gate.interface_pass)

    def test_mode_filtering_and_mixed_play_guards(self) -> None:
        day = date(2024, 3, 4)
        auto = make_play(day, 0, "A", autoplay=False, shuffle=True)
        manual = make_play(day, 1, "A", autoplay=False, shuffle=False)
        both = make_play(day, 2, "A", autoplay=True, shuffle=True)
        unknown = make_play(day, 3, "A", autoplay=None, shuffle=False)
        mixed = make_play(
            day, 4, "A", autoplay=False, shuffle=False, mode_consistent=False
        )
        plays = [auto, manual, both, unknown, mixed]
        auto_off = inference.filter_plays(plays, mode="AUTO_OFF")
        self.assertEqual(len(auto_off), 2)
        self.assertEqual(auto_off[0].autoplay, False)
        self.assertTrue(
            any(play.shuffle is False for play in auto_off)
        )
        self.assertEqual(len(inference.filter_plays(plays, mode="MANUAL_STRICT")), 1)
        self.assertEqual(len(inference.filter_plays(plays, mode="BOTH_ON")), 1)
        self.assertEqual(len(inference.filter_plays(plays, mode="UNKNOWN_MODE")), 1)
        self.assertEqual(len(inference.filter_plays(plays, mode="INCLUSIVE")), 5)
        self.assertNotIn(mixed, inference.filter_plays(plays, mode="AUTO_OFF"))

    def test_top5_training_threshold_and_future_only_genre(self) -> None:
        day = date(2024, 2, 5)
        train_plays = []
        counts = {"A": 50, "B": 35, "C": 30, "D": 20, "E": 5}
        for genre, count in counts.items():
            for index in range(count):
                train_plays.append(
                    make_play(day + timedelta(days=index % 28), index % 24, genre)
                )
        train_plays.append(make_play(day, 0, None))
        panel = inference.select_top_genres(train_plays)
        self.assertEqual(panel, ("A", "B", "C"))
        future = [
            make_play(date(2026, 6, 2), hour, "FutureGenre")
            for hour in range(40)
        ]
        self.assertNotIn("FutureGenre", inference.select_top_genres(train_plays))
        self.assertEqual(
            inference.select_top_genres(train_plays + future)[0], "A"
        )
        # A future-only test genre is not in the train-frozen panel.
        blocks = inference.partition_chronological(train_plays + future)
        self.assertNotIn("FutureGenre", inference.select_top_genres(blocks["train"]))
        self.assertEqual(
            inference.select_top_genres(blocks["train"] + blocks["validation"]),
            panel,
        )

    def test_partition_purges_boundary_weeks_and_crossing_intervals(self) -> None:
        plays = [
            make_play(date(2024, 6, 3), 0, "A"),
            make_play(date(2024, 12, 30), 0, "A"),  # boundary week
            make_play(date(2025, 1, 2), 0, "A"),  # boundary week
            make_play(date(2025, 6, 2), 0, "A"),
            make_play(date(2025, 12, 29), 0, "A"),  # boundary week
            make_play(date(2026, 1, 2), 0, "A"),  # boundary week
            make_play(date(2026, 5, 4), 0, "A"),
            make_play(date(2023, 5, 1), 0, "A"),
        ]
        # Long play crossing the 2024/25 boundary from a non-purged week.
        crossing = make_play(date(2024, 12, 23), 0, "A")
        crossing = inference.PlayRecord(
            **{
                **crossing.__dict__,
                "local_end_ms": crossing.local_start_ms + 12 * 86_400_000,
                "segments_local": (
                    (crossing.local_start_ms, 12 * 86_400_000),
                ),
                "duration_recorded_ms": 12 * 86_400_000,
                "duration_union_ms": 12 * 86_400_000,
                "over_24h": True,
            }
        )
        plays.append(crossing)
        blocks = inference.partition_chronological(plays)
        self.assertEqual(len(blocks["train"]), 1)
        self.assertEqual(len(blocks["validation"]), 1)
        self.assertEqual(len(blocks["test"]), 1)
        self.assertEqual(len(blocks["outside"]), 1)
        # 4 boundary-week plays + crossing long play.
        self.assertEqual(len(blocks["purged"]), 5)
        purged_dates = {play.start_date for play in blocks["purged"]}
        self.assertIn(date(2024, 12, 23), purged_dates)


class EstimatorTests(unittest.TestCase):
    @staticmethod
    def weeks(start: date, count: int) -> list[date]:
        return [start + timedelta(days=7 * index) for index in range(count)]

    def test_balanced_null_rr_one_diff_zero_and_q_one(self) -> None:
        weeks = self.weeks(date(2024, 1, 1), 12)
        obs = balanced_observations(weeks)
        result = inference.estimate_contrasts(
            obs, ("A", "B", "C", "D", "E"),
            bootstrap_replicates=80, block_length=4, seed=7,
        )
        self.assertEqual(result.week_count, 12)
        self.assertEqual(len(result.months), 3)
        self.assertEqual(len(result.contrasts), 20)
        self.assertEqual(result.family_size, 20)
        self.assertEqual(len(result.unknown_contrasts), 4)
        for contrast in result.contrasts:
            self.assertTrue(contrast.supported)
            self.assertAlmostEqual(contrast.rr or 0.0, 1.0, places=12)
            self.assertAlmostEqual(contrast.diff or 0.0, 0.0, places=12)
            self.assertAlmostEqual(contrast.rr_ci_low or 0.0, 1.0, places=12)
            self.assertAlmostEqual(contrast.rr_ci_high or 0.0, 1.0, places=12)
            self.assertEqual(contrast.p_value, 1.0)
            self.assertEqual(contrast.q_value_bh, 1.0)
            self.assertEqual(contrast.q_value_by, 1.0)
            self.assertGreaterEqual(contrast.bootstrap_valid, 40)
        for contrast in result.unknown_contrasts:
            self.assertAlmostEqual(contrast.diff or 0.0, 0.0, places=12)

    def test_planted_signal_ci_multiplicity_and_seed_determinism(self) -> None:
        weeks = self.weeks(date(2024, 1, 1), 16)
        panel = ("Focus", "Pop", "Rock", "Jazz", "Classical")
        obs = []
        for week_day in weeks:
            iso = week_day.isocalendar()
            week = (iso[0], iso[1])
            month = f"{week_day.year:04d}-{week_day.month:02d}"
            for bin_index in range(4):
                if bin_index == 1:
                    weights = [60, 15, 10, 5, 5]
                else:
                    weights = [5, 25, 25, 25, 15]
                for genre, weight in zip(panel, weights):
                    obs.append((month, week, bin_index, genre, float(weight)))
                obs.append((month, week, bin_index, None, 5.0))
        config = dict(
            bootstrap_replicates=1000, block_length=4, seed=123
        )
        result = inference.estimate_contrasts(obs, panel, **config)
        focus = [
            c for c in result.contrasts if c.genre == "Focus" and c.bin_index == 1
        ][0]
        self.assertTrue(focus.supported)
        self.assertGreater(focus.rr or 0.0, 2.0)
        self.assertGreater(focus.diff or 0.0, 0.3)
        self.assertGreater(focus.rr_ci_low or 0.0, 1.0)
        self.assertLess(focus.p_value or 1.0, 0.01)
        self.assertLessEqual(focus.q_value_bh or 1.0, 0.05)
        self.assertGreaterEqual(
            focus.q_value_by or 0.0, focus.q_value_bh or 0.0
        )
        again = inference.estimate_contrasts(obs, panel, **config)
        self.assertEqual(result, again)

    def test_month_stratified_adjustment_removes_calendar_confounding(self) -> None:
        obs = []
        # January: share(A)=.2 in both arms, exposure concentrated in bin 0.
        # February: share(A)=.8 in both arms, exposure concentrated elsewhere.
        for week_day in self.weeks(date(2024, 1, 1), 4):
            iso = week_day.isocalendar()
            week = (iso[0], iso[1])
            month = "2024-01"
            for bin_index in range(4):
                total = 100.0 if bin_index == 0 else 10.0
                obs.append((month, week, bin_index, "A", total * 0.2))
                obs.append((month, week, bin_index, "B", total * 0.8))
        for week_day in self.weeks(date(2024, 2, 5), 4):
            iso = week_day.isocalendar()
            week = (iso[0], iso[1])
            month = "2024-02"
            for bin_index in range(4):
                total = 10.0 if bin_index == 0 else 100.0
                obs.append((month, week, bin_index, "A", total * 0.8))
                obs.append((month, week, bin_index, "B", total * 0.2))
        result = inference.estimate_contrasts(
            obs, ("A", "B"), bootstrap_replicates=60, block_length=4, seed=5
        )
        contrast = [
            c for c in result.contrasts if c.genre == "A" and c.bin_index == 0
        ][0]
        self.assertTrue(contrast.supported)
        self.assertAlmostEqual(contrast.rr or 0.0, 1.0, places=12)
        self.assertAlmostEqual(contrast.diff or 0.0, 0.0, places=12)
        self.assertEqual(contrast.month_strata, 2)
        self.assertGreaterEqual(contrast.bootstrap_valid, 30)

    def test_sparse_support_and_short_panel(self) -> None:
        week_day = date(2024, 1, 1)
        iso = week_day.isocalendar()
        week = (iso[0], iso[1])
        obs = [("2024-01", week, 0, "A", 10.0), ("2024-01", week, 0, "B", 90.0)]
        result = inference.estimate_contrasts(
            obs, ("A", "B"), bootstrap_replicates=20, block_length=4, seed=1
        )
        for contrast in result.contrasts:
            self.assertFalse(contrast.supported)
            self.assertIsNone(contrast.rr)
            self.assertIsNone(contrast.rr_ci_low)
            self.assertIsNotNone(contrast.reason)

    def test_split_bins_end_bin_and_duration_basis(self) -> None:
        # Local 11:30 for 1 h crosses fixed 12:00 boundary, not shifted 09/15.
        day = date(2024, 1, 1)
        start = (day - date(1970, 1, 1)).days * 86_400_000 + (11 * 60 + 30) * 60_000
        play = inference.PlayRecord(
            session_id=1,
            start_ms=start,
            end_ms=start + HOUR_MS,
            local_start_ms=start,
            local_end_ms=start + HOUR_MS,
            start_date=day,
            month="2024-01",
            week=inference._iso_week(day),
            start_hour=11,
            end_hour=12,
            segments_local=((start, HOUR_MS),),
            duration_recorded_ms=HOUR_MS,
            duration_union_ms=HOUR_MS // 2,
            genre="A",
            artist=None,
            genre_consistent=True,
            mode_consistent=True,
            shuffle=False,
            autoplay=False,
            context=None,
            end_reason="NATURAL_END_OF_TRACK",
            completed=True,
            crossfade=False,
            over_24h=False,
            valid_offset=True,
            item_type="ITUNES_STORE_CONTENT",
            structural=False,
            row_count=1,
        )
        count_start = inference.build_observations(
            [play], inference.ExposureSpec("c", unit="count", binning="start")
        )
        count_end = inference.build_observations(
            [play], inference.ExposureSpec("e", unit="count", binning="end")
        )
        self.assertEqual(count_start[0][2], 1)
        self.assertEqual(count_end[0][2], 2)
        split = inference.build_observations(
            [play],
            inference.ExposureSpec(
                "split", unit="duration", binning="split",
                duration_basis="recorded",
            ),
        )
        weights = {row[2]: row[4] for row in split}
        self.assertEqual(weights, {1: 1_800_000.0, 2: 1_800_000.0})
        self.assertEqual(sum(row[4] for row in split), HOUR_MS)
        shifted_split = inference.build_observations(
            [play],
            inference.ExposureSpec(
                "split3", unit="duration", binning="split",
                duration_basis="recorded", shift_hours=3,
            ),
        )
        self.assertEqual(
            {row[2]: row[4] for row in shifted_split}, {1: float(HOUR_MS)}
        )
        rec = inference.build_observations(
            [play],
            inference.ExposureSpec(
                "dur", unit="duration", binning="start",
                duration_basis="recorded",
            ),
        )
        union = inference.build_observations(
            [play],
            inference.ExposureSpec(
                "union", unit="duration", binning="start",
                duration_basis="union",
            ),
        )
        self.assertEqual(rec[0][4], float(HOUR_MS))
        self.assertEqual(union[0][4], float(HOUR_MS // 2))
        # Also a play crossing the shifted 09:00 boundary.
        start2 = (day - date(1970, 1, 1)).days * 86_400_000 + (8 * 60 + 30) * 60_000
        play2 = inference.PlayRecord(
            **{
                **play.__dict__,
                "start_ms": start2,
                "end_ms": start2 + HOUR_MS,
                "local_start_ms": start2,
                "local_end_ms": start2 + HOUR_MS,
                "start_hour": 8,
                "end_hour": 9,
                "segments_local": ((start2, HOUR_MS),),
                "duration_union_ms": HOUR_MS,
            }
        )
        shifted = inference.build_observations(
            [play2],
            inference.ExposureSpec(
                "split3", unit="duration", binning="split",
                duration_basis="recorded", shift_hours=3,
            ),
        )
        self.assertEqual(
            {row[2]: row[4] for row in shifted},
            {0: 1_800_000.0, 1: 1_800_000.0},
        )


class ReplicationTests(unittest.TestCase):
    @staticmethod
    def _result(panel, rr_values, q_values, *, field_name="contrasts"):
        contrasts = []
        for genre in panel:
            for bin_index in range(4):
                rr = rr_values.get((genre, bin_index), 1.0)
                q = q_values.get((genre, bin_index), 0.5)
                contrasts.append(
                    inference.ContrastEstimate(
                        genre=genre,
                        bin_index=bin_index,
                        rr=rr,
                        rr_ci_low=(rr - 0.2) if rr is not None else None,
                        rr_ci_high=(rr + 0.2) if rr is not None else None,
                        diff=0.1,
                        diff_ci_low=0.05,
                        diff_ci_high=0.15,
                        p_value=0.01,
                        q_value_bh=q,
                        q_value_by=q,
                        supported=rr is not None,
                        reason=None if rr is not None else "sparse",
                        month_strata=2 if rr is not None else 0,
                        skipped_months=0,
                        zero_cells=0,
                        bootstrap_valid=100 if rr is not None else 0,
                    )
                )
        unknown = tuple(
            inference.ContrastEstimate(
                None, b, 1.0, 0.9, 1.1, 0.0, -0.02, 0.02,
                0.5, None, None, True, None, 2, 0, 0, 100
            )
            for b in range(4)
        )
        return inference.EstimationResult(
            panel=tuple(panel),
            exposure_name="x",
            months=("2024-01", "2024-02"),
            week_count=8,
            bootstrap_replicates=100,
            block_length=2,
            seed=1,
            contrasts=tuple(contrasts),
            unknown_contrasts=unknown,
            family_size=len(contrasts),
            observation_rows=10,
        )

    def test_assess_replication_rules_and_gate(self) -> None:
        panel = ("A",)
        train = self._result(panel, {("A", 0): 2.0}, {("A", 0): 0.01})
        val = self._result(panel, {("A", 0): 2.2}, {("A", 0): 0.02})
        test = self._result(panel, {("A", 0): 1.8}, {("A", 0): 0.03})
        pooled = self._result(panel, {("A", 0): 2.1}, {("A", 0): 0.01})
        blocked = inference.assess_replication(
            train, val, test, pooled, gate_pass=False
        )
        row = [
            r for r in blocked.rows if r["genre"] == "A" and r["bin_index"] == 0
        ][0]
        self.assertTrue(row["rule_holds"])
        self.assertFalse(row["confirmatory"])
        self.assertEqual(blocked.statistically_confirmable, 1)
        passed = inference.assess_replication(
            train, val, test, pooled, gate_pass=True
        )
        row2 = [
            r for r in passed.rows if r["genre"] == "A" and r["bin_index"] == 0
        ][0]
        self.assertTrue(row2["confirmatory"])

        # Inconsistent direction and CI crossing null both block confirmation.
        val_bad = self._result(panel, {("A", 0): 0.5}, {("A", 0): 0.5})
        no_dir = inference.assess_replication(
            train, val_bad, test, pooled, gate_pass=True
        )
        self.assertFalse(
            [r for r in no_dir.rows if r["genre"] == "A" and r["bin_index"] == 0][0][
                "rule_holds"
            ]
        )
        ci_null = self._result(
            panel, {("A", 0): 1.0}, {("A", 0): 0.5}
        )
        no_ci = inference.assess_replication(
            train, val, ci_null, ci_null, gate_pass=True
        )
        self.assertFalse(
            [r for r in no_ci.rows if r["genre"] == "A" and r["bin_index"] == 0][0][
                "rule_holds"
            ]
        )

    def test_chronological_analysis_uses_training_only_panels(self) -> None:
        panel = ("A", "B", "C", "D", "E")
        plays: list[inference.PlayRecord] = []
        session = 1
        for block_start, year in (
            (date(2024, 1, 1), 2024),
            (date(2025, 1, 6), 2025),
            (date(2026, 1, 5), 2026),
        ):
            for week_index in range(8):
                day = block_start + timedelta(days=7 * week_index)
                for bin_index in range(4):
                    for genre in panel:
                        for repeat in range(2):
                            plays.append(
                                make_play(
                                    day, bin_index * 6 + repeat, genre,
                                    session_id=session,
                                )
                            )
                            session += 1
        # Future-only genre appears only in test block.
        for week_index in range(8):
            day = date(2026, 3, 2) + timedelta(days=7 * week_index)
            for hour in range(4):
                plays.append(
                    make_play(day, hour, "FutureGenre", session_id=session)
                )
                session += 1
        spec = inference.ExposureSpec("count_start", unit="count", binning="start")
        result = inference.run_chronological_analysis(
            plays, spec, bootstrap_replicates=20, block_length=2, seed=7
        )
        self.assertEqual(set(result["panel_primary"]), set(panel))
        self.assertNotIn("FutureGenre", result["panel_primary"])
        self.assertNotIn("FutureGenre", result["panel_expanded"])
        self.assertNotIn("FutureGenre", result["test"].panel)
        self.assertEqual(len(result["replication"].rows), 20)
        self.assertFalse(result["replication"].rows[0]["confirmatory"])


class SensitivityTests(unittest.TestCase):
    def test_sensitivity_including_over_24h_plays_differs_from_excluded(self) -> None:
        events = []
        row = 0
        week_start = date(2024, 3, 4)
        for week_index in range(8):
            day = week_start + timedelta(days=7 * week_index)
            for hour_index, hour in enumerate((0, 3, 6, 9, 12, 15, 18, 21)):
                genre = "A" if hour_index % 2 == 0 else "B"
                events.append(
                    ev(
                        row,
                        utc_ms(day.year, day.month, day.day, hour),
                        180_000,
                        track=f"T{row}",
                        genre=genre,
                        artist=f"Artist{genre}",
                        shuffle=False,
                        autoplay=False,
                        end_reason="NATURAL_END_OF_TRACK",
                    )
                )
                row += 1
        over_day = week_start + timedelta(days=7)
        events.append(
            ev(
                row,
                utc_ms(over_day.year, over_day.month, over_day.day, 1),
                inference.DAY_MS + 5_000,
                track="Over24h",
                genre="A",
                artist="ArtistA",
                shuffle=False,
                autoplay=False,
                end_reason="NATURAL_END_OF_TRACK",
            )
        )
        events.sort(key=lambda event: (event.start_ms, event.row))
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "inference.md"
            with mock.patch.object(
                inference.events_module, "load_events", return_value=events
            ):
                inference.analyze(
                    tmp,
                    output,
                    bootstrap_replicates=10,
                    block_length=2,
                    seed=3,
                )
            report = output.read_text(encoding="utf-8")

        def section(label: str) -> str:
            marker = f"### {label}"
            start = report.index(marker) + len(marker)
            ends = [
                position
                for position in (
                    report.find("\n### ", start),
                    report.find("\n## ", start),
                )
                if position != -1
            ]
            return report[start:min(ends)]

        included = section(
            "AUTO_OFF count include over-24h plays (anomaly inclusion)"
        )
        excluded = section("AUTO_OFF count exclude crossfade plays")
        self.assertNotEqual(included, excluded)


if __name__ == "__main__":
    unittest.main()
