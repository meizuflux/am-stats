#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/weekly_profile.py (no personal data)."""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.metrics import sessions  # noqa: E402
from amstats.metrics import weekly_profile  # noqa: E402

DAY_MS = 86_400_000
HOUR_MS = 3_600_000
BASE_MS = int(datetime(2024, 1, 1, tzinfo=timezone.utc).timestamp() * 1000)


def ev(
    row: int,
    start_ms: int,
    duration_ms: int = 120_000,
    *,
    artist: str | None = "ArtistA",
    genre: str | None = "GenreA",
    shuffle: bool | None = False,
    autoplay: bool | None = False,
    track: str | None = None,
    device: str | None = "Device1",
    context: str | None = "Context1",
    offset_s: int = 0,
    end_reason: str = "NATURAL_END_OF_TRACK",
    crossfade: bool = False,
) -> SimpleNamespace:
    return SimpleNamespace(
        row=row,
        start_ms=start_ms,
        duration_ms=duration_ms,
        offset_s=offset_s,
        device=device,
        track=track if track is not None else f"Track{row}",
        context=context,
        end_reason=end_reason,
        genre=genre,
        artist=artist,
        shuffle=shuffle,
        autoplay=autoplay,
        crossfade=crossfade,
    )


def build_events(
    week_offset: int,
    specs: list[dict[str, object]],
    *,
    start_row: int = 0,
    base_ms: int = BASE_MS,
    spacing_ms: int = 5 * 60_000,
) -> list[SimpleNamespace]:
    week_ms = base_ms + week_offset * 7 * DAY_MS
    out = []
    for index, spec in enumerate(specs):
        row = start_row + index
        kwargs = dict(spec)
        out.append(ev(row, week_ms + index * spacing_ms, **kwargs))
    return out


class WeeklyProfileTest(unittest.TestCase):
    def test_local_monday_offset_and_explicit_gap_spine(self) -> None:
        # Sunday 23:30 UTC with +2h offset is Monday 01:30 local.
        sunday_late = BASE_MS + 6 * DAY_MS + 23 * HOUR_MS + 30 * 60_000
        events = [
            ev(1, BASE_MS),
            ev(2, sunday_late, offset_s=7200),
            ev(3, BASE_MS + 14 * DAY_MS),
        ]
        report = weekly_profile.build_profile(
            events, min_support=1, replicates=5, seed=11
        )
        weeks = report["weeks"]
        self.assertEqual(
            [week["week_start"] for week in weeks],
            ["2024-01-01", "2024-01-08", "2024-01-15"],
        )
        self.assertTrue(all(week["observed"] for week in weeks))
        self.assertEqual(weeks[1]["plays"], 1)
        self.assertEqual(weeks[1]["segments"], 1)

        gap_events = [ev(1, BASE_MS), ev(2, BASE_MS + 14 * DAY_MS)]
        gap_report = weekly_profile.build_profile(
            gap_events, min_support=1, replicates=5, seed=11
        )
        self.assertEqual(
            [week["week_start"] for week in gap_report["weeks"]],
            ["2024-01-01", "2024-01-08", "2024-01-15"],
        )
        middle = gap_report["weeks"][1]
        self.assertFalse(middle["observed"])
        self.assertTrue(middle["gap"])
        self.assertEqual(middle["plays"], 0)
        self.assertEqual(middle["turnover_status"], "unobserved_week")
        self.assertIsNone(middle["turnover"])
        third = gap_report["weeks"][2]
        self.assertEqual(third["turnover_status"], "gap_previous_week")
        self.assertIsNone(third["turnover"])
        self.assertEqual(
            gap_report["gaps"],
            [
                {
                    "start_week": "2024-01-08",
                    "end_week": "2024-01-08",
                    "missing_weeks": 1,
                }
            ],
        )
        self.assertEqual(gap_report["summary"]["gap_weeks"], 1)
        self.assertEqual(gap_report["summary"]["observed_weeks"], 2)
        self.assertEqual(
            gap_report["summary"]["turnover_status_counts"]["gap_previous_week"], 1
        )
        rec = gap_report["reconciliation"]
        self.assertTrue(rec["segments_conserved"])
        self.assertTrue(rec["duration_conserved"])
        self.assertEqual(rec["observed_segments"], 2)
        self.assertEqual(rec["observed_recorded_ms"], 240_000)

    def test_synthetic_null_turnover_is_zero_or_small(self) -> None:
        artists = [f"Artist{i}" for i in range(10)]
        week1 = build_events(
            0,
            [{"artist": artists[i % 10], "genre": f"Genre{i % 5}"} for i in range(30)],
        )
        week2 = build_events(
            1,
            [{"artist": artists[i % 10], "genre": f"Genre{i % 5}"} for i in range(30)],
            start_row=100,
        )
        report = weekly_profile.build_profile(
            week1 + week2, min_support=20, replicates=40, seed=99
        )
        week = report["weeks"][1]
        self.assertEqual(week["turnover_status"], "ok")
        turnover = week["turnover"]["artist"]
        self.assertEqual(turnover["n"], 30)
        self.assertAlmostEqual(turnover["turnover"]["median"], 0.0, places=6)
        self.assertAlmostEqual(turnover["turnover"]["p2_5"], 0.0, places=6)
        self.assertAlmostEqual(turnover["turnover"]["p97_5"], 0.0, places=6)
        self.assertAlmostEqual(turnover["jaccard"]["median"], 0.0, places=6)
        self.assertAlmostEqual(turnover["new_share"]["median"], 0.0, places=6)
        self.assertEqual(turnover["drivers"], [])

        # Identical underlying composition with unequal exposure: subsampling
        # to 30 should stay bounded and far below planted turnover.
        week2_more = build_events(
            1,
            [{"artist": artists[i % 10], "genre": f"Genre{i % 5}"} for i in range(60)],
            start_row=100,
        )
        unequal = weekly_profile.build_profile(
            week1 + week2_more, min_support=20, replicates=60, seed=99
        )
        unequal_turnover = unequal["weeks"][1]["turnover"]["artist"]
        self.assertEqual(unequal_turnover["n"], 30)
        self.assertLess(unequal_turnover["turnover"]["median"], 0.35)
        self.assertGreaterEqual(unequal_turnover["turnover"]["median"], 0.0)

    def test_planted_turnover_is_large_with_drivers(self) -> None:
        week1 = build_events(
            0, [{"artist": "ArtistA", "genre": "GenreA"} for _ in range(30)]
        )
        week2 = build_events(
            1,
            [{"artist": "ArtistB", "genre": "GenreB"} for _ in range(30)],
            start_row=100,
        )
        report = weekly_profile.build_profile(
            week1 + week2, min_support=20, replicates=30, seed=5
        )
        turnover = report["weeks"][1]["turnover"]["artist"]
        self.assertEqual(turnover["turnover"]["median"], 1.0)
        self.assertEqual(turnover["turnover"]["p2_5"], 1.0)
        self.assertEqual(turnover["turnover"]["p97_5"], 1.0)
        self.assertEqual(turnover["jaccard"]["median"], 1.0)
        self.assertEqual(turnover["new_share"]["median"], 1.0)
        self.assertEqual(turnover["departed_share"]["median"], 1.0)
        labels = {driver["label"]: driver["delta"] for driver in turnover["drivers"]}
        self.assertEqual(labels, {"ArtistA": -1.0, "ArtistB": 1.0})
        self.assertEqual(
            report["weeks"][1]["turnover"]["genre"]["turnover"]["median"], 1.0
        )

    def test_sparse_week_and_minimum_support_not_bridged(self) -> None:
        events = []
        events += build_events(
            0, [{"artist": "ArtistA"} for _ in range(30)], start_row=0
        )
        events += build_events(
            1, [{"artist": "ArtistB"} for _ in range(5)], start_row=100
        )
        events += build_events(
            2, [{"artist": "ArtistC"} for _ in range(30)], start_row=200
        )
        events += build_events(
            3, [{"artist": "ArtistD"} for _ in range(30)], start_row=300
        )
        report = weekly_profile.build_profile(
            events, min_support=20, replicates=20, seed=7
        )
        weeks = report["weeks"]
        self.assertTrue(weeks[0]["support_adequate"])
        self.assertFalse(weeks[1]["support_adequate"])
        self.assertEqual(weeks[1]["turnover_status"], "insufficient_support")
        self.assertIsInstance(weeks[1]["turnover"], dict)
        self.assertEqual(weeks[2]["turnover_status"], "insufficient_support")
        self.assertEqual(weeks[2]["turnover"]["n"], 5)
        self.assertFalse(weeks[2]["turnover"]["previous_support_adequate"])
        self.assertTrue(weeks[2]["turnover"]["current_support_adequate"])
        self.assertEqual(weeks[3]["turnover_status"], "ok")
        self.assertIsNotNone(weeks[3]["turnover"])
        self.assertEqual(report["summary"]["support_adequate_weeks"], 3)

        # Adequate total plays but too few known-artist plays also fails support.
        week1 = build_events(
            0, [{"artist": "ArtistA"} for _ in range(25)], start_row=0
        )
        week2_specs: list[dict[str, object]] = [
            {"artist": "ArtistA"} for _ in range(10)
        ] + [{"artist": None, "genre": None} for _ in range(15)]
        week2 = build_events(1, week2_specs, start_row=100)
        report2 = weekly_profile.build_profile(
            week1 + week2, min_support=20, replicates=20, seed=7
        )
        self.assertFalse(report2["weeks"][1]["support_adequate"])
        self.assertEqual(
            report2["weeks"][1]["turnover_status"], "insufficient_support"
        )

    def test_mode_shares_and_over_24h_sensitivity(self) -> None:
        long_ms = DAY_MS + 5_000
        specs = [
            {"artist": "ArtistA", "shuffle": False, "autoplay": False},
            {"artist": "ArtistA", "shuffle": False, "autoplay": False},
            {"artist": "ArtistA", "shuffle": True, "autoplay": False},
            {"artist": "ArtistA", "shuffle": False, "autoplay": True},
            {"artist": "ArtistA", "shuffle": True, "autoplay": True},
            {"artist": "ArtistA", "shuffle": None, "autoplay": None},
            {
                "artist": "ArtistX",
                "shuffle": False,
                "autoplay": False,
                "duration_ms": long_ms,
            },
        ]
        week1 = build_events(0, specs, start_row=0)
        week2 = build_events(
            1,
            [{"artist": "ArtistA"} for _ in range(30)],
            start_row=100,
            spacing_ms=60_000,
        )
        events = week1 + week2
        report = weekly_profile.build_profile(
            events, min_support=5, replicates=20, seed=13
        )
        first = report["weeks"][0]
        self.assertEqual(first["plays"], 7)
        self.assertEqual(first["over_24h_plays"], 1)
        mode_summary = first["modes"]["summary"]
        self.assertAlmostEqual(mode_summary["manual_strict_share"], 3 / 7, places=6)
        self.assertAlmostEqual(mode_summary["auto_off_share"], 4 / 7, places=6)
        self.assertAlmostEqual(mode_summary["shuffle_off_share"], 4 / 7, places=6)
        self.assertAlmostEqual(mode_summary["autoplay_on_share"], 2 / 7, places=6)
        self.assertAlmostEqual(mode_summary["shuffle_on_share"], 2 / 7, places=6)
        self.assertAlmostEqual(mode_summary["unknown_mode_share"], 1 / 7, places=6)
        shares_by_cat = {
            key: value["share"] for key, value in first["modes"]["by_plays"].items()
        }
        self.assertAlmostEqual(
            sum(shares_by_cat.values()), 1.0, delta=1e-5
        )

        primary_ms = sum(event.duration_ms for event in events)
        rec = report["reconciliation"]
        self.assertTrue(rec["duration_conserved"])
        self.assertEqual(rec["observed_recorded_ms"], primary_ms)
        self.assertEqual(rec["observed_segments"], len(events))
        sens = report["sensitivity_excluding_over_24h"]
        self.assertEqual(sens["excluded_plays"], 1)
        self.assertEqual(sens["excluded_recorded_ms"], long_ms)
        self.assertEqual(sens["summary"]["plays"], len(events) - 1)
        self.assertEqual(
            sens["summary"]["recorded_ms"], primary_ms - long_ms
        )
        self.assertEqual(sens["affected_week_count"], 1)
        self.assertEqual(sens["affected_weeks"][0]["week_start"], "2024-01-01")
        self.assertEqual(sens["affected_weeks"][0]["primary"]["plays"], 7)
        self.assertEqual(sens["affected_weeks"][0]["excluding_over_24h"]["plays"], 6)
        self.assertIn("2024-01-08", sens["changed_turnover_weeks"])

    def test_composition_coverage_and_effective_diversity(self) -> None:
        events = [
            ev(1, BASE_MS, artist="ArtistA", genre="Genre1"),
            ev(2, BASE_MS + 60_000, artist="ArtistA", genre="Genre1"),
            ev(3, BASE_MS + 120_000, artist="ArtistB", genre="Genre1"),
            ev(4, BASE_MS + 180_000, artist="ArtistC", genre=None),
        ]
        report = weekly_profile.build_profile(
            events, min_support=2, replicates=5, seed=3
        )
        week = report["weeks"][0]
        self.assertTrue(week["support_adequate"])
        coverage = week["coverage"]
        self.assertEqual(coverage["known_artist_plays"], 4)
        self.assertEqual(coverage["known_artist_share"], 1.0)
        self.assertEqual(coverage["known_genre_plays"], 3)
        self.assertEqual(coverage["known_genre_share"], 0.75)
        self.assertEqual(coverage["known_both_plays"], 3)
        artist = week["artist"]
        self.assertEqual(artist["distinct"], 3)
        self.assertAlmostEqual(artist["top1_share"], 0.5, places=6)
        self.assertAlmostEqual(artist["hhi"], 0.375, places=6)
        self.assertAlmostEqual(artist["effective"], 1 / 0.375, places=5)
        self.assertEqual(len(week["top_artists"]), 3)
        self.assertEqual(week["top_artists"][0]["label"], "ArtistA")
        self.assertEqual(artist["top1_share"], week["top_artists"][0]["share"])
        genre = week["genre"]
        self.assertEqual(genre["distinct"], 1)
        self.assertAlmostEqual(genre["effective"], 1.0, places=6)
        self.assertEqual(report["summary"]["coverage"]["known_genre_share"], 0.75)

    def test_stitched_play_counts_once_and_conserves_segments(self) -> None:
        events = [
            ev(
                1,
                BASE_MS,
                duration_ms=60_000,
                track="TrackSame",
                end_reason="PAUSE",
                artist="ArtistA",
                genre="GenreA",
            ),
            ev(
                2,
                BASE_MS + 70_000,
                duration_ms=60_000,
                track="TrackSame",
                end_reason="NATURAL_END_OF_TRACK",
                artist="ArtistA",
                genre="GenreA",
            ),
        ]
        plays = sessions.reconstruct(events)
        self.assertEqual(len(plays), 1)
        self.assertEqual(len(plays[0].segments), 2)
        report = weekly_profile.build_profile(
            events, plays=plays, min_support=1, replicates=2, seed=1
        )
        week = report["weeks"][0]
        self.assertEqual(week["plays"], 1)
        self.assertEqual(week["segments"], 2)
        self.assertEqual(week["recorded_ms"], 120_000)
        self.assertEqual(report["reconciliation"]["observed_segments"], 2)
        self.assertEqual(report["reconciliation"]["observed_recorded_ms"], 120_000)
        self.assertTrue(report["reconciliation"]["segments_conserved"])
        self.assertTrue(report["reconciliation"]["duration_conserved"])

    def test_render_report_and_stdout_has_no_labels(self) -> None:
        events = build_events(
            0,
            [{"artist": "SyntheticArtistZ", "genre": "SyntheticGenreZ"} for _ in range(22)],
            start_row=0,
        )
        events += build_events(
            2,
            [{"artist": "SyntheticArtistY", "genre": "SyntheticGenreY"} for _ in range(22)],
            start_row=100,
        )
        report = weekly_profile.build_profile(
            events, min_support=20, replicates=5, seed=2
        )
        summary_text = weekly_profile.format_summary(report)
        for label in (
            "SyntheticArtistZ",
            "SyntheticArtistY",
            "SyntheticGenreZ",
            "SyntheticGenreY",
        ):
            self.assertNotIn(label, summary_text)
        self.assertIn("aggregate-only", summary_text)
        md = weekly_profile.render_markdown(report)
        self.assertIn("# Private weekly listening profile", md)
        self.assertIn("| GAP |", md)
        self.assertIn("unobserved_week", md)
        with tempfile.TemporaryDirectory() as tmp:
            md_path, json_path = weekly_profile.write_reports(report, tmp)
            self.assertTrue(md_path.is_file())
            self.assertTrue(json_path.is_file())
            loaded = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(loaded["schema_version"], 1)
            self.assertEqual(len(loaded["weeks"]), 3)
            self.assertTrue(loaded["weeks"][1]["gap"])
            leftovers = [p.name for p in Path(tmp).iterdir() if ".tmp." in p.name]
            self.assertEqual(leftovers, [])

    def test_invalid_parameters_raise(self) -> None:
        events = [ev(1, BASE_MS)]
        for kwargs in (
            {"min_support": 0},
            {"replicates": 0},
            {"min_support": True},
            {"seed": False},
        ):
            with self.assertRaises(weekly_profile.WeeklyProfileError):
                weekly_profile.build_profile(events, **kwargs)

    def test_main_missing_input_is_clean_exit_2(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            stderr = io.StringIO()
            out_dir = Path(tmp) / "out"
            with contextlib.redirect_stderr(stderr):
                code = weekly_profile.main(
                    [
                        "--input", str(Path(tmp) / "does-not-exist"),
                        "--out-dir", str(out_dir),
                    ]
                )
            self.assertEqual(code, 2)
            self.assertIn("weekly_profile: error:", stderr.getvalue())
            self.assertNotIn("Traceback", stderr.getvalue())
            self.assertFalse(out_dir.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
