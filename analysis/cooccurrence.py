#!/usr/bin/env python3
"""Descriptive and chronological artist/track co-occurrence from session presence.

Pre-specified rules (frozen before inspecting outcomes):
- Population: reconstructed plays from ``sessions.reconstruct`` on the shared
  event table. Primary playback mode is ``AUTO_OFF`` (autoplay is False),
  matching the mode restriction in ``inference-review.md``. Other mode strata
  are sensitivity checks only.
- Session presence: an item (artist or track key) is present once per
  reconstructed session. Repeated plays of the same item within a session
  collapse to presence; no cross-session pairing or gap imputation is done.
  Long gaps therefore remain unobserved.
- Exclusions: plays containing any segment >24 h are separated and excluded
  from primary networks; unknown track/artist keys and unknown/mixed playback
  mode are counted and excluded rather than imputed. No library membership or
  playlist inference is used.
- Calendar: local dates use each play's recorded UTC offset. The null is
  day-stratified: within each local day it preserves every item's daily
  session-presence count and the day's session-size distribution. Expected
  co-occurrence for a pair is sum_d n_i,d * n_j,d * C_d, where
  C_d = sum_s n_s(n_s-1) / (N_d(N_d-1)) over that day's sessions. This
  controls popularity, session size, and calendar drift in daily popularity.
- Repeat support: descriptive edges require co-occurrence in sessions on at
  least 3 distinct local days and at least 4 sessions (same for discovery).
- Effect vs frequency: effect is log2((obs+0.5)/(expected+0.5)); uncertainty
  uses day-clustered variance max(expected, sum_d (obs_d - expected_d)^2).
- Chronological replication: discovery = local dates <= 2025-06-30,
  replication = local dates >= 2025-07-01. Discovery selection requires >=3
  local days, >=4 sessions, and log2 effect >= 0.5. Selected pairs are tested
  on replication with one-sided day-clustered tests and Benjamini-Hochberg q.
  Confirmation requires replication q <= 0.05 and positive replication effect.
- Deterministic work caps: sessions with >80 distinct items are skipped for
  pair enumeration (reported); observed pairs meeting support are sorted by
  (-sessions, pair) and capped at 50,000 evaluated pairs per network.

Associational only: co-occurrence in a session is not causal influence,
preference, or affinity. Shared playlist/container context can confound
co-occurrence; same-context and playlist-context counts are reported so such
pairs can be distinguished from cross-context associations. This module does
no training and makes no causal claim.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable, Sequence

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import events as events_module  # noqa: E402
import sessions as sessions_module  # noqa: E402

EXPECTED_SEGMENTS = 172_949
EXPECTED_RECORDED_MS = 13_280_322_659
DAY_MS = 86_400_000

PRIMARY_MODE = "AUTO_OFF"
MODE_ORDER = ("AUTO_OFF", "ALL_KNOWN_MODE", "SHUFFLE_OFF", "BOTH_ON", "MANUAL_STRICT")
DISCOVERY_END_DATE = "2025-06-30"
MIN_REPEAT_DAYS = 3
MIN_OBS_SESSIONS = 4
MIN_DISCOVERY_SESSIONS = 4
MIN_REPLICATION_DAYS = 2
MIN_REPLICATION_SESSIONS = 2
DISCOVERY_LOG2_THRESHOLD = 0.5
CONFIRM_Q_THRESHOLD = 0.05
MAX_SESSION_ITEMS = 80
MAX_CANDIDATE_PAIRS = 50_000
GAP_SENSITIVITY_MINUTES = (15, 30, 60)
PRIMARY_GAP_MINUTES = 30
TOP_EDGES = 50
TOP_EXAMPLES = 15

DEFAULT_OUTPUT_MD = "analysis/local/cooccurrence.md"
DEFAULT_OUTPUT_JSON = "analysis/local/cooccurrence.json"
LN2 = math.log(2.0)


class CooccurrenceError(Exception):
    """User-facing aggregate error without raw rows or identifiers."""


@dataclass(frozen=True)
class PlayRecord:
    session_id: int
    day: int
    local_date: str
    period: str
    track: str | None
    artist: str | None
    context: str | None
    context_bucket: str
    autoplay: bool | None
    shuffle: bool | None
    duration_ms: int
    over_24h: bool


def _mode_matches(autoplay: bool | None, shuffle: bool | None, mode: str) -> bool:
    if mode == "AUTO_OFF":
        return autoplay is False
    if mode == "MANUAL_STRICT":
        return autoplay is False and shuffle is False
    if mode == "SHUFFLE_OFF":
        return shuffle is False
    if mode == "BOTH_ON":
        return autoplay is True and shuffle is True
    if mode == "ALL_KNOWN_MODE":
        return autoplay is not None and shuffle is not None
    raise ValueError(f"unknown mode: {mode}")


def _day_to_iso(day: int) -> str:
    return (datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(days=day)).date().isoformat()


def _period_for_date(local_date: str) -> str:
    return "discovery" if local_date <= DISCOVERY_END_DATE else "replication"


def _context_bucket(context: str | None) -> str:
    if context is None:
        return "unknown"
    if "PLAYLIST" in context.upper():
        return "playlist"
    return "other"


def validate_events(
    events: Sequence[Any],
    expected_segments: int = EXPECTED_SEGMENTS,
    expected_ms: int = EXPECTED_RECORDED_MS,
) -> dict[str, Any]:
    segments = len(events)
    recorded_ms = sum(int(e.duration_ms) for e in events)
    return {
        "segments": segments,
        "recorded_ms": recorded_ms,
        "expected_segments": expected_segments,
        "expected_recorded_ms": expected_ms,
        "segments_match": segments == expected_segments,
        "recorded_ms_match": recorded_ms == expected_ms,
    }


def _play_attribution(play: Any) -> tuple[str | None, str | None, bool]:
    segments = play.segments
    tracks = {getattr(s, "track", None) for s in segments}
    track = segments[0].track if len(tracks) == 1 else None
    artists = {getattr(s, "artist", None) for s in segments}
    artist = next(iter(artists)) if len(artists) == 1 else None
    flags_consistent = len({(getattr(s, "autoplay", None), getattr(s, "shuffle", None)) for s in segments}) == 1
    return track, artist, flags_consistent


def build_play_records(events: Iterable[Any], gap_minutes: float = PRIMARY_GAP_MINUTES) -> list[PlayRecord]:
    """Reconstruct plays and derive private aggregate-safe record fields."""

    plays = sessions_module.reconstruct(events, gap_minutes=gap_minutes, stitch_seconds=30)
    records: list[PlayRecord] = []
    for play in plays:
        first = play.segments[0]
        track, artist, flags_consistent = _play_attribution(play)
        local_ms = first.start_ms + int(first.offset_s) * 1000
        day = local_ms // DAY_MS
        local_date = _day_to_iso(day)
        over_24h = any(int(s.duration_ms) > DAY_MS for s in play.segments)
        autoplay = first.autoplay if flags_consistent else None
        shuffle = first.shuffle if flags_consistent else None
        context = first.context
        records.append(
            PlayRecord(
                session_id=play.session_id,
                day=day,
                local_date=local_date,
                period=_period_for_date(local_date),
                track=track,
                artist=artist,
                context=context,
                context_bucket=_context_bucket(context),
                autoplay=autoplay,
                shuffle=shuffle,
                duration_ms=sum(int(s.duration_ms) for s in play.segments),
                over_24h=over_24h,
            )
        )
    return records


def _one_sided_p(obs: int, expected: float, var: float) -> float:
    if expected <= 0.0:
        return 0.0 if obs > 0 else 1.0
    if var <= 0.0:
        return 0.0 if obs > expected else 1.0
    z = (obs - expected) / math.sqrt(var)
    return max(0.0, min(1.0, 0.5 * math.erfc(z / math.sqrt(2.0))))


def _pair_stats(
    item_day_i: Counter[int],
    item_day_j: Counter[int],
    day_c: dict[int, float],
    obs_by_day: Counter[int],
    day_period: dict[int, str],
    period: str | None = None,
) -> dict[str, Any]:
    exp = 0.0
    var_terms = 0.0
    eligible_days = 0
    for day, ni in item_day_i.items():
        if period is not None and day_period.get(day) != period:
            continue
        nj = item_day_j.get(day)
        if not nj:
            continue
        cval = day_c.get(day, 0.0)
        if cval <= 0.0:
            continue
        e = ni * nj * cval
        if e <= 0.0:
            continue
        exp += e
        diff = obs_by_day.get(day, 0) - e
        var_terms += diff * diff
        eligible_days += 1
    obs_days = {
        d: c
        for d, c in obs_by_day.items()
        if period is None or day_period.get(d) == period
    }
    obs = sum(obs_days.values())
    used_days = len(obs_days)
    var = max(exp, var_terms)
    if exp > 0:
        ratio = obs / exp
        log2_eff = math.log2((obs + 0.5) / (exp + 0.5))
        se = math.sqrt(var) / ((obs + 0.5) * LN2) if var > 0 else 0.0
        ci_low = log2_eff - 1.96 * se
        ci_high = log2_eff + 1.96 * se
    else:
        ratio = float("inf") if obs > 0 else 0.0
        log2_eff = math.log2((obs + 0.5) / 0.5)
        se = 0.0
        ci_low = log2_eff
        ci_high = log2_eff
    p = _one_sided_p(obs, exp, var)
    return {
        "sessions": obs,
        "days": used_days,
        "expected": exp,
        "ratio": ratio,
        "log2_effect": log2_eff,
        "ci_low": ci_low,
        "ci_high": ci_high,
        "p": p,
        "eligible_days": eligible_days,
    }


def _bh_adjust(items: list[tuple[Any, float]]) -> dict[Any, float]:
    if not items:
        return {}
    ordered = sorted(items, key=lambda kv: (kv[1], str(kv[0])))
    m = len(ordered)
    qs: list[float] = [0.0] * m
    running = 1.0
    for idx in range(m - 1, -1, -1):
        p = ordered[idx][1]
        val = min(running, p * m / (idx + 1))
        running = val
        qs[idx] = val
    return {ordered[idx][0]: qs[idx] for idx in range(m)}


def _short_key(key: str) -> str:
    if key.startswith("trk_"):
        return "trk:" + key[4:16]
    return key


def _item_label(item_type: str, item: str) -> str:
    return item if item_type == "artist" else _short_key(item)


def _session_groups(
    records: Sequence[PlayRecord], item_type: str, mode: str
) -> tuple[dict[tuple[int, int], dict[str, set[str | None]]], dict[str, Any]]:
    grouped: dict[tuple[int, int], dict[str, set[str | None]]] = defaultdict(lambda: defaultdict(set))
    counts: Counter[str] = Counter(
        {
            "plays_total": 0,
            "excluded_over_24h": 0,
            "unknown_or_mixed_mode": 0,
            "other_mode": 0,
            "eligible_plays": 0,
            "unknown_item": 0,
        }
    )
    for rec in records:
        counts["plays_total"] += 1
        if rec.over_24h:
            counts["excluded_over_24h"] += 1
            continue
        if not _mode_matches(rec.autoplay, rec.shuffle, mode):
            if rec.autoplay is None or rec.shuffle is None:
                counts["unknown_or_mixed_mode"] += 1
            else:
                counts["other_mode"] += 1
            continue
        item = rec.artist if item_type == "artist" else rec.track
        if item is None:
            counts["unknown_item"] += 1
            continue
        counts["eligible_plays"] += 1
        grouped[(rec.day, rec.session_id)][item].add(rec.context)
    counts["eligible_sessions"] = len(grouped)
    counts["eligible_items"] = len({it for d in grouped.values() for it in d})
    counts["eligible_days"] = len({day for day, _sid in grouped})
    return grouped, {k: int(v) for k, v in counts.items()}


def run_network(
    records: Sequence[PlayRecord],
    item_type: str,
    mode: str = PRIMARY_MODE,
    *,
    focus_pairs: Iterable[tuple[str, str]] | None = None,
    min_days: int = MIN_REPEAT_DAYS,
    min_obs: int = MIN_OBS_SESSIONS,
    focus_only: bool = False,
) -> dict[str, Any]:
    """Run capped co-occurrence inference for one item type and mode."""

    if item_type not in ("artist", "track"):
        raise ValueError("item_type must be artist or track")
    grouped, coverage = _session_groups(records, item_type, mode)
    focus_sorted = sorted({tuple(sorted(p)) for p in (focus_pairs or [])})

    item_day: dict[str, Counter[int]] = defaultdict(Counter)
    day_slots: Counter[int] = Counter()
    day_pair_slots: Counter[int] = Counter()
    day_sessions: Counter[int] = Counter()
    day_period: dict[int, str] = {}
    skipped_oversize = 0
    sessions_sorted = sorted(grouped.items(), key=lambda kv: kv[0])

    for (day, _sid), item_ctx in sessions_sorted:
        n = len(item_ctx)
        day_slots[day] += n
        day_pair_slots[day] += n * (n - 1)
        day_sessions[day] += 1
        if day not in day_period:
            day_period[day] = _period_for_date(_day_to_iso(day))
        for item in item_ctx:
            item_day[item][day] += 1

    day_c: dict[int, float] = {}
    for day, slots in day_slots.items():
        day_c[day] = day_pair_slots[day] / (slots * (slots - 1)) if slots > 1 else 0.0

    pair_obs: Counter[tuple[str, str]] = Counter()
    pair_day_count: dict[tuple[str, str], int] = {}
    pair_last_day: dict[tuple[str, str], int] = {}
    pair_obs_by_day: dict[tuple[str, str], Counter[int]] = defaultdict(Counter)
    pair_contexts: dict[tuple[str, str], Counter[str]] = defaultdict(Counter)

    if not focus_only:
        for (day, _sid), item_ctx in sessions_sorted:
            n = len(item_ctx)
            if n < 2:
                continue
            if n > MAX_SESSION_ITEMS:
                skipped_oversize += 1
                continue
            items = sorted(item_ctx)
            for idx, a in enumerate(items):
                for b in items[idx + 1 :]:
                    pair = (a, b)
                    pair_obs[pair] += 1
                    pair_obs_by_day[pair][day] += 1
                    if pair_last_day.get(pair) != day:
                        pair_last_day[pair] = day
                        pair_day_count[pair] = pair_day_count.get(pair, 0) + 1
        pool = [
            pair
            for pair, obs in pair_obs.items()
            if obs >= min_obs and pair_day_count.get(pair, 0) >= min_days
        ]
        pool.sort(key=lambda pair: (-pair_obs[pair], pair))
        selected = set(pool[:MAX_CANDIDATE_PAIRS])
        truncated = len(pool) > MAX_CANDIDATE_PAIRS
        selected.update(pair for pair in focus_sorted if pair in pair_obs)
        for (_day, _sid), item_ctx in sessions_sorted:
            n = len(item_ctx)
            if n < 2 or n > MAX_SESSION_ITEMS:
                continue
            items = sorted(item_ctx)
            for idx, a in enumerate(items):
                for b in items[idx + 1 :]:
                    pair = (a, b)
                    if pair not in selected:
                        continue
                    ctx_a = item_ctx[a]
                    ctx_b = item_ctx[b]
                    combined = {c for c in ctx_a | ctx_b if c is not None}
                    if ctx_a and ctx_b and len(combined) == 1 and None not in ctx_a and None not in ctx_b:
                        pair_contexts[pair]["same_context"] += 1
                    if any(_context_bucket(c) == "playlist" for c in (ctx_a | ctx_b)):
                        pair_contexts[pair]["playlist_context"] += 1
                    if len(combined) > 1:
                        pair_contexts[pair]["cross_context"] += 1
    else:
        selected = set()
        truncated = False
        focus_set = set(focus_sorted)
        if focus_set:
            for (day, _sid), item_ctx in sessions_sorted:
                n = len(item_ctx)
                if n < 2 or n > MAX_SESSION_ITEMS:
                    continue
                items = sorted(item_ctx)
                for idx, a in enumerate(items):
                    for b in items[idx + 1 :]:
                        pair = (a, b)
                        if pair in focus_set:
                            pair_obs_by_day[pair][day] += 1

    def _evaluate(pair: tuple[str, str]) -> dict[str, Any] | None:
        a, b = pair
        if a not in item_day or b not in item_day:
            return None
        obs_map = pair_obs_by_day.get(pair, Counter())
        full = _pair_stats(item_day[a], item_day[b], day_c, obs_map, day_period, None)
        disc = _pair_stats(item_day[a], item_day[b], day_c, obs_map, day_period, "discovery")
        repl = _pair_stats(item_day[a], item_day[b], day_c, obs_map, day_period, "replication")
        ctx = pair_contexts.get(pair, Counter())
        return {
            "a": a,
            "b": b,
            "observed": full["sessions"],
            "expected": full["expected"],
            "ratio": full["ratio"],
            "log2_effect": full["log2_effect"],
            "ci_low": full["ci_low"],
            "ci_high": full["ci_high"],
            "p": full["p"],
            "days": full["days"],
            "contexts": {
                "same_context": ctx.get("same_context", 0),
                "playlist_context": ctx.get("playlist_context", 0),
                "cross_context": ctx.get("cross_context", 0),
            },
            "discovery": disc,
            "replication": repl,
        }

    evaluated_pairs = sorted(selected)
    edges_by_pair: dict[tuple[str, str], dict[str, Any]] = {}
    if not focus_only:
        for pair in evaluated_pairs:
            row = _evaluate(pair)
            if row is not None:
                edges_by_pair[pair] = row
    evaluated_pairs = [p for p in evaluated_pairs if p in edges_by_pair]
    q_full = _bh_adjust([(pair, edges_by_pair[pair]["p"]) for pair in evaluated_pairs])
    for pair in evaluated_pairs:
        edges_by_pair[pair]["q"] = q_full.get(pair, 1.0)

    focus_rows: dict[tuple[str, str], dict[str, Any]] = {}
    for pair in focus_sorted:
        row = _evaluate(pair)
        if row is not None:
            focus_rows[pair] = row

    discovery_selected: list[tuple[str, str]] = []
    for pair in evaluated_pairs:
        row = edges_by_pair[pair]
        disc = row["discovery"]
        if (
            disc["days"] >= min_days
            and disc["sessions"] >= min_obs
            and disc["log2_effect"] >= DISCOVERY_LOG2_THRESHOLD
        ):
            discovery_selected.append(pair)
    discovery_selected.sort(
        key=lambda p: (-edges_by_pair[p]["discovery"]["log2_effect"], -edges_by_pair[p]["observed"], p)
    )
    repl_q = _bh_adjust(
        [(pair, edges_by_pair[pair]["replication"]["p"]) for pair in discovery_selected]
    )
    confirmed: list[tuple[str, str]] = []
    replication_summary: Counter[str] = Counter()
    for pair in discovery_selected:
        rep = edges_by_pair[pair]["replication"]
        q = repl_q.get(pair, 1.0)
        if rep["sessions"] == 0:
            replication_summary["no_replication_cooccurrence"] += 1
        if rep["days"] < MIN_REPLICATION_DAYS or rep["sessions"] < MIN_REPLICATION_SESSIONS:
            replication_summary["insufficient_replication_support"] += 1
        if rep["log2_effect"] <= 0:
            replication_summary["opposite_direction"] += 1
        if (
            q <= CONFIRM_Q_THRESHOLD
            and rep["log2_effect"] > 0
            and rep["days"] >= MIN_REPLICATION_DAYS
            and rep["sessions"] >= MIN_REPLICATION_SESSIONS
        ):
            confirmed.append(pair)
            replication_summary["confirmed"] += 1
        else:
            replication_summary["not_confirmed"] += 1

    def _public_edge(pair: tuple[str, str], include_rep_q: bool = False) -> dict[str, Any]:
        row = dict(edges_by_pair[pair])
        row["pair"] = [_item_label(item_type, pair[0]), _item_label(item_type, pair[1])]
        if include_rep_q:
            row["replication_q"] = repl_q.get(pair, 1.0)
        return row

    positive = [p for p in evaluated_pairs if edges_by_pair[p]["log2_effect"] > 0]
    ranked = sorted(
        positive,
        key=lambda p: (-edges_by_pair[p]["log2_effect"], -edges_by_pair[p]["observed"], p),
    )
    by_frequency = sorted(
        evaluated_pairs,
        key=lambda p: (-edges_by_pair[p]["observed"], -edges_by_pair[p]["log2_effect"], p),
    )
    confirmed_sorted = sorted(
        confirmed,
        key=lambda p: (-edges_by_pair[p]["replication"]["log2_effect"], -edges_by_pair[p]["observed"], p),
    )

    return {
        "item_type": item_type,
        "mode": mode,
        "coverage": coverage,
        "coverage_counts": {
            "days": len(day_sessions),
            "sessions_total": sum(day_sessions.values()),
            "candidate_pool": len(pair_obs),
            "evaluated_pairs": len(edges_by_pair),
            "truncated": truncated,
            "skipped_oversize_sessions": skipped_oversize,
            "max_session_items": MAX_SESSION_ITEMS,
            "max_candidate_pairs": MAX_CANDIDATE_PAIRS,
        },
        "edges": {
            "evaluated": len(edges_by_pair),
            "positive_effect": len(positive),
            "ranked_top": [_public_edge(p) for p in ranked[:TOP_EDGES]],
            "frequency_top": [_public_edge(p) for p in by_frequency[:10]],
        },
        "discovery": {
            "end_date": DISCOVERY_END_DATE,
            "selected": len(discovery_selected),
            "confirmed": len(confirmed),
            "replication_summary": dict(replication_summary),
            "thresholds": {
                "min_days": min_days,
                "min_sessions": min_obs,
                "log2_effect": DISCOVERY_LOG2_THRESHOLD,
                "replication_q": CONFIRM_Q_THRESHOLD,
            },
            "confirmed_top": [
                _public_edge(p, include_rep_q=True) for p in confirmed_sorted[:TOP_EDGES]
            ],
            "selected_not_confirmed_count": len(discovery_selected) - len(confirmed),
        },
        "_selected_pairs": discovery_selected,
        "_confirmed_pairs": confirmed,
        "_focus": focus_rows,
        "_edges_by_pair": edges_by_pair,
        "_top_keys": [p for p in ranked[:TOP_EDGES]],
    }


def _strip_private(run: dict[str, Any]) -> dict[str, Any]:
    return {k: v for k, v in run.items() if not k.startswith("_")}


def _coverage_summary(records: Sequence[PlayRecord], all_plays: int) -> dict[str, Any]:
    over = [r for r in records if r.over_24h]
    unknown_track = sum(1 for r in records if not r.over_24h and r.track is None)
    unknown_artist = sum(1 for r in records if not r.over_24h and r.artist is None)
    unknown_mode = sum(
        1 for r in records if not r.over_24h and (r.autoplay is None or r.shuffle is None)
    )
    mode_counts: dict[str, dict[str, int]] = {}
    for mode in MODE_ORDER:
        eligible = [r for r in records if not r.over_24h and _mode_matches(r.autoplay, r.shuffle, mode)]
        mode_counts[mode] = {
            "plays": len(eligible),
            "sessions": len({r.session_id for r in eligible}),
            "days": len({r.day for r in eligible}),
        }
    context_buckets = Counter(r.context_bucket for r in records if not r.over_24h)
    distinct_contexts = len({r.context for r in records if not r.over_24h and r.context is not None})
    days = [r.local_date for r in records if not r.over_24h]
    disc_days = {r.local_date for r in records if not r.over_24h and r.period == "discovery"}
    repl_days = {r.local_date for r in records if not r.over_24h and r.period == "replication"}
    return {
        "plays_reconstructed": all_plays,
        "plays_after_over24h_exclusion": all_plays - len(over),
        "over_24h_plays": len(over),
        "over_24h_ms": sum(r.duration_ms for r in over),
        "unknown_track_plays": unknown_track,
        "unknown_artist_plays": unknown_artist,
        "unknown_or_mixed_mode_plays": unknown_mode,
        "mode_counts": mode_counts,
        "context_buckets": dict(sorted(context_buckets.items())),
        "distinct_context_labels": distinct_contexts,
        "first_local_date": min(days) if days else None,
        "last_local_date": max(days) if days else None,
        "discovery_days_with_plays": len(disc_days),
        "replication_days_with_plays": len(repl_days),
        "period_boundary": DISCOVERY_END_DATE,
    }


def _sensitivity_summary(run: dict[str, Any], focus_pairs: Sequence[tuple[str, str]], primary: dict[str, Any]) -> dict[str, Any]:
    focus = run["_focus"]
    observed = 0
    positive = 0
    strong_positive = 0
    replicated_like = 0
    evaluated = 0
    for pair in focus_pairs:
        row = focus.get(pair)
        if row is None:
            continue
        evaluated += 1
        if row["observed"] > 0:
            observed += 1
        if row["log2_effect"] > 0:
            positive += 1
        if row["log2_effect"] >= DISCOVERY_LOG2_THRESHOLD and row["p"] <= 0.05:
            strong_positive += 1
        if row["observed"] > 0 and row["days"] >= MIN_REPLICATION_DAYS and row["log2_effect"] > 0:
            replicated_like += 1
    return {
        "coverage": run["coverage"],
        "focus_selected": len(focus_pairs),
        "focus_evaluated": evaluated,
        "focus_observed": observed,
        "focus_positive_effect": positive,
        "focus_strong_positive": strong_positive,
        "focus_same_direction_with_repeat_days": replicated_like,
    }


def analyze_events(
    event_list: Sequence[Any],
    *,
    expected_segments: int = EXPECTED_SEGMENTS,
    expected_ms: int = EXPECTED_RECORDED_MS,
    run_sensitivity: bool = True,
) -> dict[str, Any]:
    validation = validate_events(event_list, expected_segments, expected_ms)
    records = build_play_records(event_list, PRIMARY_GAP_MINUTES)
    coverage = _coverage_summary(records, len(records))

    networks: dict[str, Any] = {}
    primary_runs: dict[str, dict[str, Any]] = {}
    for item_type in ("artist", "track"):
        run = run_network(records, item_type, PRIMARY_MODE)
        primary_runs[item_type] = run
        networks[item_type] = _strip_private(run)

    sensitivity: dict[str, Any] = {}
    if run_sensitivity:
        sensitivity["modes"] = {}
        for mode in MODE_ORDER:
            if mode == PRIMARY_MODE:
                continue
            mode_entry: dict[str, Any] = {}
            for item_type in ("artist", "track"):
                focus_pairs = primary_runs[item_type]["_selected_pairs"]
                srun = run_network(records, item_type, mode, focus_pairs=focus_pairs, focus_only=True)
                mode_entry[item_type] = _sensitivity_summary(srun, focus_pairs, primary_runs[item_type])
            sensitivity["modes"][mode] = mode_entry

        sensitivity["gaps"] = {}
        for gap in GAP_SENSITIVITY_MINUTES:
            gap_records = records if gap == PRIMARY_GAP_MINUTES else build_play_records(event_list, gap)
            gap_entry: dict[str, Any] = {
                "plays": len(gap_records),
                "sessions": len({r.session_id for r in gap_records}),
            }
            for item_type in ("artist", "track"):
                focus_pairs = primary_runs[item_type]["_selected_pairs"]
                srun = run_network(gap_records, item_type, PRIMARY_MODE, focus_pairs=focus_pairs, focus_only=True)
                gap_entry[item_type] = _sensitivity_summary(srun, focus_pairs, primary_runs[item_type])
            sensitivity["gaps"][str(gap)] = gap_entry

        sensitivity["repeat_days"] = {}
        for threshold in (2, 5):
            entry: dict[str, Any] = {}
            for item_type in ("artist", "track"):
                edges = primary_runs[item_type]["_edges_by_pair"]
                selected = primary_runs[item_type]["_selected_pairs"]
                passed = 0
                for pair in selected:
                    row = edges.get(pair)
                    if row is not None and row["days"] >= threshold and row["observed"] >= MIN_OBS_SESSIONS:
                        passed += 1
                entry[item_type] = {
                    "selected_pairs": len(selected),
                    "selected_meeting_threshold": passed,
                    "threshold_days": threshold,
                }
            sensitivity["repeat_days"][str(threshold)] = entry

    return {
        "module": "cooccurrence",
        "rules": {
            "primary_mode": PRIMARY_MODE,
            "discovery_end_date": DISCOVERY_END_DATE,
            "min_repeat_days": MIN_REPEAT_DAYS,
            "min_sessions": MIN_OBS_SESSIONS,
            "discovery_log2_threshold": DISCOVERY_LOG2_THRESHOLD,
            "confirm_q_threshold": CONFIRM_Q_THRESHOLD,
            "max_session_items": MAX_SESSION_ITEMS,
            "max_candidate_pairs": MAX_CANDIDATE_PAIRS,
            "sensitivity_gap_minutes": list(GAP_SENSITIVITY_MINUTES),
            "effect_definition": "log2((observed+0.5)/(day-stratified expected+0.5))",
            "null": "within-day preservation of item session presence and session sizes",
            "causal_boundary": "associational only; no causal or preference claims",
        },
        "validation": validation,
        "coverage": coverage,
        "networks": networks,
        "sensitivity": sensitivity,
        "limitations": [
            "Co-occurrence is not causal influence, preference, or inferred affinity.",
            "Public library/playlist context and playback mode can induce shared-session co-occurrence; playlist-context counts flag context-confounded pairs.",
            "Cross-session gaps, offline listening, and time between sessions are unobserved; no gap bridging is imputed.",
            "Unknown attribution, unknown/mixed mode, and >24 h anomaly plays are excluded and reported.",
            "Discovery/replication uses one fixed chronological boundary; residual calendar drift within days is not modeled.",
            "Capped session size and candidate pairs exclude some observed pairs; counts of skipped work are reported.",
            "Current library membership is not used, so enrichment/attribution drift remains a limitation.",
        ],
    }


def _fmt_num(value: float, digits: int = 2) -> str:
    if math.isinf(value):
        return "inf"
    return f"{value:.{digits}f}"


def _edge_line(row: dict[str, Any], include_rep: bool = False) -> str:
    a, b = row["pair"]
    ctx = row["contexts"]
    base = (
        f"| {a} | {b} | {row['observed']} | {row['days']} | "
        f"{_fmt_num(row['expected'])} | {_fmt_num(row['ratio'])} | "
        f"{_fmt_num(row['log2_effect'])} [{_fmt_num(row['ci_low'])}, {_fmt_num(row['ci_high'])}] | "
        f"{_fmt_num(row['p'], 4)} | {_fmt_num(row.get('q', 1.0), 4)} | "
        f"{ctx.get('same_context', 0)}/{ctx.get('playlist_context', 0)}/{ctx.get('cross_context', 0)} |"
    )
    if include_rep:
        rep = row["replication"]
        base += (
            f" {rep['sessions']} | {rep['days']} | {_fmt_num(rep['log2_effect'])} | "
            f"{_fmt_num(row.get('replication_q', 1.0), 4)} |"
        )
    return base


def render_markdown(result: dict[str, Any]) -> str:
    val = result["validation"]
    cov = result["coverage"]
    lines = [
        "# Artist and track co-occurrence networks (private, associational only)",
        "",
        "Private report under ignored `analysis/local/`. Contains artist display names and opaque track pseudonyms for interpretability; do not commit. No causal, preference, or affinity claim is made.",
        "",
        "## Validation and coverage",
        "",
        f"- Segments: **{val['segments']}** (expected {val['expected_segments']}, match: **{val['segments_match']}**); recorded duration: **{val['recorded_ms']} ms** (expected {val['expected_recorded_ms']}, match: **{val['recorded_ms_match']}**).",
        f"- Reconstructed plays: **{cov['plays_reconstructed']}**; after excluding >24 h anomaly: **{cov['plays_after_over24h_exclusion']}**; >24 h plays: **{cov['over_24h_plays']}** ({cov['over_24h_ms']} ms).",
        f"- Unknown track plays: **{cov['unknown_track_plays']}**; unknown artist plays: **{cov['unknown_artist_plays']}**; unknown/mixed mode plays: **{cov['unknown_or_mixed_mode_plays']}**.",
        f"- Local dates covered: **{cov['first_local_date']} .. {cov['last_local_date']}** (period-level boundaries only); discovery (<= {cov['period_boundary']}): **{cov['discovery_days_with_plays']}** play-days; replication: **{cov['replication_days_with_plays']}** play-days.",
        f"- Context buckets (non-anomaly plays): {', '.join(f'{k}={v}' for k, v in cov['context_buckets'].items())}; distinct context labels: **{cov['distinct_context_labels']}**.",
        "",
        "### Plays by playback mode",
        "",
        "| mode | plays | sessions | local days |",
        "|---|---:|---:|---:|",
    ]
    for mode, stats in cov["mode_counts"].items():
        lines.append(f"| {mode} | {stats['plays']} | {stats['sessions']} | {stats['days']} |")
    lines.extend([
        "",
        "## Pre-specified rules",
        "",
        "- Primary mode `AUTO_OFF` (autoplay off); other modes are sensitivity strata.",
        "- Session presence only; repeated plays of an item in a session collapse; no bridging across sessions, so long gaps are unobserved.",
        "- Day-stratified null preserves each item's daily session-presence counts and session-size distribution, controlling popularity, session size and calendar drift.",
        "- Effect size is log2((observed+0.5)/(expected+0.5)), separate from support (observed sessions/days); intervals use day-clustered variance.",
        f"- Repeat support: >= {MIN_REPEAT_DAYS} distinct local days and >= {MIN_OBS_SESSIONS} sessions.",
        f"- Chronological discovery <= {DISCOVERY_END_DATE}: >= {MIN_REPEAT_DAYS} days, >= {MIN_DISCOVERY_SESSIONS} sessions, log2 effect >= {DISCOVERY_LOG2_THRESHOLD}; replication >= {MIN_REPLICATION_DAYS} days and >= {MIN_REPLICATION_SESSIONS} sessions, BH q <= {CONFIRM_Q_THRESHOLD} and positive effect.",
        f"- Deterministic caps: skip sessions > {MAX_SESSION_ITEMS} distinct items for pair enumeration; evaluate at most {MAX_CANDIDATE_PAIRS} pairs per network ordered by (-sessions, pair).",
        "- Context columns: same_context / playlist_context / cross_context co-occurrence counts (overlapping categories), separating shared-container context from broader session co-occurrence.",
        "",
    ])

    for item_type in ("artist", "track"):
        net = result["networks"][item_type]
        cc = net["coverage_counts"]
        ds = net["discovery"]
        lines.extend([
            f"## {item_type.capitalize()} network",
            "",
            f"- Eligible plays: **{net['coverage']['eligible_plays']}**; sessions: **{net['coverage']['eligible_sessions']}**; items: **{net['coverage']['eligible_items']}**; days: **{net['coverage']['eligible_days']}**.",
            f"- Observed candidate pairs: **{cc['candidate_pool']}**; evaluated: **{cc['evaluated_pairs']}**; truncated: **{cc['truncated']}**; skipped oversize sessions: **{cc['skipped_oversize_sessions']}**.",
            f"- Positive-effect edges among evaluated: **{net['edges']['positive_effect']}**.",
            f"- Discovery-selected: **{ds['selected']}**; confirmed in replication: **{ds['confirmed']}**; not confirmed: **{ds['selected_not_confirmed_count']}**; failure breakdown: {ds['replication_summary']}.",
            "",
            f"### Top ranked {item_type} associations by effect",
        ])

        lines.extend([
            "",
            "| item A | item B | obs | days | expected | O/E | log2 effect [95% CI] | p | BH q | same/playlist/cross ctx |",
            "|---|---|---:|---:|---:|---:|---|---:|---:|---|",
        ])
        for row in net["edges"]["ranked_top"][:TOP_EXAMPLES]:
            lines.append(_edge_line(row))
        if not net["edges"]["ranked_top"]:
            lines.append("| (none) | | | | | | | | | |")
        lines.extend([
            "",
            f"### Chronologically confirmed {item_type} pairs",
            "",
            "| item A | item B | obs | days | expected | O/E | log2 effect [95% CI] | p | BH q | same/playlist/cross ctx | repl obs | repl days | repl log2 | repl BH q |",
            "|---|---|---:|---:|---:|---:|---|---:|---:|---|---:|---:|---:|---:|",
        ])
        for row in ds["confirmed_top"][:TOP_EXAMPLES]:
            lines.append(_edge_line(row, include_rep=True))
        if not ds["confirmed_top"]:
            lines.append("| (none) | | | | | | | | | | | | | |")
        lines.append("")

    sens = result.get("sensitivity") or {}
    if sens:
        lines.extend(["## Sensitivity checks", ""])
        if sens.get("modes"):
            lines.extend([
                "### Shuffle / autoplay mode sensitivity (discovery-selected pairs)",
                "",
                "| mode | item | eligible plays | sessions | selected | evaluated | observed | positive | strong positive | positive w/ repeat days |",
                "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
            ])
            for mode, entry in sens["modes"].items():
                for item_type in ("artist", "track"):
                    s = entry[item_type]
                    lines.append(
                        f"| {mode} | {item_type} | {s['coverage']['eligible_plays']} | {s['coverage']['eligible_sessions']} | "
                        f"{s['focus_selected']} | {s['focus_evaluated']} | {s['focus_observed']} | "
                        f"{s['focus_positive_effect']} | {s['focus_strong_positive']} | {s['focus_same_direction_with_repeat_days']} |"
                    )
        if sens.get("gaps"):
            lines.extend([
                "",
                "### Session-gap sensitivity (discovery-selected pairs, primary mode)",
                "",
                "| gap min | plays | sessions | item | selected | evaluated | observed | positive | strong positive | positive w/ repeat days |",
                "|---:|---:|---:|---|---:|---:|---:|---:|---:|---:|",
            ])
            for gap, entry in sens["gaps"].items():
                for item_type in ("artist", "track"):
                    s = entry[item_type]
                    lines.append(
                        f"| {gap} | {entry['plays']} | {entry['sessions']} | {item_type} | "
                        f"{s['focus_selected']} | {s['focus_evaluated']} | {s['focus_observed']} | "
                        f"{s['focus_positive_effect']} | {s['focus_strong_positive']} | {s['focus_same_direction_with_repeat_days']} |"
                    )
        if sens.get("repeat_days"):
            lines.extend([
                "",
                "### Repeat-day threshold sensitivity (primary discovery-selected pairs)",
                "",
                "| min days | item | selected | meeting threshold |",
                "|---:|---|---:|---:|",
            ])
            for threshold, entry in sens["repeat_days"].items():
                for item_type in ("artist", "track"):
                    s = entry[item_type]
                    lines.append(f"| {threshold} | {item_type} | {s['selected_pairs']} | {s['selected_meeting_threshold']} |")
        lines.append("")

    lines.extend(["## Limitations", ""])
    for item in result["limitations"]:
        lines.append(f"- {item}")
    lines.append("")
    return "\n".join(lines)


def _atomic_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    try:
        tmp.write_text(text, encoding="utf-8")
        tmp.replace(path)
    except BaseException:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass
        raise


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Artist/track session co-occurrence analysis (private reports)."
    )
    parser.add_argument("--input", default="temp")
    parser.add_argument("--output-md", default=DEFAULT_OUTPUT_MD)
    parser.add_argument("--output-json", default=DEFAULT_OUTPUT_JSON)
    parser.add_argument("--skip-sensitivity", action="store_true")
    args = parser.parse_args(argv)

    try:
        loaded = events_module.load_events(Path(args.input))
    except Exception as exc:  # aggregate-safe error
        print(f"Failed to load events: {type(exc).__name__}", file=sys.stderr)
        return 1
    result = analyze_events(loaded, run_sensitivity=not args.skip_sensitivity)
    val = result["validation"]
    if not (val["segments_match"] and val["recorded_ms_match"]):
        print("Validation mismatch against expected segments/duration", file=sys.stderr)
        return 1
    try:
        _atomic_write(Path(args.output_md), render_markdown(result))
        _atomic_write(
            Path(args.output_json),
            json.dumps(result, indent=2, sort_keys=True) + "\n",
        )
    except OSError as exc:
        print(f"Failed to write report: {type(exc).__name__}", file=sys.stderr)
        return 1
    cov = result["coverage"]
    print(
        f"segments={val['segments']} recorded_ms={val['recorded_ms']} "
        f"plays={cov['plays_reconstructed']} over24h={cov['over_24h_plays']} "
        f"artist_selected={result['networks']['artist']['discovery']['selected']} "
        f"artist_confirmed={result['networks']['artist']['discovery']['confirmed']} "
        f"track_selected={result['networks']['track']['discovery']['selected']} "
        f"track_confirmed={result['networks']['track']['discovery']['confirmed']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
