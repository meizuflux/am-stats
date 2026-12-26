#!/usr/bin/env python3
"""Primary listening-era detection from weekly artist composition.

Pre-specified protocol (rules fixed before inspecting real-data outcomes)
------------------------------------------------------------------------
* Input is the validated common segment table (``events.load_events``) and
  conservative reconstructed plays (``sessions.reconstruct``).  Normal runs
  check input-to-output conservation for whatever segment table is supplied
  (input -> reconstructed plays -> eligible plays -> weekly aggregates ->
  modeled blocks); they do not assume the historical export size.  The frozen
  historical totals (172,949 segments / 13,280,322,659 ms) are checked only
  when ``--strict-baseline`` is explicitly requested.  Conservation of the
  caller-supplied table cannot establish that the upstream export itself is
  complete or untruncated.
* Plays containing a segment > 24 h are excluded from all analyses and
  reported as a structural anomaly.  Local week/date assignment uses the
  recorded UTC offset of the play's first segment (no timezone database).
* Primary population: all eligible reconstructed plays, duration weights
  (sum of recorded segment durations).  Unknown artist/genre is an explicit
  bucket, never imputed.  Play counts, known-only shares, genre composition,
  playback-mode strata and a crossfade-excluded run are sensitivities.
* A calendar week is supported when it has >= 5 plays and >= 30 min recorded
  duration.  Only consecutive supported ISO weeks form a coverage block; any
  missing/unsupported week splits it (long gaps are unobserved).  Sparse
  leading/trailing weeks are therefore suppressed as unsupported edges.
  Blocks shorter than 6 supported weeks are suppressed; every detected era
  must contain at least 6 supported weeks.
* Weekly Hellinger vectors are ``sqrt(share)`` over artists (or genres) with
  denominator equal to all eligible exposure in that week.  Segment cost is
  one half of the sum of squared Euclidean distances from the Hellinger
  segment centroid, equal to sum of squared Hellinger distances to the
  centroid.  Penalized dynamic programming minimizes cost + lambda * breaks
  with a minimum-era-length constraint.  No break is forced.
* Penalty lambda is calibrated per block with a dependence-aware moving-block
  permutation null (blocks of 4 weeks, deterministic seed): lambda starts at
  the 95th percentile of the null maximum single-split gain and is increased
  until the null false-break rate is <= 5%.  The null preserves within-block
  dependence and weekly sparsity; it treats blocks as exchangeable.
* Stability uses circular moving-block bootstrap resampling of weeks within
  each detected era (era order preserved) and the same calibrated penalty.
  The penalty is also perturbed by +/-25%, support thresholds are varied, and
  mode/weight/category runs are compared.
* Adjacent eras: drivers are duration-share changes in percentage points
  among artists/genres with >= 10 plays in either era and |delta| >= 0.5 pp.
  Two-sided moving-block bootstrap sign p-values (160 replicates) are
  Benjamini-Hochberg adjusted across tested artists and across tested genres
  separately; a chronological first-half/second-half sign check is reported.
  Representative tracks are rendered only when attached to a uniquely
  linked artist, using local pseudonyms because Event exposes opaque keys.
* Concentration: HHI, effective artists (1/HHI), top-1/top-5 shares among
  known artists; unknown shares use all exposure.  Week-block bootstrap CIs
  describe within-era uncertainty.
* Confidence is a pre-specified heuristic: support (>=12 weeks and >=8 h),
  boundary stability (>=60% exact bootstrap recovery), and separation from
  an adjacent era (Hellinger distance >=0.03), requiring >=2 of 3 and at
  least one detected boundary for "high"; otherwise "medium"/"low".

This is descriptive, associational, single-listener observational analysis.
No causal or preference claims are made.  Current library membership is
attribution metadata only and is not treated as historical evidence.

Run from the repository root (stdout contains aggregate figures only):
    uv run --project analysis python -m amstats.reports.eras
Private readable outputs (artist/genre names, pseudonymized tracks) are
written under ignored ``analysis/local/eras.json`` and ``eras.md``.
"""

from __future__ import annotations

import argparse
import csv
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass, field, replace
from datetime import date, timedelta
import json
import math
import os
import random
import sys
import tempfile
import zipfile
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

from amstats.storage import event_cache  # noqa: E402
from amstats import common  # noqa: E402
from amstats.common import EXPECTED_RECORDED_MS, EXPECTED_SEGMENTS  # noqa: E402
from amstats.storage import private_io  # noqa: E402
from amstats.ingestion import events  # noqa: E402
from amstats.metrics import sessions  # noqa: E402

DAY_MS = 86_400_000
HOUR_MS = 3_600_000
WEEK_DAYS = 7
UNKNOWN = "__unknown__"
SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT_PREFIX = "analysis/local/eras"


class ErasError(Exception):
    """User-facing validation error without raw record content."""


@dataclass(frozen=True)
class EraConfig:
    """Pre-specified support, segmentation, calibration and reporting rules."""

    min_week_plays: int = 5
    min_week_duration_ms: int = 1_800_000
    max_gap_weeks: int = 0
    min_era_weeks: int = 6
    null_replicates: int = 40
    null_block_weeks: int = 4
    null_alpha: float = 0.05
    null_scale_step: float = 1.25
    null_max_rounds: int = 6
    stability_replicates: int = 32
    stability_block_weeks: int = 4
    driver_replicates: int = 160
    driver_block_weeks: int = 4
    era_metric_replicates: int = 100
    era_metric_block_weeks: int = 4
    sensitivity_null_replicates: int = 12
    sensitivity_stability_replicates: int = 12
    min_driver_plays: int = 10
    min_driver_share_delta: float = 0.005
    top_drivers: int = 5
    top_tracks: int = 3
    confidence_high_weeks: int = 12
    confidence_high_hours: float = 8.0
    confidence_high_stability: float = 0.60
    confidence_high_hellinger: float = 0.03
    seed: int = 20261224

    def __post_init__(self) -> None:
        if self.min_week_plays < 1:
            raise ValueError("min_week_plays must be >= 1")
        if self.min_week_duration_ms <= 0:
            raise ValueError("min_week_duration_ms must be > 0")
        if self.max_gap_weeks < 0:
            raise ValueError("max_gap_weeks must be >= 0")
        if self.min_era_weeks < 2:
            raise ValueError("min_era_weeks must be >= 2")
        for name in (
            "null_replicates",
            "stability_replicates",
            "driver_replicates",
            "era_metric_replicates",
            "sensitivity_null_replicates",
            "sensitivity_stability_replicates",
        ):
            if getattr(self, name) < 1:
                raise ValueError(f"{name} must be >= 1")
        if self.null_block_weeks < 1 or self.stability_block_weeks < 1:
            raise ValueError("block weeks must be >= 1")
        if not (0.0 < self.null_alpha < 1.0):
            raise ValueError("null_alpha must be in (0, 1)")
        if self.null_scale_step <= 1.0:
            raise ValueError("null_scale_step must be > 1")
        if self.null_max_rounds < 1:
            raise ValueError("null_max_rounds must be >= 1")
        if self.min_driver_plays < 1 or self.top_drivers < 1:
            raise ValueError("driver thresholds must be >= 1")
        if self.top_tracks < 1:
            raise ValueError("top_tracks must be >= 1")


@dataclass(frozen=True)
class PlayRecord:
    """One eligible reconstructed play with local week and linked metadata."""

    week_start: date
    artist: str | None
    genre: str | None
    track: str | None
    duration_ms: int
    plays: int = 1
    autoplay: bool | None = None
    shuffle: bool | None = None
    mode_consistent: bool = True
    crossfade: bool = False
    segments: int = 1


@dataclass
class WeekAggregate:
    """Aggregated exposures for one local ISO week."""

    week_start: date
    plays: int = 0
    duration_ms: int = 0
    artist_weights: dict[str, int] = field(default_factory=dict)
    artist_counts: dict[str, int] = field(default_factory=dict)
    genre_weights: dict[str, int] = field(default_factory=dict)
    genre_counts: dict[str, int] = field(default_factory=dict)
    track_weights: dict[str, int] = field(default_factory=dict)
    track_counts: dict[str, int] = field(default_factory=dict)
    track_artist: dict[str, str] = field(default_factory=dict)


@dataclass
class BlockSelection:
    """Consecutive supported coverage blocks and suppressed sparse blocks."""

    blocks: list[list[WeekAggregate]]
    suppressed: list[dict[str, Any]]
    observed_weeks: int
    supported_weeks: int
    unsupported_weeks: int
    unsupported_plays: int = 0
    unsupported_duration_ms: int = 0


# ---------------------------------------------------------------------------
# Extraction and weekly aggregation
# ---------------------------------------------------------------------------

def validate_events(
    segment_list: Sequence[Any],
    expected_segments: int | None = None,
    expected_recorded_ms: int | None = None,
) -> dict[str, Any]:
    """Compare loaded segment totals with explicitly supplied expected totals.

    Expected values are optional.  Passing only the actual totals is not a
    baseline check and makes no claim about source completeness.
    """
    actual_segments = len(segment_list)
    actual_ms = sum(int(seg.duration_ms) for seg in segment_list)
    seg_delta = (
        actual_segments - expected_segments
        if expected_segments is not None
        else None
    )
    ms_delta = (
        actual_ms - expected_recorded_ms
        if expected_recorded_ms is not None
        else None
    )
    seg_ok = seg_delta is None or seg_delta == 0
    ms_ok = ms_delta is None or ms_delta == 0
    return {
        "expected_segments": expected_segments,
        "actual_segments": actual_segments,
        "segments_delta": seg_delta,
        "expected_recorded_ms": expected_recorded_ms,
        "actual_recorded_ms": actual_ms,
        "recorded_ms_delta": ms_delta,
        "matches": seg_ok and ms_ok,
        "baseline_checked": (
            expected_segments is not None or expected_recorded_ms is not None
        ),
    }


def validate_baseline(
    segment_list: Sequence[Any],
    expected_segments: int = EXPECTED_SEGMENTS,
    expected_recorded_ms: int = EXPECTED_RECORDED_MS,
) -> dict[str, Any]:
    """Explicit opt-in regression check against frozen historical totals."""
    result = validate_events(
        segment_list,
        expected_segments=expected_segments,
        expected_recorded_ms=expected_recorded_ms,
    )
    result["mode"] = "baseline"
    return result


def _check(
    name: str, expected: int, actual: int, unit: str
) -> dict[str, Any]:
    return {
        "check": name,
        "expected": int(expected),
        "actual": int(actual),
        "delta": int(actual) - int(expected),
        "unit": unit,
        "ok": int(actual) == int(expected),
    }


def _conservation_checks(
    extraction: Mapping[str, Any],
    records: Sequence[PlayRecord],
    weekly: Sequence[WeekAggregate],
) -> list[dict[str, Any]]:
    """Derive conservation checks across each eras.py transformation."""
    input_segments = int(extraction["input_segments"])
    input_ms = int(extraction["input_recorded_ms"])
    reconstructed_segments = int(extraction["reconstructed_segments"])
    reconstructed_plays = int(extraction["reconstructed_plays"])
    reconstructed_ms = int(extraction["reconstructed_recorded_ms"])
    eligible_plays = int(extraction["eligible_plays"])
    eligible_ms = int(extraction["eligible_recorded_ms"])
    over_plays = int(extraction["over_24h_plays"])
    over_ms = int(extraction["over_24h_ms"])
    weekly_plays = sum(int(w.plays) for w in weekly)
    weekly_ms = sum(int(w.duration_ms) for w in weekly)
    weekly_artist_ms = sum(
        sum(int(v) for v in w.artist_weights.values()) for w in weekly
    )
    weekly_genre_ms = sum(
        sum(int(v) for v in w.genre_weights.values()) for w in weekly
    )
    return [
        _check(
            "input_to_reconstructed_segments",
            input_segments,
            reconstructed_segments,
            "segments",
        ),
        _check(
            "input_to_reconstructed_duration",
            input_ms,
            reconstructed_ms,
            "ms",
        ),
        _check(
            "reconstructed_to_eligible_and_excluded_plays",
            reconstructed_plays,
            eligible_plays + over_plays,
            "plays",
        ),
        _check(
            "reconstructed_to_eligible_and_excluded_duration",
            reconstructed_ms,
            eligible_ms + over_ms,
            "ms",
        ),
        _check(
            "eligible_records_duration",
            eligible_ms,
            sum(int(r.duration_ms) for r in records),
            "ms",
        ),
        _check("eligible_plays_to_weekly", eligible_plays, weekly_plays, "plays"),
        _check("eligible_duration_to_weekly", eligible_ms, weekly_ms, "ms"),
        _check("weekly_duration_to_artist_weights", weekly_ms, weekly_artist_ms, "ms"),
        _check("weekly_duration_to_genre_weights", weekly_ms, weekly_genre_ms, "ms"),
    ]


def _format_check_failures(checks: Iterable[Mapping[str, Any]]) -> str:
    parts: list[str] = []
    for check in checks:
        if check["ok"]:
            continue
        parts.append(
            f"{check['check']}: actual {check['actual']} vs expected "
            f"{check['expected']} {check['unit']} (delta {check['delta']:+d})"
        )
    return "; ".join(parts)


def _conservation_ok(checks: Sequence[Mapping[str, Any]]) -> bool:
    return all(check["ok"] for check in checks)


def _primary_conservation_checks(
    weekly: Sequence[WeekAggregate], primary: Mapping[str, Any]
) -> list[dict[str, Any]]:
    """Check weekly totals partition into modeled eras, suppressed and sparse weeks."""
    weekly_plays = sum(int(w.plays) for w in weekly)
    weekly_ms = sum(int(w.duration_ms) for w in weekly)
    cov = primary["coverage"]
    blocks_plays = sum(int(b["plays"]) for b in primary["blocks"])
    blocks_ms = sum(int(b["duration_ms"]) for b in primary["blocks"])
    suppressed_plays = sum(int(b["plays"]) for b in cov["suppressed_blocks"])
    suppressed_ms = sum(int(b["duration_ms"]) for b in cov["suppressed_blocks"])
    checks = [
        _check(
            "weekly_to_primary_partition_plays",
            weekly_plays,
            blocks_plays
            + suppressed_plays
            + int(cov.get("unsupported_plays", 0)),
            "plays",
        ),
        _check(
            "weekly_to_primary_partition_duration",
            weekly_ms,
            blocks_ms
            + suppressed_ms
            + int(cov.get("unsupported_duration_ms", 0)),
            "ms",
        ),
    ]
    era_plays = sum(
        int(era["plays"])
        for block in primary["blocks"]
        for era in block.get("eras", [])
    )
    era_ms = sum(
        int(era["duration_ms"])
        for block in primary["blocks"]
        for era in block.get("eras", [])
    )
    checks.append(
        _check("primary_blocks_to_eras_plays", blocks_plays, era_plays, "plays")
    )
    checks.append(
        _check("primary_blocks_to_eras_duration", blocks_ms, era_ms, "ms")
    )
    return checks


def _local_date(start_ms: int, offset_s: int) -> date:
    local_ms = int(start_ms) + int(offset_s) * 1000
    return date(1970, 1, 1) + timedelta(days=local_ms // DAY_MS)


def iso_week_start(local_date: date) -> date:
    """Monday of the local ISO week containing ``local_date``."""
    iso = local_date.isocalendar()
    return date.fromisocalendar(iso.year, iso.week, 1)


def extract_records(
    segment_list: Iterable[Any],
) -> tuple[list[PlayRecord], dict[str, Any]]:
    """Reconstruct plays, drop >24 h anomalies, and aggregate extraction stats."""
    segment_list = list(segment_list)
    plays = sessions.reconstruct(segment_list)
    records: list[PlayRecord] = []
    stats: dict[str, Any] = {
        "input_segments": len(segment_list),
        "input_recorded_ms": sum(int(s.duration_ms) for s in segment_list),
        "reconstructed_plays": len(plays),
        "reconstructed_segments": sum(len(p.segments) for p in plays),
        "reconstructed_recorded_ms": sum(
            int(s.duration_ms) for p in plays for s in p.segments
        ),
        "eligible_plays": 0,
        "eligible_recorded_ms": 0,
        "over_24h_plays": 0,
        "over_24h_segments": 0,
        "over_24h_ms": 0,
        "mixed_artist_plays": 0,
        "mixed_genre_plays": 0,
        "mixed_track_plays": 0,
        "mixed_mode_plays": 0,
        "crossfade_plays": 0,
        "crossfade_ms": 0,
        "unknown_artist_plays": 0,
        "unknown_artist_ms": 0,
        "unknown_genre_plays": 0,
        "unknown_genre_ms": 0,
        "mode_consistent_plays": 0,
        "mode_counts": {},
    }
    mode_counts: Counter[str] = Counter()
    for play in plays:
        segments = play.segments
        first = segments[0]
        total_ms = sum(int(s.duration_ms) for s in segments)
        over = any(int(s.duration_ms) > DAY_MS for s in segments)
        if over:
            stats["over_24h_plays"] += 1
            stats["over_24h_segments"] += sum(
                1 for s in segments if int(s.duration_ms) > DAY_MS
            )
            stats["over_24h_ms"] += total_ms
            continue
        artists = {s.artist for s in segments}
        genres = {s.genre for s in segments}
        tracks = {s.track for s in segments}
        if len(artists) > 1:
            stats["mixed_artist_plays"] += 1
        if len(genres) > 1:
            stats["mixed_genre_plays"] += 1
        if len(tracks) > 1:
            stats["mixed_track_plays"] += 1
        artist = first.artist if len(artists) == 1 else None
        genre = first.genre if len(genres) == 1 else None
        track = first.track if len(tracks) == 1 else None
        modes = {(s.autoplay, s.shuffle) for s in segments}
        mode_consistent = len(modes) == 1
        if not mode_consistent:
            stats["mixed_mode_plays"] += 1
        else:
            stats["mode_consistent_plays"] += 1
        autoplay = first.autoplay
        shuffle = first.shuffle
        if not mode_consistent:
            mode_key = "mixed"
        elif autoplay is None or shuffle is None:
            mode_key = "unknown"
        elif autoplay is True and shuffle is True:
            mode_key = "both_on"
        elif autoplay is True and shuffle is False:
            mode_key = "autoplay_only"
        elif autoplay is False and shuffle is True:
            mode_key = "shuffle_only"
        else:
            mode_key = "manual_strict"
        mode_counts[mode_key] += 1
        crossfade = any(bool(s.crossfade) for s in segments)
        if crossfade:
            stats["crossfade_plays"] += 1
            stats["crossfade_ms"] += total_ms
        if artist is None:
            stats["unknown_artist_plays"] += 1
            stats["unknown_artist_ms"] += total_ms
        if genre is None:
            stats["unknown_genre_plays"] += 1
            stats["unknown_genre_ms"] += total_ms
        local_d = _local_date(first.start_ms, first.offset_s)
        week_start = iso_week_start(local_d)
        records.append(
            PlayRecord(
                week_start=week_start,
                artist=artist,
                genre=genre,
                track=track,
                duration_ms=total_ms,
                autoplay=autoplay,
                shuffle=shuffle,
                mode_consistent=mode_consistent,
                crossfade=crossfade,
                segments=len(segments),
            )
        )
    stats["eligible_plays"] = len(records)
    stats["eligible_recorded_ms"] = sum(r.duration_ms for r in records)
    stats["mode_counts"] = dict(sorted(mode_counts.items()))
    stats["distinct_weeks"] = len({r.week_start for r in records})
    stats["distinct_artists_known"] = len(
        {r.artist for r in records if r.artist is not None}
    )
    stats["distinct_genres_known"] = len(
        {r.genre for r in records if r.genre is not None}
    )
    return records, stats


def filter_records(records: Iterable[PlayRecord], mode: str) -> list[PlayRecord]:
    """Filter plays to a pre-specified mode stratum."""
    out: list[PlayRecord] = []
    for r in records:
        if mode == "all":
            out.append(r)
        elif mode == "exclude_crossfade":
            if not r.crossfade:
                out.append(r)
        elif not r.mode_consistent:
            continue
        elif mode == "auto_off":
            if r.autoplay is False:
                out.append(r)
        elif mode == "both_on":
            if r.autoplay is True and r.shuffle is True:
                out.append(r)
        elif mode == "shuffle_off":
            if r.shuffle is False:
                out.append(r)
        elif mode == "manual_strict":
            if r.autoplay is False and r.shuffle is False:
                out.append(r)
        else:
            raise ValueError(f"unknown mode filter: {mode}")
    return out


def _add_to(mapping: dict[str, int], key: str, value: int) -> None:
    mapping[key] = mapping.get(key, 0) + value


def build_weekly(records: Iterable[PlayRecord]) -> list[WeekAggregate]:
    """Aggregate eligible records to sorted local ISO week exposures."""
    record_list = list(records)
    artist_sets: dict[str, set[str]] = defaultdict(set)
    for r in record_list:
        if r.track is not None and r.artist is not None:
            artist_sets[r.track].add(r.artist)
    safe_track_artist = {
        track: next(iter(artists))
        for track, artists in artist_sets.items()
        if len(artists) == 1
    }
    by_week: dict[date, WeekAggregate] = {}
    for r in record_list:
        week = by_week.get(r.week_start)
        if week is None:
            week = WeekAggregate(week_start=r.week_start)
            by_week[r.week_start] = week
        weight = int(r.duration_ms)
        count = int(r.plays)
        week.plays += count
        week.duration_ms += weight
        artist_key = r.artist if r.artist is not None else UNKNOWN
        genre_key = r.genre if r.genre is not None else UNKNOWN
        _add_to(week.artist_weights, artist_key, weight)
        _add_to(week.artist_counts, artist_key, count)
        _add_to(week.genre_weights, genre_key, weight)
        _add_to(week.genre_counts, genre_key, count)
        if r.track is not None:
            _add_to(week.track_weights, r.track, weight)
            _add_to(week.track_counts, r.track, count)
            linked = safe_track_artist.get(r.track)
            if linked is not None:
                week.track_artist[r.track] = linked
    return [by_week[k] for k in sorted(by_week)]


def select_blocks(
    weekly: Sequence[WeekAggregate],
    config: EraConfig,
    *,
    min_week_duration_ms: int | None = None,
    min_week_plays: int | None = None,
) -> BlockSelection:
    """Keep supported consecutive-week blocks; suppress short sparse blocks."""
    min_dur = config.min_week_duration_ms if min_week_duration_ms is None else min_week_duration_ms
    min_plays = config.min_week_plays if min_week_plays is None else min_week_plays
    weeks = sorted(weekly, key=lambda w: w.week_start)
    supported: list[WeekAggregate] = []
    unsupported: list[WeekAggregate] = []
    for w in weeks:
        if w.plays >= min_plays and w.duration_ms >= min_dur:
            supported.append(w)
        else:
            unsupported.append(w)
    raw_blocks: list[list[WeekAggregate]] = []
    for w in supported:
        if raw_blocks:
            gap_days = (w.week_start - raw_blocks[-1][-1].week_start).days
            if gap_days <= WEEK_DAYS * (1 + config.max_gap_weeks):
                raw_blocks[-1].append(w)
                continue
        raw_blocks.append([w])
    blocks: list[list[WeekAggregate]] = []
    suppressed: list[dict[str, Any]] = []
    for block in raw_blocks:
        if len(block) >= config.min_era_weeks:
            blocks.append(block)
        else:
            suppressed.append(
                {
                    "start_monday": block[0].week_start.isoformat(),
                    "end_sunday": (block[-1].week_start + timedelta(days=6)).isoformat(),
                    "supported_weeks": len(block),
                    "plays": sum(w.plays for w in block),
                    "duration_ms": sum(w.duration_ms for w in block),
                    "reason": f"fewer than {config.min_era_weeks} supported weeks",
                }
            )
    return BlockSelection(
        blocks=blocks,
        suppressed=suppressed,
        observed_weeks=len(weeks),
        supported_weeks=len(supported),
        unsupported_weeks=len(unsupported),
        unsupported_plays=sum(int(w.plays) for w in unsupported),
        unsupported_duration_ms=sum(int(w.duration_ms) for w in unsupported),
    )


# ---------------------------------------------------------------------------
# Hellinger vectors, penalized dynamic programming, null calibration
# ---------------------------------------------------------------------------

def week_weights(week: WeekAggregate, category: str, weight_mode: str) -> Mapping[str, int]:
    if category == "artist":
        return week.artist_weights if weight_mode == "duration" else week.artist_counts
    if category == "genre":
        return week.genre_weights if weight_mode == "duration" else week.genre_counts
    raise ValueError(f"unknown category: {category}")


def hellinger_vector(
    weights: Mapping[str, int], exclude_unknown: bool = False
) -> dict[str, float]:
    """Return sqrt(share) sparse vector on the eligible exposure denominator."""
    total = 0
    for key, value in weights.items():
        if value <= 0:
            continue
        if exclude_unknown and key == UNKNOWN:
            continue
        total += value
    if total <= 0:
        return {}
    return {
        key: math.sqrt(value / total)
        for key, value in weights.items()
        if value > 0 and not (exclude_unknown and key == UNKNOWN)
    }


def _vector_norm2(vec: Mapping[str, float]) -> float:
    return sum(x * x for x in vec.values())


def _prepare_vectors(
    block: Sequence[WeekAggregate],
    category: str,
    weight_mode: str,
    exclude_unknown: bool,
) -> list[tuple[list[tuple[str, float]], float]]:
    prepared: list[tuple[list[tuple[str, float]], float]] = []
    for week in block:
        vec = hellinger_vector(
            week_weights(week, category, weight_mode), exclude_unknown=exclude_unknown
        )
        prepared.append((list(vec.items()), _vector_norm2(vec)))
    return prepared


def _segment_cost(
    prepared: Sequence[tuple[list[tuple[str, float]], float]], start: int, end: int
) -> float:
    """Hellinger squared distance sum to segment centroid (half SSE)."""
    n = end - start
    if n <= 0:
        return 0.0
    sums: dict[str, float] = {}
    norm_s = 0.0
    q_sum = 0.0
    for idx in range(start, end):
        items, norm2 = prepared[idx]
        q_sum += norm2
        for key, x in items:
            old = sums.get(key)
            if old is None:
                sums[key] = x
                norm_s += x * x
            else:
                sums[key] = old + x
                norm_s += 2.0 * old * x + x * x
    return max(0.0, 0.5 * (q_sum - norm_s / n))


_ERA_KEY_IDS: dict[str, int] = {}
_ERA_DENSE_CACHE: dict[int, tuple[Any, list[tuple[int, float]]]] = {}


def _dense_items(items: list[tuple[str, float]]) -> list[tuple[int, float]]:
    cached = _ERA_DENSE_CACHE.get(id(items))
    if cached is not None and cached[0] is items:
        return cached[1]
    converted: list[tuple[int, float]] = []
    key_ids = _ERA_KEY_IDS
    for key, x in items:
        idx = key_ids.get(key)
        if idx is None:
            idx = len(key_ids) + 1
            key_ids[key] = idx
        converted.append((idx, x))
    if len(_ERA_DENSE_CACHE) > 4096:
        _ERA_DENSE_CACHE.clear()
    _ERA_DENSE_CACHE[id(items)] = (items, converted)
    return converted


def _build_cost_matrix(
    prepared: Sequence[tuple[list[tuple[str, float]], float]], min_len: int
) -> list[list[float]]:
    """Precompute clamped segment SSE costs for every valid start/end pair."""
    n_weeks = len(prepared)
    dense = [(_dense_items(items), norm2) for items, norm2 in prepared]
    nkeys = len(_ERA_KEY_IDS) + 1
    matrix: list[list[float]] = []
    for i in range(n_weeks):
        row = [0.0] * (n_weeks + 1)
        sums = [0.0] * nkeys
        norm_s = 0.0
        q_sum = 0.0
        for j in range(i + 1, n_weeks + 1):
            items, norm2 = dense[j - 1]
            q_sum += norm2
            for idx, x in items:
                old = sums[idx]
                if old == 0.0:
                    sums[idx] = x
                    norm_s += x * x
                else:
                    sums[idx] = old + x
                    norm_s += 2.0 * old * x + x * x
            if j - i >= min_len:
                cost = 0.5 * (q_sum - norm_s / (j - i))
                row[j] = cost if cost > 0.0 else 0.0
        matrix.append(row)
    return matrix


def _segmentation_from_costs(
    matrix: Sequence[Sequence[float]],
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    penalty: float,
    min_len: int,
) -> dict[str, Any] | None:
    n_weeks = len(prepared)
    if min_len < 1 or n_weeks < min_len:
        return None
    inf = float("inf")
    dp = [inf] * (n_weeks + 1)
    prev = [-1] * (n_weeks + 1)
    dp[0] = 0.0
    for i in range(n_weeks + 1):
        if dp[i] == inf:
            continue
        if i > 0 and i < min_len:
            continue
        add_penalty = 0.0 if i == 0 else penalty
        row = matrix[i] if i < n_weeks else None
        if row is None:
            continue
        base = dp[i] + add_penalty
        for j in range(i + min_len, n_weeks + 1):
            candidate = base + row[j]
            if candidate < dp[j]:
                dp[j] = candidate
                prev[j] = i
    if dp[n_weeks] == inf:
        return None
    starts: list[int] = []
    ends: list[int] = []
    cursor = n_weeks
    while cursor > 0:
        p = prev[cursor]
        if p < 0:
            return None
        starts.append(p)
        ends.append(cursor)
        cursor = p
    starts.reverse()
    ends.reverse()
    costs = [matrix[s][e] for s, e in zip(starts, ends)]
    return {
        "starts": tuple(starts),
        "ends": tuple(ends),
        "costs": tuple(costs),
        "total_cost": sum(costs),
        "n_eras": len(starts),
        "objective": dp[n_weeks],
    }


def penalized_segmentation(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    penalty: float,
    min_len: int,
) -> dict[str, Any] | None:
    """Optimal penalized partition with every segment at least min_len weeks."""
    n_weeks = len(prepared)
    if min_len < 1 or n_weeks < min_len:
        return None
    matrix = _build_cost_matrix(prepared, min_len)
    return _segmentation_from_costs(matrix, prepared, penalty, min_len)


def _prefix_suffix_norm2(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
) -> tuple[list[float], list[float]]:
    n = len(prepared)
    prefix = [0.0] * (n + 1)
    sums: dict[str, float] = {}
    norm_s = 0.0
    for idx in range(1, n + 1):
        items, _ = prepared[idx - 1]
        for key, x in items:
            old = sums.get(key)
            if old is None:
                sums[key] = x
                norm_s += x * x
            else:
                sums[key] = old + x
                norm_s += 2.0 * old * x + x * x
        prefix[idx] = norm_s
    suffix = [0.0] * (n + 1)
    sums = {}
    norm_s = 0.0
    for idx in range(n - 1, -1, -1):
        items, _ = prepared[idx]
        for key, x in items:
            old = sums.get(key)
            if old is None:
                sums[key] = x
                norm_s += x * x
            else:
                sums[key] = old + x
                norm_s += 2.0 * old * x + x * x
        suffix[idx] = norm_s
    return prefix, suffix


def _prefix_q(prepared: Sequence[tuple[list[tuple[str, float]], float]]) -> list[float]:
    out = [0.0]
    for _, norm2 in prepared:
        out.append(out[-1] + norm2)
    return out


def max_single_split_gain_fast(
    prepared: Sequence[tuple[list[tuple[str, float]], float]], min_len: int
) -> float:
    n = len(prepared)
    if n < 2 * min_len:
        return 0.0
    prefix, suffix = _prefix_suffix_norm2(prepared)
    q = _prefix_q(prepared)
    sse1 = q[n] - prefix[n] / n
    best = 0.0
    for k in range(min_len, n - min_len + 1):
        sse_left = q[k] - prefix[k] / k
        n2 = n - k
        sse_right = (q[n] - q[k]) - suffix[k] / n2
        gain = 0.5 * (sse1 - sse_left - sse_right)
        if gain > best:
            best = gain
    return best


def _block_permute(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    block_weeks: int,
    rng: random.Random,
) -> list[tuple[list[tuple[str, float]], float]]:
    n = len(prepared)
    blocks = [list(prepared[i : i + block_weeks]) for i in range(0, n, block_weeks)]
    rng.shuffle(blocks)
    out: list[tuple[list[tuple[str, float]], float]] = []
    for block in blocks:
        out.extend(block)
    return out[:n]


def _block_bootstrap(
    sequence: Sequence[Any],
    block_weeks: int,
    rng: random.Random,
) -> list[Any]:
    """Circular moving-block bootstrap sample of the same length."""
    n = len(sequence)
    if n == 0:
        return []
    block_weeks = max(1, min(block_weeks, n))
    out: list[Any] = []
    while len(out) < n:
        start = rng.randrange(n)
        for offset in range(block_weeks):
            if len(out) >= n:
                break
            out.append(sequence[(start + offset) % n])
    return out


def calibrate_penalty(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    config: EraConfig,
    rng: random.Random,
    *,
    replicates: int | None = None,
) -> dict[str, Any]:
    """Dependence-aware moving-block permutation calibration of penalty."""
    n = len(prepared)
    if n < 2 * config.min_era_weeks:
        return {
            "calibrated": False,
            "reason": "block shorter than two minimum eras",
            "penalty": 0.0,
            "replicates": 0,
            "null_false_break_rate": None,
            "target_alpha": config.null_alpha,
            "block_weeks": config.null_block_weeks,
            "rounds": [],
        }
    reps = config.null_replicates if replicates is None else replicates
    null_samples = [
        _block_permute(prepared, config.null_block_weeks, rng) for _ in range(reps)
    ]
    single_gains = [
        max_single_split_gain_fast(sample, config.min_era_weeks)
        for sample in null_samples
    ]
    ordered = sorted(single_gains)
    alpha = config.null_alpha
    # Order statistic close to the (1-alpha) quantile without over-extrapolating.
    idx = min(len(ordered) - 1, max(0, int(math.ceil((1.0 - alpha) * len(ordered))) - 1))
    start_penalty = max(ordered[idx], 1e-12)
    penalty = start_penalty
    rounds: list[dict[str, Any]] = []
    false_rate = 1.0
    calibrated = False
    min_len = config.min_era_weeks
    matrices = [
        _build_cost_matrix(sample, min_len)
        if len(sample) >= min_len
        else None
        for sample in null_samples
    ]
    for round_idx in range(config.null_max_rounds):
        false_breaks = 0
        for sample, matrix in zip(null_samples, matrices):
            if matrix is None:
                continue
            seg = _segmentation_from_costs(matrix, sample, penalty, min_len)
            if seg is not None and seg["n_eras"] > 1:
                false_breaks += 1
        false_rate = false_breaks / reps
        rounds.append(
            {
                "round": round_idx + 1,
                "penalty": penalty,
                "false_break_rate": false_rate,
                "false_breaks": false_breaks,
            }
        )
        if false_rate <= alpha + 1e-12:
            calibrated = True
            break
        if round_idx + 1 < config.null_max_rounds:
            penalty *= config.null_scale_step
    result: dict[str, Any] = {
        "calibrated": calibrated,
        "penalty": penalty,
        "start_penalty": start_penalty,
        "single_split_quantile": ordered[idx],
        "replicates": reps,
        "null_false_break_rate": false_rate,
        "target_alpha": alpha,
        "block_weeks": config.null_block_weeks,
        "rounds": rounds,
        "seed": config.seed,
    }
    if not calibrated:
        result["reason"] = (
            f"target false-break rate not achieved after "
            f"{config.null_max_rounds} rounds"
        )
    return result


def _resample_within_eras(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    starts: Sequence[int],
    ends: Sequence[int],
    block_weeks: int,
    rng: random.Random,
) -> list[tuple[list[tuple[str, float]], float]]:
    """Block-bootstrap weeks inside each era while preserving era order."""
    out: list[tuple[list[tuple[str, float]], float]] = []
    for start, end in zip(starts, ends):
        out.extend(_block_bootstrap(prepared[start:end], block_weeks, rng))
    return out


def bootstrap_stability(
    prepared: Sequence[tuple[list[tuple[str, float]], float]],
    penalty: float,
    segmentation: Mapping[str, Any],
    config: EraConfig,
    rng: random.Random,
    *,
    replicates: int | None = None,
) -> dict[str, Any]:
    n = len(prepared)
    reps = config.stability_replicates if replicates is None else replicates
    original_boundaries = list(segmentation["starts"][1:])
    boundary_exact = {str(b): 0 for b in original_boundaries}
    boundary_near = {str(b): 0 for b in original_boundaries}
    era_count_hits: Counter[int] = Counter()
    partition_exact = 0
    if n < 2 * config.min_era_weeks:
        return {
            "replicates": 0,
            "original_era_boundaries": original_boundaries,
            "boundary_recovery_exact": {
                str(b): (1.0 if segmentation["n_eras"] == 1 else None)
                for b in original_boundaries
            },
            "boundary_recovery_near": {
                str(b): (1.0 if segmentation["n_eras"] == 1 else None)
                for b in original_boundaries
            },
            "era_count_mode": segmentation["n_eras"],
            "era_count_mode_frequency": 1.0,
            "partition_exact_frequency": 1.0,
            "note": "block shorter than two minimum eras; partition fixed by length rule",
        }
    orig_starts = tuple(segmentation["starts"])
    orig_ends = tuple(segmentation["ends"])
    for _ in range(reps):
        sample = _resample_within_eras(
            prepared, orig_starts, orig_ends, config.stability_block_weeks, rng
        )
        seg = penalized_segmentation(sample, penalty, config.min_era_weeks)
        if seg is None:
            continue
        era_count_hits[seg["n_eras"]] += 1
        if tuple(seg["starts"]) == orig_starts:
            partition_exact += 1
        sample_boundaries = seg["starts"][1:]
        for b in original_boundaries:
            if b in sample_boundaries:
                boundary_exact[str(b)] += 1
            if any(abs(b - x) <= 1 for x in sample_boundaries):
                boundary_near[str(b)] += 1
    mode_count, mode_freq = (
        sorted(era_count_hits.items(), key=lambda kv: (-kv[1], kv[0]))[0]
        if era_count_hits
        else (segmentation["n_eras"], 1.0)
    )
    return {
        "replicates": reps,
        "original_era_boundaries": original_boundaries,
        "boundary_recovery_exact": {
            k: v / reps for k, v in boundary_exact.items()
        },
        "boundary_recovery_near": {
            k: v / reps for k, v in boundary_near.items()
        },
        "era_count_mode": int(mode_count),
        "era_count_mode_frequency": mode_freq / reps,
        "partition_exact_frequency": partition_exact / reps,
    }


# ---------------------------------------------------------------------------
# Era summaries, concentration, comparisons and drivers
# ---------------------------------------------------------------------------

def _pct(value: float | None) -> float | None:
    if value is None or not math.isfinite(value):
        return None
    return round(100.0 * value, 4)


def _concentration(weights: Mapping[str, int]) -> dict[str, Any]:
    total_all = sum(v for v in weights.values() if v > 0)
    known = {k: v for k, v in weights.items() if k != UNKNOWN and v > 0}
    known_total = sum(known.values())
    if total_all <= 0:
        return {
            "known_total": 0,
            "unknown_share": None,
            "hhi_known": None,
            "effective_known": None,
            "top1_known_share": None,
            "top5_known_share": None,
            "top_known": None,
        }
    unknown_share = weights.get(UNKNOWN, 0) / total_all
    if known_total <= 0:
        return {
            "known_total": 0,
            "unknown_share": unknown_share,
            "hhi_known": None,
            "effective_known": None,
            "top1_known_share": None,
            "top5_known_share": None,
            "top_known": None,
        }
    ordered = sorted(known.items(), key=lambda kv: (-kv[1], kv[0]))
    shares = [v / known_total for _, v in ordered]
    hhi = sum(s * s for s in shares)
    return {
        "known_total": known_total,
        "unknown_share": unknown_share,
        "hhi_known": hhi,
        "effective_known": (1.0 / hhi) if hhi > 0 else None,
        "top1_known_share": shares[0],
        "top5_known_share": sum(shares[:5]),
        "top_known": {"name": ordered[0][0], "share": shares[0]},
    }


def _aggregate_era_raw(
    block: Sequence[WeekAggregate], start: int, end: int
) -> dict[str, Any]:
    artist_weights: dict[str, int] = defaultdict(int)
    artist_counts: dict[str, int] = defaultdict(int)
    genre_weights: dict[str, int] = defaultdict(int)
    genre_counts: dict[str, int] = defaultdict(int)
    track_weights: dict[str, int] = defaultdict(int)
    track_counts: dict[str, int] = defaultdict(int)
    track_artist: dict[str, str] = {}
    plays = 0
    duration_ms = 0
    for week in block[start:end]:
        plays += week.plays
        duration_ms += week.duration_ms
        for key, value in week.artist_weights.items():
            artist_weights[key] += value
        for key, value in week.artist_counts.items():
            artist_counts[key] += value
        for key, value in week.genre_weights.items():
            genre_weights[key] += value
        for key, value in week.genre_counts.items():
            genre_counts[key] += value
        for key, value in week.track_weights.items():
            track_weights[key] += value
        for key, value in week.track_counts.items():
            track_counts[key] += value
        for key, value in week.track_artist.items():
            if key not in track_artist:
                track_artist[key] = value
    return {
        "artist_weights": dict(artist_weights),
        "artist_counts": dict(artist_counts),
        "genre_weights": dict(genre_weights),
        "genre_counts": dict(genre_counts),
        "track_weights": dict(track_weights),
        "track_counts": dict(track_counts),
        "track_artist": track_artist,
        "plays": plays,
        "duration_ms": duration_ms,
    }


def _week_share_maps(
    weeks: Sequence[WeekAggregate], weight_mode: str
) -> tuple[dict[str, float], dict[str, float]]:
    artist_weights: dict[str, int] = defaultdict(int)
    genre_weights: dict[str, int] = defaultdict(int)
    for week in weeks:
        for k, v in week.artist_weights.items():
            artist_weights[k] += v
        for k, v in week.genre_weights.items():
            genre_weights[k] += v
    if weight_mode == "count":
        artist_weights = defaultdict(int)
        genre_weights = defaultdict(int)
        for week in weeks:
            for k, v in week.artist_counts.items():
                artist_weights[k] += v
            for k, v in week.genre_counts.items():
                genre_weights[k] += v

    def norm(mapping: Mapping[str, int]) -> dict[str, float]:
        total = sum(mapping.values())
        if total <= 0:
            return {}
        return {k: v / total for k, v in mapping.items() if v > 0}

    return norm(artist_weights), norm(genre_weights)


def _bootstrap_share_maps(
    weeks: Sequence[WeekAggregate],
    weight_mode: str,
    reps: int,
    block_weeks: int,
    rng: random.Random,
) -> list[tuple[dict[str, float], dict[str, float]]]:
    out: list[tuple[dict[str, float], dict[str, float]]] = []
    n = len(weeks)
    if n == 0:
        return [({}, {}) for _ in range(reps)]
    block_weeks = max(1, min(block_weeks, n))
    for _ in range(reps):
        chosen: list[WeekAggregate] = []
        while len(chosen) < n:
            start = rng.randrange(n)
            for offset in range(block_weeks):
                if len(chosen) >= n:
                    break
                chosen.append(weeks[(start + offset) % n])
        out.append(_week_share_maps(chosen, weight_mode))
    return out


def _era_uncertainty(
    block: Sequence[WeekAggregate],
    start: int,
    end: int,
    config: EraConfig,
    weight_mode: str,
    rng: random.Random,
) -> dict[str, Any]:
    weeks = list(block[start:end])
    reps = config.era_metric_replicates
    n = len(weeks)
    if n == 0:
        return {"replicates": 0, "metrics": {}}
    block_weeks = max(1, min(config.era_metric_block_weeks, n))
    metrics: dict[str, list[float]] = defaultdict(list)
    for _ in range(reps):
        chosen: list[WeekAggregate] = []
        while len(chosen) < n:
            anchor = rng.randrange(n)
            for offset in range(block_weeks):
                if len(chosen) >= n:
                    break
                chosen.append(weeks[(anchor + offset) % n])
        aw: dict[str, int] = defaultdict(int)
        gw: dict[str, int] = defaultdict(int)
        if weight_mode == "duration":
            for week in chosen:
                for k, v in week.artist_weights.items():
                    aw[k] += v
                for k, v in week.genre_weights.items():
                    gw[k] += v
        else:
            for week in chosen:
                for k, v in week.artist_counts.items():
                    aw[k] += v
                for k, v in week.genre_counts.items():
                    gw[k] += v
        ac = _concentration(aw)
        gc = _concentration(gw)
        for name, value in (
            ("artist_hhi_known", ac["hhi_known"]),
            ("effective_artists", ac["effective_known"]),
            ("top1_artist_share", ac["top1_known_share"]),
            ("top5_artist_share", ac["top5_known_share"]),
            ("unknown_artist_share", ac["unknown_share"]),
            ("genre_hhi_known", gc["hhi_known"]),
            ("unknown_genre_share", gc["unknown_share"]),
        ):
            if value is not None:
                metrics[name].append(float(value))
    intervals: dict[str, dict[str, float | None]] = {}
    for name, values in metrics.items():
        if not values:
            continue
        ordered = sorted(values)
        intervals[name] = {
            "low": common.quantile(ordered, 0.025, empty=float("nan")),
            "high": common.quantile(ordered, 0.975, empty=float("nan")),
        }
    return {
        "replicates": reps,
        "block_weeks": block_weeks,
        "metrics": intervals,
    }


def _hellinger_between_weights(
    left: Mapping[str, int], right: Mapping[str, int]
) -> float | None:
    total_l = sum(v for v in left.values() if v > 0)
    total_r = sum(v for v in right.values() if v > 0)
    if total_l <= 0 or total_r <= 0:
        return None
    keys = set(left) | set(right)
    bc = 0.0
    for key in keys:
        lv = left.get(key, 0)
        rv = right.get(key, 0)
        if lv > 0 and rv > 0:
            bc += math.sqrt((lv / total_l) * (rv / total_r))
    return max(0.0, 1.0 - bc)


def _bh_adjust(pvalues: Mapping[str, float]) -> dict[str, float]:
    """Benjamini-Hochberg FDR adjusted q-values."""
    items = list(pvalues.items())
    m = len(items)
    if m == 0:
        return {}
    ordered = sorted(items, key=lambda kv: (kv[1], kv[0]))
    adjusted: dict[str, float] = {}
    running = 1.0
    for rank in range(m, 0, -1):
        key, p = ordered[rank - 1]
        candidate = min(1.0, p * m / rank)
        running = min(running, candidate)
        adjusted[key] = running
    return adjusted


def _split_halves(
    weeks: Sequence[WeekAggregate]
) -> tuple[list[WeekAggregate], list[WeekAggregate]]:
    mid = len(weeks) // 2
    return list(weeks[:mid]), list(weeks[mid:])


def _share_deltas_bootstrap(
    prev_weeks: Sequence[WeekAggregate],
    cur_weeks: Sequence[WeekAggregate],
    category: str,
    weight_mode: str,
    candidates: Sequence[str],
    config: EraConfig,
    rng: random.Random,
) -> dict[str, Any]:
    prev_maps = _bootstrap_share_maps(
        prev_weeks, weight_mode, config.driver_replicates, config.driver_block_weeks, rng
    )
    cur_maps = _bootstrap_share_maps(
        cur_weeks, weight_mode, config.driver_replicates, config.driver_block_weeks, rng
    )
    idx = 0 if category == "artist" else 1
    results: dict[str, Any] = {}
    pvalues: dict[str, float] = {}
    reps = len(prev_maps)
    for key in candidates:
        deltas = [
            cur_maps[i][idx].get(key, 0.0) - prev_maps[i][idx].get(key, 0.0)
            for i in range(reps)
        ]
        ordered = sorted(deltas)
        opposite = min(
            sum(1 for d in deltas if d <= 0.0), sum(1 for d in deltas if d >= 0.0)
        )
        p_value = min(1.0, 2.0 * (opposite + 1) / (reps + 1))
        pvalues[key] = p_value
        results[key] = {
            "ci_low": common.quantile(ordered, 0.025, empty=float("nan")),
            "ci_high": common.quantile(ordered, 0.975, empty=float("nan")),
            "p_value": p_value,
        }
    qvalues = _bh_adjust(pvalues)
    for key in results:
        results[key]["q_value"] = qvalues.get(key, 1.0)
    return results


def _track_stats_for_era(
    raw: Mapping[str, Any], labels: Mapping[str, str]
) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    for track, weight in raw["track_weights"].items():
        link = raw["track_artist"].get(track)
        if link is None or track not in labels:
            continue
        out[track] = {
            "ref": labels[track],
            "artist": link,
            "duration_ms": int(weight),
            "plays": int(raw["track_counts"].get(track, 0)),
        }
    return out


def _representative_tracks(
    raw: Mapping[str, Any],
    labels: Mapping[str, str],
    top_n: int,
    artist_filter: str | None = None,
) -> list[dict[str, Any]]:
    total = sum(raw["artist_weights"].values()) or 1
    rows: list[dict[str, Any]] = []
    for track, info in _track_stats_for_era(raw, labels).items():
        if artist_filter is not None and info["artist"] != artist_filter:
            continue
        rows.append(
            {
                "track_ref": info["ref"],
                "linked_artist": info["artist"],
                "plays": info["plays"],
                "duration_ms": info["duration_ms"],
                "share_of_total": info["duration_ms"] / total,
            }
        )
    rows.sort(key=lambda r: (-r["duration_ms"], r["track_ref"]))
    return rows[:top_n]


def _compare_eras(
    prev_raw: Mapping[str, Any],
    cur_raw: Mapping[str, Any],
    prev_weeks: Sequence[WeekAggregate],
    cur_weeks: Sequence[WeekAggregate],
    weight_mode: str,
    labels: Mapping[str, str],
    config: EraConfig,
    rng: random.Random,
) -> dict[str, Any]:
    def totals(raw: Mapping[str, Any], category: str) -> dict[str, int]:
        return raw[f"{category}_weights"] if weight_mode == "duration" else raw[f"{category}_counts"]

    def count_map(raw: Mapping[str, Any], category: str) -> dict[str, int]:
        return raw[f"{category}_counts"]

    out: dict[str, Any] = {
        "hellinger_artist": _hellinger_between_weights(
            prev_raw["artist_weights"], cur_raw["artist_weights"]
        ),
        "hellinger_genre": _hellinger_between_weights(
            prev_raw["genre_weights"], cur_raw["genre_weights"]
        ),
    }
    prev_halves = _split_halves(prev_weeks)
    cur_halves = _split_halves(cur_weeks)
    for category in ("artist", "genre"):
        prev_w = totals(prev_raw, category)
        cur_w = totals(cur_raw, category)
        prev_total = sum(prev_w.values()) or 1
        cur_total = sum(cur_w.values()) or 1
        prev_counts = count_map(prev_raw, category)
        cur_counts = count_map(cur_raw, category)
        candidates = [
            key
            for key in (set(prev_w) | set(cur_w))
            if key != UNKNOWN
            and max(prev_counts.get(key, 0), cur_counts.get(key, 0))
            >= config.min_driver_plays
        ]
        candidates.sort()
        boot = (
            _share_deltas_bootstrap(
                prev_weeks, cur_weeks, category, weight_mode, candidates, config, rng
            )
            if candidates
            else {}
        )
        # Chronological first-half/second-half sign checks.
        prev_half_shares = []
        cur_half_shares = []
        for category_halves, target in ((prev_halves, prev_half_shares), (cur_halves, cur_half_shares)):
            for half in category_halves:
                if weight_mode == "duration":
                    mapping = defaultdict(int)
                    for week in half:
                        for k, v in week_weights(week, category, weight_mode).items():
                            mapping[k] += v
                    total = sum(mapping.values()) or 1
                    target.append({k: v / total for k, v in mapping.items()})
                else:
                    mapping = defaultdict(int)
                    for week in half:
                        for k, v in week_weights(week, category, weight_mode).items():
                            mapping[k] += v
                    total = sum(mapping.values()) or 1
                    target.append({k: v / total for k, v in mapping.items()})
        prev_unknown_share = prev_w.get(UNKNOWN, 0) / prev_total
        cur_unknown_share = cur_w.get(UNKNOWN, 0) / cur_total
        rows: list[dict[str, Any]] = []
        for key in candidates:
            p_share = prev_w.get(key, 0) / prev_total
            c_share = cur_w.get(key, 0) / cur_total
            delta = c_share - p_share
            info = boot[key]
            d_half1 = cur_half_shares[0].get(key, 0.0) - prev_half_shares[0].get(key, 0.0)
            d_half2 = cur_half_shares[1].get(key, 0.0) - prev_half_shares[1].get(key, 0.0)
            if delta > 0:
                chrono_ok = d_half1 > 0 and d_half2 > 0
            elif delta < 0:
                chrono_ok = d_half1 < 0 and d_half2 < 0
            else:
                chrono_ok = False
            rows.append(
                {
                    "name": key,
                    "prev_share": p_share,
                    "cur_share": c_share,
                    "delta": delta,
                    "delta_pp": _pct(delta),
                    "ci_low_pp": _pct(info["ci_low"]),
                    "ci_high_pp": _pct(info["ci_high"]),
                    "p_value": info["p_value"],
                    "q_value": info["q_value"],
                    "prev_plays": int(prev_counts.get(key, 0)),
                    "cur_plays": int(cur_counts.get(key, 0)),
                    "chronological_sign_consistent": bool(chrono_ok),
                }
            )
        threshold = config.min_driver_share_delta
        rising = sorted(
            [r for r in rows if r["delta"] >= threshold],
            key=lambda r: (-r["delta"], r["name"]),
        )[: config.top_drivers]
        falling = sorted(
            [r for r in rows if r["delta"] <= -threshold],
            key=lambda r: (r["delta"], r["name"]),
        )[: config.top_drivers]
        # Attach linked representative tracks to artist drivers.
        if category == "artist":
            prev_tracks = _track_stats_for_era(prev_raw, labels)
            cur_tracks = _track_stats_for_era(cur_raw, labels)
            for row in rising + falling:
                artist = row["name"]
                chosen: list[dict[str, Any]] = []
                for side, track_map, raw in (
                    ("current", cur_tracks, cur_raw),
                    ("prior", prev_tracks, prev_raw),
                ):
                    total = sum(raw["artist_weights"].values()) or 1
                    side_rows = [
                        {
                            "track_ref": info["ref"],
                            "side": side,
                            "plays": info["plays"],
                            "duration_ms": info["duration_ms"],
                            "share_of_total": info["duration_ms"] / total,
                        }
                        for info in track_map.values()
                        if info["artist"] == artist
                    ]
                    side_rows.sort(key=lambda r: (-r["duration_ms"], r["track_ref"]))
                    chosen.extend(side_rows[:2])
                row["representative_tracks"] = chosen
        out[f"{category}_drivers"] = {
            "candidates_tested": len(candidates),
            "significant_q_0_1": sum(1 for r in rows if r["q_value"] <= 0.1),
            "min_plays": config.min_driver_plays,
            "min_abs_delta_pp": round(threshold * 100, 4),
            "rising": rising,
            "falling": falling,
            "unknown_share_prev": prev_unknown_share,
            "unknown_share_cur": cur_unknown_share,
            "unknown_share_delta_pp": _pct(cur_unknown_share - prev_unknown_share),
        }
    return out


def _pmap(mapping: Mapping[str, Any]) -> dict[str, Any]:
    return {k: (round(v, 6) if isinstance(v, float) else v) for k, v in mapping.items()}


def analyze_block(
    block: Sequence[WeekAggregate],
    block_index: int,
    config: EraConfig,
    *,
    category: str = "artist",
    weight_mode: str = "duration",
    exclude_unknown: bool = False,
    detailed: bool = True,
    calibrate: bool = True,
    fixed_penalty: float | None = None,
    null_replicates: int | None = None,
    stability_replicates: int | None = None,
    track_labels: Mapping[str, str] | None = None,
    salt: str = "primary",
) -> dict[str, Any]:
    """Segment one coverage block and summarise its eras."""
    labels = track_labels or {}
    prepared = _prepare_vectors(block, category, weight_mode, exclude_unknown)
    n = len(block)
    rng_cal = random.Random(f"{config.seed}:{salt}:{block[0].week_start.isoformat()}:cal")
    if fixed_penalty is not None:
        penalty = float(fixed_penalty)
        calibration = {
            "calibrated": False,
            "reason": "fixed penalty transferred from another run",
            "penalty": penalty,
            "replicates": 0,
            "null_false_break_rate": None,
            "target_alpha": config.null_alpha,
            "block_weeks": config.null_block_weeks,
            "rounds": [],
        }
    elif calibrate:
        calibration = calibrate_penalty(
            prepared, config, rng_cal, replicates=null_replicates
        )
        penalty = float(calibration["penalty"])
    else:
        penalty = 0.0
        calibration = {
            "calibrated": False,
            "reason": "calibration disabled",
            "penalty": penalty,
            "replicates": 0,
            "null_false_break_rate": None,
            "target_alpha": config.null_alpha,
            "block_weeks": config.null_block_weeks,
            "rounds": [],
        }
    segmentation = penalized_segmentation(prepared, penalty, config.min_era_weeks)
    if segmentation is None:
        return {
            "block_index": block_index,
            "start_monday": block[0].week_start.isoformat(),
            "end_sunday": (block[-1].week_start + timedelta(days=6)).isoformat(),
            "supported_weeks": n,
            "plays": sum(w.plays for w in block),
            "duration_ms": sum(w.duration_ms for w in block),
            "penalty": penalty,
            "calibration": calibration,
            "stability": None,
            "eras": [],
            "comparisons": [],
            "suppressed_reason": "segmentation failed under min_era_weeks rule",
        }
    rng_stab = random.Random(f"{config.seed}:{salt}:{block[0].week_start.isoformat()}:stab")
    stability = bootstrap_stability(
        prepared,
        penalty,
        segmentation,
        config,
        rng_stab,
        replicates=stability_replicates,
    )
    starts = list(segmentation["starts"])
    ends = list(segmentation["ends"])
    raw_eras = [_aggregate_era_raw(block, s, e) for s, e in zip(starts, ends)]
    eras: list[dict[str, Any]] = []
    rng_metric = random.Random(f"{config.seed}:{salt}:{block[0].week_start.isoformat()}:metric")
    for idx, (s, e) in enumerate(zip(starts, ends)):
        raw = raw_eras[idx]
        weeks = list(block[s:e])
        artist_weights = raw["artist_weights"]
        if weight_mode == "count":
            artist_weights = raw["artist_counts"]
        genre_weights = raw["genre_weights"]
        if weight_mode == "count":
            genre_weights = raw["genre_counts"]
        ac = _concentration(artist_weights)
        gc = _concentration(genre_weights)
        era = {
            "era_index": idx,
            "start_monday": weeks[0].week_start.isoformat(),
            "end_sunday": (weeks[-1].week_start + timedelta(days=6)).isoformat(),
            "supported_weeks": len(weeks),
            "plays": sum(w.plays for w in weeks),
            "duration_ms": sum(w.duration_ms for w in weeks),
            "duration_hours": round(sum(w.duration_ms for w in weeks) / HOUR_MS, 3),
            "exposure_unit": weight_mode,
            "artist_concentration": {
                "unknown_share": ac["unknown_share"],
                "hhi_known": ac["hhi_known"],
                "effective_known": ac["effective_known"],
                "top1_known_share": ac["top1_known_share"],
                "top5_known_share": ac["top5_known_share"],
                "top_known_artist": ac["top_known"]["name"] if ac["top_known"] else None,
                "top_known_artist_share": ac["top_known"]["share"] if ac["top_known"] else None,
            },
            "genre_concentration": {
                "unknown_share": gc["unknown_share"],
                "hhi_known": gc["hhi_known"],
                "effective_known": gc["effective_known"],
                "top1_known_share": gc["top1_known_share"],
                "top5_known_share": gc["top5_known_share"],
                "top_known_genre": gc["top_known"]["name"] if gc["top_known"] else None,
                "top_known_genre_share": gc["top_known"]["share"] if gc["top_known"] else None,
            },
            "representative_tracks": _representative_tracks(
                raw, labels, config.top_tracks
            )
            if detailed
            else [],
        }
        if detailed:
            era["uncertainty"] = _era_uncertainty(
                block, s, e, config, weight_mode, rng_metric
            )
        eras.append(era)
    comparisons: list[dict[str, Any]] = []
    if len(raw_eras) > 1:
        for i in range(1, len(raw_eras)):
            if detailed:
                rng_cmp = random.Random(
                    f"{config.seed}:{salt}:{block[0].week_start.isoformat()}:cmp:{i}"
                )
                cmp = _compare_eras(
                    raw_eras[i - 1],
                    raw_eras[i],
                    block[starts[i - 1] : ends[i - 1]],
                    block[starts[i] : ends[i]],
                    weight_mode,
                    labels,
                    config,
                    rng_cmp,
                )
            else:
                cmp = {
                    "hellinger_artist": _hellinger_between_weights(
                        raw_eras[i - 1]["artist_weights"],
                        raw_eras[i]["artist_weights"],
                    ),
                    "hellinger_genre": _hellinger_between_weights(
                        raw_eras[i - 1]["genre_weights"],
                        raw_eras[i]["genre_weights"],
                    ),
                }
            cmp["from_era"] = i - 1
            cmp["to_era"] = i
            boundary = starts[i]
            prev_boundary = starts[i - 1]
            combined_end = ends[i]
            combined_cost = _segment_cost(prepared, prev_boundary, combined_end)
            parts_cost = segmentation["costs"][i - 1] + segmentation["costs"][i]
            gain = max(0.0, combined_cost - parts_cost)
            cmp["boundary"] = {
                "week_index": boundary,
                "start_monday": block[boundary].week_start.isoformat(),
                "split_gain": gain,
                "penalty_multiple": (gain / penalty) if penalty > 0 else None,
                "combined_cost": combined_cost,
                "parts_cost": parts_cost,
                "recovery_exact": stability["boundary_recovery_exact"].get(str(boundary)),
                "recovery_near": stability["boundary_recovery_near"].get(str(boundary)),
            }
            comparisons.append(cmp)
    # Confidence labels depend on comparisons and stability.
    cmp_by_era: dict[int, list[dict[str, Any]]] = defaultdict(list)
    for cmp in comparisons:
        cmp_by_era[cmp["to_era"]].append(cmp)
        cmp_by_era[cmp["from_era"]].append(cmp)
    for idx, era in enumerate(eras):
        support_ok = (
            era["supported_weeks"] >= config.confidence_high_weeks
            and era["duration_ms"] >= config.confidence_high_hours * HOUR_MS
        )
        boundary_keys: list[str] = []
        if idx > 0:
            boundary_keys.append(str(starts[idx]))
        if idx < len(eras) - 1:
            boundary_keys.append(str(starts[idx + 1]))
        recoveries = [
            stability["boundary_recovery_exact"].get(k)
            for k in boundary_keys
            if stability["boundary_recovery_exact"].get(k) is not None
        ]
        stability_ok = bool(recoveries) and all(
            r is not None and r >= config.confidence_high_stability
            for r in recoveries
        )
        adjacent_cmps = cmp_by_era.get(idx, [])
        distance_key = "hellinger_genre" if category == "genre" else "hellinger_artist"
        max_hell = max(
            [
                c.get(distance_key) or 0.0
                for c in adjacent_cmps
            ],
            default=0.0,
        )
        separation_ok = max_hell >= config.confidence_high_hellinger
        reasons = [
            f"support={'yes' if support_ok else 'no'}",
            f"boundary_stability={'yes' if stability_ok else 'no'}",
            f"adjacent_hellinger={max_hell:.4f}",
        ]
        has_boundary = bool(boundary_keys)
        score = int(support_ok) + int(stability_ok) + int(separation_ok)
        if has_boundary and score == 3:
            confidence = "high"
        elif score >= 2:
            confidence = "medium"
        else:
            confidence = "low"
        if not has_boundary:
            reasons.append("single era in block; no internal boundary")
        era["confidence"] = confidence
        era["confidence_reasons"] = reasons
        era["support_ok"] = bool(support_ok)
        era["stability_ok"] = bool(stability_ok)
        era["separation_ok"] = bool(separation_ok)
        if idx == 0:
            era["evidence"] = {
                "prior_boundary": None,
                "note": "first era in block; block edge is a coverage edge",
            }
        else:
            cmp = comparisons[idx - 1]
            era["evidence"] = {
                "prior_boundary": cmp["boundary"],
                "hellinger_artist_vs_prior": cmp["hellinger_artist"],
                "hellinger_genre_vs_prior": cmp["hellinger_genre"],
            }
        era["drivers_vs_prior"] = (
            comparisons[idx - 1] if idx > 0 else None
        )
    result = {
        "block_index": block_index,
        "start_monday": block[0].week_start.isoformat(),
        "end_sunday": (block[-1].week_start + timedelta(days=6)).isoformat(),
        "supported_weeks": n,
        "plays": sum(w.plays for w in block),
        "duration_ms": sum(w.duration_ms for w in block),
        "penalty": penalty,
        "segmentation": {
            "total_cost": segmentation["total_cost"],
            "objective": segmentation["objective"],
            "n_eras": segmentation["n_eras"],
            "starts": list(segmentation["starts"]),
            "ends": list(segmentation["ends"]),
        },
        "calibration": calibration,
        "stability": stability,
        "eras": eras,
        "comparisons": comparisons,
        "category": category,
        "weight_mode": weight_mode,
        "exclude_unknown": exclude_unknown,
    }
    return result


def analyze_aggregates(
    weekly: Sequence[WeekAggregate],
    config: EraConfig,
    *,
    category: str = "artist",
    weight_mode: str = "duration",
    exclude_unknown: bool = False,
    detailed: bool = False,
    calibrate: bool = True,
    penalty_map: Mapping[str, float] | None = None,
    penalty_factor: float = 1.0,
    null_replicates: int | None = None,
    stability_replicates: int | None = None,
    track_labels: Mapping[str, str] | None = None,
    salt: str = "primary",
    min_week_duration_ms: int | None = None,
    min_week_plays: int | None = None,
    min_era_weeks: int | None = None,
) -> dict[str, Any]:
    cfg = replace(config, min_era_weeks=min_era_weeks) if min_era_weeks is not None else config
    selection = select_blocks(
        weekly,
        cfg,
        min_week_duration_ms=min_week_duration_ms,
        min_week_plays=min_week_plays,
    )
    blocks_out: list[dict[str, Any]] = []
    for idx, block in enumerate(selection.blocks):
        fixed = None
        if penalty_map is not None and block[0].week_start.isoformat() in penalty_map:
            fixed = penalty_map[block[0].week_start.isoformat()] * penalty_factor
        blocks_out.append(
            analyze_block(
                block,
                idx,
                cfg,
                category=category,
                weight_mode=weight_mode,
                exclude_unknown=exclude_unknown,
                detailed=detailed,
                calibrate=calibrate,
                fixed_penalty=fixed,
                null_replicates=null_replicates,
                stability_replicates=stability_replicates,
                track_labels=track_labels,
                salt=salt,
            )
        )
    era_count = sum(len(b.get("eras", [])) for b in blocks_out)
    boundaries: list[dict[str, Any]] = []
    eras_compact: list[dict[str, Any]] = []
    for block in blocks_out:
        for era in block.get("eras", []):
            eras_compact.append(
                {
                    "block_start_monday": block["start_monday"],
                    "start_monday": era["start_monday"],
                    "end_sunday": era["end_sunday"],
                    "supported_weeks": era["supported_weeks"],
                    "plays": era["plays"],
                    "duration_ms": era["duration_ms"],
                    "confidence": era.get("confidence"),
                }
            )
        for cmp in block.get("comparisons", []):
            b = cmp["boundary"]
            boundaries.append(
                {
                    "start_monday": b["start_monday"],
                    "block_start_monday": block["start_monday"],
                    "split_gain": b["split_gain"],
                    "penalty_multiple": b["penalty_multiple"],
                }
            )
    penalty_map_out = {
        b["start_monday"]: b["penalty"]
        for b in blocks_out
        if b.get("penalty") is not None
    }
    return {
        "category": category,
        "weight_mode": weight_mode,
        "exclude_unknown": exclude_unknown,
        "config": {
            "min_week_plays": cfg.min_week_plays,
            "min_week_duration_ms": cfg.min_week_duration_ms,
            "min_era_weeks": cfg.min_era_weeks,
            "max_gap_weeks": cfg.max_gap_weeks,
        },
        "coverage": {
            "observed_weeks": selection.observed_weeks,
            "supported_weeks": selection.supported_weeks,
            "unsupported_weeks": selection.unsupported_weeks,
            "analyzed_blocks": len(selection.blocks),
            "suppressed_blocks": selection.suppressed,
            "unsupported_plays": selection.unsupported_plays,
            "unsupported_duration_ms": selection.unsupported_duration_ms,
        },
        "penalty_map": penalty_map_out,
        "blocks": blocks_out,
        "era_count": era_count,
        "eras_compact": eras_compact,
        "boundaries": boundaries,
    }


# ---------------------------------------------------------------------------
# Report helpers, sensitivities, CLI
# ---------------------------------------------------------------------------

def _track_label_map(weekly: Sequence[WeekAggregate], top_n: int = 400) -> dict[str, str]:
    totals: dict[str, int] = defaultdict(int)
    seen = set()
    for week in weekly:
        for track, weight in week.track_weights.items():
            if week.track_artist.get(track) is not None:
                totals[track] += weight
                seen.add(track)
    ordered = sorted(seen, key=lambda t: (-totals[t], t))
    # Label every linked track deterministically; cap JSON via top tracks per era.
    return {track: f"track-{i + 1:03d}" for i, track in enumerate(ordered)}


def summarize_run(run: Mapping[str, Any], primary_boundaries: set[str] | None = None) -> dict[str, Any]:
    boundaries = [b["start_monday"] for b in run.get("boundaries", [])]
    if primary_boundaries is None:
        matched_exact = None
        matched_near = None
    else:
        exact = sum(1 for b in boundaries if b in primary_boundaries)
        near = sum(
            1
            for b in boundaries
            if any(
                abs((date.fromisoformat(b) - date.fromisoformat(p)).days) <= 7
                for p in primary_boundaries
            )
        )
        matched_exact = exact
        matched_near = near
    return {
        "category": run.get("category"),
        "weight_mode": run.get("weight_mode"),
        "exclude_unknown": run.get("exclude_unknown"),
        "era_count": run.get("era_count"),
        "analyzed_blocks": run.get("coverage", {}).get("analyzed_blocks"),
        "supported_weeks": run.get("coverage", {}).get("supported_weeks"),
        "suppressed_block_count": len(run.get("coverage", {}).get("suppressed_blocks", [])),
        "boundaries": boundaries,
        "matched_primary_boundaries_exact": matched_exact,
        "matched_primary_boundaries_within_1w": matched_near,
        "eras": run.get("eras_compact", []),
    }


def _fmt_hours(ms: int) -> str:
    return f"{ms / HOUR_MS:,.1f} h"


def render_markdown(report: Mapping[str, Any]) -> str:
    lines: list[str] = []
    lines.append("# Listening eras (private timeline)")
    lines.append("")
    lines.append(
        "Private, aggregate-timeline report for one listener. It may contain artist/genre "
        "labels and locally pseudonymized track labels; it contains no raw rows, raw track "
        "keys, device IDs, or timestamps of individual records. All estimates are "
        "associational and descriptive; no preference or causal claim is made."
    )
    lines.append("")
    val = report["validation"]
    lines.append("## Validation and extraction")
    lines.append("")
    lines.append("| Metric | Value |")
    lines.append("|---|---:|")
    mode = val.get("mode", "baseline")
    if mode == "baseline":
        lines.append(f"| Segments (expected / actual / delta) | {val['expected_segments']:,} / {val['actual_segments']:,} / {val['segments_delta']:+,} |")
        lines.append(f"| Recorded ms (expected / actual / delta) | {val['expected_recorded_ms']:,} / {val['actual_recorded_ms']:,} / {val['recorded_ms_delta']:+,} |")
        lines.append(f"| Totals match historical frozen baseline | {'yes' if val['matches'] else 'NO'} |")
    else:
        lines.append(f"| Input segments | {val['actual_segments']:,} |")
        lines.append(f"| Input recorded ms | {val['actual_recorded_ms']:,} |")
        lines.append(f"| Input-to-output conservation | {'passed' if val['matches'] else 'FAILED'} |")
    cons = val.get("conservation")
    if isinstance(cons, dict) and isinstance(cons.get("checks"), list):
        failed = [c for c in cons["checks"] if not c.get("ok")]
        lines.append(
            f"| Conservation checks ({len(cons['checks'])} total) | "
            f"{'all passed' if not failed else str(len(failed)) + ' failed'} |"
        )
    lines.append("| Source completeness | caller-supplied segment table only; upstream export truncation is not detected |")
    ex = report["extraction"]
    lines.append(f"| Reconstructed plays | {ex['reconstructed_plays']:,} |")
    lines.append(f"| Eligible plays (excluding >24 h) | {ex['eligible_plays']:,} |")
    lines.append(f"| Eligible recorded exposure | {_fmt_hours(ex['eligible_recorded_ms'])} |")
    lines.append(f"| Excluded >24 h anomaly plays / ms | {ex['over_24h_plays']} / {ex['over_24h_ms']:,} |")
    lines.append(f"| Mixed-mode plays | {ex['mixed_mode_plays']:,} |")
    lines.append(f"| Mixed artist / genre / track plays | {ex['mixed_artist_plays']:,} / {ex['mixed_genre_plays']:,} / {ex['mixed_track_plays']:,} |")
    lines.append(f"| Crossfade-marked eligible plays | {ex['crossfade_plays']:,} |")
    lines.append(f"| Unknown-artist eligible plays / share of duration | {ex['unknown_artist_plays']:,} / {common.fmt_pct(ex['unknown_artist_ms'] / ex['eligible_recorded_ms'] if ex['eligible_recorded_ms'] else None, digits=1, missing="n/a")} |")
    lines.append(f"| Unknown-genre eligible plays / share of duration | {ex['unknown_genre_plays']:,} / {common.fmt_pct(ex['unknown_genre_ms'] / ex['eligible_recorded_ms'] if ex['eligible_recorded_ms'] else None, digits=1, missing="n/a")} |")
    lines.append(f"| Distinct observed weeks / known artists / known genres | {ex['distinct_weeks']:,} / {ex['distinct_artists_known']:,} / {ex['distinct_genres_known']:,} |")
    lines.append("")
    cfg = report["config"]
    lines.append("## Pre-specified rules")
    lines.append("")
    lines.append(
        f"- Supported week: >= {cfg['min_week_plays']} plays and >= {cfg['min_week_duration_ms'] / 60000:.0f} min recorded duration. "
        f"Consecutive supported ISO weeks form blocks; missing/unsupported weeks split blocks, so sparse edges are suppressed. "
        f"Blocks and eras shorter than {cfg['min_era_weeks']} supported weeks are suppressed."
    )
    lines.append(
        "- Hellinger weekly artist shares (duration primary) with unknown attribution as an explicit bucket; "
        "penalized DP minimizes within-era squared Hellinger cost plus lambda per break; no break is forced."
    )
    lines.append(
        f"- Penalty calibrated per block by moving-block permutation null ({cfg['null_block_weeks']}-week blocks, "
        f"target false-break rate {cfg['null_alpha']:.0%}); stability by circular block bootstrap "
        f"({cfg['stability_replicates']} within-era replicates); drivers use {cfg['driver_replicates']} bootstrap replicates "
        "with BH q-values and a chronological half-split sign check."
    )
    lines.append("")
    prim = report["primary"]
    cov = prim["coverage"]
    lines.append("## Primary coverage")
    lines.append("")
    lines.append(
        f"Observed weeks with data: **{cov['observed_weeks']}**; supported: **{cov['supported_weeks']}**; "
        f"unsupported sparse/short weeks: **{cov['unsupported_weeks']}**; analyzed blocks: **{cov['analyzed_blocks']}**; "
        f"suppressed short blocks: **{len(cov['suppressed_blocks'])}**. "
        f"Detected eras: **{prim['era_count']}**."
    )
    lines.append("")
    if cov["suppressed_blocks"]:
        lines.append("Suppressed short blocks (not modeled):")
        for block in cov["suppressed_blocks"]:
            lines.append(
                f"- {block['start_monday']} to {block['end_sunday']}: {block['supported_weeks']} supported weeks, "
                f"{block['plays']:,} plays, {_fmt_hours(block['duration_ms'])}."
            )
        lines.append("")
    for block in prim["blocks"]:
        lines.append(f"### Coverage block {block['block_index'] + 1}: {block['start_monday']} to {block['end_sunday']}")
        lines.append("")
        lines.append(
            f"Supported weeks: **{block['supported_weeks']}**; plays: **{block['plays']:,}**; "
            f"recorded exposure: **{_fmt_hours(block['duration_ms'])}**; penalty lambda: **{block['penalty']:.5f}**; "
            f"eras: **{len(block['eras'])}**."
        )
        cal = block["calibration"]
        if cal.get("calibrated"):
            lines.append(
                f"Null calibration: {cal['replicates']} moving-block permutations, "
                f"null false-break rate **{cal['null_false_break_rate']:.3f}** (target <= {cal['target_alpha']:.2f}); "
                f"single-split quantile {cal['single_split_quantile']:.5f}; "
                f"selected penalty {cal['penalty']:.5f}."
            )
        else:
            lines.append(f"Penalty calibration: {cal.get('reason', 'not calibrated')}.")
        stab = block.get("stability") or {}
        if stab:
            lines.append(
                f"Stability: exact partition recovery **{stab.get('partition_exact_frequency', 0):.0%}**; "
                f"modal era count {stab.get('era_count_mode')}."
            )
        lines.append("")
        for era in block["eras"]:
            lines.append(f"#### Era {era['era_index'] + 1}: {era['start_monday']} to {era['end_sunday']}")
            lines.append("")
            lines.append(
                f"- Support: {era['supported_weeks']} supported weeks, {era['plays']:,} plays, "
                f"{_fmt_hours(era['duration_ms'])} recorded exposure."
            )
            lines.append(
                f"- Confidence: **{era['confidence']}** ({'; '.join(era['confidence_reasons'])})."
            )
            ac = era["artist_concentration"]
            gc = era["genre_concentration"]
            unc = era.get("uncertainty", {}).get("metrics", {})
            def ci_text(name: str, fmt) -> str:
                obs = {
                    "artist_hhi_known": ac["hhi_known"],
                    "effective_artists": ac["effective_known"],
                    "top1_artist_share": ac["top1_known_share"],
                    "top5_artist_share": ac["top5_known_share"],
                    "unknown_artist_share": ac["unknown_share"],
                    "genre_hhi_known": gc["hhi_known"],
                    "unknown_genre_share": gc["unknown_share"],
                }[name]
                base = fmt(obs)
                if name in unc:
                    base += f" (95% week-block CI {fmt(unc[name]['low'])} to {fmt(unc[name]['high'])})"
                return base
            pct1 = lambda v: common.fmt_pct(v, 1, missing="n/a")
            lines.append(
                f"- Concentration (known artists): HHI {ci_text('artist_hhi_known', lambda v: 'n/a' if v is None else f'{v:.3f}')}; "
                f"effective artists {ci_text('effective_artists', lambda v: 'n/a' if v is None else f'{v:.1f}')}; "
                f"top-1 share {ci_text('top1_artist_share', pct1)}; top-5 share {ci_text('top5_artist_share', pct1)}."
            )
            lines.append(
                f"- Attribution: unknown artist {ci_text('unknown_artist_share', pct1)}; unknown genre {ci_text('unknown_genre_share', pct1)}; "
                f"top known artist: **{ac['top_known_artist'] or 'n/a'}** ({common.fmt_pct(ac['top_known_artist_share'], digits=1, missing="n/a")}); "
                f"top known genre: **{gc['top_known_genre'] or 'n/a'}** ({common.fmt_pct(gc['top_known_genre_share'], digits=1, missing="n/a")})."
            )
            ev = era["evidence"]
            if ev.get("prior_boundary"):
                b = ev["prior_boundary"]
                lines.append(
                    f"- Boundary evidence vs prior era: Hellinger(artist) **{ev['hellinger_artist_vs_prior']:.4f}**, "
                    f"Hellinger(genre) **{ev['hellinger_genre_vs_prior']:.4f}**; split gain {b['split_gain']:.5f} "
                    f"({b['penalty_multiple']:.1f}x penalty); bootstrap recovery exact "
                    f"**{common.fmt_pct(b['recovery_exact'], 0, missing="n/a")}** / within 1 week {common.fmt_pct(b['recovery_near'], 0, missing="n/a")}."
                )
            if era.get("representative_tracks"):
                refs = ", ".join(
                    f"{t['track_ref']} ({t['linked_artist']}, {t['plays']} plays, {_fmt_hours(t['duration_ms'])})"
                    for t in era["representative_tracks"]
                )
                lines.append(f"- Representative linked tracks (pseudonymized): {refs}.")
            else:
                lines.append("- Representative linked tracks: none safely linkable in this era.")
            drivers = era.get("drivers_vs_prior")
            if drivers:
                for category in ("artist", "genre"):
                    d = drivers[f"{category}_drivers"]
                    lines.append(
                        f"- {category.capitalize()} drivers vs prior era (candidates tested {d['candidates_tested']}, "
                        f"q<=0.1: {d['significant_q_0_1']}; |delta| >= {d['min_abs_delta_pp']:.1f} pp; "
                        f"unknown-share change {d['unknown_share_delta_pp']:+.2f} pp)."
                    )
                    for direction in ("rising", "falling"):
                        rows = d[direction]
                        if not rows:
                            lines.append(f"  - {direction.capitalize()}: none above materiality threshold.")
                            continue
                        lines.append(f"  - {direction.capitalize()}:")
                        for row in rows:
                            track_txt = ""
                            if row.get("representative_tracks"):
                                track_txt = "; tracks " + ", ".join(
                                    f"{t['track_ref']} ({t['side']}, {t['plays']} plays)"
                                    for t in row["representative_tracks"][:2]
                                )
                            lines.append(
                                f"    - {row['name']}: {row['delta_pp']:+.2f} pp "
                                f"(95% CI {row['ci_low_pp']:+.2f} to {row['ci_high_pp']:+.2f}), "
                                f"q={row['q_value']:.3f}, plays {row['prev_plays']} -> {row['cur_plays']}, "
                                f"chronological sign consistent: {'yes' if row['chronological_sign_consistent'] else 'no'}{track_txt}."
                            )
            lines.append("")
        if block.get("comparisons"):
            lines.append("#### Era boundary summary")
            lines.append("")
            lines.append("| New era starts | Hellinger artist | Hellinger genre | Split gain | x penalty | Recovery exact | Recovery <=1w |")
            lines.append("|---|---:|---:|---:|---:|---:|---:|")
            for cmp in block["comparisons"]:
                b = cmp["boundary"]
                lines.append(
                    f"| {b['start_monday']} | {cmp['hellinger_artist']:.4f} | {cmp['hellinger_genre']:.4f} | "
                    f"{b['split_gain']:.5f} | {b['penalty_multiple']:.1f} | "
                    f"{common.fmt_pct(b['recovery_exact'], 0, missing="n/a")} | {common.fmt_pct(b['recovery_near'], 0, missing="n/a")} |"
                )
            lines.append("")
    lines.append("## Sensitivity and robustness")
    lines.append("")
    lines.append("| Run | Change | Blocks | Eras | Supported weeks | Boundaries | Exact match to primary | Within 1 week |")
    lines.append("|---|---|---:|---:|---:|---|---:|---:|")
    for item in report["sensitivity"]:
        s = item["summary"]
        boundaries = ", ".join(s["boundaries"]) if s["boundaries"] else "none"
        lines.append(
            f"| {item['name']} | {item['description']} | {s['analyzed_blocks']} | {s['era_count']} | "
            f"{s['supported_weeks']} | {boundaries} | "
            f"{s['matched_primary_boundaries_exact'] if s['matched_primary_boundaries_exact'] is not None else 'n/a'} | "
            f"{s['matched_primary_boundaries_within_1w'] if s['matched_primary_boundaries_within_1w'] is not None else 'n/a'} |"
        )
    lines.append("")
    lines.append("### Sensitivity era periods")
    lines.append("")
    for item in report["sensitivity"]:
        s = item["summary"]
        if not s["eras"]:
            lines.append(f"- **{item['name']}**: no eras survived support/minimum-week rules.")
            continue
        spans = "; ".join(
            f"{e['start_monday']}..{e['end_sunday']} ({e['supported_weeks']}w, {e['plays']:,} plays)"
            for e in s["eras"]
        )
        lines.append(f"- **{item['name']}**: {spans}.")
    lines.append("")
    lines.append("## Failure cases and limitations")
    lines.append("")
    for note in report["limitations"]:
        lines.append(f"- {note}")
    lines.append("")
    return "\n".join(lines)


def run_analysis(
    segment_list: Sequence[Any],
    config: EraConfig | None = None,
    *,
    include_sensitivity: bool = True,
    require_baseline: bool = False,
) -> dict[str, Any]:
    """Full analysis from loaded events to JSON-serializable report."""
    cfg = config or EraConfig()
    records, extraction = extract_records(segment_list)
    weekly = build_weekly(records)
    conservation_checks = _conservation_checks(extraction, records, weekly)
    baseline = validate_baseline(segment_list) if require_baseline else None
    failures: list[str] = []
    if not _conservation_ok(conservation_checks):
        failures.append(
            "event conservation check failed: "
            + _format_check_failures(conservation_checks)
        )
    if baseline is not None and not baseline["matches"]:
        failures.append(
            "event totals do not match historical frozen baseline: "
            f"segments actual {baseline['actual_segments']} expected "
            f"{baseline['expected_segments']} (delta {baseline['segments_delta']:+d}), "
            f"ms actual {baseline['actual_recorded_ms']} expected "
            f"{baseline['expected_recorded_ms']} (delta {baseline['recorded_ms_delta']:+d})"
        )
    if failures:
        raise ErasError("; ".join(failures))
    labels = _track_label_map(weekly)
    primary = analyze_aggregates(
        weekly,
        cfg,
        category="artist",
        weight_mode="duration",
        exclude_unknown=False,
        detailed=True,
        calibrate=True,
        track_labels=labels,
        salt="primary",
    )
    primary_boundaries = {b["start_monday"] for b in primary["boundaries"]}
    primary_penalties = primary["penalty_map"]
    conservation_checks.extend(_primary_conservation_checks(weekly, primary))
    if not _conservation_ok(conservation_checks):
        raise ErasError(
            "event conservation check failed: "
            + _format_check_failures(conservation_checks)
        )

    sensitivities: list[dict[str, Any]] = []
    if include_sensitivity:
        def sens_run(
            name: str,
            description: str,
            weekly_data: Sequence[WeekAggregate],
            **kwargs: Any,
        ) -> None:
            run = analyze_aggregates(
                weekly_data,
                cfg,
                detailed=False,
                null_replicates=kwargs.pop("null_replicates", cfg.sensitivity_null_replicates),
                stability_replicates=kwargs.pop(
                    "stability_replicates", cfg.sensitivity_stability_replicates
                ),
                salt=name,
                **kwargs,
            )
            sensitivities.append(
                {
                    "name": name,
                    "description": description,
                    "summary": summarize_run(run, primary_boundaries),
                    "coverage": run["coverage"],
                }
            )

        sens_run(
            "play_count",
            "weight = play count (same artist/unknown rules)",
            weekly,
            weight_mode="count",
            calibrate=True,
        )
        sens_run(
            "known_artist_only",
            "unknown-artist plays removed from numerator and denominator",
            weekly,
            weight_mode="duration",
            exclude_unknown=True,
            calibrate=True,
        )
        sens_run(
            "genre_composition",
            "category = genre instead of artist (duration)",
            weekly,
            category="genre",
            weight_mode="duration",
            calibrate=True,
        )
        for mode_name, mode_desc in (
            ("auto_off", "autoplay off stratum"),
            ("both_on", "autoplay on and shuffle on stratum"),
            ("shuffle_off", "shuffle off stratum"),
            ("manual_strict", "autoplay off and shuffle off stratum (sparse)"),
            ("exclude_crossfade", "crossfade-marked plays excluded"),
        ):
            subset = filter_records(records, mode_name)
            sens_run(
                f"mode_{mode_name}" if mode_name != "exclude_crossfade" else mode_name,
                mode_desc,
                build_weekly(subset),
                weight_mode="duration",
                calibrate=True,
            )
        for factor_name, factor in (("penalty_low", 0.75), ("penalty_high", 1.25)):
            sens_run(
                factor_name,
                f"primary penalty x {factor:.2f} (no recalibration)",
                weekly,
                weight_mode="duration",
                calibrate=False,
                penalty_map=primary_penalties,
                penalty_factor=factor,
            )
        for support_name, support_ms in (("support_15m", 900_000), ("support_60m", 3_600_000)):
            sens_run(
                support_name,
                f"weekly support duration >= {support_ms // 60000} min",
                weekly,
                weight_mode="duration",
                calibrate=True,
                min_week_duration_ms=support_ms,
            )
    limitations = [
        "Descriptive, associational analysis of one listener's export under evolving client behavior; no causal or preference claim and no training/recommendation.",
        "Current library membership supplies attribution metadata only; membership and genre edits are independent of the historical listening event stream and can drift over time.",
        "Unknown artist/genre is retained as an explicit exposure bucket in the primary run; drivers exclude unknown and known-only sensitivity renormalizes; attribution missingness is not assumed random.",
        "Primary population pools playback modes to describe observed listening exposure; autoplay/shuffle dominate the export and mode strata are sensitivities, not preference estimates. Strict manual listening is sparse and may not yield eras.",
        "Recorded segment durations can overlap (crossfade/overlap geometry noted in the inference review); primary uses recorded duration and a crossfade-excluded sensitivity is reported, not a full de-overlapped timeline.",
        "The >24 h structural anomaly play is excluded from all runs; long gaps are unobserved and split coverage blocks rather than being bridged or imputed.",
        "Moving-block permutation null preserves within-week sparsity and short-range dependence but treats blocks as exchangeable; heterogeneous blocks can make the penalty conservative, and finite null/bootstrap replicates carry Monte Carlo error.",
        "Bootstrap sign p-values are approximate descriptive uncertainty measures; BH q-values control each driver family separately, while sensitivity runs are not a formal multiple-testing family.",
        "Boundary stability block-resamples weeks within each detected era (era order preserved) and compares week-index boundaries; exact and +/-1-week recovery are reported. It measures within-era sampling stability, not alternative era definitions. Confidence labels are a pre-specified heuristic, not calibrated error rates.",
        "The validated Event interface exposes opaque track keys rather than display names; representative tracks are safely linked only when a track maps to one artist and are shown as local pseudonyms.",
        "Input-to-output conservation validates the segment table supplied to this analysis; it cannot detect rows omitted or truncated upstream in the export or event loader. Historical frozen totals are enforced only with explicit --strict-baseline and are not a completeness claim for other exports.",
        "Sparse blocks (<6 supported weeks) and unsupported weeks at edges are suppressed rather than forced into eras; small early strata may have no detectable eras.",
    ]
    conservation = {
        "ok": _conservation_ok(conservation_checks),
        "checks": conservation_checks,
    }
    if baseline is not None:
        validation = dict(baseline)
        validation["matches"] = bool(baseline["matches"] and conservation["ok"])
    else:
        validation = validate_events(segment_list)
        validation["mode"] = "conservation"
        validation["matches"] = conservation["ok"]
    validation["conservation"] = conservation
    report = {
        "schema_version": SCHEMA_VERSION,
        "module": "eras",
        "privacy": "Private ignored report; may contain artist/genre labels and local track pseudonyms; no raw rows, raw keys, or identifiers.",
        "config": asdict(cfg),
        "validation": validation,
        "extraction": extraction,
        "primary": primary,
        "sensitivity": sensitivities,
        "limitations": limitations,
    }
    return report


def _write_outputs_atomic(outputs: list[tuple[Path, str]]) -> None:
    """Stage all private outputs as unique same-directory temps, then replace."""
    private_io.write_outputs_atomic([(str(path), content) for path, content in outputs])


_atomic_write = private_io.write_text_atomic


def _stdout_with_current_paths(
    text: str, json_path: Path, md_path: Path
) -> str:
    lines = text.splitlines(keepends=True)
    for index in range(len(lines) - 1, -1, -1):
        line = lines[index]
        if line.startswith("wrote "):
            ending = line[len(line.rstrip("\r\n")) :]
            lines[index] = f"wrote {json_path} and {md_path}{ending}"
            break
    return "".join(lines)


def _stage_eras(database: Path | None, encoded: bytes) -> None:
    if database is None:
        return
    from amstats.storage.duckdb_eras import write_eras
    from amstats.storage.staged_reports import insert_report

    try:
        # Use the same serialized contract for fresh and cached reports.
        report = json.loads(encoded)
        if report["schema_version"] != SCHEMA_VERSION:
            raise ValueError("Unsupported eras schema")
        insert_report(database, report, write_eras)
    except Exception:
        raise ErasError("Could not store eras in the staged snapshot") from None


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Detect sustained weekly artist-composition eras (private aggregate outputs)."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output-prefix", default=DEFAULT_OUTPUT_PREFIX)
    parser.add_argument("--staged-database", type=Path, help="Unpublished listening.duckdb to enrich")
    parser.add_argument("--seed", type=int, default=EraConfig.seed)
    parser.add_argument("--skip-sensitivity", action="store_true")
    parser.add_argument(
        "--strict-baseline",
        action="store_true",
        help="Require the historical frozen export totals (172,949 segments / 13,280,322,659 ms).",
    )
    args = parser.parse_args(argv)
    prefix = Path(args.output_prefix)
    json_path = prefix.with_suffix(".json")
    md_path = prefix.with_suffix(".md")
    key = None
    try:
        from amstats.storage import export_cache

        try:
            activity_dir = events.dashboard.locate_activity_dir(Path(args.input))
            modules = [
                sys.modules[__name__],
                events,
                events.dashboard,
                events.history,
                events.library,
                events.segments,
                events.dashboard.music_metadata,
                sessions,
                event_cache,
            ]
            key = export_cache.compute_key(
                "eras",
                1,
                inputs=[
                    ("play_activity", activity_dir / events.library.PLAY_ACTIVITY_CSV),
                    ("tracks", activity_dir / events.library.TRACKS_ZIP),
                    ("daily_tracks", activity_dir / events.library.DAILY_TRACKS_CSV),
                ],
                options={
                    "input": str(args.input),
                    "seed": args.seed,
                    "skip_sensitivity": bool(args.skip_sensitivity),
                    "strict_baseline": bool(args.strict_baseline),
                },
                modules=modules,
            )
            cached = export_cache.load_cached(
                "eras", 1, key, ["json", "md", "stdout"]
            )
            if cached is not None:
                _stage_eras(args.staged_database, cached["json"])
                export_cache.write_atomic_bytes(json_path, cached["json"])
                export_cache.write_atomic_bytes(md_path, cached["md"])
                sys.stdout.write(
                    _stdout_with_current_paths(
                        cached["stdout"].decode("utf-8"), json_path, md_path
                    )
                )
                return 0
        except export_cache.CacheError:
            key = None
        segment_list = event_cache.load_events(Path(args.input))
        cfg = EraConfig(seed=args.seed)
        report = run_analysis(
            segment_list,
            cfg,
            include_sensitivity=not args.skip_sensitivity,
            require_baseline=args.strict_baseline,
        )
        json_text = json.dumps(report, indent=2, sort_keys=False) + "\n"
        md_text = render_markdown(report)
        json_bytes = json_text.encode("utf-8")
        md_bytes = md_text.encode("utf-8")
        _stage_eras(args.staged_database, json_bytes)
        _write_outputs_atomic([(json_path, json_text), (md_path, md_text)])
        val = report["validation"]
        prim = report["primary"]
        boundaries = ", ".join(b["start_monday"] for b in prim["boundaries"]) or "none"
        stdout_text = "\n".join(
            [
                f"validation: segments {val['actual_segments']} "
                f"ms {val['actual_recorded_ms']} mode={val.get('mode', 'baseline')} "
                f"conservation={val.get('conservation', {}).get('ok')} matches={val['matches']}",
                f"eligible plays={report['extraction']['eligible_plays']} "
                f"excluded_over_24h={report['extraction']['over_24h_plays']}",
                f"primary duration artist eras={prim['era_count']} blocks={len(prim['blocks'])} "
                f"supported_weeks={prim['coverage']['supported_weeks']} boundaries={boundaries}",
                f"sensitivity_runs={len(report['sensitivity'])}",
                f"wrote {json_path} and {md_path}",
            ]
        ) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "eras",
                1,
                key,
                {
                    "json": json_bytes,
                    "md": md_bytes,
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except (ErasError, events.EventsError, events.dashboard.DashboardError) as exc:
        print(f"eras: {exc}", file=sys.stderr)
        return 2
    except zipfile.BadZipFile:
        print("eras: Input archive is not a valid zip file", file=sys.stderr)
        return 2
    except UnicodeError:
        print("eras: Input contains invalid text encoding", file=sys.stderr)
        return 2
    except csv.Error:
        print("eras: CSV parse error", file=sys.stderr)
        return 2
    except OSError as exc:
        detail = exc.strerror or "I/O error"
        print(f"eras: {detail}", file=sys.stderr)
        return 2
    except (OverflowError, ValueError):
        print("eras: Input contains an out-of-range value", file=sys.stderr)
        return 2
    except (TypeError, KeyError, AttributeError):
        print("eras: Input format is invalid", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
