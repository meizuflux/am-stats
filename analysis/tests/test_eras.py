#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/eras.py (no personal data)."""

from __future__ import annotations

import contextlib
import io
import json
import os
import tempfile
from collections import defaultdict
from datetime import date, timedelta
import math
import random
import sys
import types
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.reports import eras  # noqa: E402

MONDAY = date(2025, 1, 6)


def small_config(**overrides):
    defaults = dict(
        min_week_plays=5,
        min_week_duration_ms=1_800_000,
        min_era_weeks=6,
        null_replicates=16,
        null_block_weeks=4,
        stability_replicates=12,
        stability_block_weeks=4,
        driver_replicates=40,
        era_metric_replicates=20,
        sensitivity_null_replicates=6,
        sensitivity_stability_replicates=6,
        top_drivers=3,
        top_tracks=2,
        seed=12345,
    )
    defaults.update(overrides)
    return eras.EraConfig(**defaults)


def make_week(
    monday: date,
    artist_shares: dict[str, float],
    *,
    plays: int = 100,
    duration_ms: int = 3_600_000,
    genre_map: dict[str, str] | None = None,
    genre_shares: dict[str, float] | None = None,
    tracks: dict[str, list[str]] | None = None,
) -> eras.WeekAggregate:
    week = eras.WeekAggregate(week_start=monday)
    week.plays = plays
    week.duration_ms = duration_ms
    total_shares = sum(artist_shares.values())
    allocated_counts = 0
    items = list(artist_shares.items())
    for idx, (artist, share) in enumerate(items):
        w = int(round(duration_ms * share / total_shares))
        if idx == len(items) - 1:
            w = duration_ms - sum(week.artist_weights.values())
        c = int(round(plays * share / total_shares))
        if idx == len(items) - 1:
            c = plays - allocated_counts
        allocated_counts += c
        week.artist_weights[artist] = max(0, w)
        week.artist_counts[artist] = max(0, c)
        if artist != eras.UNKNOWN and tracks and artist in tracks:
            for track in tracks[artist]:
                if track not in week.track_weights:
                    week.track_weights[track] = max(0, w)
                    week.track_counts[track] = max(0, c)
                    week.track_artist[track] = artist
    # Genres are either explicit or derived from the mapping.
    gmap = genre_map or {}
    gshares: dict[str, float] = defaultdict(float)
    if genre_shares is not None:
        gshares.update(genre_shares)
    else:
        for artist, share in artist_shares.items():
            genre = eras.UNKNOWN if artist == eras.UNKNOWN else gmap.get(artist, "G1")
            gshares[genre] += share
    gtotal = sum(gshares.values()) or 1.0
    g_items = list(gshares.items())
    for idx, (genre, share) in enumerate(g_items):
        w = int(round(duration_ms * share / gtotal))
        if idx == len(g_items) - 1:
            w = duration_ms - sum(week.genre_weights.values())
        c = int(round(plays * share / gtotal))
        if idx == len(g_items) - 1:
            c = plays - sum(week.genre_counts.values())
        week.genre_weights[genre] = max(0, w)
        week.genre_counts[genre] = max(0, c)
    return week


def planted_weekly(n_weeks=48, boundary=24, start=MONDAY):
    weeks = []
    for i in range(n_weeks):
        monday = start + timedelta(days=7 * i)
        if i < boundary:
            shares = {"ArtistA": 0.75, "ArtistB": 0.15, "ArtistC": 0.10}
            genres = {"ArtistA": "Rock", "ArtistB": "Pop", "ArtistC": "Jazz"}
            tracks = {"ArtistA": ["trk-raw-aaa"], "ArtistC": ["trk-raw-ccc"]}
        else:
            shares = {"ArtistA": 0.15, "ArtistB": 0.15, "ArtistC": 0.70}
            genres = {"ArtistA": "Rock", "ArtistB": "Pop", "ArtistC": "Jazz"}
            tracks = {"ArtistA": ["trk-raw-aaa"], "ArtistC": ["trk-raw-ccc"]}
        weeks.append(
            make_week(
                monday,
                shares,
                genre_map=genres,
                tracks=tracks,
                duration_ms=3_600_000 + (i % 3) * 600_000,
            )
        )
    return weeks


def synthetic_export(weeks: int = 48, per_week: int = 16, duration_ms: int = 120_000):
    """Flat standalone segments over weekly buckets with a planted artist shift."""
    base = 1_736_121_600_000  # 2025-01-06T00:00:00Z (Monday)
    segments = []
    row = 0
    for week in range(weeks):
        week_start = base + week * 7 * 86_400_000
        for idx in range(per_week):
            if week < weeks // 2:
                artist = "ArtistA" if idx < max(1, (per_week * 3) // 4) else "ArtistB"
            else:
                artist = "ArtistC" if idx < max(1, (per_week * 3) // 4) else "ArtistB"
            segments.append(
                types.SimpleNamespace(
                    row=row,
                    start_ms=week_start + idx * (duration_ms + 1000),
                    duration_ms=duration_ms,
                    offset_s=0,
                    device="dev1",
                    track=f"track-{artist}",
                    context="ALBUM",
                    end_reason="NATURAL_END_OF_TRACK",
                    genre="Rock" if artist != "ArtistC" else "Jazz",
                    artist=artist,
                    shuffle=False,
                    autoplay=False,
                    crossfade=False,
                )
            )
            row += 1
    return segments


def compact_report_from_run(run, cfg):
    """Wrap a primary run in enough report structure for markdown rendering tests."""
    return {
        "validation": {
            "expected_segments": 10,
            "actual_segments": 10,
            "segments_delta": 0,
            "expected_recorded_ms": 100,
            "actual_recorded_ms": 100,
            "recorded_ms_delta": 0,
            "matches": True,
        },
        "extraction": {
            "reconstructed_plays": 10,
            "eligible_plays": 10,
            "eligible_recorded_ms": 100,
            "over_24h_plays": 0,
            "over_24h_ms": 0,
            "mixed_mode_plays": 0,
            "mixed_artist_plays": 0,
            "mixed_genre_plays": 0,
            "mixed_track_plays": 0,
            "crossfade_plays": 0,
            "unknown_artist_plays": 0,
            "unknown_artist_ms": 0,
            "unknown_genre_plays": 0,
            "unknown_genre_ms": 0,
            "distinct_weeks": len(run["eras_compact"]),
            "distinct_artists_known": 3,
            "distinct_genres_known": 3,
        },
        "config": {
            "min_week_plays": cfg.min_week_plays,
            "min_week_duration_ms": cfg.min_week_duration_ms,
            "min_era_weeks": cfg.min_era_weeks,
            "null_block_weeks": cfg.null_block_weeks,
            "null_alpha": cfg.null_alpha,
            "stability_replicates": cfg.stability_replicates,
            "driver_replicates": cfg.driver_replicates,
        },
        "primary": run,
        "sensitivity": [],
        "limitations": ["synthetic limitation"],
    }


class ValidationAndExtractionTests(unittest.TestCase):
    def test_validate_events_exact_and_mismatch(self) -> None:
        segs = [types.SimpleNamespace(duration_ms=100), types.SimpleNamespace(duration_ms=50)]
        ok = eras.validate_events(segs, expected_segments=2, expected_recorded_ms=150)
        self.assertTrue(ok["matches"])
        self.assertEqual(ok["segments_delta"], 0)
        self.assertEqual(ok["recorded_ms_delta"], 0)
        bad = eras.validate_events(segs, expected_segments=3, expected_recorded_ms=150)
        self.assertFalse(bad["matches"])
        self.assertEqual(bad["segments_delta"], -1)

    def test_extract_records_stitches_excludes_over24h_and_uses_local_offset(self) -> None:
        base = 1_735_689_600_000  # arbitrary fixed UTC epoch ms for synthetic test

        def seg(row, start, dur, offset=3600, artist="A", genre="G", track="T1",
                autoplay=False, shuffle=False, reason="NATURAL_END_OF_TRACK", xfade=False):
            return types.SimpleNamespace(
                row=row,
                start_ms=start,
                duration_ms=dur,
                offset_s=offset,
                device="dev1",
                track=track,
                context="ALBUM",
                end_reason=reason,
                genre=genre,
                artist=artist,
                shuffle=shuffle,
                autoplay=autoplay,
                crossfade=xfade,
            )

        # Two pause-stitched segments form one play; a >24 h segment is excluded.
        events = [
            seg(0, base, 120_000, reason="PLAYBACK_MANUALLY_PAUSED"),
            seg(1, base + 120_000 + 10_000, 30_000, reason="NATURAL_END_OF_TRACK"),
            seg(2, base + 2_000_000, 86_400_001, artist="B", genre=None, track="T2"),
        ]
        records, stats = eras.extract_records(events)
        self.assertEqual(stats["reconstructed_plays"], 2)
        self.assertEqual(stats["over_24h_plays"], 1)
        self.assertEqual(stats["over_24h_ms"], 86_400_001)
        self.assertEqual(stats["eligible_plays"], 1)
        self.assertEqual(records[0].duration_ms, 150_000)
        self.assertEqual(records[0].artist, "A")
        self.assertEqual(records[0].genre, "G")
        # Local timestamp with offset +1 h determines the local ISO week.
        local_date = eras._local_date(base, 3600)
        self.assertEqual(records[0].week_start, eras.iso_week_start(local_date))
        self.assertEqual(records[0].week_start.weekday(), 0)

        # Local date helper respects recorded positive and negative offsets.
        self.assertEqual(
            eras._local_date(0, 0), date(1970, 1, 1)
        )
        self.assertEqual(eras._local_date(0, 3600), date(1970, 1, 1))
        self.assertEqual(eras._local_date(0, -1), date(1969, 12, 31))

    def test_filter_records_mode_strata_and_crossfade(self) -> None:
        recs = [
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=False, shuffle=False),
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=False, shuffle=True, crossfade=True),
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=True, shuffle=True),
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=True, shuffle=False),
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=None, shuffle=False),
            eras.PlayRecord(MONDAY, "A", "G", "T", 1000, autoplay=False, shuffle=False, mode_consistent=False),
        ]
        self.assertEqual(len(eras.filter_records(recs, "all")), 6)
        self.assertEqual(len(eras.filter_records(recs, "auto_off")), 2)
        self.assertEqual(len(eras.filter_records(recs, "both_on")), 1)
        self.assertEqual(len(eras.filter_records(recs, "shuffle_off")), 3)
        self.assertEqual(len(eras.filter_records(recs, "manual_strict")), 1)
        self.assertEqual(len(eras.filter_records(recs, "exclude_crossfade")), 5)
        with self.assertRaises(ValueError):
            eras.filter_records(recs, "bogus")

    def test_build_weekly_track_link_only_when_unique_artist(self) -> None:
        recs = [
            eras.PlayRecord(MONDAY, "A", None, "same", 1000),
            eras.PlayRecord(MONDAY, "A", "G", "same", 1000),
            eras.PlayRecord(MONDAY, "A", "G", "conflict", 1000),
            eras.PlayRecord(MONDAY, "B", "G", "conflict", 1000),
            eras.PlayRecord(MONDAY, None, None, None, 1000),
        ]
        weeks = eras.build_weekly(recs)
        self.assertEqual(len(weeks), 1)
        week = weeks[0]
        self.assertEqual(week.plays, 5)
        self.assertEqual(week.duration_ms, 5000)
        self.assertEqual(week.artist_weights[eras.UNKNOWN], 1000)
        self.assertEqual(week.genre_weights[eras.UNKNOWN], 2000)
        self.assertEqual(week.track_artist.get("same"), "A")
        self.assertIsNone(week.track_artist.get("conflict"))
        self.assertNotIn(None, week.track_weights)


    def test_conservation_validation_accepts_changed_exports_below_and_above_1000_segments(self) -> None:
        cfg = small_config(
            null_replicates=8,
            stability_replicates=6,
            driver_replicates=20,
            era_metric_replicates=8,
        )
        for weeks, per_week in ((24, 16), (48, 25)):
            events = synthetic_export(weeks=weeks, per_week=per_week)
            self.assertGreater(len(events), 0)
            if per_week == 16:
                self.assertLess(len(events), 1000)
            else:
                self.assertGreater(len(events), 1000)
            report = eras.run_analysis(events, cfg, include_sensitivity=False)
            val = report["validation"]
            self.assertEqual(val["mode"], "conservation")
            self.assertEqual(val["actual_segments"], len(events))
            self.assertEqual(
                val["actual_recorded_ms"],
                sum(s.duration_ms for s in events),
            )
            self.assertIsNone(val["expected_segments"])
            self.assertIsNone(val["expected_recorded_ms"])
            self.assertTrue(val["matches"])
            self.assertTrue(val["conservation"]["ok"])
            self.assertTrue(
                all(check["ok"] for check in val["conservation"]["checks"])
            )
            self.assertGreaterEqual(report["primary"]["era_count"], 1)
            self.assertNotEqual(val["actual_segments"], eras.EXPECTED_SEGMENTS)

    def test_historical_baseline_is_explicit_opt_in_and_reports_mismatch(self) -> None:
        events = synthetic_export(weeks=2, per_week=16)
        with self.assertRaises(eras.ErasError) as ctx:
            eras.run_analysis(
                events,
                small_config(),
                include_sensitivity=False,
                require_baseline=True,
            )
        message = str(ctx.exception)
        self.assertIn("historical frozen baseline", message)
        self.assertIn(f"actual {len(events)} expected {eras.EXPECTED_SEGMENTS}", message)
        self.assertIn(f"delta {len(events) - eras.EXPECTED_SEGMENTS:+d}", message)
        ms = sum(s.duration_ms for s in events)
        self.assertIn(
            f"actual {ms} expected {eras.EXPECTED_RECORDED_MS}", message
        )
        exact = eras.validate_baseline(
            events,
            expected_segments=len(events),
            expected_recorded_ms=ms,
        )
        self.assertEqual(exact["mode"], "baseline")
        self.assertTrue(exact["baseline_checked"])
        self.assertTrue(exact["matches"])
        self.assertEqual(exact["segments_delta"], 0)
        self.assertEqual(exact["recorded_ms_delta"], 0)
        frozen = eras.validate_baseline(events)
        self.assertFalse(frozen["matches"])
        self.assertEqual(frozen["expected_segments"], eras.EXPECTED_SEGMENTS)
        self.assertEqual(frozen["expected_recorded_ms"], eras.EXPECTED_RECORDED_MS)

    def test_conservation_failure_detects_dropped_segment_and_duration_corruption(self) -> None:
        events = synthetic_export(weeks=12, per_week=16)
        original = eras.sessions.reconstruct

        def dropped(segment_list, *args, **kwargs):
            plays = original(segment_list, *args, **kwargs)
            return plays[:-1]

        with mock.patch.object(
            eras.sessions, "reconstruct", side_effect=dropped
        ):
            with self.assertRaises(eras.ErasError) as ctx:
                eras.run_analysis(
                    events,
                    small_config(),
                    include_sensitivity=False,
                )
        message = str(ctx.exception)
        self.assertIn("event conservation check failed", message)
        self.assertIn("input_to_reconstructed_segments", message)
        self.assertIn(
            f"actual {len(events) - 1} vs expected {len(events)} segments",
            message,
        )
        self.assertIn("delta -1", message)
        self.assertIn("input_to_reconstructed_duration", message)

        def inflated(segment_list, *args, **kwargs):
            plays = original(segment_list, *args, **kwargs)
            first = plays[0]
            first_segment = first.segments[0]
            bad = types.SimpleNamespace(
                **{**vars(first_segment), "duration_ms": first_segment.duration_ms + 5}
            )
            plays[0] = eras.sessions.Play(
                segments=(bad,) + tuple(first.segments[1:]),
                session_id=first.session_id,
            )
            return plays

        with mock.patch.object(
            eras.sessions, "reconstruct", side_effect=inflated
        ):
            with self.assertRaises(eras.ErasError) as ctx2:
                eras.run_analysis(
                    events,
                    small_config(),
                    include_sensitivity=False,
                )
        message2 = str(ctx2.exception)
        self.assertIn("input_to_reconstructed_duration", message2)
        self.assertIn("delta +5", message2)

    def test_markdown_reports_conservation_mode_and_source_limit(self) -> None:
        cfg = small_config()
        weeks = planted_weekly(24, boundary=12)
        run = eras.analyze_aggregates(weeks, cfg, detailed=False, calibrate=True)
        report = compact_report_from_run(run, cfg)
        report["validation"] = {
            "mode": "conservation",
            "actual_segments": 240,
            "actual_recorded_ms": 240000,
            "matches": True,
            "conservation": {
                "ok": True,
                "checks": [
                    {"check": "input_to_reconstructed_segments", "ok": True}
                ],
            },
        }
        md = eras.render_markdown(report)
        self.assertIn("Input-to-output conservation | passed", md)
        self.assertIn("upstream export truncation is not detected", md)


    def test_supported_unsupported_and_suppressed_partition_accounting(self) -> None:
        cfg = small_config(
            null_replicates=6,
            stability_replicates=4,
            driver_replicates=12,
            era_metric_replicates=6,
        )
        weeks = planted_weekly(18, boundary=9)
        # Supported block shorter than min_era_weeks (suppressed, not modeled).
        for i in range(30, 32):
            weeks.append(
                make_week(MONDAY + timedelta(days=7 * i), {"ArtistA": 0.6, "ArtistB": 0.4})
            )
        # Sparse week below support thresholds (unsupported, not in any block).
        unsupported = make_week(
            MONDAY + timedelta(days=7 * 40),
            {"ArtistA": 1.0},
            plays=2,
            duration_ms=60_000,
        )
        weeks.append(unsupported)
        selection = eras.select_blocks(weeks, cfg)
        self.assertEqual([len(b) for b in selection.blocks], [18])
        self.assertEqual(len(selection.suppressed), 1)
        self.assertEqual(selection.supported_weeks, 20)
        self.assertEqual(selection.unsupported_weeks, 1)
        self.assertEqual(selection.unsupported_plays, 2)
        self.assertEqual(selection.unsupported_duration_ms, 60_000)
        suppressed = selection.suppressed[0]
        self.assertEqual(suppressed["supported_weeks"], 2)
        self.assertEqual(suppressed["plays"], 200)
        self.assertEqual(suppressed["duration_ms"], 7_200_000)
        self.assertEqual(
            sum(w.plays for w in weeks),
            sum(w.plays for b in selection.blocks for w in b)
            + suppressed["plays"]
            + selection.unsupported_plays,
        )
        self.assertEqual(
            sum(w.duration_ms for w in weeks),
            sum(w.duration_ms for b in selection.blocks for w in b)
            + suppressed["duration_ms"]
            + selection.unsupported_duration_ms,
        )

        run = eras.analyze_aggregates(
            weeks, cfg, detailed=False, calibrate=False
        )
        cov = run["coverage"]
        self.assertEqual(cov["analyzed_blocks"], 1)
        self.assertEqual(len(cov["suppressed_blocks"]), 1)
        self.assertEqual(cov["unsupported_plays"], 2)
        self.assertEqual(cov["unsupported_duration_ms"], 60_000)
        checks = eras._primary_conservation_checks(weeks, run)
        by_name = {c["check"]: c for c in checks}
        self.assertTrue(all(c["ok"] for c in checks), checks)
        partition_plays = by_name["weekly_to_primary_partition_plays"]
        partition_ms = by_name["weekly_to_primary_partition_duration"]
        self.assertEqual(partition_plays["expected"], sum(w.plays for w in weeks))
        self.assertEqual(partition_ms["expected"], sum(w.duration_ms for w in weeks))
        self.assertEqual(partition_plays["actual"], partition_plays["expected"])
        self.assertEqual(partition_ms["actual"], partition_ms["expected"])

    def test_corrupted_weekly_weights_partition_and_era_break_conservation(self) -> None:
        cfg = small_config(
            null_replicates=4,
            stability_replicates=4,
            driver_replicates=8,
            era_metric_replicates=4,
        )
        events = synthetic_export(weeks=12, per_week=16)
        original_weekly = eras.build_weekly
        original_analyze = eras.analyze_aggregates

        def corrupt_artist(records):
            weeks = original_weekly(records)
            key = next(iter(weeks[0].artist_weights))
            weeks[0].artist_weights[key] += 7
            return weeks

        def corrupt_genre(records):
            weeks = original_weekly(records)
            key = next(iter(weeks[0].genre_weights))
            weeks[0].genre_weights[key] += 3
            return weeks

        def corrupt_unsupported_partition(weekly, config, *args, **kwargs):
            run = original_analyze(weekly, config, *args, **kwargs)
            run["coverage"]["unsupported_plays"] += 1
            return run

        def corrupt_era(weekly, config, *args, **kwargs):
            run = original_analyze(weekly, config, *args, **kwargs)
            run["blocks"][0]["eras"][0]["plays"] += 2
            return run

        cases = [
            ("build_weekly", corrupt_artist, "weekly_duration_to_artist_weights", "delta +7"),
            ("build_weekly", corrupt_genre, "weekly_duration_to_genre_weights", "delta +3"),
            ("analyze_aggregates", corrupt_unsupported_partition, "weekly_to_primary_partition_plays", "delta +1"),
            ("analyze_aggregates", corrupt_era, "primary_blocks_to_eras_plays", "delta +2"),
        ]
        for target, fake, check_name, delta_text in cases:
            with self.subTest(check=check_name), mock.patch.object(
                eras, target, side_effect=fake
            ):
                with self.assertRaises(eras.ErasError) as ctx:
                    eras.run_analysis(
                        events, cfg, include_sensitivity=False
                    )
                message = str(ctx.exception)
                self.assertIn("event conservation check failed", message)
                self.assertIn(check_name, message)
                self.assertIn(delta_text, message)

    def test_zero_event_export_is_conservation_valid_with_no_eras(self) -> None:
        # Current contract: an empty caller-supplied segment table is accepted
        # as a conservation-valid zero-event analysis with no modeled eras.
        # The upstream event loader still rejects exports with no play rows;
        # eras.py does not invent data or loosen that import policy.
        report = eras.run_analysis(
            [], small_config(), include_sensitivity=False
        )
        self.assertEqual(report["validation"]["mode"], "conservation")
        self.assertEqual(report["validation"]["actual_segments"], 0)
        self.assertEqual(report["validation"]["actual_recorded_ms"], 0)
        self.assertTrue(report["validation"]["matches"])
        self.assertTrue(report["validation"]["conservation"]["ok"])
        self.assertTrue(
            all(c["ok"] for c in report["validation"]["conservation"]["checks"])
        )
        self.assertEqual(report["extraction"]["eligible_plays"], 0)
        self.assertEqual(report["primary"]["era_count"], 0)
        self.assertEqual(report["primary"]["coverage"]["observed_weeks"], 0)
        self.assertEqual(report["primary"]["blocks"], [])

    def test_cli_cache_separates_normal_and_strict_baseline_modes(self) -> None:
        events = synthetic_export(weeks=12, per_week=16)
        total_ms = sum(s.duration_ms for s in events)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "activity"
            activity.mkdir()
            out_dir = root / "out"
            out_dir.mkdir()
            prefix = out_dir / "eras"
            json_path = prefix.with_suffix(".json")
            cache_root = root / "cache"
            argv = [
                "--input", str(root / "input"),
                "--output-prefix", str(prefix),
                "--skip-sensitivity",
            ]
            env = {"AM_STATS_EXPORT_CACHE": str(cache_root)}
            with mock.patch.dict(os.environ, env, clear=False):
                os.environ.pop("AM_STATS_EXPORT_CACHE_REFRESH", None)
                with mock.patch.object(
                    eras.events.dashboard, "locate_activity_dir", return_value=activity
                ), mock.patch.object(
                    eras.event_cache, "load_events", return_value=events
                ):
                    # Normal mode warm run and cache write.
                    stdout = io.StringIO()
                    with contextlib.redirect_stdout(stdout):
                        rc = eras.main(argv)
                    self.assertEqual(rc, 0)
                    self.assertIn("mode=conservation", stdout.getvalue())
                    normal = json.loads(json_path.read_text(encoding="utf-8"))
                    self.assertEqual(normal["validation"]["mode"], "conservation")
                    self.assertTrue(normal["validation"]["matches"])

                    # Strict baseline is not served from the normal cache.
                    stderr = io.StringIO()
                    with contextlib.redirect_stderr(stderr):
                        rc_strict_fail = eras.main(argv + ["--strict-baseline"])
                    self.assertEqual(rc_strict_fail, 2)
                    self.assertIn("historical frozen baseline", stderr.getvalue())
                    still_normal = json.loads(json_path.read_text(encoding="utf-8"))
                    self.assertEqual(still_normal["validation"]["mode"], "conservation")

                    # Successful strict baseline with synthetic patched expected totals.
                    real_baseline = eras.validate_baseline

                    def matching_baseline(segment_list):
                        return real_baseline(
                            segment_list,
                            expected_segments=len(events),
                            expected_recorded_ms=total_ms,
                        )

                    with mock.patch.object(
                        eras, "validate_baseline", side_effect=matching_baseline
                    ):
                        stdout = io.StringIO()
                        with contextlib.redirect_stdout(stdout):
                            rc_strict = eras.main(argv + ["--strict-baseline"])
                        self.assertEqual(rc_strict, 0)
                        self.assertIn("mode=baseline", stdout.getvalue())
                        strict = json.loads(json_path.read_text(encoding="utf-8"))
                        self.assertEqual(strict["validation"]["mode"], "baseline")
                        self.assertEqual(
                            strict["validation"]["expected_segments"], len(events)
                        )
                        self.assertEqual(
                            strict["validation"]["expected_recorded_ms"], total_ms
                        )
                        self.assertTrue(strict["validation"]["matches"])

                        # Strict cache is populated and separate from normal cache.
                        with mock.patch.object(
                            eras, "run_analysis", side_effect=AssertionError("cache miss")
                        ):
                            rc_strict_cached = eras.main(
                                argv + ["--strict-baseline"]
                            )
                        self.assertEqual(rc_strict_cached, 0)
                        cached_strict = json.loads(json_path.read_text(encoding="utf-8"))
                        self.assertEqual(cached_strict["validation"]["mode"], "baseline")

                    # Normal cache still serves normal mode, not strict output.
                    with mock.patch.object(
                        eras, "run_analysis", side_effect=AssertionError("cache miss")
                    ):
                        rc_normal_cached = eras.main(argv)
                    self.assertEqual(rc_normal_cached, 0)
                    cached_normal = json.loads(json_path.read_text(encoding="utf-8"))
                    self.assertEqual(cached_normal["validation"]["mode"], "conservation")
                    self.assertIsNone(cached_normal["validation"]["expected_segments"])

class HellingerAndDpTests(unittest.TestCase):
    def test_hellinger_vector_shares_and_known_only(self) -> None:
        weights = {"A": 75, "B": 25, eras.UNKNOWN: 100}
        v = eras.hellinger_vector(weights)
        self.assertAlmostEqual(v["A"], math.sqrt(0.375))
        self.assertAlmostEqual(v["B"], math.sqrt(0.125))
        self.assertAlmostEqual(v[eras.UNKNOWN], math.sqrt(0.5))
        self.assertAlmostEqual(sum(x * x for x in v.values()), 1.0)
        known = eras.hellinger_vector(weights, exclude_unknown=True)
        self.assertNotIn(eras.UNKNOWN, known)
        self.assertAlmostEqual(known["A"], math.sqrt(0.75))
        self.assertAlmostEqual(known["B"], math.sqrt(0.25))
        self.assertEqual(eras.hellinger_vector({}), {})

    def test_select_blocks_splits_gaps_and_suppresses_short_blocks(self) -> None:
        cfg = small_config()
        weeks = []
        # 8 supported weeks.
        for i in range(8):
            weeks.append(make_week(MONDAY + timedelta(days=7 * i), {"A": 1.0}))
        # One sparse week below duration support sits in the gap.
        weeks.append(
            make_week(MONDAY + timedelta(days=7 * 8), {"A": 1.0}, plays=3, duration_ms=600_000)
        )
        # Short block of 2 supported weeks (suppressed).
        for i in range(9, 11):
            weeks.append(make_week(MONDAY + timedelta(days=7 * i), {"A": 1.0}))
        # Gap, then exactly 6 supported weeks (analyzed).
        for i in range(15, 21):
            weeks.append(make_week(MONDAY + timedelta(days=7 * i), {"A": 1.0}))
        selection = eras.select_blocks(weeks, cfg)
        self.assertEqual([len(b) for b in selection.blocks], [8, 6])
        self.assertEqual(len(selection.suppressed), 1)
        self.assertEqual(selection.suppressed[0]["supported_weeks"], 2)
        self.assertEqual(selection.supported_weeks, 16)
        self.assertEqual(selection.unsupported_weeks, 1)
        self.assertEqual(selection.observed_weeks, 17)

    def test_dp_does_not_force_break_and_respects_minimum_era_length(self) -> None:
        weeks = [make_week(MONDAY + timedelta(days=7 * i), {"A": 0.8, "B": 0.2}) for i in range(12)]
        prepared = eras._prepare_vectors(weeks, "artist", "duration", False)
        seg = eras.penalized_segmentation(prepared, penalty=10.0, min_len=6)
        self.assertEqual(seg["n_eras"], 1)
        self.assertEqual(seg["starts"], (0,))
        # Even with zero penalty identical weeks prefer no gratuitous break.
        seg_zero = eras.penalized_segmentation(prepared, penalty=0.0, min_len=6)
        self.assertEqual(seg_zero["n_eras"], 1)
        self.assertIsNone(eras.penalized_segmentation(prepared[:5], penalty=1.0, min_len=6))
        # Any returned partition satisfies every era length constraint.
        planted = planted_weekly(36, boundary=18)
        prep = eras._prepare_vectors(planted, "artist", "duration", False)
        for penalty in (0.1, 1.0, 5.0, 50.0):
            result = eras.penalized_segmentation(prep, penalty=penalty, min_len=6)
            for s, e in zip(result["starts"], result["ends"]):
                self.assertGreaterEqual(e - s, 6)
            self.assertEqual(result["starts"][0], 0)
            self.assertEqual(result["ends"][-1], len(planted))

    def test_calibration_reports_failure_when_target_rate_not_reached(self) -> None:
        cfg = small_config(null_replicates=4, null_max_rounds=2)
        prepared = eras._prepare_vectors(
            planted_weekly(24, boundary=12), "artist", "duration", False
        )
        with mock.patch.object(
            eras,
            "_segmentation_from_costs",
            return_value={"n_eras": 2},
        ):
            result = eras.calibrate_penalty(prepared, cfg, random.Random(1))
        self.assertFalse(result["calibrated"])
        self.assertGreater(result["null_false_break_rate"], cfg.null_alpha)
        self.assertEqual(len(result["rounds"]), cfg.null_max_rounds)
        self.assertEqual(result["penalty"], result["rounds"][-1]["penalty"])
        self.assertIn("reason", result)

    def test_confidence_separation_uses_category_specific_hellinger(self) -> None:
        cfg = small_config(stability_replicates=2)
        weeks = []
        for idx in range(12):
            if idx < 6:
                artists = {"A": 0.8, "B": 0.2}
                genres = {"Rock": 0.9, "Jazz": 0.1}
            else:
                artists = {"A": 0.79, "B": 0.21}
                genres = {"Rock": 0.6, "Jazz": 0.4}
            weeks.append(
                make_week(
                    MONDAY + timedelta(days=7 * idx),
                    artists,
                    genre_shares=genres,
                )
            )
        genre_block = eras.analyze_block(
            weeks,
            0,
            cfg,
            category="genre",
            detailed=False,
            fixed_penalty=0.0,
        )
        self.assertEqual(len(genre_block["eras"]), 2)
        cmp = genre_block["comparisons"][0]
        self.assertLess(cmp["hellinger_artist"], cfg.confidence_high_hellinger)
        self.assertGreaterEqual(cmp["hellinger_genre"], cfg.confidence_high_hellinger)
        self.assertTrue(all(e["separation_ok"] for e in genre_block["eras"]))
        artist_block = eras.analyze_block(
            weeks,
            0,
            cfg,
            category="artist",
            detailed=False,
            fixed_penalty=0.0,
        )
        self.assertEqual(len(artist_block["eras"]), 2)
        self.assertFalse(any(e["separation_ok"] for e in artist_block["eras"]))

    def test_penalty_monotonic_era_count(self) -> None:
        prepared = eras._prepare_vectors(planted_weekly(48, boundary=24), "artist", "duration", False)
        counts = []
        for penalty in (0.0, 0.2, 1.0, 4.0):
            seg = eras.penalized_segmentation(prepared, penalty, 6)
            counts.append(seg["n_eras"])
        self.assertGreaterEqual(counts[0], counts[-1])
        self.assertEqual(counts[-1], 1)

    def test_block_permutation_and_bootstrap_preserve_length(self) -> None:
        prepared = eras._prepare_vectors(planted_weekly(20, boundary=10), "artist", "duration", False)
        rng = random.Random(1)
        perm = eras._block_permute(prepared, 4, rng)
        self.assertEqual(len(perm), len(prepared))
        self.assertEqual(sorted(id(x) for x in perm), sorted(id(x) for x in prepared))
        boot = eras._block_bootstrap(prepared, 4, rng)
        self.assertEqual(len(boot), len(prepared))
        self.assertTrue(all(any(x is y for y in prepared) for x in boot))

    def test_multiple_testing_bh_adjust(self) -> None:
        adjusted = eras._bh_adjust({"a": 0.01, "b": 0.04, "c": 0.03, "d": 0.5})
        self.assertAlmostEqual(adjusted["a"], 0.04)
        self.assertAlmostEqual(adjusted["b"], 0.04 * 4 / 3)
        self.assertAlmostEqual(adjusted["c"], 0.04 * 4 / 3)
        self.assertAlmostEqual(adjusted["d"], 0.5)
        self.assertTrue(all(0.0 <= v <= 1.0 for v in adjusted.values()))
        self.assertEqual(eras._bh_adjust({}), {})


class PlantedAndNullTests(unittest.TestCase):
    def test_planted_signal_detected_with_era_outputs_drivers_and_unknown(self) -> None:
        cfg = small_config()
        weeks = planted_weekly(48, boundary=24)
        labels = eras._track_label_map(weeks)
        run = eras.analyze_aggregates(
            weeks,
            cfg,
            category="artist",
            weight_mode="duration",
            detailed=True,
            calibrate=True,
            track_labels=labels,
        )
        self.assertEqual(run["era_count"], 2)
        self.assertEqual(len(run["blocks"]), 1)
        block = run["blocks"][0]
        self.assertEqual(block["segmentation"]["starts"], [0, 24])
        self.assertEqual([e["supported_weeks"] for e in block["eras"]], [24, 24])
        self.assertTrue(block["calibration"]["calibrated"])
        self.assertLessEqual(block["calibration"]["null_false_break_rate"], cfg.null_alpha + 1e-12)
        # Within-era block bootstrap should recover the clear planted boundary often.
        self.assertGreater(block["stability"]["boundary_recovery_exact"]["24"], 0.5)
        self.assertLessEqual(block["stability"]["era_count_mode"], 2)
        self.assertEqual(len(block["comparisons"]), 1)
        cmp = block["comparisons"][0]
        self.assertGreater(cmp["hellinger_artist"], 0.2)
        self.assertGreater(cmp["hellinger_genre"], 0.2)
        rising = {r["name"]: r for r in cmp["artist_drivers"]["rising"]}
        falling = {r["name"]: r for r in cmp["artist_drivers"]["falling"]}
        self.assertIn("ArtistC", rising)
        self.assertIn("ArtistA", falling)
        self.assertGreater(rising["ArtistC"]["delta_pp"], 40.0)
        self.assertLess(falling["ArtistA"]["delta_pp"], -40.0)
        self.assertTrue(rising["ArtistC"]["chronological_sign_consistent"])
        self.assertTrue(falling["ArtistA"]["chronological_sign_consistent"])
        self.assertGreaterEqual(rising["ArtistC"]["q_value"], rising["ArtistC"]["p_value"])
        self.assertIn("Rock", {r["name"] for r in cmp["genre_drivers"]["falling"]})
        self.assertIn("Jazz", {r["name"] for r in cmp["genre_drivers"]["rising"]})
        # Representative linked tracks are pseudonymized, never raw keys.
        self.assertTrue(rising["ArtistC"].get("representative_tracks"))
        self.assertTrue(rising["ArtistC"]["representative_tracks"][0]["track_ref"].startswith("track-"))
        self.assertEqual(
            {t["side"] for t in rising["ArtistC"]["representative_tracks"]},
            {"current", "prior"},
        )
        # Era metrics and uncertainty exist and intervals bracket observed values.
        era = block["eras"][0]
        self.assertIn("uncertainty", era)
        self.assertIsNotNone(era["artist_concentration"]["hhi_known"])
        self.assertIsNotNone(era["genre_concentration"]["top_known_genre"])
        self.assertIn(era["confidence"], {"low", "medium", "high"})
        self.assertTrue(era["confidence_reasons"])
        # Later era has drivers vs prior; first has none.
        self.assertIsNone(block["eras"][0]["drivers_vs_prior"])
        self.assertIsNotNone(block["eras"][1]["drivers_vs_prior"])
        # Markdown report keeps names but replaces raw track keys with pseudonyms.
        report = compact_report_from_run(run, cfg)
        md = eras.render_markdown(report)
        self.assertIn("Listening eras", md)
        self.assertIn("ArtistC", md)
        self.assertIn("track-", md)
        self.assertNotIn("trk-raw", md)

    def test_stationary_null_does_not_force_break(self) -> None:
        cfg = small_config()
        # Constant composition: zero change.
        constant = [
            make_week(MONDAY + timedelta(days=7 * i), {"A": 0.5, "B": 0.3, "C": 0.2})
            for i in range(36)
        ]
        run_const = eras.analyze_aggregates(constant, cfg, detailed=True, calibrate=True)
        self.assertEqual(run_const["era_count"], 1)
        # Stationary deterministic wobble around a fixed composition (no sustained shift).
        wobble = []
        for i in range(42):
            amp = 0.06 * math.sin(i * 1.7)
            shares = {"A": 0.5 + amp, "B": 0.3 - amp / 2, "C": 0.2 - amp / 2}
            wobble.append(make_week(MONDAY + timedelta(days=7 * i), shares))
        run_wobble = eras.analyze_aggregates(
            wobble, cfg, detailed=False, calibrate=True
        )
        self.assertEqual(run_wobble["era_count"], 1)

    def test_unknown_attribution_and_known_only_vectors(self) -> None:
        cfg = small_config()
        weeks = []
        for i in range(24):
            if i < 12:
                shares = {"A": 0.8, "B": 0.1, eras.UNKNOWN: 0.1}
            else:
                shares = {"A": 0.8, "B": 0.1, eras.UNKNOWN: 0.1}
            weeks.append(make_week(MONDAY + timedelta(days=7 * i), shares))
        run = eras.analyze_aggregates(weeks, cfg, detailed=True, calibrate=True)
        self.assertEqual(run["era_count"], 1)
        self.assertAlmostEqual(run["blocks"][0]["eras"][0]["artist_concentration"]["unknown_share"], 0.1, places=3)
        known = eras.analyze_aggregates(
            weeks, cfg, detailed=False, exclude_unknown=True, calibrate=True
        )
        self.assertEqual(known["era_count"], 1)
        self.assertEqual(known["blocks"][0]["comparisons"], [])
        # No drivers for one era.
        self.assertIsNone(run["blocks"][0]["eras"][0]["drivers_vs_prior"])

    def test_gap_blocks_detect_separately_and_suppress_sparse_edges(self) -> None:
        cfg = small_config()
        weeks = []
        # First coverage block: 18 weeks around A, then 18 weeks around C (planted break).
        for i in range(36):
            shares = {"A": 0.8, "C": 0.2} if i < 18 else {"A": 0.2, "C": 0.8}
            weeks.append(make_week(MONDAY + timedelta(days=7 * i), shares))
        # Sparse week inside the long gap must not be analyzed.
        weeks.append(
            make_week(MONDAY + timedelta(days=7 * 42), {"A": 1.0}, plays=2, duration_ms=60_000)
        )
        # Long gap then a second 12-week block with a different dominant artist.
        for j in range(12):
            weeks.append(
                make_week(MONDAY + timedelta(days=7 * (52 + j)), {"A": 0.2, "B": 0.8})
            )
        run = eras.analyze_aggregates(weeks, cfg, detailed=False, calibrate=True)
        self.assertEqual(run["coverage"]["analyzed_blocks"], 2)
        self.assertEqual(run["coverage"]["unsupported_weeks"], 1)
        self.assertEqual(len(run["coverage"]["suppressed_blocks"]), 0)
        self.assertEqual(run["era_count"], 3)
        self.assertEqual([len(b["eras"]) for b in run["blocks"]], [2, 1])
        starts = run["blocks"][0]["segmentation"]["starts"]
        self.assertEqual(len(starts), 2)
        self.assertGreaterEqual(starts[1] - starts[0], 6)
        self.assertEqual(len(run["blocks"][1]["eras"]), 1)

    def test_penalty_perturbation_and_fixed_penalty_map(self) -> None:
        cfg = small_config()
        weeks = planted_weekly(42, boundary=21)
        primary = eras.analyze_aggregates(weeks, cfg, detailed=False, calibrate=True)
        self.assertEqual(primary["era_count"], 2)
        low = eras.analyze_aggregates(
            weeks,
            cfg,
            detailed=False,
            calibrate=False,
            penalty_map=primary["penalty_map"],
            penalty_factor=0.25,
        )
        high = eras.analyze_aggregates(
            weeks,
            cfg,
            detailed=False,
            calibrate=False,
            penalty_map=primary["penalty_map"],
            penalty_factor=2.0,
        )
        self.assertGreaterEqual(low["era_count"], primary["era_count"])
        self.assertLessEqual(high["era_count"], primary["era_count"])


if __name__ == "__main__":
    unittest.main()
