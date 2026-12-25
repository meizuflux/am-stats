#!/usr/bin/env python3
"""Independent listening-era scan using rolling windows and Jensen-Shannon divergence.

This is an exploratory, associational, offline analysis of one local export. It
does not read raw CSVs and does not use current library membership as history.
It consumes the shared Event table (``events.load_events``) and conservative
reconstructed Plays (``sessions.reconstruct``).

Pre-specified rules (frozen before looking at real outcomes)
-------------------------------------------------------------
Primary population:
* reconstructed plays from the shared defaults (30 min session gap, 30 s
  stitch), excluding mixed-flag/mixed-metadata plays and plays containing any
  segment longer than 24 h;
* playback mode fixed to ``AUTO_OFF`` (autoplay is False; shuffle may be
  True/False/None). Alternative modes are descriptive sensitivity strata only.
* local start time = first segment start + recorded offset; ISO weeks start
  Monday. Local dates/weeks are never inferred from UTC or a timezone database.
* exposure unit = reconstructed play count (recorded-duration sum is a
  sensitivity weight). Genre/artist unknown is an explicit category in the
  primary share distribution, so the denominator is all eligible plays.

Weekly coverage and gaps:
* an ISO week is active when it has at least 5 eligible primary plays;
* active weeks belong to the same coverage run when their Monday starts are at
  most 3 weeks apart (allowing at most 2 consecutive zero-play calendar weeks
  inside a run, which are carried as zero-count weeks in windows). A gap of
  more than 3 weeks between active weeks is treated as unobserved and splits
  runs, so rolling windows never bridge a long gap and plays across it are not
  treated as a transition;
* both adjacent W-week calendar windows must contain at least 40 eligible plays.

Divergence and scan:
* compared distributions are artist shares and genre shares; primary effect is
  Jensen-Shannon divergence in bits, base 2, in [0, 1];
* primary rolling width W = 8 weeks; width sensitivity W = 4 and 13 weeks;
* practical threshold JSD >= 0.02 bits;
* the durable scan statistic at a boundary is the larger of the artist/genre
  minimum of (pre-vs-post1 JSD, pre-vs-post2 JSD), requiring post2 coverage;
  a boundary is scan-significant when this statistic reaches the threshold and
  its scan-wide p <= 0.05, where the null is 399 blocked permutations (circular
  block shuffle of whole weeks within each coverage run, block = max(1, W // 4)
  weeks, same permutation for artist and genre) and p compares the observed
  statistic with the null distribution of the scan maximum over all boundaries
  and both dimensions. A parallel adjacent-window scan over the same blocked
  permutations identifies brief spikes/transient divergences. These controls
  cover the scan family-wise error rate. BH q-values over all tested boundaries
  are also reported; they do not replace the scan-wide p.
* persistent/durable transition: in at least one dimension meeting the 0.02
  threshold, pre-vs-post2 JSD >= 0.02, pre-vs-post2 >= 0.5 * pre-vs-post1, and
  post1-vs-post2 <= 0.5 * pre-vs-post1, where post2 is the next non-overlapping
  W-week window. A boundary immediately after a brief spike is a reversal, not
  a durable new era: if pre2 (the W weeks before pre) is available and
  pre2-vs-pre JSD >= 0.02 while pre2-vs-post1 JSD < 0.02 in that dimension, the
  boundary is marked as a reversal and is not durable. Insufficient post2 or
  pre2 coverage is reported as unverified. Significant boundaries within less
  than W weeks in the same run are clustered; the peak-JSD boundary represents
  the cluster.
* candidate timing stability is reported as peak week, neighbouring boundaries
  at >= 0.8 * peak, cross-width peak alignment, and block-bootstrap intervals.

Private reports go under ignored ``analysis/local/era_check.md`` and
``analysis/local/era_check.json``. Stdout contains aggregate counts only.

Run from the repository root:
    uv run --project analysis python -m amstats.validation.era_check
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable, Sequence

_THIS_DIR = Path(__file__).resolve().parents[2]
from amstats.storage import private_io  # noqa: E402
from amstats.ingestion import events as events_module  # noqa: E402
from amstats.metrics import sessions as sessions_module  # noqa: E402
from amstats.common import EXPECTED_RECORDED_MS, EXPECTED_SEGMENTS  # noqa: E402

DAY_MS = 86_400_000
WEEK_DAYS = 7

MIN_WEEK_PLAYS = 5
MIN_WINDOW_PLAYS = 40
MIN_JSD = 0.02
PRIMARY_WIDTH = 8
WIDTHS = (4, 8, 13)
PERMUTATIONS = 399
ALPHA = 0.05
SEED = 20240101
BOOTSTRAPS = 199
RAREFY_DRAWS = 99
DRIVER_LIMIT = 5

UNKNOWN_ARTIST = "artist_unknown"
UNKNOWN_GENRE = "genre_unknown"


class EraCheckError(Exception):
    """Privacy-safe expected error."""


@dataclass(frozen=True)
class PlayFacts:
    week_start: date
    iso_week: str
    local_date: str
    autoplay: bool | None
    shuffle: bool | None
    mixed: bool
    over24h: bool
    crossfade: bool
    duration_ms: int
    artist: str | None
    genre: str | None


@dataclass(frozen=True)
class WeekRecord:
    week_start: date
    iso_week: str
    play_count: int
    weight: int
    artist: dict[str, int]
    genre: dict[str, int]


@dataclass(frozen=True)
class SensitivityConfig:
    name: str
    mode: str
    exclude_over24h: bool = True
    weight_mode: str = "count"
    include_unknown: bool = True
    crossfade: str = "include"


SENSITIVITY_CONFIGS = (
    SensitivityConfig("primary", "AUTO_OFF"),
    SensitivityConfig("include_over_24h", "AUTO_OFF", exclude_over24h=False),
    SensitivityConfig("duration_recorded", "AUTO_OFF", weight_mode="duration"),
    SensitivityConfig("exclude_crossfade", "AUTO_OFF", crossfade="exclude"),
    SensitivityConfig("known_only", "AUTO_OFF", include_unknown=False),
    SensitivityConfig("mode_shuffle_off", "SHUFFLE_OFF"),
    SensitivityConfig("mode_manual_strict", "MANUAL_STRICT"),
    SensitivityConfig("mode_both_on", "BOTH_ON"),
    SensitivityConfig("mode_all_known", "ALL_KNOWN_MODE"),
    SensitivityConfig("mode_unknown", "UNKNOWN_MODE"),
)


def _iso_week(d: date) -> tuple[date, str]:
    cal = d.isocalendar()
    monday = d - timedelta(days=d.weekday())
    return monday, f"{cal.year}-W{cal.week:02d}"


def _local_datetime(start_ms: int, offset_s: int) -> datetime:
    return datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(
        milliseconds=start_ms + offset_s * 1000
    )


def extract_play_facts(plays: Iterable[Any]) -> list[PlayFacts]:
    """Map reconstructed plays to aggregate-safe analysis facts."""
    facts: list[PlayFacts] = []
    for play in plays:
        segments = tuple(play.segments)
        first = segments[0]
        local_dt = _local_datetime(first.start_ms, first.offset_s)
        local_date = local_dt.date()
        week_start, iso_week = _iso_week(local_date)
        flags = {(seg.shuffle, seg.autoplay) for seg in segments}
        artists = {seg.artist for seg in segments}
        genres = {seg.genre for seg in segments}
        mixed = len(flags) > 1 or len(artists) > 1 or len(genres) > 1
        first_flag = next(iter(flags)) if len(flags) == 1 else (None, None)
        shuffle, autoplay = first_flag
        facts.append(
            PlayFacts(
                week_start=week_start,
                iso_week=iso_week,
                local_date=local_date.isoformat(),
                autoplay=autoplay,
                shuffle=shuffle,
                mixed=mixed,
                over24h=any(int(seg.duration_ms) > DAY_MS for seg in segments),
                crossfade=any(bool(seg.crossfade) for seg in segments),
                duration_ms=sum(int(seg.duration_ms) for seg in segments),
                artist=first.artist,
                genre=first.genre,
            )
        )
    return facts


def mode_included(fact: PlayFacts, mode: str) -> bool:
    if fact.mixed:
        return False
    if mode == "AUTO_OFF":
        return fact.autoplay is False
    if mode == "SHUFFLE_OFF":
        return fact.shuffle is False
    if mode == "MANUAL_STRICT":
        return fact.autoplay is False and fact.shuffle is False
    if mode == "BOTH_ON":
        return fact.autoplay is True and fact.shuffle is True
    if mode == "ALL_KNOWN_MODE":
        return fact.autoplay is not None and fact.shuffle is not None
    if mode == "UNKNOWN_MODE":
        return fact.autoplay is None or fact.shuffle is None
    raise ValueError(f"unknown mode {mode}")


def build_week_records(
    facts: Sequence[PlayFacts],
    config: SensitivityConfig = SENSITIVITY_CONFIGS[0],
) -> list[WeekRecord]:
    """Aggregate eligible plays by local ISO week for one sensitivity config."""
    grouped: dict[date, dict[str, Any]] = {}
    for fact in facts:
        if not mode_included(fact, config.mode):
            continue
        if config.exclude_over24h and fact.over24h:
            continue
        if config.crossfade == "exclude" and fact.crossfade:
            continue
        weight = fact.duration_ms if config.weight_mode == "duration" else 1
        bucket = grouped.setdefault(
            fact.week_start,
            {
                "iso": fact.iso_week,
                "plays": 0,
                "weight": 0,
                "artist": Counter(),
                "genre": Counter(),
            },
        )
        bucket["plays"] += 1
        bucket["weight"] += weight
        if config.include_unknown or fact.artist is not None:
            key = fact.artist if fact.artist is not None else UNKNOWN_ARTIST
            bucket["artist"][key] += weight
        if config.include_unknown or fact.genre is not None:
            key = fact.genre if fact.genre is not None else UNKNOWN_GENRE
            bucket["genre"][key] += weight
    records = [
        WeekRecord(
            week_start=week_start,
            iso_week=item["iso"],
            play_count=item["plays"],
            weight=item["weight"],
            artist=dict(item["artist"]),
            genre=dict(item["genre"]),
        )
        for week_start, item in sorted(grouped.items())
    ]
    return records


def _sum_field(weeks: Sequence[WeekRecord], field: str) -> dict[str, int]:
    total: Counter[str] = Counter()
    for week in weeks:
        total.update(getattr(week, field))
    return dict(total)


def js_divergence(counts_a: dict[str, Any], counts_b: dict[str, Any]) -> float:
    """Jensen-Shannon divergence in bits between two count/weight vectors."""
    total_a = float(sum(counts_a.values()))
    total_b = float(sum(counts_b.values()))
    if total_a <= 0.0 and total_b <= 0.0:
        return 0.0
    if total_a <= 0.0 or total_b <= 0.0:
        return 1.0
    inv_a = 1.0 / total_a
    inv_b = 1.0 / total_b
    value = 0.0
    for key, raw in counts_a.items():
        p = raw * inv_a
        if p <= 0.0:
            continue
        q = counts_b.get(key, 0) * inv_b
        m = 0.5 * (p + q)
        value += 0.5 * p * math.log2(p / m)
        if q > 0.0:
            value += 0.5 * q * math.log2(q / m)
    for key, raw in counts_b.items():
        if key in counts_a:
            continue
        q = raw * inv_b
        if q <= 0.0:
            continue
        m = 0.5 * q
        value += 0.5 * q * math.log2(q / m)
    if value < 0.0:
        return 0.0
    if value > 1.0:
        return 1.0
    return value


def js_contributions(
    counts_a: dict[str, Any], counts_b: dict[str, Any]
) -> dict[str, float]:
    """Per-category contributions to JSD bits (non-negative, sum to JSD)."""
    total_a = float(sum(counts_a.values()))
    total_b = float(sum(counts_b.values()))
    if total_a <= 0.0 or total_b <= 0.0:
        return {}
    out: dict[str, float] = {}
    keys = set(counts_a) | set(counts_b)
    for key in keys:
        p = counts_a.get(key, 0) / total_a
        q = counts_b.get(key, 0) / total_b
        m = 0.5 * (p + q)
        term = 0.0
        if p > 0.0:
            term += 0.5 * p * math.log2(p / m)
        if q > 0.0:
            term += 0.5 * q * math.log2(q / m)
        out[key] = max(0.0, term)
    return out


def _empty_week(monday: date) -> WeekRecord:
    return WeekRecord(
        week_start=monday,
        iso_week=_iso_week(monday)[1],
        play_count=0,
        weight=0,
        artist={},
        genre={},
    )


def build_runs(
    records: Sequence[WeekRecord],
    min_week_plays: int = MIN_WEEK_PLAYS,
    max_gap_weeks: int = 3,
) -> list[list[WeekRecord]]:
    """Coverage runs; long (> max_gap_weeks) gaps split, short gaps are zero weeks."""
    observed = sorted(
        (r for r in records if r.play_count >= min_week_plays),
        key=lambda r: r.week_start,
    )
    runs: list[list[WeekRecord]] = []
    for record in observed:
        if not runs:
            runs.append([record])
            continue
        last = runs[-1][-1]
        diff_weeks = (record.week_start - last.week_start).days // WEEK_DAYS
        if diff_weeks <= max_gap_weeks:
            for step in range(1, diff_weeks):
                runs[-1].append(
                    _empty_week(last.week_start + timedelta(days=WEEK_DAYS * step))
                )
            runs[-1].append(record)
        else:
            runs.append([record])
    return runs


def _observe_scan(
    runs: Sequence[Sequence[WeekRecord]],
    width: int,
    min_window_plays: int = MIN_WINDOW_PLAYS,
) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    for run_id, run in enumerate(runs):
        n = len(run)
        if n < 2 * width:
            continue
        for i in range(width, n - width + 1):
            pre = run[i - width : i]
            post = run[i : i + width]
            pre_plays = sum(w.play_count for w in pre)
            post_plays = sum(w.play_count for w in post)
            if pre_plays < min_window_plays or post_plays < min_window_plays:
                continue
            pre_a = _sum_field(pre, "artist")
            post_a = _sum_field(post, "artist")
            pre_g = _sum_field(pre, "genre")
            post_g = _sum_field(post, "genre")
            ja = js_divergence(pre_a, post_a)
            jg = js_divergence(pre_g, post_g)
            item: dict[str, Any] = {
                "run_id": run_id,
                "boundary_index": i,
                "boundary_week": run[i].week_start,
                "boundary_iso": run[i].iso_week,
                "jsd_artist": ja,
                "jsd_genre": jg,
                "max_jsd": max(ja, jg),
                "durable_stat_artist": 0.0,
                "durable_stat_genre": 0.0,
                "durable_stat": 0.0,
                "pre_plays": pre_plays,
                "post_plays": post_plays,
                "pre_weight": sum(w.weight for w in pre),
                "post_weight": sum(w.weight for w in post),
                "pre2_available": False,
                "jsd_artist_pre2_pre": None,
                "jsd_genre_pre2_pre": None,
                "jsd_artist_pre2_post1": None,
                "jsd_genre_pre2_post1": None,
                "post2_available": False,
                "post2_plays": 0,
                "jsd_artist_pre_post2": None,
                "jsd_genre_pre_post2": None,
                "jsd_artist_post1_post2": None,
                "jsd_genre_post1_post2": None,
                "_pre_weeks": list(pre),
                "_post_weeks": list(post),
                "_pre_artist": pre_a,
                "_post_artist": post_a,
                "_pre_genre": pre_g,
                "_post_genre": post_g,
            }
            if i - 2 * width >= 0:
                pre2 = run[i - 2 * width : i - width]
                if sum(w.play_count for w in pre2) >= min_window_plays:
                    pre2_a = _sum_field(pre2, "artist")
                    pre2_g = _sum_field(pre2, "genre")
                    item.update(
                        {
                            "pre2_available": True,
                            "jsd_artist_pre2_pre": js_divergence(pre2_a, pre_a),
                            "jsd_genre_pre2_pre": js_divergence(pre2_g, pre_g),
                            "jsd_artist_pre2_post1": js_divergence(pre2_a, post_a),
                            "jsd_genre_pre2_post1": js_divergence(pre2_g, post_g),
                        }
                    )
            if i + 2 * width <= n:
                post2 = run[i + width : i + 2 * width]
                post2_plays = sum(w.play_count for w in post2)
                if post2_plays >= min_window_plays:
                    post2_a = _sum_field(post2, "artist")
                    post2_g = _sum_field(post2, "genre")
                    ja2 = js_divergence(pre_a, post2_a)
                    jg2 = js_divergence(pre_g, post2_g)
                    item.update(
                        {
                            "post2_available": True,
                            "post2_plays": post2_plays,
                            "jsd_artist_pre_post2": ja2,
                            "jsd_genre_pre_post2": jg2,
                            "jsd_artist_post1_post2": js_divergence(post_a, post2_a),
                            "jsd_genre_post1_post2": js_divergence(post_g, post2_g),
                            "durable_stat_artist": min(ja, ja2),
                            "durable_stat_genre": min(jg, jg2),
                            "durable_stat": max(min(ja, ja2), min(jg, jg2)),
                            "_post2_weeks": list(post2),
                        }
                    )
            results.append(item)
    return results


def _persistent(
    pre1: float,
    pre2: float | None,
    post12: float | None,
    available: bool,
    min_jsd: float,
) -> bool:
    if not available or pre2 is None or post12 is None:
        return False
    if pre1 < min_jsd or pre2 < min_jsd:
        return False
    if pre2 < 0.5 * pre1:
        return False
    if post12 > 0.5 * pre1:
        return False
    return True


def _block_permute(
    items: Sequence[WeekRecord], block_len: int, rng: random.Random
) -> list[WeekRecord]:
    n = len(items)
    if n <= 2:
        return list(items)
    offset = rng.randrange(n)
    rotated = list(items[offset:]) + list(items[:offset])
    blocks = [rotated[j : j + block_len] for j in range(0, n, block_len)]
    rng.shuffle(blocks)
    out = [week for block in blocks for week in block]
    return out


def _window_update(
    target: dict[str, int], source: dict[str, int], sign: int
) -> None:
    for key, value in source.items():
        new_value = target.get(key, 0) + sign * value
        if new_value:
            target[key] = new_value
        else:
            target.pop(key, None)


def _max_field_sliding(
    run: Sequence[WeekRecord],
    width: int,
    field: str,
    min_window_plays: int,
) -> float:
    n = len(run)
    if n < 2 * width:
        return 0.0
    left = _sum_field(run[:width], field)
    right = _sum_field(run[width : 2 * width], field)
    left_plays = sum(w.play_count for w in run[:width])
    right_plays = sum(w.play_count for w in run[width : 2 * width])
    best = 0.0
    last = n - width
    for i in range(width, last + 1):
        if left_plays >= min_window_plays and right_plays >= min_window_plays:
            value = js_divergence(left, right)
            if value > best:
                best = value
        if i == last:
            break
        old_left = run[i - width]
        new_left = run[i]
        old_right = run[i]
        new_right = run[i + width]
        _window_update(left, getattr(old_left, field), -1)
        _window_update(left, getattr(new_left, field), 1)
        _window_update(right, getattr(old_right, field), -1)
        _window_update(right, getattr(new_right, field), 1)
        left_plays += new_left.play_count - old_left.play_count
        right_plays += new_right.play_count - old_right.play_count
    return best


def _max_persistent_field_sliding(
    run: Sequence[WeekRecord],
    width: int,
    field: str,
    min_window_plays: int,
) -> float:
    """Max over boundaries of min(JSD(pre,post1), JSD(pre,post2))."""
    n = len(run)
    if n < 3 * width:
        return 0.0
    left = _sum_field(run[:width], field)
    mid = _sum_field(run[width : 2 * width], field)
    right = _sum_field(run[2 * width : 3 * width], field)
    left_plays = sum(w.play_count for w in run[:width])
    mid_plays = sum(w.play_count for w in run[width : 2 * width])
    right_plays = sum(w.play_count for w in run[2 * width : 3 * width])
    best = 0.0
    last = n - 2 * width
    for i in range(width, last + 1):
        if (
            left_plays >= min_window_plays
            and mid_plays >= min_window_plays
            and right_plays >= min_window_plays
        ):
            value = min(
                js_divergence(left, mid),
                js_divergence(left, right),
            )
            if value > best:
                best = value
        if i == last:
            break
        old_left, new_left = run[i - width], run[i]
        old_mid, new_mid = run[i], run[i + width]
        old_right, new_right = run[i + width], run[i + 2 * width]
        _window_update(left, getattr(old_left, field), -1)
        _window_update(left, getattr(new_left, field), 1)
        _window_update(mid, getattr(old_mid, field), -1)
        _window_update(mid, getattr(new_mid, field), 1)
        _window_update(right, getattr(old_right, field), -1)
        _window_update(right, getattr(new_right, field), 1)
        left_plays += new_left.play_count - old_left.play_count
        mid_plays += new_mid.play_count - old_mid.play_count
        right_plays += new_right.play_count - old_right.play_count
    return best


def permutation_null_maxima(
    runs: Sequence[Sequence[WeekRecord]],
    width: int,
    n_perm: int,
    seed: int,
    min_window_plays: int = MIN_WINDOW_PLAYS,
) -> tuple[list[float], list[float]]:
    """Null scan maxima for adjacent and persistent statistics."""
    rng = random.Random(seed)
    block_len = max(1, width // 4)
    null_adjacent: list[float] = []
    null_persistent: list[float] = []
    for _ in range(n_perm):
        worst_adj = 0.0
        worst_persist = 0.0
        for run in runs:
            if len(run) < 2 * width:
                continue
            order = _block_permute(run, block_len, rng)
            for field in ("artist", "genre"):
                adj = _max_field_sliding(order, width, field, min_window_plays)
                if adj > worst_adj:
                    worst_adj = adj
                persist = _max_persistent_field_sliding(
                    order, width, field, min_window_plays
                )
                if persist > worst_persist:
                    worst_persist = persist
        null_adjacent.append(worst_adj)
        null_persistent.append(worst_persist)
    return null_adjacent, null_persistent


def _bh_qvalues(pvalues: Sequence[float]) -> list[float]:
    n = len(pvalues)
    if n == 0:
        return []
    order = sorted(range(n), key=lambda idx: pvalues[idx])
    q = [1.0] * n
    running = 1.0
    for rank in range(n, 0, -1):
        idx = order[rank - 1]
        running = min(running, pvalues[idx] * n / rank)
        q[idx] = min(1.0, running)
    return q


def scan_width(
    records: Sequence[WeekRecord],
    width: int,
    n_perm: int,
    seed: int,
    min_week_plays: int = MIN_WEEK_PLAYS,
    min_window_plays: int = MIN_WINDOW_PLAYS,
    min_jsd: float = MIN_JSD,
) -> dict[str, Any]:
    """Observed scan plus blocked-permutation scan-wide control for one width."""
    runs = build_runs(records, min_week_plays=min_week_plays)
    boundaries = _observe_scan(runs, width, min_window_plays=min_window_plays)
    null_adjacent, null_persistent = permutation_null_maxima(
        runs, width, n_perm=n_perm, seed=seed + width * 101,
        min_window_plays=min_window_plays,
    )
    null_max = null_persistent
    null_adj_sorted = sorted(null_adjacent)
    null_persist_sorted = sorted(null_persistent)
    n_null = len(null_persist_sorted)

    def tail_p(observed: float, sorted_null: list[float]) -> float:
        lo, hi = 0, len(sorted_null)
        while lo < hi:
            mid = (lo + hi) // 2
            if sorted_null[mid] < observed:
                lo = mid + 1
            else:
                hi = mid
        exceed = len(sorted_null) - lo
        return (1.0 + exceed) / (len(sorted_null) + 1.0)

    pvalues: list[float] = []
    for item in boundaries:
        p_persist = tail_p(item["durable_stat"], null_persist_sorted)
        p_adjacent = tail_p(item["max_jsd"], null_adj_sorted)
        item["p_scan"] = p_persist
        item["p_scan_adjacent"] = p_adjacent
        pvalues.append(p_persist)
    qvalues = _bh_qvalues(pvalues)
    for item, q in zip(boundaries, qvalues):
        item["q_bh"] = q
        item["significant"] = (
            item["durable_stat"] >= min_jsd and item["p_scan"] <= ALPHA
        )
        item["transient_significant"] = (
            item["max_jsd"] >= min_jsd and item["p_scan_adjacent"] <= ALPHA
        )
        item["persistent_artist"] = _persistent(
            item["jsd_artist"],
            item["jsd_artist_pre_post2"],
            item["jsd_artist_post1_post2"],
            item["post2_available"],
            min_jsd,
        )
        item["persistent_genre"] = _persistent(
            item["jsd_genre"],
            item["jsd_genre_pre_post2"],
            item["jsd_genre_post1_post2"],
            item["post2_available"],
            min_jsd,
        )
        item["reversal_artist"] = bool(
            item["pre2_available"]
            and item["jsd_artist_pre2_pre"] is not None
            and item["jsd_artist_pre2_pre"] >= min_jsd
            and item["jsd_artist_pre2_post1"] is not None
            and item["jsd_artist_pre2_post1"] < min_jsd
        )
        item["reversal_genre"] = bool(
            item["pre2_available"]
            and item["jsd_genre_pre2_pre"] is not None
            and item["jsd_genre_pre2_pre"] >= min_jsd
            and item["jsd_genre_pre2_post1"] is not None
            and item["jsd_genre_pre2_post1"] < min_jsd
        )
        durable_artist = (
            item["durable_stat_artist"] >= min_jsd
            and item["jsd_artist"] >= min_jsd
            and item["persistent_artist"]
            and not item["reversal_artist"]
        )
        durable_genre = (
            item["durable_stat_genre"] >= min_jsd
            and item["jsd_genre"] >= min_jsd
            and item["persistent_genre"]
            and not item["reversal_genre"]
        )
        item["durable"] = item["significant"] and (durable_artist or durable_genre)
    return {
        "width": width,
        "records": len(records),
        "runs": [[w.week_start for w in run] for run in runs],
        "n_runs": len(runs),
        "boundaries": boundaries,
        "null_max": null_max,
        "null_max_adjacent": null_adjacent,
        "null_max_median": null_persist_sorted[n_null // 2] if n_null else 0.0,
        "null_max_q95": null_persist_sorted[int(0.95 * (n_null - 1))] if n_null else 0.0,
        "null_max_adjacent_q95": null_adj_sorted[int(0.95 * (n_null - 1))] if n_null else 0.0,
        "min_week_plays": min_week_plays,
        "min_window_plays": min_window_plays,
        "min_jsd": min_jsd,
    }


def cluster_candidates(scan: dict[str, Any]) -> list[dict[str, Any]]:
    """Cluster adjacent significant boundaries; peak JSD represents each."""
    width = int(scan["width"])
    significant = [
        b for b in scan["boundaries"]
        if b["significant"] or b.get("transient_significant")
    ]
    significant.sort(key=lambda b: (b["boundary_week"], b["run_id"]))
    clusters: list[list[dict[str, Any]]] = []
    for item in significant:
        if (
            clusters
            and clusters[-1][-1]["run_id"] == item["run_id"]
            and (item["boundary_week"] - clusters[-1][-1]["boundary_week"]).days
            < width * WEEK_DAYS
        ):
            clusters[-1].append(item)
        else:
            clusters.append([item])
    out: list[dict[str, Any]] = []
    for members in clusters:
        peak = max(members, key=lambda b: (b["max_jsd"], -b["boundary_week"].toordinal()))
        out.append(
            {
                "peak": peak,
                "members": members,
                "durable": bool(peak["durable"]),
                "transient": bool(peak.get("transient_significant")),
                "classification": (
                    "durable" if peak["durable"] else
                    ("brief_spike_or_transient" if peak.get("transient_significant")
                     else "unstable_or_unverified")
                ),
            }
        )
    return out


def _block_resample(
    weeks: Sequence[WeekRecord], block_len: int, rng: random.Random
) -> list[WeekRecord]:
    n = len(weeks)
    if n == 0:
        return []
    out: list[WeekRecord] = []
    while len(out) < n:
        start = rng.randrange(n)
        for step in range(block_len):
            out.append(weeks[(start + step) % n])
            if len(out) == n:
                break
    return out


def bootstrap_jsd_ci(
    pre_weeks: Sequence[WeekRecord],
    post_weeks: Sequence[WeekRecord],
    n_boot: int = BOOTSTRAPS,
    seed: int = SEED,
    block_len: int = 4,
) -> dict[str, list[float]]:
    rng = random.Random(seed)
    vals_a: list[float] = []
    vals_g: list[float] = []
    vals_m: list[float] = []
    for _ in range(n_boot):
        pre = _block_resample(pre_weeks, block_len, rng)
        post = _block_resample(post_weeks, block_len, rng)
        ja = js_divergence(_sum_field(pre, "artist"), _sum_field(post, "artist"))
        jg = js_divergence(_sum_field(pre, "genre"), _sum_field(post, "genre"))
        vals_a.append(ja)
        vals_g.append(jg)
        vals_m.append(max(ja, jg))

    def interval(values: list[float]) -> list[float]:
        ordered = sorted(values)
        if not ordered:
            return [0.0, 0.0]
        lo = ordered[int(0.025 * (len(ordered) - 1))]
        hi = ordered[int(math.ceil(0.975 * (len(ordered) - 1)))]
        return [round(lo, 6), round(hi, 6)]

    return {
        "artist": interval(vals_a),
        "genre": interval(vals_g),
        "max": interval(vals_m),
    }


def _sample_counts(
    counts: dict[str, int], n: int, rng: random.Random
) -> dict[str, int]:
    population: list[str] = []
    for key, value in counts.items():
        population.extend([key] * int(value))
    if n >= len(population):
        return dict(Counter(population))
    return dict(Counter(rng.sample(population, n)))


def rarefied_jsd(
    pre_a: dict[str, int],
    pre_g: dict[str, int],
    post_a: dict[str, int],
    post_g: dict[str, int],
    draws: int = RAREFY_DRAWS,
    seed: int = SEED,
) -> dict[str, Any]:
    """Equal-exposure rarefaction sensitivity (counts only)."""
    n_artist = min(sum(pre_a.values()), sum(post_a.values()))
    n_genre = min(sum(pre_g.values()), sum(post_g.values()))
    if n_artist <= 0 or n_genre <= 0:
        return {"valid": False}
    rng = random.Random(seed)
    vals_a: list[float] = []
    vals_g: list[float] = []
    for _ in range(draws):
        vals_a.append(
            js_divergence(
                _sample_counts(pre_a, n_artist, rng),
                _sample_counts(post_a, n_artist, rng),
            )
        )
        vals_g.append(
            js_divergence(
                _sample_counts(pre_g, n_genre, rng),
                _sample_counts(post_g, n_genre, rng),
            )
        )

    def summary(vals: list[float]) -> dict[str, float]:
        ordered = sorted(vals)
        return {
            "mean": round(sum(ordered) / len(ordered), 6),
            "p2_5": round(ordered[int(0.025 * (len(ordered) - 1))], 6),
            "p97_5": round(ordered[int(math.ceil(0.975 * (len(ordered) - 1)))], 6),
        }

    return {
        "valid": True,
        "n_artist": n_artist,
        "n_genre": n_genre,
        "artist": summary(vals_a),
        "genre": summary(vals_g),
    }


def _driver_rows(
    pre: dict[str, int], post: dict[str, int], limit: int = DRIVER_LIMIT
) -> tuple[list[dict[str, Any]], float]:
    contributions = js_contributions(pre, post)
    total_a = float(sum(pre.values()))
    total_b = float(sum(post.values()))
    rows: list[dict[str, Any]] = []
    for key, contrib in sorted(
        contributions.items(), key=lambda kv: (-kv[1], str(kv[0]))
    )[:limit]:
        share_pre = (pre.get(key, 0) / total_a * 100.0) if total_a else 0.0
        share_post = (post.get(key, 0) / total_b * 100.0) if total_b else 0.0
        rows.append(
            {
                "label": key,
                "contribution_bits": round(contrib, 6),
                "share_pre_pct": round(share_pre, 3),
                "share_post_pct": round(share_post, 3),
                "delta_pp": round(share_post - share_pre, 3),
            }
        )
    return rows, sum(contributions.values())


def _unknown_share(counts: dict[str, int], token: str) -> float:
    total = sum(counts.values())
    if total <= 0:
        return 0.0
    return counts.get(token, 0) / total


def _window_records_map(
    records: Sequence[WeekRecord],
) -> dict[date, WeekRecord]:
    return {w.week_start: w for w in records}


def _window_sums(
    record_map: dict[date, WeekRecord], boundary: date, width: int
) -> tuple[list[WeekRecord], list[WeekRecord]]:
    pre: list[WeekRecord] = []
    post: list[WeekRecord] = []
    for offset in range(1, width + 1):
        week = boundary - timedelta(days=WEEK_DAYS * offset)
        if week in record_map:
            pre.append(record_map[week])
    for offset in range(width):
        week = boundary + timedelta(days=WEEK_DAYS * offset)
        if week in record_map:
            post.append(record_map[week])
    return pre, post


def _sensitivity_at(
    facts: Sequence[PlayFacts],
    boundary: date,
    width: int,
    min_window_plays: int,
    record_cache: dict[str, list[WeekRecord]],
) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    empty = WeekRecord(boundary, "", 0, 0, {}, {})
    for config in SENSITIVITY_CONFIGS:
        if config.name not in record_cache:
            record_cache[config.name] = build_week_records(facts, config)
        rmap = _window_records_map(record_cache[config.name])
        pre = [rmap.get(boundary - timedelta(days=WEEK_DAYS * k)) for k in range(1, width + 1)]
        post = [rmap.get(boundary + timedelta(days=WEEK_DAYS * k)) for k in range(width)]
        pre_valid = [w for w in pre if w is not None]
        post_valid = [w for w in post if w is not None]
        pre_plays = sum(w.play_count for w in pre_valid)
        post_plays = sum(w.play_count for w in post_valid)
        item: dict[str, Any] = {
            "pre_plays": pre_plays,
            "post_plays": post_plays,
            "pre_weeks_observed": len(pre_valid),
            "post_weeks_observed": len(post_valid),
            "valid": pre_plays >= min_window_plays and post_plays >= min_window_plays,
        }
        if item["valid"]:
            pre_a = _sum_field(pre_valid, "artist")
            post_a = _sum_field(post_valid, "artist")
            pre_g = _sum_field(pre_valid, "genre")
            post_g = _sum_field(post_valid, "genre")
            ja = js_divergence(pre_a, post_a)
            jg = js_divergence(pre_g, post_g)
            item.update(
                {
                    "jsd_artist": round(ja, 6),
                    "jsd_genre": round(jg, 6),
                    "max_jsd": round(max(ja, jg), 6),
                }
            )
        out[config.name] = item
    return out


def _mode_composition(
    facts: Sequence[PlayFacts], boundary: date, width: int
) -> dict[str, Any]:
    pre_set = {
        boundary - timedelta(days=WEEK_DAYS * k) for k in range(1, width + 1)
    }
    post_set = {
        boundary + timedelta(days=WEEK_DAYS * k) for k in range(width)
    }

    def shares(weeks: set[date]) -> dict[str, Any]:
        selected = [
            f for f in facts if f.week_start in weeks and not f.mixed and not f.over24h
        ]
        total = len(selected)
        if total == 0:
            return {"plays": 0}
        return {
            "plays": total,
            "auto_off_pct": round(
                100.0 * sum(1 for f in selected if f.autoplay is False) / total, 2
            ),
            "shuffle_off_pct": round(
                100.0 * sum(1 for f in selected if f.shuffle is False) / total, 2
            ),
            "manual_strict_pct": round(
                100.0
                * sum(
                    1 for f in selected
                    if f.autoplay is False and f.shuffle is False
                )
                / total,
                2,
            ),
            "both_on_pct": round(
                100.0
                * sum(
                    1 for f in selected
                    if f.autoplay is True and f.shuffle is True
                )
                / total,
                2,
            ),
            "unknown_mode_pct": round(
                100.0
                * sum(
                    1 for f in selected
                    if f.autoplay is None or f.shuffle is None
                )
                / total,
                2,
            ),
        }

    return {"pre": shares(pre_set), "post": shares(post_set)}


def _leave_one_week_out(
    pre_weeks: Sequence[WeekRecord],
    post_weeks: Sequence[WeekRecord],
    baseline: float,
) -> dict[str, Any]:
    items: list[tuple[str, WeekRecord]] = [
        ("pre", w) for w in pre_weeks
    ] + [("post", w) for w in post_weeks]
    if len(items) <= 2:
        return {"valid": False}
    best_drop = 0.0
    dropped_iso = None
    min_value = baseline
    for side, week in items:
        pre = [w for w in pre_weeks if not (side == "pre" and w.week_start == week.week_start)]
        post = [w for w in post_weeks if not (side == "post" and w.week_start == week.week_start)]
        ja = js_divergence(_sum_field(pre, "artist"), _sum_field(post, "artist"))
        jg = js_divergence(_sum_field(pre, "genre"), _sum_field(post, "genre"))
        value = max(ja, jg)
        drop = baseline - value
        if value < min_value:
            min_value = value
        if drop > best_drop:
            best_drop = drop
            dropped_iso = week.iso_week
    return {
        "valid": True,
        "min_jsd_after_drop": round(min_value, 6),
        "max_drop_bits": round(best_drop, 6),
        "most_influential_week": dropped_iso,
        "fragile_below_threshold": min_value < MIN_JSD,
    }


def analyze_facts(
    facts: Sequence[PlayFacts],
    *,
    widths: Sequence[int] = WIDTHS,
    n_perm: int = PERMUTATIONS,
    seed: int = SEED,
    min_week_plays: int = MIN_WEEK_PLAYS,
    min_window_plays: int = MIN_WINDOW_PLAYS,
    min_jsd: float = MIN_JSD,
    bootstraps: int = BOOTSTRAPS,
) -> dict[str, Any]:
    primary_config = SENSITIVITY_CONFIGS[0]
    primary_records = build_week_records(facts, primary_config)
    scans: dict[int, dict[str, Any]] = {}
    for width in widths:
        scans[width] = scan_width(
            primary_records,
            width=width,
            n_perm=n_perm,
            seed=seed,
            min_week_plays=min_week_plays,
            min_window_plays=min_window_plays,
            min_jsd=min_jsd,
        )
    primary_width = PRIMARY_WIDTH if PRIMARY_WIDTH in scans else widths[len(widths) // 2]
    primary_scan = scans[primary_width]
    clusters = cluster_candidates(primary_scan)
    primary_runs = build_runs(primary_records, min_week_plays=min_week_plays)

    # Coverage summary from primary records.
    observed_weeks = [r for r in primary_records if r.play_count >= min_week_plays]
    weekly_counts = [r.play_count for r in observed_weeks]
    all_gaps: list[int] = []
    long_gaps: list[int] = []
    if len(observed_weeks) >= 2:
        for prev, nxt in zip(observed_weeks, observed_weeks[1:]):
            gap = (nxt.week_start - prev.week_start).days // WEEK_DAYS - 1
            if gap > 0:
                all_gaps.append(gap)
            if gap >= 3:
                long_gaps.append(gap)
    coverage = {
        "eligible_weeks": len(primary_records),
        "observed_weeks": len(observed_weeks),
        "runs": [sum(1 for w in run if w.play_count >= min_week_plays) for run in primary_runs],
        "run_calendar_weeks": [len(run) for run in primary_runs],
        "unobserved_week_gaps": len(all_gaps),
        "gap_weeks_total": sum(all_gaps),
        "long_gap_count": len(long_gaps),
        "long_gap_weeks_total": sum(long_gaps),
        "max_gap_weeks": max(all_gaps) if all_gaps else 0,
        "weekly_plays_min": min(weekly_counts) if weekly_counts else 0,
        "weekly_plays_median": (
            sorted(weekly_counts)[len(weekly_counts) // 2] if weekly_counts else 0
        ),
        "weekly_plays_max": max(weekly_counts) if weekly_counts else 0,
        "first_observed_iso": observed_weeks[0].iso_week if observed_weeks else None,
        "last_observed_iso": observed_weeks[-1].iso_week if observed_weeks else None,
    }

    # Width comparison summary and public boundary strips.
    width_summary: dict[str, Any] = {}
    for width, scan in scans.items():
        boundaries = scan["boundaries"]
        width_summary[str(width)] = {
            "runs": scan["n_runs"],
            "valid_boundaries": len(boundaries),
            "significant_boundaries": sum(1 for b in boundaries if b["significant"]),
            "durable_boundaries": sum(1 for b in boundaries if b["durable"]),
            "clusters": len(cluster_candidates(scan)),
            "durable_clusters": sum(
                1 for c in cluster_candidates(scan) if c["durable"]
            ),
            "transient_clusters": sum(
                1 for c in cluster_candidates(scan)
                if c["classification"] == "brief_spike_or_transient"
            ),
            "max_jsd": round(max((b["max_jsd"] for b in boundaries), default=0.0), 6),
            "null_max_median": round(scan["null_max_median"], 6),
            "null_max_q95": round(scan["null_max_q95"], 6),
            "null_max_adjacent_q95": round(scan["null_max_adjacent_q95"], 6),
            "candidate_iso_weeks": [
                c["peak"]["boundary_iso"] for c in cluster_candidates(scan)
            ],
            "durable_iso_weeks": [
                c["peak"]["boundary_iso"]
                for c in cluster_candidates(scan)
                if c["durable"]
            ],
        }

    record_cache: dict[str, list[WeekRecord]] = {"primary": primary_records}
    primary_map = _window_records_map(primary_records)
    candidates_out: list[dict[str, Any]] = []

    for cluster_index, cluster in enumerate(clusters):
        peak = cluster["peak"]
        boundary = peak["boundary_week"]
        iso = peak["boundary_iso"]
        pre_weeks: list[WeekRecord] = peak["_pre_weeks"]
        post_weeks: list[WeekRecord] = peak["_post_weeks"]
        trigger_dimension = (
            "artist"
            if peak["jsd_artist"] >= peak["jsd_genre"]
            else "genre"
        )
        driver_artist, sum_artist = _driver_rows(
            peak["_pre_artist"], peak["_post_artist"]
        )
        driver_genre, sum_genre = _driver_rows(
            peak["_pre_genre"], peak["_post_genre"]
        )
        ci = bootstrap_jsd_ci(
            pre_weeks,
            post_weeks,
            n_boot=bootstraps,
            seed=seed + cluster_index * 17 + primary_width,
            block_len=max(2, primary_width // 2),
        )
        rare = rarefied_jsd(
            peak["_pre_artist"],
            peak["_pre_genre"],
            peak["_post_artist"],
            peak["_post_genre"],
            draws=RAREFY_DRAWS,
            seed=seed + cluster_index * 31 + 5,
        )
        pre_plays = peak["pre_plays"]
        post_plays = peak["post_plays"]
        ratio = post_plays / pre_plays if pre_plays else 0.0
        coverage_flag = ratio < 0.67 or ratio > 1.5 or len(pre_weeks) < primary_width or len(post_weeks) < primary_width
        unknown_artist_pre = _unknown_share(peak["_pre_artist"], UNKNOWN_ARTIST)
        unknown_artist_post = _unknown_share(peak["_post_artist"], UNKNOWN_ARTIST)
        unknown_genre_pre = _unknown_share(peak["_pre_genre"], UNKNOWN_GENRE)
        unknown_genre_post = _unknown_share(peak["_post_genre"], UNKNOWN_GENRE)

        # Timing stability: neighbouring boundaries near the peak, cluster range.
        nearby = [
            b for b in primary_scan["boundaries"]
            if b["run_id"] == peak["run_id"]
            and abs((b["boundary_week"] - boundary).days) <= primary_width * WEEK_DAYS
        ]
        strong_nearby = [b for b in nearby if b["max_jsd"] >= 0.8 * peak["max_jsd"]]
        threshold_nearby = [b for b in nearby if b["max_jsd"] >= min_jsd]
        cluster_peak_boundaries = [b["boundary_iso"] for b in cluster["members"]]

        cross_width: list[dict[str, Any]] = []
        for width in widths:
            scan = scans[width]
            near = [
                b for b in scan["boundaries"]
                if b["run_id"] == peak["run_id"]
                and abs((b["boundary_week"] - boundary).days) <= 13 * WEEK_DAYS
            ]
            if not near:
                cross_width.append({"width": width, "found": False})
                continue
            best = max(near, key=lambda b: b["max_jsd"])
            cross_width.append(
                {
                    "width": width,
                    "found": True,
                    "best_boundary_iso": best["boundary_iso"],
                    "offset_weeks": (best["boundary_week"] - boundary).days // WEEK_DAYS,
                    "max_jsd": round(best["max_jsd"], 6),
                    "p_scan": round(best["p_scan"], 6),
                    "significant": best["significant"],
                    "durable": best["durable"],
                }
            )

        sensitivity = _sensitivity_at(
            facts, boundary, primary_width, min_window_plays, record_cache
        )
        mode_comp = _mode_composition(facts, boundary, primary_width)
        loo = _leave_one_week_out(pre_weeks, post_weeks, peak["max_jsd"])

        candidates_out.append(
            {
                "representative_iso_week": iso,
                "boundary_week": boundary.isoformat(),
                "classification": cluster["classification"],
                "durable_cluster": cluster["durable"],
                "dimensions_significant": {
                    "artist": peak["durable_stat_artist"] >= min_jsd and peak["p_scan"] <= ALPHA,
                    "genre": peak["durable_stat_genre"] >= min_jsd and peak["p_scan"] <= ALPHA,
                },
                "triggering_dimension": trigger_dimension,
                "jsd_artist_bits": round(peak["jsd_artist"], 6),
                "jsd_genre_bits": round(peak["jsd_genre"], 6),
                "max_jsd_bits": round(peak["max_jsd"], 6),
                "durable_scan_stat_bits": round(peak["durable_stat"], 6),
                "p_scan_fwer": round(peak["p_scan"], 6),
                "p_scan_adjacent_fwer": round(peak["p_scan_adjacent"], 6),
                "q_bh_boundary": round(peak["q_bh"], 6),
                "bootstrap_95ci": ci,
                "driver_checksum_artist_bits": round(sum_artist, 6),
                "driver_checksum_genre_bits": round(sum_genre, 6),
                "drivers_artist": driver_artist,
                "drivers_genre": driver_genre,
                "persistence": {
                    "post2_available": peak["post2_available"],
                    "post2_plays": peak["post2_plays"],
                    "artist_pre_post2": None if peak["jsd_artist_pre_post2"] is None else round(peak["jsd_artist_pre_post2"], 6),
                    "genre_pre_post2": None if peak["jsd_genre_pre_post2"] is None else round(peak["jsd_genre_pre_post2"], 6),
                    "artist_post1_post2": None if peak["jsd_artist_post1_post2"] is None else round(peak["jsd_artist_post1_post2"], 6),
                    "genre_post1_post2": None if peak["jsd_genre_post1_post2"] is None else round(peak["jsd_genre_post1_post2"], 6),
                    "persistent_artist": peak["persistent_artist"],
                    "persistent_genre": peak["persistent_genre"],
                    "reversal_artist": peak["reversal_artist"],
                    "reversal_genre": peak["reversal_genre"],
                    "pre2_available": peak["pre2_available"],
                    "durable": peak["durable"],
                },
                "timing_stability": {
                    "cluster_member_iso_weeks": cluster_peak_boundaries,
                    "cluster_peak_count": len(cluster["members"]),
                    "near_peak_80pct_iso": [b["boundary_iso"] for b in strong_nearby],
                    "near_peak_80pct_range": (
                        [strong_nearby[0]["boundary_iso"], strong_nearby[-1]["boundary_iso"]]
                        if strong_nearby else []
                    ),
                    "near_threshold_iso": [b["boundary_iso"] for b in threshold_nearby],
                    "cross_width": cross_width,
                },
                "coverage": {
                    "pre_plays": pre_plays,
                    "post_plays": post_plays,
                    "post_pre_ratio": round(ratio, 3),
                    "pre_weeks_observed": len(pre_weeks),
                    "post_weeks_observed": len(post_weeks),
                    "pre_weight": peak["pre_weight"],
                    "post_weight": peak["post_weight"],
                    "coverage_flag": coverage_flag,
                    "pre_median_weekly_plays": sorted(w.play_count for w in pre_weeks)[len(pre_weeks) // 2],
                    "post_median_weekly_plays": sorted(w.play_count for w in post_weeks)[len(post_weeks) // 2],
                },
                "unknown_share": {
                    "artist_pre_pct": round(100.0 * unknown_artist_pre, 3),
                    "artist_post_pct": round(100.0 * unknown_artist_post, 3),
                    "artist_delta_pp": round(100.0 * (unknown_artist_post - unknown_artist_pre), 3),
                    "genre_pre_pct": round(100.0 * unknown_genre_pre, 3),
                    "genre_post_pct": round(100.0 * unknown_genre_post, 3),
                    "genre_delta_pp": round(100.0 * (unknown_genre_post - unknown_genre_pre), 3),
                },
                "rarefied_equal_exposure": rare,
                "leave_one_week_out": loo,
                "mode_composition_all_eligible": mode_comp,
                "sensitivity": sensitivity,
            }
        )

    return {
        "protocol": {
            "primary_mode": "AUTO_OFF",
            "primary_width_weeks": primary_width,
            "widths_sensitivity": list(widths),
            "min_week_plays": min_week_plays,
            "min_window_plays": min_window_plays,
            "min_jsd_bits": min_jsd,
            "alpha": ALPHA,
            "permutations": n_perm,
            "permutation_block_weeks": {
                str(w): max(1, w // 4) for w in widths
            },
            "seed": seed,
            "bootstraps": bootstraps,
            "exposure_primary": "reconstructed play count",
            "unknown_handling": "explicit category in all-play denominator",
            "persistence_rule": "pre-vs-post2 >= threshold and >=0.5*pre-vs-post1; post1-vs-post2 <=0.5*pre-vs-post1; not reversal to pre2 baseline",
            "multiple_testing": "scan-wide max blocked permutation (dimensions and boundaries); BH reported",
        },
        "coverage": coverage,
        "widths": width_summary,
        "primary_width": primary_width,
        "candidates": candidates_out,
        "limitations": [
            "Associational only; no causal claims about clock time, preference, or intent.",
            "Current library membership is not historical membership; unresolved genre/artist reflects the current snapshot.",
            "Shared Event.context is playback Container Type and does not expose Item Type; aggregate non-catalog/STREAM rows cannot be separated here beyond mode and unknown-attribution sensitivity.",
            "Local time uses recorded offsets only; DST/travel are not modeled beyond the recorded offset.",
            "Recorded duration overlaps/crossfades are handled only through the shared conservative reconstruction and crossfade/duration sensitivity checks.",
            "Unobserved weeks split coverage runs; eras in sparse periods or across gaps cannot be detected.",
            "Permutation p-values have resolution 1/(permutations+1); timing stability is limited by weekly aggregation and rolling width.",
        ],
    }


def _fmt(value: float | None, digits: int = 3) -> str:
    if value is None:
        return "NA"
    return f"{value:.{digits}f}"


def _signed(value: float | None, digits: int = 3) -> str:
    if value is None:
        return "NA"
    return f"{value:+.{digits}f}"


def render_markdown(
    report: dict[str, Any],
    validation: dict[str, Any],
) -> str:
    lines: list[str] = []
    add = lines.append
    add("# Independent listening-era rolling-window check (private)")
    add("")
    add(
        "Private aggregate report under ignored `analysis/local/`. No raw rows, "
        "record identifiers, or individual record dates are included. Week "
        "starts and driver labels are period-level/category-level only."
    )
    add("")
    add("## Scope and frozen rules")
    add("")
    proto = report["protocol"]
    add(
        f"- Primary population: reconstructed plays, mode `{proto['primary_mode']}`, "
        "excluding mixed metadata/flags and >24 h segments; local start via recorded offset."
    )
    add(
        f"- Primary rolling width W = {proto['primary_width_weeks']} weeks; "
        f"sensitivity widths {proto['widths_sensitivity']}; "
        f"observed week >= {proto['min_week_plays']} plays; each window >= {proto['min_window_plays']} plays."
    )
    add(
        f"- JSD base 2 bits; practical threshold {proto['min_jsd_bits']}; "
        f"scan-wide alpha {proto['alpha']}; {proto['permutations']} blocked permutations; "
        f"seed {proto['seed']}; bootstrap {proto['bootstraps']}."
    )
    add(
        "- Persistence: " + proto["persistence_rule"] + "."
    )
    add(
        f"- Multiple testing: {proto['multiple_testing']}. "
        f"Width comparisons are descriptive; W={proto['primary_width_weeks']} is the single primary width."
    )
    add("- No causal claims, no training, no network, no shared edits.")
    add("")
    add("## Validation and coverage")
    add("")
    if validation.get("baseline_checked"):
        expected_segments = validation.get("expected_segments")
        expected_recorded_ms = validation.get("expected_recorded_ms")
        seg_expectation = (
            f"expected {expected_segments:,}"
            if expected_segments is not None
            else "expected not set"
        )
        ms_expectation = (
            f"expected {expected_recorded_ms:,}"
            if expected_recorded_ms is not None
            else "expected not set"
        )
        add(
            f"- Input segments **{validation['segments']:,}** ({seg_expectation}); "
            f"recorded ms **{validation['recorded_ms']:,}** ({ms_expectation}); "
            f"match **{validation['matches']}**."
        )
    else:
        add(
            f"- Input segments **{validation['segments']:,}**; "
            f"recorded ms **{validation['recorded_ms']:,}**; "
            "baseline check **not requested** (conservation-only validation)."
        )
    add(
        f"- Reconstructed plays **{validation['plays']}**; sessions **{validation['sessions']}**; "
        f"primary eligible facts **{validation['facts']}**; primary weekly records "
        f"**{report['coverage']['eligible_weeks']}** weeks; observed weeks "
        f"**{report['coverage']['observed_weeks']}** in active-week runs {report['coverage']['runs']} "
        f"(calendar spans {report['coverage']['run_calendar_weeks']})."
    )
    add(
        f"- Missing-week gaps **{report['coverage']['unobserved_week_gaps']}** "
        f"(total {report['coverage']['gap_weeks_total']} weeks, max "
        f"{report['coverage']['max_gap_weeks']} weeks; long >=3-week gaps "
        f"{report['coverage']['long_gap_count']} totaling {report['coverage']['long_gap_weeks_total']} weeks); "
        f"weekly primary plays min/median/max "
        f"{report['coverage']['weekly_plays_min']}/{report['coverage']['weekly_plays_median']}/"
        f"{report['coverage']['weekly_plays_max']}; observed ISO range "
        f"{report['coverage']['first_observed_iso']}..{report['coverage']['last_observed_iso']}."
    )
    add(
        f"- Excluded >24 h plays **{validation['over24h_plays']}**; mixed plays "
        f"**{validation['mixed_plays']}**; unknown-mode plays **{validation['unknown_mode_plays']}**."
    )
    add("")
    add("## Window-width comparison (primary population)")
    add("")
    add("| Width (weeks) | Runs | Valid boundaries | Significant | Durable boundaries | Clusters | Durable clusters | Transient clusters | Max JSD | Null q95 (persistent) | Null q95 (adjacent) | Candidate ISO weeks |")
    add("|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for key, item in report["widths"].items():
        add(
            f"| {key} | {item['runs']} | {item['valid_boundaries']} | "
            f"{item['significant_boundaries']} | {item['durable_boundaries']} | "
            f"{item['clusters']} | {item['durable_clusters']} | "
            f"{item['transient_clusters']} | "
            f"{_fmt(item['max_jsd'], 4)} | "
            f"{_fmt(item['null_max_q95'], 4)} | {_fmt(item['null_max_adjacent_q95'], 4)} | "
            f"{', '.join(item['candidate_iso_weeks']) or 'none'} |"
        )
    add("")
    candidates = report["candidates"]
    if not candidates:
        add("## Candidates")
        add("")
        add(
            "No boundary met the pre-specified significance and practical-threshold "
            "rules at the primary width. Null result; no listening era is declared."
        )
        add("")
    else:
        add("## Candidate boundaries (primary width)")
        add("")
        add(
            "| Representative ISO week | Class | Trigger | JSD artist | JSD genre | "
            "Max JSD | Durable stat | Bootstrap 95% CI (max) | Scan p (FWER) | "
            "Adjacent p | BH q | Coverage flag |"
        )
        add("|---|---|---|---:|---:|---:|---:|---|---:|---:|---:|---|")
        for item in candidates:
            add(
                f"| {item['representative_iso_week']} | {item['classification']} | "
                f"{item['triggering_dimension']} | {_fmt(item['jsd_artist_bits'], 4)} | "
                f"{_fmt(item['jsd_genre_bits'], 4)} | {_fmt(item['max_jsd_bits'], 4)} | "
                f"{_fmt(item['durable_scan_stat_bits'], 4)} | "
                f"[{_fmt(item['bootstrap_95ci']['max'][0], 4)}, {_fmt(item['bootstrap_95ci']['max'][1], 4)}] | "
                f"{_fmt(item['p_scan_fwer'], 4)} | {_fmt(item['p_scan_adjacent_fwer'], 4)} | "
                f"{_fmt(item['q_bh_boundary'], 4)} | "
                f"{'yes' if item['coverage']['coverage_flag'] else 'no'} |"
            )
        add("")
        for item in candidates:
            add(f"### {item['representative_iso_week']} ({item['classification']})")
            add("")
            add(
                f"- Dimensions significant: artist={item['dimensions_significant']['artist']}, "
                f"genre={item['dimensions_significant']['genre']}; bootstrap 95% CIs: "
                f"artist {item['bootstrap_95ci']['artist']}, genre {item['bootstrap_95ci']['genre']}."
            )
            pers = item["persistence"]
            add(
                f"- Persistence: post2 available={pers['post2_available']} "
                f"({pers['post2_plays']} plays); pre-vs-post2 artist={_fmt(pers['artist_pre_post2'], 4)}, "
                f"genre={_fmt(pers['genre_pre_post2'], 4)}; post1-vs-post2 artist="
                f"{_fmt(pers['artist_post1_post2'], 4)}, genre={_fmt(pers['genre_post1_post2'], 4)}; "
                f"reversal artist={pers['reversal_artist']}, genre={pers['reversal_genre']}; durable={pers['durable']}."
            )
            timing = item["timing_stability"]
            add(
                f"- Timing stability: cluster members {timing['cluster_member_iso_weeks']}; "
                f">=80% peak range {timing['near_peak_80pct_range']}; near-threshold "
                f"boundaries {timing['near_threshold_iso']}."
            )
            add(
                "- Cross-width peaks: "
                + "; ".join(
                    (
                        f"W={cw['width']} {cw['best_boundary_iso']} offset={cw['offset_weeks']}w "
                        f"JSD={_fmt(cw['max_jsd'], 4)} p={_fmt(cw['p_scan'], 4)} "
                        f"sig={cw['significant']} durable={cw['durable']}"
                        if cw.get("found")
                        else f"W={cw['width']} none"
                    )
                    for cw in timing["cross_width"]
                )
                + "."
            )
            cov = item["coverage"]
            add(
                f"- Coverage: pre {cov['pre_plays']} plays / post {cov['post_plays']} "
                f"(ratio {_fmt(cov['post_pre_ratio'], 2)}); observed weeks "
                f"{cov['pre_weeks_observed']}/{cov['post_weeks_observed']}; median weekly "
                f"{cov['pre_median_weekly_plays']}/{cov['post_median_weekly_plays']}; "
                f"flag={cov['coverage_flag']}."
            )
            unk = item["unknown_share"]
            add(
                f"- Unknown share: artist {unk['artist_pre_pct']}% -> {unk['artist_post_pct']}% "
                f"({_signed(unk['artist_delta_pp'], 2)} pp); genre {unk['genre_pre_pct']}% -> "
                f"{unk['genre_post_pct']}% ({_signed(unk['genre_delta_pp'], 2)} pp)."
            )
            rare = item["rarefied_equal_exposure"]
            if rare.get("valid"):
                add(
                    f"- Equal-exposure rarefaction ({RAREFY_DRAWS} draws): artist mean "
                    f"{_fmt(rare['artist']['mean'], 4)} [{_fmt(rare['artist']['p2_5'], 4)}, "
                    f"{_fmt(rare['artist']['p97_5'], 4)}]; genre mean {_fmt(rare['genre']['mean'], 4)} "
                    f"[{_fmt(rare['genre']['p2_5'], 4)}, {_fmt(rare['genre']['p97_5'], 4)}]."
                )
            loo = item["leave_one_week_out"]
            if loo.get("valid"):
                add(
                    f"- Leave-one-week-out: min JSD after single week drop "
                    f"{_fmt(loo['min_jsd_after_drop'], 4)}; max drop {_fmt(loo['max_drop_bits'], 4)} "
                    f"bits (week {loo['most_influential_week']}); fragile below threshold="
                    f"{loo['fragile_below_threshold']}."
                )
            comp = item["mode_composition_all_eligible"]
            if comp["pre"].get("plays") and comp["post"].get("plays"):
                add(
                    "- Mode composition among all eligible (non-mixed, <=24h): "
                    f"auto-off {comp['pre']['auto_off_pct']}% -> {comp['post']['auto_off_pct']}%, "
                    f"shuffle-off {comp['pre']['shuffle_off_pct']}% -> {comp['post']['shuffle_off_pct']}%, "
                    f"manual-strict {comp['pre']['manual_strict_pct']}% -> {comp['post']['manual_strict_pct']}%, "
                    f"both-on {comp['pre']['both_on_pct']}% -> {comp['post']['both_on_pct']}%, "
                    f"unknown-mode {comp['pre']['unknown_mode_pct']}% -> {comp['post']['unknown_mode_pct']}%."
                )
            add("")
            add("| Sensitivity config | Valid | Pre plays | Post plays | JSD artist | JSD genre |")
            add("|---|---|---:|---:|---:|---:|")
            for name, sens in item["sensitivity"].items():
                add(
                    f"| {name} | {sens['valid']} | {sens['pre_plays']} | {sens['post_plays']} | "
                    f"{_fmt(sens.get('jsd_artist'), 4)} | {_fmt(sens.get('jsd_genre'), 4)} |"
                )
            add("")
            add("Strongest artist drivers (private category labels):")
            add("")
            add("| Label | JSD contribution (bits) | Pre share % | Post share % | Delta pp |")
            add("|---|---:|---:|---:|---:|")
            for row in item["drivers_artist"]:
                add(
                    f"| {row['label']} | {_fmt(row['contribution_bits'], 4)} | "
                    f"{_fmt(row['share_pre_pct'], 2)} | {_fmt(row['share_post_pct'], 2)} | "
                    f"{_signed(row['delta_pp'], 2)} |"
                )
            add("")
            add("Strongest genre drivers (private category labels):")
            add("")
            add("| Label | JSD contribution (bits) | Pre share % | Post share % | Delta pp |")
            add("|---|---:|---:|---:|---:|")
            for row in item["drivers_genre"]:
                add(
                    f"| {row['label']} | {_fmt(row['contribution_bits'], 4)} | "
                    f"{_fmt(row['share_pre_pct'], 2)} | {_fmt(row['share_post_pct'], 2)} | "
                    f"{_signed(row['delta_pp'], 2)} |"
                )
            add("")
    add("## Limitations and failure cases")
    add("")
    for item in report["limitations"]:
        add(f"- {item}")
    add(
        "- If a candidate is non-durable or has coverage/unknown/sensitivity flags, "
        "it is not evidence of a durable listening era; brief spikes are kept separate."
    )
    add("")
    return "\n".join(lines)


write_atomic = private_io.write_text_atomic


def run_cli(
    input_root: Path,
    md_path: Path,
    json_path: Path,
    *,
    n_perm: int = PERMUTATIONS,
    widths: Sequence[int] = WIDTHS,
    expected_segments: int | None = None,
    expected_recorded_ms: int | None = None,
) -> dict[str, Any]:
    events = events_module.load_events(input_root)
    segments = len(events)
    recorded_ms = sum(e.duration_ms for e in events)
    baseline_checked = (
        expected_segments is not None or expected_recorded_ms is not None
    )
    if expected_segments is not None and segments != expected_segments:
        raise EraCheckError(
            f"validation mismatch: segments={segments} "
            f"expected_segments={expected_segments} recorded_ms={recorded_ms}"
        )
    if expected_recorded_ms is not None and recorded_ms != expected_recorded_ms:
        raise EraCheckError(
            f"validation mismatch: segments={segments} "
            f"recorded_ms={recorded_ms} "
            f"expected_recorded_ms={expected_recorded_ms}"
        )
    plays = sessions_module.reconstruct(events)
    facts = extract_play_facts(plays)
    report = analyze_facts(facts, widths=widths, n_perm=n_perm)
    validation = {
        "segments": segments,
        "recorded_ms": recorded_ms,
        "expected_segments": expected_segments,
        "expected_recorded_ms": expected_recorded_ms,
        "baseline_checked": baseline_checked,
        "matches": True,
        "plays": len(plays),
        "sessions": len({p.session_id for p in plays}),
        "facts": len(facts),
        "over24h_plays": sum(1 for f in facts if f.over24h),
        "mixed_plays": sum(1 for f in facts if f.mixed),
        "unknown_mode_plays": sum(
            1 for f in facts if f.autoplay is None or f.shuffle is None
        ),
    }
    payload = {"validation": validation, **report}
    write_atomic(json_path, json.dumps(payload, indent=2, sort_keys=True) + "\n")
    write_atomic(md_path, render_markdown(report, validation))
    return payload


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Independent rolling-window listening-era scan (aggregate-only stdout)."
    )
    parser.add_argument("--input", default="temp")
    parser.add_argument(
        "--output",
        default=str(_THIS_DIR / "local" / "era_check.md"),
    )
    parser.add_argument(
        "--json-output",
        default=str(_THIS_DIR / "local" / "era_check.json"),
    )
    parser.add_argument("--permutations", type=int, default=PERMUTATIONS)
    parser.add_argument("--expected-segments", type=int, default=None)
    parser.add_argument("--expected-recorded-ms", type=int, default=None)
    args = parser.parse_args(argv)
    try:
        payload = run_cli(
            Path(args.input),
            Path(args.output),
            Path(args.json_output),
            n_perm=args.permutations,
            expected_segments=args.expected_segments,
            expected_recorded_ms=args.expected_recorded_ms,
        )
    except EraCheckError as exc:
        print(f"era_check: error: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:  # privacy-safe aggregate error
        print(f"era_check: failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    val = payload["validation"]
    cov = payload["coverage"]
    primary = payload["widths"][str(payload["primary_width"])]
    durable = sum(
        1 for c in payload["candidates"] if c["durable_cluster"]
    )
    print(
        f"era_check: segments={val['segments']} duration_ms={val['recorded_ms']} "
        f"plays={val['plays']} facts={val['facts']} "
        f"observed_weeks={cov['observed_weeks']} runs={len(cov['runs'])} "
        f"primary_width={payload['primary_width']} boundaries={primary['valid_boundaries']} "
        f"candidates={len(payload['candidates'])} durable_clusters={durable} "
        f"max_jsd={primary['max_jsd']} output={Path(args.output)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
