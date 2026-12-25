#!/usr/bin/env python3
"""Observed listening cycles: discovery, habit formation, repeat bursts,
apparent fatigue and rediscovery in one local Apple Music export.

Read-only, offline, standard-library analysis.  Rules below are fixed before
inspecting real outcomes; sensitivity analyses vary thresholds only.

Pre-specified rules
-------------------
* Input is the validated common event table (``events.load_events``).  Plays
  are reconstructed conservatively with ``sessions.reconstruct`` defaults
  (30 min session gap, 30 s stitch, pause/scrub/suspension continuation only).
  Track identity is the loader's opaque, exact normalized Song+Album hash;
  missing track identity is never coerced or guessed.  A play containing any
  segment longer than 24 h is flagged as an anomaly (excluded in primary,
  included in sensitivity).  Track/segment rows and recorded milliseconds are
  retained/conserved by reconstruction.
* Local time is ``start_ms + recorded_offset_seconds * 1000`` (no DST or
  travel invention).  Local calendar weeks are Monday 00:00 local.
* A substantial play is a reconstructed play whose recorded duration sum is at
  least 60 s (sensitivity 30 s, 120 s).  Primary playback mode is autoplay off
  (``AUTO_OFF``; shuffle either value), following the independent design
  review.  Unknown shuffle/autoplay values stay None and are never coerced;
  all-mode, autoplay-on, shuffle-off, strict-manual and known-mode strata are
  sensitivity analyses.
* Observed opportunity uses device activity from all positive valid events
  (excluding >24 h anomaly rows): activity separated by more than 7 days of
  apparatus-assessed inactivity starts a new observed spell (sensitivity 3 d,
  14 d).  Long gaps are unobserved, never zero-event follow-up.  A window is
  observed only when one spell covers the whole window and contains at least
  one activity timestamp inside it.
* Discovery is the first observed substantial play of a track.  It is not
  first-ever exposure.  Repeat conversion: among discoveries with an observed
  opportunity over the following 7 days (sensitivity 1, 30 d), the fraction
  with a second substantial play of that track inside the horizon.  Left-
  censored discoveries (first observed within 30 days of data start) are
  counted; right-censored/no-opportunity discoveries are excluded and counted.
* Repeat burst: a track has two or more substantial plays inside a 24 h
  window (sensitivity >=3).  A repeat-burst week is an ISO local week
  containing any play of a burst episode.
* Weekly episode: track x local week with at least one substantial play, with
  the previous, current and next complete local weeks all observed.  Intense
  repeat week: >=4 substantial plays (sensitivity 3, 5) and a repeat burst.
  Outcomes in the next week: play count and any play (persistence).
  Regression to mean is addressed by primary matched stratification on
  previous-week count bucket, current-week count bucket, observed maturity
  bucket and calendar quarter (hierarchical pre-specified fallback when cells
  lack >=2 comparison episodes); a secondary typical-week baseline stratifies
  on previous-week count, maturity and quarter without matching current-week
  count.  No causal claim: these are associations after intensity matching.
* Rediscovery: after a substantial play, if the next play of that track is at
  least 30 days later (or absent), the track reaches dormancy at +30 days
  (sensitivity 14, 60 d).  A dormancy opportunity is observed only when the
  next 30-day window (sensitivity windows via return-window grid not needed
  for primary) is covered by an observed spell with activity inside.  Return
  is any later substantial play inside that window.  Calendar cohort control
  uses stratified calendar quarter x observed maturity; prior-burst status of
  the origin play is the exposure contrast.  Chronological change and early/
  late replication are reported.
* Uncertainty: seeded track-cluster bootstrap percentile intervals (resampling
  tracks, all episodes of a track together) and seeded within-stratum label
  permutation p-values.  Wilson intervals for proportions.  Benjamini-Hochberg
  q-values (and BY sensitivity) are applied across the confirmatory family of
  supported effect tests.  Unsupported/minimum-cell failure cases are explicit.
* Chronological replication uses a local-midnight midpoint boundary of the
  observed span; each half is estimated with the same rules.  A result is
  marked replicated only when both halves are supported, share sign and each
  half's confidence interval excludes zero.
* Private reports are written only under ignored ``analysis/local/``.  Reports
  contain aggregate results, period-level boundaries and opaque hashed track
  examples only; stdout contains aggregate counts/effects only.  Current
  library membership is independent of historical listening and may miss
  deleted/edited tracks; unmatched/unknown attribution is reported, not
  repaired from history.  No psychological diagnosis, training, causal or
  preference claim is made.

Run from the repository root (no arguments)::

    uv run --project analysis python analysis/listening_cycles.py
"""

from __future__ import annotations

import argparse
import bisect
import json
import math
import os
import random
import statistics
import sys
from collections import defaultdict
from dataclasses import asdict, dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from statistics import NormalDist
from typing import Any, Callable, Iterable, Mapping, Sequence

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats import common  # noqa: E402
from amstats.storage import private_io  # noqa: E402
from amstats.ingestion import events as events_module  # noqa: E402
from amstats.metrics import sessions  # noqa: E402

HOUR_MS = 3_600_000
DAY_MS = 86_400_000
WEEK_MS = 7 * DAY_MS
DEFAULT_INPUT = "temp"
DEFAULT_OUT_DIR = "analysis/local"
REPORT_STEM = "listening_cycles"
EXPECTED_SEGMENTS = 172_949
EXPECTED_RECORDED_MS = 13_280_322_659

MODE_NAMES = (
    "autoplay_off",
    "autoplay_on",
    "shuffle_off",
    "strict_manual",
    "known_mode",
    "all_modes",
)


class ListeningCyclesError(Exception):
    """Privacy-safe analysis/reporting error."""


@dataclass(frozen=True)
class ListeningConfig:
    min_duration_ms: int = 60_000
    duration_thresholds: tuple[int, ...] = (30_000, 60_000, 120_000)
    horizon_days: int = 7
    horizon_grid: tuple[int, ...] = (1, 7, 30)
    spell_gap_days: int = 7
    spell_gap_grid: tuple[int, ...] = (3, 7, 14)
    burst_hours: int = 24
    burst_min_plays: int = 2
    burst_min_grid: tuple[int, ...] = (2, 3)
    intense_min_week_plays: int = 4
    intense_min_grid: tuple[int, ...] = (3, 4, 5)
    rediscovery_days: int = 30
    rediscovery_window_days: int = 30
    rediscovery_days_grid: tuple[int, ...] = (14, 30, 60)
    bootstrap_replicates: int = 300
    permutation_replicates: int = 300
    seed: int = 20261224
    confidence: float = 0.95
    min_treated: int = 15
    min_comparison: int = 15
    min_strata: int = 2
    min_comparison_cell: int = 2
    min_coverage: float = 0.6
    min_bootstrap_valid_fraction: float = 0.5
    adjust_method: str = "bh"

    def __post_init__(self) -> None:
        for name in (
            "min_duration_ms",
            "horizon_days",
            "spell_gap_days",
            "burst_hours",
            "burst_min_plays",
            "intense_min_week_plays",
            "rediscovery_days",
            "rediscovery_window_days",
            "min_treated",
            "min_comparison",
            "min_strata",
            "min_comparison_cell",
        ):
            value = getattr(self, name)
            if not isinstance(value, int) or isinstance(value, bool) or value < 1:
                raise ValueError(f"{name} must be a positive integer")
        for name in ("duration_thresholds", "horizon_grid", "spell_gap_grid",
                     "burst_min_grid", "intense_min_grid", "rediscovery_days_grid"):
            value = getattr(self, name)
            if not isinstance(value, tuple) or not value:
                raise ValueError(f"{name} must be a non-empty tuple")
            for item in value:
                if not isinstance(item, int) or isinstance(item, bool) or item < 1:
                    raise ValueError(f"{name} entries must be positive integers")
        if not isinstance(self.bootstrap_replicates, int) or self.bootstrap_replicates < 10:
            raise ValueError("bootstrap_replicates must be an integer >= 10")
        if not isinstance(self.permutation_replicates, int) or self.permutation_replicates < 10:
            raise ValueError("permutation_replicates must be an integer >= 10")
        if not isinstance(self.seed, int) or isinstance(self.seed, bool):
            raise ValueError("seed must be an integer")
        if not isinstance(self.confidence, (int, float)) or not 0 < float(self.confidence) < 1:
            raise ValueError("confidence must be in (0, 1)")
        if not 0 < float(self.min_coverage) <= 1:
            raise ValueError("min_coverage must be in (0, 1]")
        if not 0 < float(self.min_bootstrap_valid_fraction) <= 1:
            raise ValueError("min_bootstrap_valid_fraction must be in (0, 1]")
        if self.adjust_method not in ("bh", "by"):
            raise ValueError("adjust_method must be 'bh' or 'by'")


@dataclass(frozen=True)
class PlayRec:
    track: str | None
    start_ms: int  # local wall-clock represented as UTC epoch ms
    duration_ms: int
    shuffle: bool | None
    autoplay: bool | None
    over_24h: bool
    local_date: date
    week_start_ms: int
    quarter: str
    month: str
    genre: str | None = None
    artist: str | None = None


@dataclass(frozen=True)
class DiscoveryResult:
    track: str
    first_ms: int
    eligible: bool
    converted: bool
    left_censored: bool
    right_censored: bool
    quarter: str


@dataclass(frozen=True)
class FatigueEpisode:
    track: str
    week_start_ms: int
    quarter: str
    pre_plays: int
    current_plays: int
    next_plays: int
    burst: bool
    observed_prior_plays: int

    @property
    def any_next(self) -> int:
        return 1 if self.next_plays > 0 else 0


@dataclass(frozen=True)
class ReturnOpportunity:
    track: str
    origin_ms: int
    target_ms: int
    returned: int
    quarter: str
    month: str
    maturity: int
    prior_burst: bool


# ---------------------------------------------------------------------------
# Basic helpers
# ---------------------------------------------------------------------------


def _epoch_ms(value: date) -> int:
    return int(datetime(value.year, value.month, value.day, tzinfo=timezone.utc).timestamp() * 1000)


def _date_from_local_ms(value: int) -> date:
    return common.date_from_local_ms(value)


def _quarter(value: date) -> str:
    return f"{value.year}Q{(value.month - 1) // 3 + 1}"


def _month(value: date) -> str:
    return f"{value.year:04d}-{value.month:02d}"


def _local_fields(start_ms: int, offset_s: int) -> tuple[int, date, int, str, str]:
    local_ms = start_ms + offset_s * 1000
    d = _date_from_local_ms(local_ms)
    monday = d - timedelta(days=d.weekday())
    return local_ms, d, _epoch_ms(monday), _quarter(d), _month(d)


def _pre_bucket(count: int) -> str:
    if count <= 0:
        return "0"
    if count == 1:
        return "1"
    if count == 2:
        return "2"
    if count <= 4:
        return "3-4"
    return "5+"


def _current_bucket(count: int) -> str:
    if count >= 8:
        return "8+"
    return str(count)


def _exp_bucket(count: int) -> str:
    if count <= 0:
        return "0"
    if count <= 3:
        return "1-3"
    if count <= 9:
        return "4-9"
    return "10+"


def _maturity_bucket(count: int) -> str:
    if count <= 1:
        return "1"
    if count <= 4:
        return "2-4"
    if count <= 9:
        return "5-9"
    return "10+"


def _wilson(successes: int, total: int, confidence: float = 0.95) -> dict[str, Any]:
    if total <= 0:
        return {"n": 0, "events": 0, "rate": None, "ci_low": None, "ci_high": None}
    z = NormalDist().inv_cdf(0.5 + confidence / 2.0)
    p = successes / total
    denom = 1.0 + z * z / total
    center = (p + z * z / (2.0 * total)) / denom
    half = z * math.sqrt(p * (1.0 - p) / total + z * z / (4.0 * total * total)) / denom
    return {
        "n": total,
        "events": successes,
        "rate": round(p, 6),
        "ci_low": round(max(0.0, center - half), 6),
        "ci_high": round(min(1.0, center + half), 6),
    }


def _percentile(values: Sequence[float], q: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    pos = q * (len(ordered) - 1)
    lo = int(math.floor(pos))
    hi = int(math.ceil(pos))
    if lo == hi:
        return ordered[lo]
    frac = pos - lo
    return ordered[lo] * (1.0 - frac) + ordered[hi] * frac


def adjust_pvalues(p_values: Sequence[float | None], method: str = "bh") -> tuple[float | None, ...]:
    """Benjamini-Hochberg (bh) or Benjamini-Yekutieli (by); None preserved."""
    if method not in ("bh", "by"):
        raise ValueError("method must be 'bh' or 'by'")
    indexed: list[tuple[float, int]] = []
    for index, value in enumerate(p_values):
        if value is None:
            continue
        if not isinstance(value, (int, float)) or isinstance(value, bool):
            raise ValueError("p-values must be numeric or None")
        numeric = float(value)
        if not math.isfinite(numeric) or not 0.0 <= numeric <= 1.0:
            raise ValueError("p-values must be in [0, 1]")
        indexed.append((numeric, index))
    result: list[float | None] = [None] * len(p_values)
    m = len(indexed)
    if m == 0:
        return tuple(result)
    factor = sum(1.0 / rank for rank in range(1, m + 1)) if method == "by" else 1.0
    ordered = sorted(indexed, key=lambda item: (item[0], item[1]))
    running = 1.0
    adjusted: list[float] = [0.0] * m
    for pos in range(m - 1, -1, -1):
        p, _ = ordered[pos]
        rank = pos + 1
        raw = p * m * factor / rank
        running = min(running, raw)
        adjusted[pos] = min(1.0, running)
    for (_, original_index), value in zip(ordered, adjusted):
        result[original_index] = round(value, 6)
    return tuple(result)


class Activity:
    """Observed listener activity spells and window coverage query."""

    def __init__(self, timestamps: Iterable[int], gap_ms: int) -> None:
        self.timestamps = sorted(set(int(t) for t in timestamps))
        if not self.timestamps:
            raise ValueError("activity requires at least one timestamp")
        self.gap_ms = gap_ms
        self.spell_starts: list[int] = []
        self.spell_ends: list[int] = []
        current_start = self.timestamps[0]
        prev = self.timestamps[0]
        gaps: list[int] = []
        for value in self.timestamps[1:]:
            delta = value - prev
            if delta > gap_ms:
                self.spell_starts.append(current_start)
                self.spell_ends.append(prev)
                gaps.append(delta)
                current_start = value
            prev = value
        self.spell_starts.append(current_start)
        self.spell_ends.append(prev)
        self.gaps_ms = gaps

    @property
    def first_ms(self) -> int:
        return self.timestamps[0]

    @property
    def last_ms(self) -> int:
        return self.timestamps[-1]

    def covers(self, a: int, b: int) -> bool:
        if a >= b:
            return False
        idx = bisect.bisect_right(self.spell_starts, a) - 1
        return idx >= 0 and self.spell_ends[idx] >= b

    def active_between(self, a: int, b: int, *, strict_start: bool = False) -> bool:
        if a >= b:
            return False
        idx = bisect.bisect_right(self.timestamps, a) if strict_start else bisect.bisect_left(self.timestamps, a)
        return idx < len(self.timestamps) and self.timestamps[idx] < b

    def observed_window(self, a: int, b: int, *, strict_start: bool = False) -> bool:
        return self.covers(a, b) and self.active_between(a, b, strict_start=strict_start)


# ---------------------------------------------------------------------------
# Play and activity construction
# ---------------------------------------------------------------------------


def build_activity(events: Iterable[Any], space_gap_days: int) -> Activity:
    points: list[int] = []
    for event in events:
        if event.duration_ms <= 0 or event.duration_ms > DAY_MS:
            continue
        local_ms, _, _, _, _ = _local_fields(event.start_ms, event.offset_s)
        points.append(local_ms)
    return Activity(points, space_gap_days * DAY_MS)


def build_plays(events: Iterable[Any]) -> list[PlayRec]:
    """Reconstruct conservative plays and attach local calendar fields."""
    plays = sessions.reconstruct(events)
    result: list[PlayRec] = []
    for play in plays:
        segments = play.segments
        first = segments[0]
        track = first.track if all(seg.track == first.track for seg in segments) else None
        duration_ms = sum(int(seg.duration_ms) for seg in segments)
        local_ms, local_date, week_start_ms, quarter, month = _local_fields(first.start_ms, first.offset_s)
        result.append(
            PlayRec(
                track=track,
                start_ms=local_ms,
                duration_ms=duration_ms,
                shuffle=first.shuffle,
                autoplay=first.autoplay,
                over_24h=any(int(seg.duration_ms) > DAY_MS for seg in segments),
                local_date=local_date,
                week_start_ms=week_start_ms,
                quarter=quarter,
                month=month,
                genre=first.genre,
                artist=first.artist,
            )
        )
    return result


def mode_filter(mode: str) -> Callable[[PlayRec], bool]:
    if mode == "autoplay_off":
        return lambda p: p.autoplay is False
    if mode == "autoplay_on":
        return lambda p: p.autoplay is True
    if mode == "shuffle_off":
        return lambda p: p.shuffle is False
    if mode == "strict_manual":
        return lambda p: p.autoplay is False and p.shuffle is False
    if mode == "known_mode":
        return lambda p: p.autoplay is not None and p.shuffle is not None
    if mode == "all_modes":
        return lambda p: True
    raise ValueError(f"unknown mode: {mode}")


def filter_plays(
    plays: Iterable[PlayRec],
    cfg: ListeningConfig,
    *,
    mode: str = "autoplay_off",
    min_duration_ms: int | None = None,
    include_over_24h: bool = False,
    require_known_attribution: bool = False,
) -> list[PlayRec]:
    threshold = cfg.min_duration_ms if min_duration_ms is None else min_duration_ms
    keep = mode_filter(mode)
    out: list[PlayRec] = []
    for play in plays:
        if play.track is None:
            continue
        if not keep(play):
            continue
        if play.duration_ms < threshold:
            continue
        if not include_over_24h and play.over_24h:
            continue
        if require_known_attribution and (play.genre is None or play.artist is None):
            continue
        out.append(play)
    out.sort(key=lambda p: (p.track or "", p.start_ms))
    return out


def group_tracks(plays: Iterable[PlayRec]) -> dict[str, list[PlayRec]]:
    grouped: dict[str, list[PlayRec]] = defaultdict(list)
    for play in plays:
        if play.track is None:
            continue
        grouped[play.track].append(play)
    for items in grouped.values():
        items.sort(key=lambda p: p.start_ms)
    return dict(grouped)


def _load(events: Iterable[Any], cfg: ListeningConfig) -> tuple[list[PlayRec], Activity]:
    events_list = list(events)
    plays = build_plays(events_list)
    activity = build_activity(events_list, cfg.spell_gap_days)
    return plays, activity


def _cutoff_from_dates(dates: Sequence[date]) -> tuple[int, date]:
    if not dates:
        raise ListeningCyclesError("no valid local activity dates")
    lo, hi = min(dates), max(dates)
    if (hi - lo).days > 0:
        mid = lo + timedelta(days=(hi - lo).days // 2)
    else:
        mid = lo
    return _epoch_ms(mid), mid


def _cutoff_ms(events: Iterable[Any]) -> tuple[int, date]:
    dates = [
        _date_from_local_ms(e.start_ms + e.offset_s * 1000)
        for e in events
        if e.duration_ms > 0 and e.duration_ms <= DAY_MS
    ]
    return _cutoff_from_dates(dates)


# ---------------------------------------------------------------------------
# Discovery, bursts, habits, fatigue, rediscovery
# ---------------------------------------------------------------------------


def burst_indices(plays: Sequence[PlayRec], cfg: ListeningConfig, burst_min_plays: int | None = None) -> tuple[set[int], list[int]]:
    """Return burst-participating play indices and sizes of maximal burst runs.

    A play participates when some 24 h (``cfg.burst_hours``) window anchored at
    that play or an earlier one contains at least ``minimum`` plays. Overlapping
    qualifying windows are scanned independently so chained repeats are not
    skipped; contiguous marked plays form one burst episode for ``sizes``.
    """
    minimum = cfg.burst_min_plays if burst_min_plays is None else burst_min_plays
    window = cfg.burst_hours * HOUR_MS
    marked: set[int] = set()
    sizes: list[int] = []
    n = len(plays)
    j = 0
    for i in range(n):
        if j < i + 1:
            j = i + 1
        while j < n and plays[j].start_ms - plays[i].start_ms < window:
            j += 1
        if j - i >= minimum:
            marked.update(range(i, j))
    if marked:
        ordered = sorted(marked)
        run_start = prev = ordered[0]
        for idx in ordered[1:]:
            if idx != prev + 1:
                sizes.append(prev - run_start + 1)
                run_start = idx
            prev = idx
        sizes.append(prev - run_start + 1)
    return marked, sizes


def discovery_records(
    tracks: Mapping[str, Sequence[PlayRec]],
    activity: Activity,
    cfg: ListeningConfig,
    horizon_days: int | None = None,
    cutoff_ms: int | None = None,
    observation_start_ms: int | None = None,
) -> tuple[list[DiscoveryResult], dict[str, Any]]:
    horizon = cfg.horizon_days if horizon_days is None else horizon_days
    horizon_ms = horizon * DAY_MS
    earliest = activity.first_ms if observation_start_ms is None else observation_start_ms
    records: list[DiscoveryResult] = []
    right_censored = 0
    no_opportunity = 0
    for track, plays in sorted(tracks.items()):
        first = plays[0]
        end = first.start_ms + horizon_ms
        if not activity.covers(first.start_ms, end):
            if end > activity.last_ms or first.start_ms + horizon_ms > activity.last_ms:
                right_censored += 1
            else:
                no_opportunity += 1
            continue
        if not activity.active_between(first.start_ms, end, strict_start=True):
            no_opportunity += 1
            continue
        converted = any(first.start_ms < p.start_ms < end for p in plays[1:])
        left = first.start_ms - earliest <= 30 * DAY_MS
        records.append(
            DiscoveryResult(
                track=track,
                first_ms=first.start_ms,
                eligible=True,
                converted=converted,
                left_censored=left,
                right_censored=False,
                quarter=first.quarter,
            )
        )
    total = len(records)
    converted = sum(1 for r in records if r.converted)
    by_quarter: dict[str, dict[str, Any]] = {}
    q_groups: dict[str, list[DiscoveryResult]] = defaultdict(list)
    for r in records:
        q_groups[r.quarter].append(r)
    for q in sorted(q_groups):
        group = q_groups[q]
        by_quarter[q] = _wilson(sum(1 for r in group if r.converted), len(group), cfg.confidence)
    half: dict[str, Any] = {}
    if cutoff_ms is not None:
        early = [r for r in records if r.first_ms < cutoff_ms]
        late = [r for r in records if r.first_ms >= cutoff_ms]
        half = {
            "early": _wilson(sum(1 for r in early if r.converted), len(early), cfg.confidence),
            "late": _wilson(sum(1 for r in late if r.converted), len(late), cfg.confidence),
        }
    stats = {
        "horizon_days": horizon,
        "tracks_total": len(tracks),
        "eligible": total,
        "converted": converted,
        "conversion": _wilson(converted, total, cfg.confidence),
        "excluded_right_censored": right_censored,
        "excluded_no_opportunity": no_opportunity,
        "left_censored_discoveries": sum(1 for r in records if r.left_censored),
        "eligible_left_censored": sum(1 for r in records if r.left_censored),
        "by_quarter": by_quarter,
        "chronological_halves": half,
    }
    return records, stats


def weekly_episodes(
    tracks: Mapping[str, Sequence[PlayRec]],
    activity: Activity,
    cfg: ListeningConfig,
    *,
    burst_min_plays: int | None = None,
) -> tuple[list[FatigueEpisode], dict[str, Any]]:
    episodes: list[FatigueEpisode] = []
    eligible_weeks = 0
    skipped_observed = 0
    skipped_window = 0
    skipped_activity = 0
    burst_episode_count = 0
    burst_sizes: list[int] = []
    for track, plays in sorted(tracks.items()):
        marked, sizes = burst_indices(plays, cfg, burst_min_plays)
        burst_episode_count += len(sizes)
        burst_sizes.extend(sizes)
        by_week: dict[int, list[PlayRec]] = defaultdict(list)
        for play in plays:
            by_week[play.week_start_ms].append(play)
        burst_weeks = {plays[idx].week_start_ms for idx in marked}
        for week in sorted(by_week):
            prev_start = week - WEEK_MS
            next_start = week + WEEK_MS
            next_end = next_start + WEEK_MS
            if not activity.covers(prev_start, next_end):
                skipped_window += 1
                continue
            if not (
                activity.active_between(prev_start, week)
                and activity.active_between(week, next_start)
                and activity.active_between(next_start, next_end)
            ):
                skipped_activity += 1
                continue
            eligible_weeks += 1
            current = by_week[week]
            week_date = _date_from_local_ms(week)
            prior_count = sum(1 for p in plays if p.start_ms < week)
            episodes.append(
                FatigueEpisode(
                    track=track,
                    week_start_ms=week,
                    quarter=_quarter(week_date),
                    pre_plays=len(by_week.get(prev_start, ())),
                    current_plays=len(current),
                    next_plays=len(by_week.get(next_start, ())),
                    burst=week in burst_weeks,
                    observed_prior_plays=prior_count,
                )
            )
    total_plays = sum(len(v) for v in tracks.values())
    burst_plays = 0
    for plays in tracks.values():
        marked, _ = burst_indices(plays, cfg, burst_min_plays)
        burst_plays += len(marked)
    stats = {
        "eligible_weeks": eligible_weeks,
        "skipped_unobserved_window": skipped_window,
        "skipped_no_activity": skipped_activity,
        "burst_episodes": burst_episode_count,
        "burst_plays": burst_plays,
        "plays_total": total_plays,
        "burst_play_share": round(burst_plays / total_plays, 6) if total_plays else None,
        "burst_size_histogram": {
            str(size): burst_sizes.count(size) for size in sorted(set(burst_sizes))
        },
        "tracks_with_burst": sum(
            1 for plays in tracks.values() if burst_indices(plays, cfg, burst_min_plays)[0]
        ),
    }
    return episodes, stats


def _matched_levels() -> list[Callable[[FatigueEpisode], tuple[Any, ...]]]:
    return [
        lambda e: (_pre_bucket(e.pre_plays), _current_bucket(e.current_plays), _exp_bucket(e.observed_prior_plays), e.quarter),
        lambda e: (_pre_bucket(e.pre_plays), _current_bucket(e.current_plays), e.quarter),
        lambda e: (_pre_bucket(e.pre_plays), _current_bucket(e.current_plays), _exp_bucket(e.observed_prior_plays)),
        lambda e: (_pre_bucket(e.pre_plays), _current_bucket(e.current_plays)),
        lambda e: (_pre_bucket(e.pre_plays),),
        lambda e: ("all",),
    ]


def _typical_levels() -> list[Callable[[FatigueEpisode], tuple[Any, ...]]]:
    return [
        lambda e: (_pre_bucket(e.pre_plays), _exp_bucket(e.observed_prior_plays), e.quarter),
        lambda e: (_pre_bucket(e.pre_plays), e.quarter),
        lambda e: (_pre_bucket(e.pre_plays), _exp_bucket(e.observed_prior_plays)),
        lambda e: (_pre_bucket(e.pre_plays),),
        lambda e: ("all",),
    ]


def _return_levels() -> list[Callable[[ReturnOpportunity], tuple[Any, ...]]]:
    return [
        lambda e: (e.quarter, _maturity_bucket(e.maturity)),
        lambda e: (e.quarter,),
        lambda e: (_maturity_bucket(e.maturity),),
        lambda e: ("all",),
    ]


def _chrono_return_levels() -> list[Callable[[ReturnOpportunity], tuple[Any, ...]]]:
    return [
        lambda e: (_maturity_bucket(e.maturity),),
        lambda e: ("all",),
    ]


def _choose_level(
    records: Sequence[Any],
    treated_fn: Callable[[Any], bool],
    levels: Sequence[Callable[[Any], tuple[Any, ...]]],
    cfg: ListeningConfig,
) -> tuple[int, Callable[[Any], tuple[Any, ...]], dict[str, Any]]:
    treated = [r for r in records if treated_fn(r)]
    if not treated:
        return len(levels) - 1, levels[-1], {"treated": 0, "coverage": 0.0, "index": len(levels) - 1}
    for index, level in enumerate(levels):
        comp_counts: dict[tuple[Any, ...], int] = defaultdict(int)
        for r in records:
            if not treated_fn(r):
                comp_counts[level(r)] += 1
        covered = sum(1 for r in treated if comp_counts[level(r)] >= cfg.min_comparison_cell)
        coverage = covered / len(treated)
        if coverage >= cfg.min_coverage:
            return index, level, {"treated": len(treated), "coverage": round(coverage, 6), "index": index}
    index = len(levels) - 1
    return index, levels[index], {"treated": len(treated), "coverage": 0.0, "index": index}


def _effect_from_accum(
    accum: Mapping[tuple[Any, ...], Mapping[int, tuple[int, float]]],
    cfg: ListeningConfig,
    *,
    min_strata: int | None = None,
) -> tuple[float | None, dict[str, Any]]:
    treated_total = sum(cell[1][0] for cell in accum.values() if 1 in cell)
    comparison_total = sum(cell[0][0] for cell in accum.values() if 0 in cell)
    included: list[tuple[Any, ...]] = []
    for key, cell in accum.items():
        if 1 not in cell or 0 not in cell:
            continue
        if cell[0][0] >= cfg.min_comparison_cell and cell[1][0] > 0:
            included.append(key)
    covered = sum(accum[k][1][0] for k in included)
    coverage = covered / treated_total if treated_total else 0.0
    reason = None
    if treated_total < cfg.min_treated:
        reason = "insufficient_treated"
    elif comparison_total < cfg.min_comparison:
        reason = "insufficient_comparison"
    elif len(included) < (cfg.min_strata if min_strata is None else min_strata):
        reason = "insufficient_strata"
    elif coverage < cfg.min_coverage:
        reason = "insufficient_coverage"
    if reason is not None:
        return None, {
            "supported": False,
            "reason": reason,
            "treated_n": treated_total,
            "comparison_n": comparison_total,
            "strata_used": len(included),
            "treated_coverage": round(coverage, 6),
        }
    weight_total = sum(accum[k][1][0] for k in included)
    effect = 0.0
    treated_mean_sum = 0.0
    comparison_mean_sum = 0.0
    for key in included:
        t_n, t_sum = accum[key][1]
        c_n, c_sum = accum[key][0]
        w = t_n / weight_total
        t_mean = t_sum / t_n
        c_mean = c_sum / c_n
        effect += w * (t_mean - c_mean)
        treated_mean_sum += w * t_mean
        comparison_mean_sum += w * c_mean
    return effect, {
        "supported": True,
        "reason": None,
        "treated_n": treated_total,
        "comparison_n": comparison_total,
        "treated_included_n": weight_total,
        "comparison_included_n": sum(accum[k][0][0] for k in included),
        "strata_used": len(included),
        "treated_coverage": round(coverage, 6),
        "treated_mean": round(treated_mean_sum, 6),
        "comparison_mean": round(comparison_mean_sum, 6),
    }


def stratified_effect(
    records: Sequence[Any],
    *,
    track_fn: Callable[[Any], str],
    treated_fn: Callable[[Any], bool],
    outcome_fn: Callable[[Any], float],
    level: Callable[[Any], tuple[Any, ...]],
    level_index: int,
    cfg: ListeningConfig,
    inference: bool,
    seed: int,
    bootstrap_replicates: int | None = None,
    permutation_replicates: int | None = None,
    min_strata: int | None = None,
    label: str = "",
) -> dict[str, Any]:
    boot_n = cfg.bootstrap_replicates if bootstrap_replicates is None else bootstrap_replicates
    perm_n = cfg.permutation_replicates if permutation_replicates is None else permutation_replicates
    prepared: list[tuple[str, tuple[Any, ...], int, float]] = []
    track_contrib: dict[str, dict[tuple[tuple[Any, ...], int], list[float]]] = defaultdict(
        lambda: defaultdict(lambda: [0, 0.0])
    )
    observed_accum: dict[tuple[Any, ...], dict[int, tuple[int, float]]] = defaultdict(dict)
    sums: dict[tuple[Any, ...], dict[int, list[float]]] = defaultdict(lambda: {0: [0, 0.0], 1: [0, 0.0]})
    for record in records:
        key = level(record)
        arm = 1 if treated_fn(record) else 0
        y = float(outcome_fn(record))
        track = track_fn(record)
        prepared.append((track, key, arm, y))
        track_contrib[track][(key, arm)][0] += 1
        track_contrib[track][(key, arm)][1] += y
        sums[key][arm][0] += 1
        sums[key][arm][1] += y
    accum = {
        key: {arm: (int(vals[0]), float(vals[1])) for arm, vals in arms.items() if vals[0] > 0}
        for key, arms in sums.items()
    }
    effect, stats = _effect_from_accum(accum, cfg, min_strata=min_strata)
    result: dict[str, Any] = {
        "label": label,
        "effect": None if effect is None else round(effect, 6),
        "ci_low": None,
        "ci_high": None,
        "p_value": None,
        "p_adjusted": None,
        "p_adjusted_by": None,
        "level_index": level_index,
        "bootstrap_valid": 0,
        "bootstrap_replicates": boot_n,
        "permutation_replicates": perm_n,
        **stats,
    }
    if effect is None or not inference:
        return result

    # Track-cluster bootstrap: resample whole tracks with replacement.
    rng = random.Random(seed)
    track_ids = sorted(track_contrib)
    n_tracks = len(track_ids)
    boot_effects: list[float] = []
    all_keys: set[tuple[Any, ...]] = set()
    for contrib in track_contrib.values():
        for key, _arm in contrib:
            all_keys.add(key)
    keys_list = list(all_keys)
    for _ in range(boot_n):
        sample = [track_ids[rng.randrange(n_tracks)] for _ in range(n_tracks)]
        bag: dict[tuple[Any, ...], list[list[float]]] = {}
        for tid in sample:
            contrib = track_contrib[tid]
            for (key, arm), (cnt, sm) in contrib.items():
                cell = bag.get(key)
                if cell is None:
                    cell = [[0, 0.0], [0, 0.0]]
                    bag[key] = cell
                cell[arm][0] += cnt
                cell[arm][1] += sm
        b_accum = {
            key: {arm: (int(cell[arm][0]), float(cell[arm][1])) for arm in (0, 1) if cell[arm][0] > 0}
            for key, cell in bag.items()
        }
        b_effect, _ = _effect_from_accum(b_accum, cfg, min_strata=min_strata)
        if b_effect is not None:
            boot_effects.append(b_effect)
    result["bootstrap_valid"] = len(boot_effects)
    if len(boot_effects) >= max(10, int(math.ceil(cfg.min_bootstrap_valid_fraction * boot_n))):
        alpha = 1.0 - cfg.confidence
        result["ci_low"] = round(float(_percentile(boot_effects, alpha / 2.0)), 6)
        result["ci_high"] = round(float(_percentile(boot_effects, 1.0 - alpha / 2.0)), 6)

    # Within-stratum permutation of treatment labels (included observed strata).
    included = [key for key in accum if 1 in accum[key] and 0 in accum[key] and accum[key][0][0] >= cfg.min_comparison_cell]
    if included and len(included) >= (cfg.min_strata if min_strata is None else min_strata):
        rng_perm = random.Random(seed + 7919)
        stratum_values: dict[tuple[Any, ...], list[float]] = defaultdict(list)
        stratum_treated_n: dict[tuple[Any, ...], int] = {}
        for _track, key, arm, y in prepared:
            if key not in included:
                continue
            stratum_values[key].append(y)
            if arm == 1:
                stratum_treated_n[key] = stratum_treated_n.get(key, 0) + 1
        weight_total = sum(stratum_treated_n[k] for k in included)
        observed_perm = 0.0
        for key in included:
            t_n, t_sum = accum[key][1]
            c_n, c_sum = accum[key][0]
            observed_perm += (t_n / weight_total) * (t_sum / t_n - c_sum / c_n)
        extreme = 0
        for _ in range(perm_n):
            perm_effect = 0.0
            for key in included:
                vals = stratum_values[key]
                n_t = stratum_treated_n[key]
                if n_t == len(vals):
                    continue
                idx = rng_perm.sample(range(len(vals)), n_t)
                t_sum = sum(vals[i] for i in idx)
                total_sum = sum(vals)
                t_mean = t_sum / n_t
                c_mean = (total_sum - t_sum) / (len(vals) - n_t)
                perm_effect += (n_t / weight_total) * (t_mean - c_mean)
            if abs(perm_effect) >= abs(observed_perm) - 1e-12:
                extreme += 1
        result["p_value"] = round((1 + extreme) / (1 + perm_n), 6)
    else:
        result["p_value"] = None
    return result


def estimate_fatigue(
    episodes: Sequence[FatigueEpisode],
    cfg: ListeningConfig,
    *,
    kind: str = "matched",
    intense_min: int | None = None,
    inference: bool = True,
    seed_offset: int = 0,
    bootstrap_replicates: int | None = None,
    permutation_replicates: int | None = None,
) -> dict[str, Any]:
    threshold = cfg.intense_min_week_plays if intense_min is None else intense_min
    treated_fn = lambda e: e.current_plays >= threshold and e.burst
    levels = _matched_levels() if kind == "matched" else _typical_levels()
    level_index, level, choice = _choose_level(episodes, treated_fn, levels, cfg)
    out: dict[str, Any] = {
        "kind": kind,
        "intense_min_week_plays": threshold,
        "level_index": level_index,
        "level_choice": choice,
        "outcomes": {},
    }
    for outcome_name, outcome_fn in (("next_plays", lambda e: e.next_plays), ("persistence", lambda e: e.any_next)):
        out["outcomes"][outcome_name] = stratified_effect(
            episodes,
            track_fn=lambda e: e.track,
            treated_fn=treated_fn,
            outcome_fn=outcome_fn,
            level=level,
            level_index=level_index,
            cfg=cfg,
            inference=inference,
            seed=cfg.seed + seed_offset,
            bootstrap_replicates=bootstrap_replicates,
            permutation_replicates=permutation_replicates,
            label=f"fatigue_{kind}_{outcome_name}",
        )
    return out


def return_opportunities(
    tracks: Mapping[str, Sequence[PlayRec]],
    activity: Activity,
    cfg: ListeningConfig,
    *,
    rediscovery_days: int | None = None,
    window_days: int | None = None,
) -> tuple[list[ReturnOpportunity], dict[str, Any]]:
    r_days = cfg.rediscovery_days if rediscovery_days is None else rediscovery_days
    w_days = cfg.rediscovery_window_days if window_days is None else window_days
    r_ms = r_days * DAY_MS
    w_ms = w_days * DAY_MS
    records: list[ReturnOpportunity] = []
    excluded_unobserved = 0
    excluded_no_activity = 0
    for track, plays in sorted(tracks.items()):
        marked, _ = burst_indices(plays, cfg)
        for index, play in enumerate(plays):
            next_play = plays[index + 1] if index + 1 < len(plays) else None
            if next_play is not None and next_play.start_ms - play.start_ms < r_ms:
                continue
            target = play.start_ms + r_ms
            end = target + w_ms
            if not activity.covers(target, end):
                excluded_unobserved += 1
                continue
            if not activity.active_between(target, end):
                excluded_no_activity += 1
                continue
            returned = 1 if (next_play is not None and target <= next_play.start_ms < end) else 0
            target_date = _date_from_local_ms(target)
            records.append(
                ReturnOpportunity(
                    track=track,
                    origin_ms=play.start_ms,
                    target_ms=target,
                    returned=returned,
                    quarter=_quarter(target_date),
                    month=_month(target_date),
                    maturity=index + 1,
                    prior_burst=index in marked,
                )
            )
    total = len(records)
    returns = sum(r.returned for r in records)
    by_quarter: dict[str, dict[str, Any]] = {}
    groups: dict[str, list[ReturnOpportunity]] = defaultdict(list)
    for r in records:
        groups[r.quarter].append(r)
    for q in sorted(groups):
        grp = groups[q]
        by_quarter[q] = _wilson(sum(x.returned for x in grp), len(grp), cfg.confidence)
    stats = {
        "rediscovery_days": r_days,
        "return_window_days": w_days,
        "eligible": total,
        "returns": returns,
        "return_rate": _wilson(returns, total, cfg.confidence),
        "excluded_unobserved_window": excluded_unobserved,
        "excluded_no_activity": excluded_no_activity,
        "by_quarter": by_quarter,
    }
    return records, stats


def estimate_return_association(
    records: Sequence[ReturnOpportunity],
    cfg: ListeningConfig,
    *,
    inference: bool,
    seed_offset: int = 0,
    bootstrap_replicates: int | None = None,
    permutation_replicates: int | None = None,
) -> dict[str, Any]:
    treated_fn = lambda e: e.prior_burst
    level_index, level, choice = _choose_level(records, treated_fn, _return_levels(), cfg)
    effect = stratified_effect(
        records,
        track_fn=lambda e: e.track,
        treated_fn=treated_fn,
        outcome_fn=lambda e: e.returned,
        level=level,
        level_index=level_index,
        cfg=cfg,
        inference=inference,
        seed=cfg.seed + seed_offset,
        bootstrap_replicates=bootstrap_replicates,
        permutation_replicates=permutation_replicates,
        label="rediscovery_return_after_burst",
    )
    return {"level_index": level_index, "level_choice": choice, **effect}


def estimate_chrono_return(
    records: Sequence[ReturnOpportunity],
    cutoff_ms: int,
    cfg: ListeningConfig,
    *,
    inference: bool,
    seed_offset: int = 0,
    bootstrap_replicates: int | None = None,
    permutation_replicates: int | None = None,
) -> dict[str, Any]:
    early = [r for r in records if r.target_ms < cutoff_ms]
    late = [r for r in records if r.target_ms >= cutoff_ms]
    treated_fn = lambda e: e.target_ms >= cutoff_ms
    level_index, level, choice = _choose_level(records, treated_fn, _chrono_return_levels(), cfg)
    effect = stratified_effect(
        records,
        track_fn=lambda e: e.track,
        treated_fn=treated_fn,
        outcome_fn=lambda e: e.returned,
        level=level,
        level_index=level_index,
        cfg=cfg,
        inference=inference,
        seed=cfg.seed + seed_offset,
        bootstrap_replicates=bootstrap_replicates,
        permutation_replicates=permutation_replicates,
        min_strata=1,
        label="rediscovery_late_minus_early",
    )
    return {
        "early": _wilson(sum(r.returned for r in early), len(early), cfg.confidence),
        "late": _wilson(sum(r.returned for r in late), len(late), cfg.confidence),
        "late_minus_early": effect,
        "level_index": level_index,
        "level_choice": choice,
    }


def _chrono_split_effect(
    records: Sequence[DiscoveryResult],
    cutoff_ms: int,
    cfg: ListeningConfig,
    *,
    inference: bool,
    seed_offset: int = 0,
) -> dict[str, Any]:
    if not records:
        return {"supported": False, "reason": "no_records", "effect": None}
    treated_fn = lambda r: r.first_ms >= cutoff_ms
    levels = [lambda r: ("all",)]
    return stratified_effect(
        records,
        track_fn=lambda r: r.track,
        treated_fn=treated_fn,
        outcome_fn=lambda r: 1 if r.converted else 0,
        level=levels[0],
        level_index=0,
        cfg=cfg,
        inference=inference,
        seed=cfg.seed + seed_offset,
        min_strata=1,
        label="habit_late_minus_early",
    )


def _chrono_fatigue_effect(
    episodes: Sequence[FatigueEpisode],
    cutoff_ms: int,
    cfg: ListeningConfig,
    *,
    kind: str,
    intense_min: int | None,
    inference: bool,
) -> dict[str, Any]:
    early_eps = [e for e in episodes if e.week_start_ms < cutoff_ms]
    late_eps = [e for e in episodes if e.week_start_ms >= cutoff_ms]
    return {
        "early": estimate_fatigue(early_eps, cfg, kind=kind, intense_min=intense_min, inference=inference, seed_offset=101)
        if early_eps else {"outcomes": {}, "supported": False},
        "late": estimate_fatigue(late_eps, cfg, kind=kind, intense_min=intense_min, inference=inference, seed_offset=202)
        if late_eps else {"outcomes": {}, "supported": False},
    }


def _replicated(half_result: dict[str, Any]) -> bool:
    early = half_result.get("early", {}).get("outcomes", {})
    late = half_result.get("late", {}).get("outcomes", {})
    usable = 0
    for key in ("next_plays", "persistence"):
        e = early.get(key)
        l = late.get(key)
        if not e or not l:
            continue
        # Degenerate zero-variance outcome (e.g. persistence always 1) is not
        # evidence either way; it is ignored rather than forced to replicate.
        if (
            e.get("effect") == 0 and e.get("ci_low") == 0 and e.get("ci_high") == 0
            and l.get("effect") == 0 and l.get("ci_low") == 0 and l.get("ci_high") == 0
        ):
            continue
        if not e.get("supported") or not l.get("supported"):
            return False
        e_eff, l_eff = e.get("effect"), l.get("effect")
        if e_eff is None or l_eff is None or (e_eff > 0) != (l_eff > 0) or e_eff == 0 or l_eff == 0:
            return False
        e_ci, l_ci = (e.get("ci_low"), e.get("ci_high")), (l.get("ci_low"), l.get("ci_high"))
        if None in e_ci or None in l_ci or not (e_ci[0] > 0 or e_ci[1] < 0) or not (l_ci[0] > 0 or l_ci[1] < 0):
            return False
        usable += 1
    return usable > 0


# ---------------------------------------------------------------------------
# Population summary and full analysis
# ---------------------------------------------------------------------------


def _track_examples(
    tracks: Mapping[str, Sequence[PlayRec]],
    episodes: Sequence[FatigueEpisode],
    opportunities: Sequence[ReturnOpportunity],
    cfg: ListeningConfig,
) -> list[dict[str, Any]]:
    if not tracks:
        return []
    burst_by_track: dict[str, int] = defaultdict(int)
    for track, plays in tracks.items():
        _, sizes = burst_indices(plays, cfg)
        burst_by_track[track] = len(sizes)
    ep_by_track: dict[str, list[FatigueEpisode]] = defaultdict(list)
    for e in episodes:
        ep_by_track[e.track].append(e)
    opp_by_track: dict[str, list[ReturnOpportunity]] = defaultdict(list)
    for o in opportunities:
        opp_by_track[o.track].append(o)
    picks: list[tuple[str, str]] = []
    if tracks:
        picks.append(("most_observed_plays", max(tracks, key=lambda t: (len(tracks[t]), t))))
        if burst_by_track:
            picks.append(("most_burst_episodes", max(burst_by_track, key=lambda t: (burst_by_track[t], t))))
        if opp_by_track:
            picks.append(("most_dormancy_returns", max(opp_by_track, key=lambda t: (sum(o.returned for o in opp_by_track[t]), len(opp_by_track[t]), t))))
    seen: dict[str, str] = {}
    examples: list[dict[str, Any]] = []
    for label, track in picks:
        if track in seen:
            continue
        seen[track] = label
        plays = tracks[track]
        prefix = track[:16]
        dates = [p.local_date for p in plays]
        examples.append({
            "label": label,
            "track_key_prefix": prefix,
            "observed_plays": len(plays),
            "observed_weeks": len({p.week_start_ms for p in plays}),
            "active_month_span_bucket": _span_bucket((max(dates) - min(dates)).days),
            "first_observed_quarter": plays[0].quarter,
            "burst_episodes": burst_by_track.get(track, 0),
            "eligible_weekly_episodes": len(ep_by_track.get(track, [])),
            "intense_weeks": sum(
                1 for e in ep_by_track.get(track, []) if e.current_plays >= cfg.intense_min_week_plays and e.burst
            ),
            "dormancy_opportunities": len(opp_by_track.get(track, [])),
            "dormancy_returns": sum(o.returned for o in opp_by_track.get(track, [])),
        })
    return examples


def _span_bucket(days: int) -> str:
    if days < 7:
        return "<1w"
    if days < 31:
        return "1-4w"
    if days < 92:
        return "1-3m"
    if days < 366:
        return "3-12m"
    return ">1y"


def summarize_population(
    plays: Sequence[PlayRec],
    activity: Activity,
    cfg: ListeningConfig,
    cutoff_ms: int,
    *,
    inference: bool = True,
    replication: bool = True,
    examples: bool = False,
) -> dict[str, Any]:
    tracks = group_tracks(plays)
    duration_ms = sum(p.duration_ms for p in plays)
    pop_start_ms = min((p.start_ms for p in plays), default=None)
    disc_records, discovery = discovery_records(tracks, activity, cfg, cfg.horizon_days, cutoff_ms, pop_start_ms)
    discovery["conversion_excluding_left_censored"] = _wilson(
        sum(1 for r in disc_records if r.converted and not r.left_censored),
        sum(1 for r in disc_records if not r.left_censored),
        cfg.confidence,
    )
    horizon_table: dict[str, Any] = {}
    for horizon in cfg.horizon_grid:
        recs, stats = discovery_records(tracks, activity, cfg, horizon, cutoff_ms, pop_start_ms)
        horizon_table[str(horizon)] = {
            "eligible": stats["eligible"],
            "converted": stats["converted"],
            "rate": stats["conversion"]["rate"],
            "ci_low": stats["conversion"]["ci_low"],
            "ci_high": stats["conversion"]["ci_high"],
        }
    episodes, burst_stats = weekly_episodes(tracks, activity, cfg)
    fatigue_matched = estimate_fatigue(episodes, cfg, kind="matched", inference=inference)
    fatigue_typical = estimate_fatigue(episodes, cfg, kind="typical", inference=inference, seed_offset=50)
    return_records, return_stats = return_opportunities(tracks, activity, cfg)
    return_assoc = estimate_return_association(return_records, cfg, inference=inference)
    return_chrono = estimate_chrono_return(return_records, cutoff_ms, cfg, inference=inference)
    habit_chrono = _chrono_split_effect(disc_records, cutoff_ms, cfg, inference=inference, seed_offset=303)
    rep: dict[str, Any] = {}
    if replication and inference:
        rep = {
            "fatigue_matched": _chrono_fatigue_effect(episodes, cutoff_ms, cfg, kind="matched", intense_min=None, inference=True),
        }
        rep["fatigue_matched"]["replicated"] = _replicated(rep["fatigue_matched"])
        early_returns = [r for r in return_records if r.target_ms < cutoff_ms]
        late_returns = [r for r in return_records if r.target_ms >= cutoff_ms]
        rep["rediscovery_return_after_burst"] = {
            "early": estimate_return_association(early_returns, cfg, inference=True, seed_offset=404) if early_returns else {"supported": False, "effect": None},
            "late": estimate_return_association(late_returns, cfg, inference=True, seed_offset=505) if late_returns else {"supported": False, "effect": None},
        }
        e_assoc = rep["rediscovery_return_after_burst"]["early"]
        l_assoc = rep["rediscovery_return_after_burst"]["late"]
        rep["rediscovery_return_after_burst"]["replicated"] = bool(
            e_assoc.get("supported") and l_assoc.get("supported")
            and e_assoc.get("effect") is not None and l_assoc.get("effect") is not None
            and (e_assoc["effect"] > 0) == (l_assoc["effect"] > 0)
            and e_assoc.get("ci_low") is not None and e_assoc.get("ci_high") is not None
            and l_assoc.get("ci_low") is not None and l_assoc.get("ci_high") is not None
            and (e_assoc["ci_low"] > 0 or e_assoc["ci_high"] < 0)
            and (l_assoc["ci_low"] > 0 or l_assoc["ci_high"] < 0)
        )
    return {
        "plays": len(plays),
        "duration_ms": duration_ms,
        "tracks": len(tracks),
        "observed_start": min((p.local_date for p in plays), default=None).isoformat() if plays else None,
        "observed_end": max((p.local_date for p in plays), default=None).isoformat() if plays else None,
        "discovery": discovery,
        "habit_horizons": horizon_table,
        "bursts": burst_stats,
        "fatigue": {
            "matched": fatigue_matched,
            "typical": fatigue_typical,
            "eligible_weeks": len(episodes),
        },
        "rediscovery": {
            "return_rate": return_stats,
            "burst_association": return_assoc,
            "chronological_change": return_chrono,
        },
        "habits_chronological_change": habit_chrono,
        "chronological_replication": rep,
        "examples": _track_examples(tracks, episodes, return_records, cfg) if examples else [],
    }


def _coverage(events: Sequence[Any], plays: Sequence[PlayRec], cfg: ListeningConfig) -> dict[str, Any]:
    total_ms = sum(int(e.duration_ms) for e in events)
    over24 = [e for e in events if e.duration_ms > DAY_MS]
    def acc(items: Iterable[Any]) -> dict[str, int]:
        rows = list(items)
        return {"events": len(rows), "ms": sum(int(x.duration_ms) for x in rows)}
    local_dates = [ _date_from_local_ms(e.start_ms + e.offset_s * 1000) for e in events ]
    mode_counts = {
        name: acc(e for e in events if (mode_filter(name)(e) if name == "autoplay_off" else
                                        e.autoplay is True if name == "autoplay_on" else
                                        e.shuffle is False if name == "shuffle_off" else
                                        (e.autoplay is False and e.shuffle is False) if name == "strict_manual" else
                                        (e.autoplay is not None and e.shuffle is not None) if name == "known_mode" else True))
        for name in MODE_NAMES
    }
    return {
        "events": len(events),
        "recorded_ms": total_ms,
        "distinct_local_dates": len(set(local_dates)),
        "observed_start": min(local_dates).isoformat() if local_dates else None,
        "observed_end": max(local_dates).isoformat() if local_dates else None,
        "over_24h_events": len(over24),
        "over_24h_ms": sum(int(e.duration_ms) for e in over24),
        "track_known": acc(e for e in events if getattr(e, "track", None) is not None),
        "track_missing": acc(e for e in events if getattr(e, "track", None) is None),
        "artist_unknown": acc(e for e in events if getattr(e, "artist", None) is None),
        "genre_unknown": acc(e for e in events if getattr(e, "genre", None) is None),
        "mode_events": mode_counts,
        "reconstructed_plays": len(plays),
        "reconstructed_plays_known_track": sum(1 for p in plays if p.track is not None),
        "reconstructed_plays_missing_track": sum(1 for p in plays if p.track is None),
        "reconstructed_plays_over_24h": sum(1 for p in plays if p.over_24h),
        "reconstructed_plays_below_threshold": sum(
            1 for p in plays if p.track is not None and p.duration_ms < cfg.min_duration_ms
        ),
    }


def _confirmatory_effects(report: dict[str, Any]) -> list[tuple[str, dict[str, Any]]]:
    primary = report["primary"]
    items: list[tuple[str, dict[str, Any]]] = []
    fatigue = primary["fatigue"]
    for outcome_name, effect in fatigue["matched"]["outcomes"].items():
        items.append((f"fatigue_matched_{outcome_name}", effect))
    for outcome_name, effect in fatigue["typical"]["outcomes"].items():
        items.append((f"fatigue_typical_{outcome_name}", effect))
    items.append(("rediscovery_return_after_burst", primary["rediscovery"]["burst_association"]))
    items.append(("rediscovery_late_minus_early", primary["rediscovery"]["chronological_change"]["late_minus_early"]))
    items.append(("habit_conversion_late_minus_early", primary["habits_chronological_change"]))
    rep = primary.get("chronological_replication", {})
    for half in ("early", "late"):
        for outcome_name in ("next_plays", "persistence"):
            eff = rep.get("fatigue_matched", {}).get(half, {}).get("outcomes", {}).get(outcome_name)
            if eff:
                items.append((f"replication_fatigue_{half}_{outcome_name}", eff))
        eff = rep.get("rediscovery_return_after_burst", {}).get(half)
        if eff:
            items.append((f"replication_rediscovery_{half}", eff))
    return items


def analyze_events(
    events: Iterable[Any],
    cfg: ListeningConfig | None = None,
    *,
    expected_segments: int | None = None,
    expected_recorded_ms: int | None = None,
    run_sensitivity: bool = True,
) -> dict[str, Any]:
    cfg = cfg or ListeningConfig()
    event_list = list(events)
    all_plays = build_plays(event_list)
    activity = build_activity(event_list, cfg.spell_gap_days)
    coverage = _coverage(event_list, all_plays, cfg)
    actual_ms = sum(int(e.duration_ms) for e in event_list)
    reconciliation: dict[str, Any] = {
        "segments_actual": len(event_list),
        "recorded_ms_actual": actual_ms,
    }
    if expected_segments is not None:
        reconciliation.update({
            "segments_expected": expected_segments,
            "segments_match": len(event_list) == expected_segments,
            "segments_delta": len(event_list) - expected_segments,
        })
    if expected_recorded_ms is not None:
        reconciliation.update({
            "recorded_ms_expected": expected_recorded_ms,
            "recorded_ms_match": actual_ms == expected_recorded_ms,
            "recorded_ms_delta": actual_ms - expected_recorded_ms,
        })
    reconciliation["play_duration_conserved"] = sum(p.duration_ms for p in all_plays) == actual_ms

    primary_plays = filter_plays(all_plays, cfg, mode="autoplay_off")
    # Chronological replication splits the analyzed primary population's span,
    # avoiding sparse legacy rows pulling the boundary outside observed data.
    if primary_plays:
        cutoff_ms, cutoff_date = _cutoff_from_dates([p.local_date for p in primary_plays])
    else:
        cutoff_ms, cutoff_date = _cutoff_ms(event_list)
    primary = summarize_population(
        primary_plays, activity, cfg, cutoff_ms, inference=True, replication=True, examples=True
    )
    activity_gaps = [g for g in activity.gaps_ms]
    report: dict[str, Any] = {
        "module": "listening_cycles",
        "schema_version": 1,
        "config": asdict(cfg),
        "rules_summary": [
            "conservative sessions.reconstruct plays; opaque exact song+album track keys; missing tracks excluded",
            "substantial >=60s default; >24h plays excluded primary; autoplay_off primary mode",
            "long activity gaps >7d unobserved; observed opportunity requires full spell coverage and inside activity",
            "first observed is not first ever; left/right censoring counted",
            "matched burst-week comparison stratified on pre/current/maturity/calendar; typical-week secondary",
            "calendar-quarter and observed-maturity controls for rediscovery; cluster bootstrap and permutation",
            "BH across confirmatory family; chronological midpoint replication; no causal or diagnosis claim",
        ],
        "reconciliation": reconciliation,
        "coverage": coverage,
        "activity": {
            "spell_gap_days": cfg.spell_gap_days,
            "spells": len(activity.spell_starts),
            "gap_count_over_spell_gap": len(activity_gaps),
            "gap_total_days": round(sum(activity_gaps) / DAY_MS, 4),
            "gap_max_days": round(max(activity_gaps) / DAY_MS, 4) if activity_gaps else 0.0,
            "gaps_over_24h": sum(1 for g in activity_gaps if g > DAY_MS),
            "gaps_over_7d": sum(1 for g in activity_gaps if g > 7 * DAY_MS),
        },
        "chronological_cutoff": cutoff_date.isoformat(),
        "primary": primary,
    }
    effects = _confirmatory_effects(report)
    p_values = [eff.get("p_value") for _name, eff in effects]
    bh = adjust_pvalues(p_values, "bh")
    by = adjust_pvalues(p_values, "by")
    for (_name, eff), q_bh, q_by in zip(effects, bh, by):
        eff["p_adjusted"] = q_bh
        eff["p_adjusted_by"] = q_by
    report["multiple_testing"] = {
        "method": "bh",
        "by_method": "by",
        "family_size": sum(1 for p in p_values if p is not None),
        "tests": [
            {
                "id": name,
                "p_value": eff.get("p_value"),
                "p_adjusted": eff.get("p_adjusted"),
                "p_adjusted_by": eff.get("p_adjusted_by"),
                "supported": eff.get("supported"),
                "reason": eff.get("reason"),
            }
            for name, eff in effects
        ],
        "failure_cases": [
            {"id": name, "reason": eff.get("reason")}
            for name, eff in effects
            if not eff.get("supported")
        ],
    }

    if run_sensitivity:
        sensitivity: dict[str, Any] = {
            "duration_thresholds": {},
            "spell_gaps": {},
            "over_24h_included": None,
            "modes": {},
            "burst_min_plays": {},
            "intense_min_week_plays": {},
            "rediscovery_days": {},
            "known_attribution_only": None,
        }
        # Duration thresholds (other rules fixed).
        for threshold in sorted(set(cfg.duration_thresholds) | {cfg.min_duration_ms}):
            if threshold == cfg.min_duration_ms:
                pop = primary
            else:
                subset = filter_plays(all_plays, cfg, mode="autoplay_off", min_duration_ms=threshold)
                pop = summarize_population(subset, activity, cfg, cutoff_ms, inference=False, replication=False)
            sensitivity["duration_thresholds"][str(threshold)] = _sensitivity_digest(pop)
        # Spell gaps recompute activity.
        for gap_days in sorted(set(cfg.spell_gap_grid) | {cfg.spell_gap_days}):
            if gap_days == cfg.spell_gap_days:
                pop = primary
            else:
                alt_activity = build_activity(event_list, gap_days)
                pop = summarize_population(primary_plays, alt_activity, cfg, cutoff_ms, inference=False, replication=False)
            sensitivity["spell_gaps"][str(gap_days)] = _sensitivity_digest(pop)
        # Include >24h anomaly instead of excluding.
        subset = filter_plays(all_plays, cfg, mode="autoplay_off", include_over_24h=True)
        pop_over = summarize_population(subset, activity, cfg, cutoff_ms, inference=False, replication=False)
        sensitivity["over_24h_included"] = _sensitivity_digest(pop_over)
        # Unknown attribution: restrict to track plays whose genre and artist
        # are both resolved in the current library/Daily Tracks join.
        attr_subset = filter_plays(all_plays, cfg, mode="autoplay_off", require_known_attribution=True)
        attr_pop = summarize_population(attr_subset, activity, cfg, cutoff_ms, inference=False, replication=False) if attr_subset else {}
        sensitivity["known_attribution_only"] = {"known_genre_artist": _sensitivity_digest(attr_pop)}
        # Mode strata.
        for mode in MODE_NAMES:
            subset = filter_plays(all_plays, cfg, mode=mode)
            pop_mode = summarize_population(subset, activity, cfg, cutoff_ms, inference=False, replication=False) if subset else {}
            sensitivity["modes"][mode] = _sensitivity_digest(pop_mode)
        # Burst definition threshold.
        for minimum in sorted(set(cfg.burst_min_grid) | {cfg.burst_min_plays}):
            if minimum == cfg.burst_min_plays:
                pop = primary
            else:
                tracks = group_tracks(primary_plays)
                episodes, bstats = weekly_episodes(tracks, activity, cfg, burst_min_plays=minimum)
                fatigue = estimate_fatigue(episodes, cfg, kind="matched", inference=False)
                pop = {"plays": len(primary_plays), "tracks": len(tracks), "boss": bstats,
                       "fatigue": {"matched": fatigue}, "bursts_override": bstats}
                # digest handles bursts_override separately below
            if minimum == cfg.burst_min_plays:
                sensitivity["burst_min_plays"][str(minimum)] = _sensitivity_digest(primary)
            else:
                sensitivity["burst_min_plays"][str(minimum)] = {
                    "burst_episodes": pop.get("bursts_override", {}).get("burst_episodes"),
                    "burst_play_share": pop.get("bursts_override", {}).get("burst_play_share"),
                    "fatigue_matched_next_plays": _digest_fatigue(pop["fatigue"]["matched"]),
                }
        # Intense-week threshold.
        tracks = group_tracks(primary_plays)
        episodes, _ = weekly_episodes(tracks, activity, cfg)
        for minimum in sorted(set(cfg.intense_min_grid) | {cfg.intense_min_week_plays}):
            if minimum == cfg.intense_min_week_plays:
                fatigue = primary["fatigue"]["matched"]
            else:
                fatigue = estimate_fatigue(episodes, cfg, kind="matched", intense_min=minimum, inference=False)
            sensitivity["intense_min_week_plays"][str(minimum)] = _digest_fatigue(fatigue)
        # Rediscovery threshold.
        for r_days in sorted(set(cfg.rediscovery_days_grid) | {cfg.rediscovery_days}):
            if r_days == cfg.rediscovery_days:
                ret = primary["rediscovery"]["return_rate"]
            else:
                _, rstats = return_opportunities(tracks, activity, cfg, rediscovery_days=r_days)
                ret = rstats
            sensitivity["rediscovery_days"][str(r_days)] = {
                "eligible": ret.get("eligible"),
                "returns": ret.get("returns"),
                "rate": ret.get("return_rate", {}).get("rate"),
                "ci_low": ret.get("return_rate", {}).get("ci_low"),
                "ci_high": ret.get("return_rate", {}).get("ci_high"),
            }
        report["sensitivity"] = sensitivity
    report["limitations"] = [
        "Single-listener observational export; no control group, randomisation, causal effect or psychological diagnosis.",
        "First observed track play is not first-ever exposure; tracks deleted or edited out of the current library may be missing or ambiguous, and library membership is independent of historical listening.",
        "Long inactivity gaps are treated as unobserved rather than zero repeat/return; spell-gap sensitivity is reported.",
        "Playlist/album/container context and current library membership are not used to infer preference, discovery intent or attribution.",
        "Bootstrap and permutation p-values are approximate, stratified, and depend on observed episode composition; unsupported cells are reported rather than imputed.",
        "Period-level chronological halves can be sparse; non-replication is a failure case rather than evidence of no association.",
        "All estimates describe one observed playback record under evolving client/autoplay behaviour.",
    ]
    return report


def _digest_fatigue(fatigue: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {
        "level_index": fatigue.get("level_index"),
        "level_choice": fatigue.get("level_choice"),
    }
    for outcome_name, eff in (fatigue.get("outcomes") or {}).items():
        out[outcome_name] = {
            "effect": eff.get("effect"),
            "ci_low": eff.get("ci_low"),
            "ci_high": eff.get("ci_high"),
            "p_value": eff.get("p_value"),
            "supported": eff.get("supported"),
            "reason": eff.get("reason"),
            "treated_n": eff.get("treated_n"),
            "comparison_n": eff.get("comparison_n"),
            "treated_coverage": eff.get("treated_coverage"),
        }
    if not out.get("next_plays") and not out.get("persistence"):
        out["supported"] = False
    return out


def _sensitivity_digest(pop: dict[str, Any]) -> dict[str, Any]:
    if not pop:
        return {"plays": 0, "tracks": 0}
    discovery = pop.get("discovery", {})
    fatigue = pop.get("fatigue", {}).get("matched", {})
    bursts = pop.get("bursts", {})
    redis = pop.get("rediscovery", {})
    return {
        "plays": pop.get("plays"),
        "duration_ms": pop.get("duration_ms"),
        "tracks": pop.get("tracks"),
        "discovery_eligible": discovery.get("eligible"),
        "discovery_conversion": discovery.get("conversion", {}).get("rate"),
        "discovery_conversion_ci": [discovery.get("conversion", {}).get("ci_low"), discovery.get("conversion", {}).get("ci_high")],
        "burst_episodes": bursts.get("burst_episodes"),
        "burst_play_share": bursts.get("burst_play_share"),
        "eligible_weeks": pop.get("fatigue", {}).get("eligible_weeks"),
        "fatigue_matched_next_plays": _digest_fatigue(fatigue),
        "return_rate": redis.get("return_rate", {}).get("return_rate", {}).get("rate"),
        "return_eligible": redis.get("return_rate", {}).get("eligible"),
        "return_burst_association": {
            "effect": redis.get("burst_association", {}).get("effect"),
            "supported": redis.get("burst_association", {}).get("supported"),
            "reason": redis.get("burst_association", {}).get("reason"),
        },
    }


# ---------------------------------------------------------------------------
# Rendering and CLI
# ---------------------------------------------------------------------------


def _fmt_pct(value: Any) -> str:
    return common.fmt_pct(value, digits=2, missing="n/a")


def _fmt_num(value: Any, digits: int = 3) -> str:
    return common.fmt_num(value, digits, missing="n/a")


def _fmt_ci(effect: Mapping[str, Any], digits: int = 3) -> str:
    if effect.get("ci_low") is None or effect.get("ci_high") is None:
        return "CI n/a"
    return f"CI [{float(effect['ci_low']):.{digits}f}, {float(effect['ci_high']):.{digits}f}]"


def _effect_line(name: str, effect: Mapping[str, Any], digits: int = 3) -> str:
    status = "supported" if effect.get("supported") else f"unsupported ({effect.get('reason')})"
    return (
        f"- {name}: effect {_fmt_num(effect.get('effect'), digits)} ({_fmt_ci(effect, digits)}), "
        f"p={_fmt_num(effect.get('p_value'), 4)}, q={_fmt_num(effect.get('p_adjusted'), 4)}, "
        f"treated n={effect.get('treated_n')}, comparison n={effect.get('comparison_n')}, "
        f"coverage={_fmt_num(effect.get('treated_coverage'), 2)}, {status}."
    )


def render_markdown(report: dict[str, Any]) -> str:
    cov = report["coverage"]
    rec = report["reconciliation"]
    primary = report["primary"]
    lines: list[str] = [
        "# Private Listening Cycles Report (do not commit)",
        "",
        "Generated locally under ignored `analysis/local/`. Contains aggregate results, period-level boundaries and opaque hashed track examples only; no names, raw identifiers, or individual row dates.",
        "",
        "## Reconciliation and coverage",
        "",
        f"- Events: **{rec['segments_actual']:,}**; recorded ms: **{rec['recorded_ms_actual']:,}**; "
        f"segments match: **{rec.get('segments_match')}**; recorded ms match: **{rec.get('recorded_ms_match')}**; "
        f"play duration conserved: **{rec['play_duration_conserved']}**.",
        f"- Observed period boundaries: {cov.get('observed_start')} to {cov.get('observed_end')} "
        f"({cov.get('distinct_local_dates')} local dates); chronological cutoff: {report['chronological_cutoff']}.",
        f"- Known track events/ms: {cov['track_known']['events']:,} / {cov['track_known']['ms']:,}; "
        f"missing track events/ms: {cov['track_missing']['events']:,} / {cov['track_missing']['ms']:,}.",
        f"- Unknown artist/ms: {cov['artist_unknown']['ms']:,}; unknown genre/ms: {cov['genre_unknown']['ms']:,}.",
        f"- >24h anomaly events/ms: {cov['over_24h_events']:,} / {cov['over_24h_ms']:,}.",
        f"- Reconstructed plays: {cov['reconstructed_plays']:,}; known track: {cov['reconstructed_plays_known_track']:,}; "
        f"missing track: {cov['reconstructed_plays_missing_track']:,}; >24h plays: {cov['reconstructed_plays_over_24h']:,}; "
        f"below threshold: {cov['reconstructed_plays_below_threshold']:,}.",
        f"- Primary mode autoplay_off plays: {primary['plays']:,}; duration ms: {primary['duration_ms']:,}; tracks: {primary['tracks']:,}.",
        "",
        "## Activity spells and observed opportunity",
        "",
        f"- Spells: {report['activity']['spells']}; gaps over spell gap: {report['activity']['gap_count_over_spell_gap']}; "
        f"gap total days: {report['activity']['gap_total_days']}; max gap days: {report['activity']['gap_max_days']}; "
        f"gaps >24h: {report['activity']['gaps_over_24h']}; gaps >7d: {report['activity']['gaps_over_7d']}.",
        f"- Rules: {report['config']}",
        "",
        "## Primary results",
        "",
        "### Track discovery and repeat conversion",
        "",
        f"- Tracks observed: {primary['discovery']['tracks_total']:,}; discoveries with observed opportunity: "
        f"{primary['discovery']['eligible']:,}; left-censored eligible: {primary['discovery']['eligible_left_censored']:,}; "
        f"right-censored excluded: {primary['discovery']['excluded_right_censored']:,}; no opportunity excluded: "
        f"{primary['discovery']['excluded_no_opportunity']:,}.",
        f"- {primary['discovery']['horizon_days']}-day conversion: "
        f"{primary['discovery']['converted']:,}/{primary['discovery']['eligible']:,} = "
        f"{_fmt_pct(primary['discovery']['conversion']['rate'])} ({_fmt_pct(primary['discovery']['conversion']['ci_low'])}, "
        f"{_fmt_pct(primary['discovery']['conversion']['ci_high'])}).",
        "- Horizon sensitivity: " + ", ".join(
            f"{days}d {_fmt_pct(item['rate'])} (n={item['eligible']})"
            for days, item in primary["habit_horizons"].items()
        ) + ".",
    ]
    for q, item in primary["discovery"].get("by_quarter", {}).items():
        lines.append(f"- Discovery cohort {q}: {item['events']}/{item['n']} = {_fmt_pct(item['rate'])}.")
    halves = primary["discovery"].get("chronological_halves", {})
    if halves:
        lines.append(
            f"- Discovery conversion early vs late: {_fmt_pct(halves.get('early', {}).get('rate'))} "
            f"vs {_fmt_pct(halves.get('late', {}).get('rate'))}; "
            + _effect_line("late minus early", primary["habits_chronological_change"], 4)
        )
    lines.extend([
        "",
        "### Repeat bursts",
        "",
        f"- Burst episodes: {primary['bursts']['burst_episodes']:,}; burst plays: {primary['bursts']['burst_plays']:,} / "
        f"{primary['bursts']['plays_total']:,} ({_fmt_pct(primary['bursts']['burst_play_share'])}); tracks with burst: "
        f"{primary['bursts']['tracks_with_burst']:,}.",
        f"- Eligible weekly episodes: {primary['fatigue']['eligible_weeks']:,}; skipped unobserved windows: "
        f"{primary['bursts']['skipped_unobserved_window']:,}; skipped no activity: {primary['bursts']['skipped_no_activity']:,}.",
        "",
        "### Apparent fatigue after intense repeat weeks",
        "",
        f"- Matched baseline level index {primary['fatigue']['matched']['level_index']} "
        f"(coverage {primary['fatigue']['matched']['level_choice']['coverage']}).",
    ])
    for name, eff in primary["fatigue"]["matched"]["outcomes"].items():
        lines.append(_effect_line(f"matched {name}", eff))
    lines.append(
        f"- Typical-week baseline level index {primary['fatigue']['typical']['level_index']} "
        f"(coverage {primary['fatigue']['typical']['level_choice']['coverage']})."
    )
    for name, eff in primary["fatigue"]["typical"]["outcomes"].items():
        lines.append(_effect_line(f"typical {name}", eff))
    rep = primary.get("chronological_replication", {})
    if rep.get("fatigue_matched"):
        for half in ("early", "late"):
            for name, eff in rep["fatigue_matched"].get(half, {}).get("outcomes", {}).items():
                lines.append(_effect_line(f"replication {half} matched {name}", eff))
        lines.append(f"- Fatigue chronological replicated: **{rep['fatigue_matched'].get('replicated')}**.")
    lines.extend([
        "",
        "### Rediscovery after inactivity",
        "",
        f"- Dormancy opportunities: {primary['rediscovery']['return_rate']['eligible']:,}; returns: "
        f"{primary['rediscovery']['return_rate']['returns']:,}; rate "
        f"{_fmt_pct(primary['rediscovery']['return_rate']['return_rate']['rate'])} "
        f"({_fmt_pct(primary['rediscovery']['return_rate']['return_rate']['ci_low'])}, "
        f"{_fmt_pct(primary['rediscovery']['return_rate']['return_rate']['ci_high'])}); excluded unobserved "
        f"{primary['rediscovery']['return_rate']['excluded_unobserved_window']:,}; no activity "
        f"{primary['rediscovery']['return_rate']['excluded_no_activity']:,}.",
        _effect_line("return after burst origin vs other", primary["rediscovery"]["burst_association"]),
        f"- Calendar cohorts: " + ", ".join(
            f"{q}: {item['events']}/{item['n']}={_fmt_pct(item['rate'])}"
            for q, item in primary["rediscovery"]["return_rate"].get("by_quarter", {}).items()
        ) + ".",
        f"- Chronological return early vs late: {_fmt_pct(primary['rediscovery']['chronological_change']['early']['rate'])} "
        f"vs {_fmt_pct(primary['rediscovery']['chronological_change']['late']['rate'])}; "
        + _effect_line("late minus early", primary["rediscovery"]["chronological_change"]["late_minus_early"]),
    ])
    rd = primary.get("chronological_replication", {}).get("rediscovery_return_after_burst", {})
    if rd:
        for half in ("early", "late"):
            eff = rd.get(half, {})
            lines.append(_effect_line(f"replication {half} return after burst", eff))
        lines.append(f"- Rediscovery chronological replicated: **{rd.get('replicated')}**.")
    lines.extend(["", "## Multiple testing", ""])
    for test in report["multiple_testing"]["tests"]:
        lines.append(
            f"- {test['id']}: p={_fmt_num(test['p_value'], 4)}, BH q={_fmt_num(test['p_adjusted'], 4)}, "
            f"BY q={_fmt_num(test['p_adjusted_by'], 4)}, supported={test['supported']}."
        )
    failures = report["multiple_testing"].get("failure_cases", [])
    lines.append(
        "- Unsupported confirmatory failure cases: "
        + (", ".join(f"{item['id']} ({item['reason']})" for item in failures) if failures else "none")
        + "."
    )
    lines.extend(["", "## Sensitivity analyses (exploratory, unadjusted)", ""])
    sens = report.get("sensitivity", {})
    for group_name, group in sens.items():
        lines.append(f"### {group_name}")
        for key, value in group.items():
            if group_name == "modes":
                lines.append(
                    f"- {key}: plays {value.get('plays')}, tracks {value.get('tracks')}, "
                    f"conversion {_fmt_pct(value.get('discovery_conversion'))} (n={value.get('discovery_eligible')}), "
                    f"burst episodes {value.get('burst_episodes')}, return {_fmt_pct(value.get('return_rate'))} "
                    f"(n={value.get('return_eligible')})."
                )
            elif group_name == "duration_thresholds":
                fm = value.get("fatigue_matched_next_plays", {})
                lines.append(
                    f"- {key}: plays {value.get('plays')}, tracks {value.get('tracks')}, conversion "
                    f"{_fmt_pct(value.get('discovery_conversion'))}, fatigue {_fmt_num(fm.get('next_plays', {}).get('effect'))}, "
                    f"return {_fmt_pct(value.get('return_rate'))}."
                )
            elif group_name == "spell_gaps":
                lines.append(
                    f"- {key}: plays {value.get('plays')}, conversion {_fmt_pct(value.get('discovery_conversion'))} "
                    f"(n={value.get('discovery_eligible')}), return {_fmt_pct(value.get('return_rate'))} "
                    f"(n={value.get('return_eligible')})."
                )
            elif group_name == "known_attribution_only":
                fm = value.get("fatigue_matched_next_plays", {})
                lines.append(
                    f"- {key}: plays {value.get('plays')}, tracks {value.get('tracks')}, conversion "
                    f"{_fmt_pct(value.get('discovery_conversion'))} (n={value.get('discovery_eligible')}), "
                    f"fatigue next plays {_fmt_num(fm.get('next_plays', {}).get('effect'))}, "
                    f"return {_fmt_pct(value.get('return_rate'))} (n={value.get('return_eligible')})."
                )
            else:
                lines.append(f"- {key}: {json.dumps(value, sort_keys=True)}")
        lines.append("")
    lines.extend(["## Private opaque track examples", ""])
    for example in primary.get("examples", []):
        lines.append(
            f"- {example['track_key_prefix']}: {example['label']}, plays {example['observed_plays']}, "
            f"weeks {example['observed_weeks']}, span {example['active_month_span_bucket']}, "
            f"bursts {example['burst_episodes']}, eligible weeks {example['eligible_weekly_episodes']}, "
            f"intense weeks {example['intense_weeks']}, dormancy opps {example['dormancy_opportunities']}, "
            f"returns {example['dormancy_returns']}."
        )
    lines.extend(["", "## Limitations", ""])
    for item in report.get("limitations", []):
        lines.append(f"- {item}")
    lines.append("")
    return "\n".join(lines)


def format_summary(report: dict[str, Any]) -> str:
    rec = report["reconciliation"]
    cov = report["coverage"]
    primary = report["primary"]
    fatigue = primary["fatigue"]["matched"]["outcomes"]
    ret = primary["rediscovery"]["return_rate"]
    return "\n".join([
        f"listening_cycles: events={rec['segments_actual']} recorded_ms={rec['recorded_ms_actual']} "
        f"segments_match={rec.get('segments_match')} ms_match={rec.get('recorded_ms_match')} "
        f"conserved={rec['play_duration_conserved']}",
        f"coverage: known_track={cov['track_known']['events']} missing_track={cov['track_missing']['events']} "
        f"over24={cov['over_24h_events']} modes={ {k: v['events'] for k, v in cov['mode_events'].items()} }",
        f"primary: plays={primary['plays']} tracks={primary['tracks']} "
        f"discovery_eligible={primary['discovery']['eligible']} conversion={primary['discovery']['conversion']['rate']} "
        f"burst_episodes={primary['bursts']['burst_episodes']} burst_play_share={primary['bursts']['burst_play_share']}",
        f"fatigue_matched: weeks={primary['fatigue']['eligible_weeks']} "
        f"next_plays={fatigue.get('next_plays', {}).get('effect')} "
        f"next_plays_supported={fatigue.get('next_plays', {}).get('supported')} "
        f"persistence={fatigue.get('persistence', {}).get('effect')} "
        f"replicated={primary.get('chronological_replication', {}).get('fatigue_matched', {}).get('replicated')}",
        f"rediscovery: eligible={ret['eligible']} returns={ret['returns']} rate={ret['return_rate']['rate']} "
        f"burst_assoc={primary['rediscovery']['burst_association'].get('effect')} "
        f"burst_assoc_supported={primary['rediscovery']['burst_association'].get('supported')}",
        f"multiple_testing: family={report['multiple_testing']['family_size']} method={report['multiple_testing']['method']}",
    ])


def write_reports(report: dict[str, Any], out_dir: str | os.PathLike[str] = DEFAULT_OUT_DIR) -> tuple[Path, Path]:
    directory = Path(out_dir)
    json_path = directory / f"{REPORT_STEM}.json"
    md_path = directory / f"{REPORT_STEM}.md"
    private_io.write_json_atomic(
        json_path,
        report,
        sort_keys=True,
        ensure_ascii=True,
        allow_nan=False,
    )
    private_io.write_text_atomic(md_path, render_markdown(report))
    return md_path, json_path


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Observed listening cycles (offline, aggregate stdout).")
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--out-dir", default=DEFAULT_OUT_DIR)
    args = parser.parse_args(argv)
    try:
        event_list = events_module.load_events(Path(args.input))
        report = analyze_events(
            event_list,
            ListeningConfig(),
            expected_segments=EXPECTED_SEGMENTS,
            expected_recorded_ms=EXPECTED_RECORDED_MS,
            run_sensitivity=True,
        )
        md_path, json_path = write_reports(report, args.out_dir)
    except (ListeningCyclesError, events_module.EventsError, ValueError, OSError) as exc:
        print(f"listening_cycles: error: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2
    print(format_summary(report))
    print(f"reports: {md_path} {json_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
