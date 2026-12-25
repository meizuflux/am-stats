#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/sessions.py (no personal data)."""

from __future__ import annotations

import contextlib
import io
import sys
import tempfile
import types
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.metrics import sessions  # noqa: E402

MIN = 60_000


def ev(
    row: int,
    start_ms: int,
    duration_ms: int = 120_000,
    *,
    track: str | None = "T1",
    device: str | None = "D1",
    context: str | None = "C1",
    end_reason: str = "PAUSE",
    shuffle: bool | None = False,
    autoplay: bool | None = False,
    crossfade: bool = False,
    offset_s: int = 0,
    genre: str | None = "G1",
    artist: str | None = "A1",
) -> SimpleNamespace:
    # SimpleNamespace deliberately exercises duck typing, not a concrete Event.
    return SimpleNamespace(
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


def rows(plays):
    return [segment.row for play in plays for segment in play.segments]


class StitchRulesTest(unittest.TestCase):
    def test_pause_gap_at_boundary_stitches(self) -> None:
        events = [
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 150_000, 60_000, end_reason="NATURAL_END_OF_TRACK"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 1)
        self.assertEqual(rows(plays), [1, 2])
        self.assertEqual(len(plays[0].segments), 2)
        self.assertEqual(sum(s.duration_ms for s in plays[0].segments), 180_000)

    def test_stitch_gap_over_threshold_splits(self) -> None:
        events = [
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 150_001, 60_000),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 2)
        self.assertEqual(plays[0].session_id, plays[1].session_id)

    def test_scrub_and_suspension_stitch(self) -> None:
        events = [
            ev(1, 0, 10_000, end_reason="SCRUB_BEGIN"),
            ev(2, 15_000, 10_000, end_reason="SUSPENDED"),
            ev(3, 30_000, 10_000, end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 1)
        self.assertEqual(rows(plays), [1, 2, 3])

    def test_completion_repeat_never_stitches(self) -> None:
        for reason in ("NATURAL_END", "NATURAL_END_OF_TRACK", "COMPLETED", ""):
            events = [
                ev(1, 0, 120_000, end_reason=reason),
                ev(2, 120_001, 120_000),
            ]
            plays = sessions.reconstruct(events)
            self.assertEqual(len(plays), 2, reason)

    def test_skip_and_terminal_reasons_never_stitch(self) -> None:
        for reason in ("SKIP", "APP_EXIT", "ERROR", "USER_CLOSE", None):
            events = [
                ev(1, 0, 120_000, end_reason=reason),
                ev(2, 121_000, 120_000),
            ]
            plays = sessions.reconstruct(events)
            self.assertEqual(len(plays), 2, str(reason))

    def test_missing_and_different_identity_never_stitches(self) -> None:
        cases = [
            (ev(1, 0), ev(2, 121_000, track=None)),
            (ev(1, 0, track=None), ev(2, 121_000, track=None)),
            (ev(1, 0), ev(2, 121_000, track="T2")),
            (ev(1, 0), ev(2, 121_000, device=None)),
            (ev(1, 0, device=None), ev(2, 121_000, device=None)),
            (ev(1, 0), ev(2, 121_000, device="D2")),
            (ev(1, 0), ev(2, 121_000, context="C2")),
            (ev(1, 0), ev(2, 121_000, context=None)),
            (ev(1, 0, context=None), ev(2, 121_000, context="C1")),
            (ev(1, 0), ev(2, 121_000, shuffle=True)),
            (ev(1, 0), ev(2, 121_000, shuffle=None)),
            (ev(1, 0), ev(2, 121_000, autoplay=True)),
            (ev(1, 0), ev(2, 121_000, autoplay=None)),
        ]
        for first, second in cases:
            plays = sessions.reconstruct([first, second])
            self.assertEqual(len(plays), 2, (first, second))

    def test_both_missing_context_and_flags_are_compatible(self) -> None:
        events = [
            ev(1, 0, context=None, shuffle=None, autoplay=None),
            ev(2, 121_000, context=None, shuffle=None, autoplay=None),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 1)

    def test_crossfade_never_stitches_by_default(self) -> None:
        for first_cf, second_cf in ((True, False), (False, True), (True, True)):
            events = [
                ev(1, 0, crossfade=first_cf),
                ev(2, 121_000, crossfade=second_cf),
            ]
            self.assertEqual(len(sessions.reconstruct(events)), 2)
            allowed = sessions.reconstruct(events, allow_crossfade=True)
            self.assertEqual(len(allowed), 1)

    def test_overlap_never_stitches(self) -> None:
        events = [
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 119_999, 60_000),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 2)

    def test_zero_stitch_seconds_disables_even_touching_segments(self) -> None:
        events = [
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 120_000, 60_000),
        ]
        self.assertEqual(len(sessions.reconstruct(events, stitch_seconds=30)), 1)
        self.assertEqual(len(sessions.reconstruct(events, stitch_seconds=0)), 2)

    def test_over_24h_and_nonpositive_segments_never_stitch(self) -> None:
        day = 86_400_000
        events = [
            ev(1, 0, day + 1, end_reason="PAUSE"),
            ev(2, day + 2, 10_000),
        ]
        self.assertEqual(len(sessions.reconstruct(events)), 2)
        self.assertEqual(
            len(sessions.reconstruct(events, allow_gt24h=True)), 1
        )
        for duration in (0, -5):
            pair = [
                ev(1, 0, duration),
                ev(2, max(duration, 0), 10_000),
            ]
            self.assertEqual(len(sessions.reconstruct(pair)), 2)

    def test_intervening_track_prevents_stitching_back(self) -> None:
        events = [
            ev(1, 0, 10_000, track="T1", end_reason="PAUSE"),
            ev(2, 15_000, 10_000, track="T2", end_reason="NATURAL_END"),
            ev(3, 30_000, 10_000, track="T1", end_reason="PAUSE"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual([rows([p]) for p in plays], [[1], [2], [3]])

    def test_invalid_parameters_raise(self) -> None:
        for bad in (-1, float("nan"), float("inf"), True):
            with self.assertRaises(ValueError):
                sessions.reconstruct([], gap_minutes=bad)
            with self.assertRaises(ValueError):
                sessions.reconstruct([], stitch_seconds=bad)


class SessionizationConservationTest(unittest.TestCase):
    def test_window_sensitivity_counts(self) -> None:
        # Four plays starting 0, 10, 40, 110 min with 1 min duration:
        # inactivity gaps 9, 29, 69 min.
        events = []
        for index, start_min in enumerate((0, 10, 40, 110), start=1):
            events.append(
                ev(
                    index,
                    start_min * MIN,
                    MIN,
                    track=f"T{index}",
                    end_reason="NATURAL_END",
                )
            )
        expected = {15: 3, 30: 2, 60: 2, 70: 1}
        for gap, count in expected.items():
            plays = sessions.reconstruct(events, gap_minutes=gap)
            self.assertEqual(len({p.session_id for p in plays}), count, gap)

    def test_exact_gap_threshold_splits_and_context_switch_splits(self) -> None:
        events = [
            ev(1, 0, 60_000, track="T1", end_reason="NATURAL_END"),
            ev(2, 60_000 + 30 * MIN, 60_000, track="T2", end_reason="NATURAL_END"),
            ev(3, 60_000 + 30 * MIN + 121_000, 60_000, track="T3", device="D2"),
            ev(4, 60_000 + 30 * MIN + 242_000, 60_000, track="T4", context="C2"),
            ev(6, 60_000 + 30 * MIN + 363_000, 60_000, track="T6", shuffle=True),
            ev(7, 60_000 + 30 * MIN + 484_000, 60_000, track="T7", autoplay=True),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual([p.session_id for p in plays], [1, 2, 3, 4, 5, 6])

    def test_unsorted_input_is_ordered_and_exactly_conserved(self) -> None:
        day = 86_400_000
        events = [
            ev(5, 2 * day, 500, track=None, end_reason="SKIP"),
            ev(2, 121_000, 60_000, end_reason="PAUSE"),
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(4, 3 * day, day + 1, end_reason="PAUSE", crossfade=True),
            ev(3, 200_000, 1_000, track="T2", end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(rows(plays), [1, 2, 3, 5, 4])
        self.assertEqual(sorted(rows(plays)), [1, 2, 3, 4, 5])
        self.assertEqual(
            sum(s.duration_ms for p in plays for s in p.segments),
            sum(e.duration_ms for e in events),
        )
        ids = [p.session_id for p in plays]
        self.assertEqual(ids[0], 1)
        self.assertEqual(ids, sorted(ids))
        self.assertEqual(len(set(ids)), max(ids))

    def test_session_ids_unique_across_separated_sessions(self) -> None:
        events = [
            ev(1, 0, 60_000, track="T1", end_reason="NATURAL_END"),
            ev(2, 5 * MIN, 60_000, track="T2", end_reason="NATURAL_END"),
            ev(3, 100 * MIN, 60_000, track="T3", end_reason="NATURAL_END"),
            ev(4, 101 * MIN, 60_000, track="T4", end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events, gap_minutes=30)
        self.assertEqual([p.session_id for p in plays], [1, 1, 2, 2])

    def test_play_is_frozen_with_tuple_segments(self) -> None:
        plays = sessions.reconstruct([ev(1, 0)])
        self.assertIsInstance(plays[0], sessions.Play)
        self.assertIsInstance(plays[0].segments, tuple)
        with self.assertRaises(Exception):
            plays[0].session_id = 9  # type: ignore[misc]

    def test_missing_device_none_still_sessionizes_by_equality(self) -> None:
        events = [
            ev(1, 0, 60_000, device=None, end_reason="NATURAL_END"),
            ev(2, 10 * MIN, 60_000, device=None, end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(plays[0].session_id, plays[1].session_id)

    def test_session_inactivity_uses_last_stitched_segment_end(self) -> None:
        # First play is stitched from a 120 s pause segment (ends 120 s) and a
        # 60 s continuation starting at 150 s (ends 210 s). A next play at
        # 235.001 s has 25.001 s inactivity from the play's last segment end,
        # but would be 115.001 s from the first segment end.
        events = [
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 150_000, 60_000, end_reason="NATURAL_END"),
            ev(3, 235_001, 60_000, track="T2", end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 2)
        self.assertEqual(rows(plays[:1]), [1, 2])
        self.assertEqual(plays[0].session_id, plays[1].session_id)
        # At the exact 30 min boundary after the last segment end it splits.
        boundary = [
            events[0],
            events[1],
            ev(3, 210_000 + 30 * MIN, 60_000, track="T2", end_reason="NATURAL_END"),
        ]
        split = sessions.reconstruct(boundary)
        self.assertEqual([p.session_id for p in split], [1, 2])

    def test_overlapping_unstitched_segments_stay_in_same_session(self) -> None:
        events = [
            ev(1, 0, 120_000, track="T1", end_reason="NATURAL_END"),
            ev(2, 60_000, 120_000, track="T2", end_reason="NATURAL_END"),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 2)
        self.assertEqual(rows(plays[:1]), [1])
        self.assertEqual(rows(plays[1:]), [2])
        self.assertEqual(plays[0].session_id, plays[1].session_id)


class DiagnosticsAndCliTest(unittest.TestCase):
    def fixture(self):
        day = 86_400_000
        return [
            # pause stitch
            ev(1, 0, 120_000, end_reason="PAUSE"),
            ev(2, 130_000, 60_000, end_reason="NATURAL_END_OF_TRACK"),
            # scrub stitch
            ev(3, 1 * day, 10_000, track="T2", end_reason="SCRUB_BEGIN"),
            ev(4, 1 * day + 15_000, 10_000, track="T2", end_reason="NATURAL_END"),
            # crossfade blocked
            ev(
                5,
                2 * day,
                60_000,
                track="T3",
                end_reason="PAUSE",
                crossfade=True,
            ),
            ev(6, 2 * day + 65_000, 60_000, track="T3", end_reason="NATURAL_END"),
            # over-24h blocked
            ev(7, 3 * day, day + 1, track="T4", end_reason="PAUSE"),
            ev(8, 3 * day + day + 2, 10_000, track="T4", end_reason="NATURAL_END"),
            # long gap starts new session
            ev(9, 10 * day, 60_000, track="T5", end_reason="NATURAL_END"),
        ]

    def test_diagnostics_deterministic_and_conserving(self) -> None:
        events = self.fixture()
        first = sessions.build_diagnostics(events)
        second = sessions.build_diagnostics(list(reversed(events)))
        self.assertEqual(first, second)
        for key in ("primary",):
            self.assertTrue(first[key]["rows_conserved"])
            self.assertTrue(first[key]["duration_conserved"])
            self.assertEqual(first[key]["rows_delta"], 0)
            self.assertEqual(first[key]["duration_delta_ms"], 0)
        for group in ("session_windows", "stitching"):
            for row in first[group]:
                self.assertTrue(row["rows_conserved"])
                self.assertTrue(row["duration_conserved"])
        for row in first["sensitivity"].values():
            if isinstance(row, dict):
                self.assertTrue(row["rows_conserved"])
                self.assertTrue(row["duration_conserved"])

        primary = first["primary"]
        self.assertEqual(primary["events"], 9)
        self.assertEqual(primary["plays"], 7)
        self.assertEqual(primary["stitched_plays"], 2)
        self.assertEqual(primary["stitched_merges"], 2)
        self.assertEqual(first["merged_reason_counts"]["pause"], 1)
        self.assertEqual(first["merged_reason_counts"]["scrub"], 1)

        stitch_off = first["stitching"][0]
        self.assertEqual(stitch_off["stitch_seconds"], 0)
        self.assertEqual(stitch_off["plays"], 9)
        self.assertEqual(stitch_off["stitched_merges"], 0)
        self.assertEqual(first["stitching"][1]["plays"], 7)

        sens = first["sensitivity"]
        self.assertEqual(sens["crossfade_blocked_merges"], 1)
        self.assertEqual(sens["allow_crossfade"]["plays"], 6)
        self.assertEqual(sens["scrub_dependent_merges"], 1)
        self.assertEqual(sens["disallow_scrub_stitch"]["plays"], 8)
        self.assertEqual(sens["over_24h_blocked_merges"], 1)
        self.assertEqual(sens["allow_over_24h_stitch"]["plays"], 6)
        self.assertEqual(sens["over_24h_excluded_events"], 1)
        self.assertEqual(sens["excluding_over_24h"]["events"], 8)
        self.assertEqual(sens["excluding_over_24h"]["plays"], 6)
        self.assertTrue(sens["excluding_over_24h"]["rows_conserved"])
        self.assertTrue(sens["excluding_over_24h"]["duration_conserved"])
        self.assertEqual(first["input"]["over_24h_events"], 1)
        self.assertEqual(first["input"]["over_24h_ms"], 86_400_001)
        self.assertEqual(first["input"]["crossfade_events"], 1)

    def test_report_is_aggregate_only_and_deterministic(self) -> None:
        events = self.fixture()
        for event in events:
            event.track = "SECRET_TRACK_" + str(event.track)
            event.device = "SECRET_DEVICE"
            event.context = "SECRET_CONTEXT"
            event.artist = "SECRET_ARTIST"
            event.genre = "SECRET_GENRE"
        report = sessions.render_report(sessions.build_diagnostics(events))
        self.assertEqual(
            report,
            sessions.render_report(sessions.build_diagnostics(events)),
        )
        for secret in (
            "SECRET_TRACK",
            "SECRET_DEVICE",
            "SECRET_CONTEXT",
            "SECRET_ARTIST",
            "SECRET_GENRE",
        ):
            self.assertNotIn(secret, report)
        self.assertIn("Exact row conservation: **yes**", report)
        self.assertIn("Session window sensitivity", report)
        self.assertIn("Scrub, crossfade, and >24 h effects", report)

    def test_cli_uses_events_load_events_and_writes_private_report(self) -> None:
        events = self.fixture()
        calls = []

        def fake_load_events(root: Path):
            calls.append(root)
            return events

        fake_module = types.ModuleType("amstats.ingestion.events")
        fake_module.load_events = fake_load_events
        old = sys.modules.get("amstats.ingestion.events")
        sys.modules["amstats.ingestion.events"] = fake_module
        try:
            with tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "local" / "sessions.md"
                stdout = io.StringIO()
                with contextlib.redirect_stdout(stdout):
                    code = sessions.main(
                        ["--input", str(Path(directory) / "temp"), "--output", str(out)]
                    )
                self.assertEqual(code, 0)
                self.assertEqual(calls, [Path(directory) / "temp"])
                self.assertTrue(out.is_file())
                printed = stdout.getvalue()
                self.assertIn("rows_conserved=True", printed)
                self.assertNotIn("SECRET", printed)
                self.assertNotIn(str(out), printed)
                text = out.read_text(encoding="utf-8")
                self.assertIn("Session and play reconstruction diagnostics", text)
                self.assertNotIn("SECRET", text)
        finally:
            if old is None:
                sys.modules.pop("amstats.ingestion.events", None)
            else:
                sys.modules["amstats.ingestion.events"] = old


if __name__ == "__main__":
    unittest.main()
