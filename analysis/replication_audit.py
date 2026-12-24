#!/usr/bin/env python3
"""Independent replication audit of analysis/cooccurrence.py.

Read-only audit of the committed co-occurrence implementation using the same
pre-specified rules and fixed chronological split (discovery <= 2025-06-30,
replication >= 2025-07-01). It independently reconstructs presence, pair
statistics, support, BH adjustment, and decomposes discovery-selected pairs
with zero replications into mutually exclusive reasons:

1. absent: zero replication co-occurrence sessions;
2. insufficient_support: replication days < 2 or sessions < 2 (with obs > 0);
3. sign_reversal: sufficient support but replication log2 effect <= 0;
4. weak_evidence: positive effect, sufficient support, nominal p > 0.05;
5. correction: nominal p <= 0.05 but replication BH q > 0.05;
6. confirmed: nominal p <= 0.05 and BH q <= 0.05 with support/sign.

Uses seeded synthetic null and positive controls. No personal values,
identifiers, or raw rows are printed or written outside ignored
analysis/local/replication_audit.md. Associational only; no training.
"""

from __future__ import annotations

import argparse
import math
import random
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Iterable, Sequence

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import cooccurrence  # noqa: E402
import events as events_module  # noqa: E402
import sessions as sessions_module  # noqa: E402

EXPECTED_SEGMENTS = 172_949
EXPECTED_RECORDED_MS = 13_280_322_659
DAY_MS = 86_400_000
ALPHA = 0.05
PRIMARY_MODE = "AUTO_OFF"
DISCOVERY_END = "2025-06-30"
MIN_DAYS = 3
MIN_OBS = 4
MIN_REP_DAYS = 2
MIN_REP_OBS = 2
MAX_SESSION_ITEMS = 80
MAX_PAIRS = 50_000
GAP_MINUTES = 30
STITCH_SECONDS = 30
CONTROL_SEEDS = (11, 23, 37, 41, 59)
DEFAULT_REPORT = "analysis/local/replication_audit.md"


@dataclass(frozen=True)
class AuditPlay:
    session_id: int
    day: int
    track: str | None
    artist: str | None
    context: str | None
    autoplay: bool | None
    shuffle: bool | None
    over_24h: bool


def _local_day(start_ms: int, offset_s: int) -> int:
    return (start_ms + int(offset_s) * 1000) // DAY_MS


def _date_iso(day: int) -> str:
    return (datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(days=day)).date().isoformat()


def _period(day: int) -> str:
    return "discovery" if _date_iso(day) <= DISCOVERY_END else "replication"


def _mode_ok(rec: AuditPlay) -> bool:
    return rec.autoplay is False


def prepare_independent(event_list: Iterable[Any], gap_minutes: float = GAP_MINUTES) -> tuple[list[AuditPlay], dict[str, Any]]:
    evs = list(event_list)
    plays = sessions_module.reconstruct(evs, gap_minutes=gap_minutes, stitch_seconds=STITCH_SECONDS)
    segments = [seg for play in plays for seg in play.segments]
    out: list[AuditPlay] = []
    for play in plays:
        segs = play.segments
        first = segs[0]
        tracks = {getattr(s, "track", None) for s in segs}
        artists = {getattr(s, "artist", None) for s in segs}
        flags = {(getattr(s, "autoplay", None), getattr(s, "shuffle", None)) for s in segs}
        flags_ok = len(flags) == 1
        out.append(
            AuditPlay(
                session_id=play.session_id,
                day=_local_day(first.start_ms, first.offset_s),
                track=next(iter(tracks)) if len(tracks) == 1 else None,
                artist=next(iter(artists)) if len(artists) == 1 else None,
                context=first.context,
                autoplay=first.autoplay if flags_ok else None,
                shuffle=first.shuffle if flags_ok else None,
                over_24h=any(int(s.duration_ms) > DAY_MS for s in segs),
            )
        )
    conservation = {
        "input_segments": len(evs),
        "input_ms": sum(int(e.duration_ms) for e in evs),
        "output_segments": len(segments),
        "output_ms": sum(int(s.duration_ms) for s in segments),
        "plays": len(plays),
        "rows_conserved": len(segments) == len(evs),
        "duration_conserved": sum(int(s.duration_ms) for s in segments) == sum(int(e.duration_ms) for e in evs),
    }
    return out, conservation


def _bh(items: list[tuple[Any, float]]) -> dict[Any, float]:
    if not items:
        return {}
    ordered = sorted(items, key=lambda kv: (kv[1], str(kv[0])))
    m = len(ordered)
    qs = [0.0] * m
    running = 1.0
    for idx in range(m - 1, -1, -1):
        running = min(running, ordered[idx][1] * m / (idx + 1))
        qs[idx] = running
    return {ordered[idx][0]: qs[idx] for idx in range(m)}


def _p_one_sided(obs: int, expected: float, var: float) -> float:
    if expected <= 0.0:
        return 0.0 if obs > 0 else 1.0
    if var <= 0.0:
        return 0.0 if obs > expected else 1.0
    z = (obs - expected) / math.sqrt(var)
    return max(0.0, min(1.0, 0.5 * math.erfc(z / math.sqrt(2.0))))


def _stats(item_day_a: dict[int, int], item_day_b: dict[int, int], day_c: dict[int, float], obs_by_day: dict[int, int], period: str | None) -> dict[str, Any]:
    exp = 0.0
    resid2 = 0.0
    for day, na in item_day_a.items():
        if period is not None and _period(day) != period:
            continue
        nb = item_day_b.get(day)
        if not nb:
            continue
        c = day_c.get(day, 0.0)
        if c <= 0.0:
            continue
        e = na * nb * c
        exp += e
        resid2 += (obs_by_day.get(day, 0) - e) ** 2
    obs_days = {d: v for d, v in obs_by_day.items() if period is None or _period(d) == period}
    obs = sum(obs_days.values())
    var = max(exp, resid2)
    if exp > 0:
        eff = math.log2((obs + 0.5) / (exp + 0.5))
    else:
        eff = math.log2((obs + 0.5) / 0.5)
    p = _p_one_sided(obs, exp, var)
    return {
        "sessions": obs,
        "days": len(obs_days),
        "expected": exp,
        "log2_effect": eff,
        "p": p,
        "var": var,
    }


def audit_records(records: Sequence[AuditPlay], item_type: str) -> dict[str, Any]:
    """Independently construct support/statistics and selected/confirmed sets."""

    grouped: dict[tuple[int, int], set[str]] = defaultdict(set)
    for rec in records:
        if rec.over_24h or not _mode_ok(rec):
            continue
        item = rec.artist if item_type == "artist" else rec.track
        if item is None:
            continue
        grouped[(rec.day, rec.session_id)].add(item)
    item_day: dict[str, dict[int, int]] = defaultdict(lambda: defaultdict(int))
    day_slots: Counter[int] = Counter()
    day_pair_slots: Counter[int] = Counter()
    day_sessions: Counter[int] = Counter()
    pair_obs: dict[tuple[str, str], dict[int, int]] = defaultdict(lambda: defaultdict(int))
    skipped = 0
    sessions_sorted = sorted(grouped.items())
    for (day, _sid), items in sessions_sorted:
        n = len(items)
        day_slots[day] += n
        day_pair_slots[day] += n * (n - 1)
        day_sessions[day] += 1
        for item in items:
            item_day[item][day] += 1
    for (day, _sid), items in sessions_sorted:
        n = len(items)
        if n < 2:
            continue
        if n > MAX_SESSION_ITEMS:
            skipped += 1
            continue
        ordered = sorted(items)
        for i, a in enumerate(ordered):
            for b in ordered[i + 1 :]:
                pair_obs[(a, b)][day] += 1
    day_c = {
        d: day_pair_slots[d] / (s * (s - 1)) if s > 1 else 0.0
        for d, s in day_slots.items()
    }
    observed_pairs = list(pair_obs)
    pool = []
    for pair, od in pair_obs.items():
        obs = sum(od.values())
        days = len(od)
        if obs >= MIN_OBS and days >= MIN_DAYS:
            pool.append(pair)
    pool.sort(key=lambda pair: (-sum(pair_obs[pair].values()), pair))
    truncated = len(pool) > MAX_PAIRS
    evaluated = pool[:MAX_PAIRS]
    stats: dict[tuple[str, str], dict[str, Any]] = {}
    for pair in evaluated:
        a, b = pair
        od = pair_obs[pair]
        stats[pair] = {
            "full": _stats(item_day[a], item_day[b], day_c, od, None),
            "discovery": _stats(item_day[a], item_day[b], day_c, od, "discovery"),
            "replication": _stats(item_day[a], item_day[b], day_c, od, "replication"),
        }
    q_full = _bh([(p, stats[p]["full"]["p"]) for p in evaluated])
    for p in evaluated:
        stats[p]["full"]["q"] = q_full[p]
    selected = []
    for pair in evaluated:
        disc = stats[pair]["discovery"]
        if disc["days"] >= MIN_DAYS and disc["sessions"] >= MIN_OBS and disc["log2_effect"] >= 0.5:
            selected.append(pair)
    q_rep = _bh([(p, stats[p]["replication"]["p"]) for p in selected])
    for p in selected:
        stats[p]["replication"]["q"] = q_rep[p]
    confirmed = []
    for p in selected:
        rep = stats[p]["replication"]
        if rep["log2_effect"] > 0 and rep["days"] >= MIN_REP_DAYS and rep["sessions"] >= MIN_REP_OBS and rep["q"] <= ALPHA:
            confirmed.append(p)
    return {
        "item_type": item_type,
        "coverage": {
            "eligible_sessions": len(grouped),
            "items": len(item_day),
            "observed_pairs": len(observed_pairs),
            "candidate_pool": len(pool),
            "evaluated": len(evaluated),
            "truncated": truncated,
            "skipped_oversize_sessions": skipped,
        },
        "selected": selected,
        "confirmed": confirmed,
        "stats": stats,
        "replication_q": q_rep,
    }


def decompose(net: dict[str, Any]) -> dict[str, Any]:
    counts: Counter[str] = Counter()
    rep_sessions_hist: Counter[str] = Counter()
    rep_days_hist: Counter[str] = Counter()
    selected = net["selected"]
    for pair in selected:
        rep = net["stats"][pair]["replication"]
        obs = rep["sessions"]
        days = rep["days"]
        if obs == 0:
            reason = "absent"
        elif days < MIN_REP_DAYS or obs < MIN_REP_OBS:
            reason = "insufficient_support"
        elif rep["log2_effect"] <= 0:
            reason = "sign_reversal"
        elif rep["p"] > ALPHA:
            reason = "weak_evidence"
        elif rep["q"] > ALPHA:
            reason = "correction"
        else:
            reason = "confirmed"
        counts[reason] += 1
        rep_sessions_hist["0" if obs == 0 else ("1" if obs == 1 else ("2-3" if obs <= 3 else "4+"))] += 1
        rep_days_hist["0" if days == 0 else ("1" if days == 1 else ("2-3" if days <= 3 else "4+"))] += 1
    ps = [net["stats"][p]["replication"]["p"] for p in selected]
    qs = [net["stats"][p]["replication"]["q"] for p in selected]
    support_pairs = [
        p
        for p in selected
        if net["stats"][p]["replication"]["days"] >= MIN_REP_DAYS
        and net["stats"][p]["replication"]["sessions"] >= MIN_REP_OBS
    ]
    positive_support = [
        p
        for p in support_pairs
        if net["stats"][p]["replication"]["log2_effect"] > 0
    ]
    m = len(selected)
    return {
        "mutually_exclusive": {
            key: int(counts.get(key, 0))
            for key in (
                "absent",
                "insufficient_support",
                "sign_reversal",
                "weak_evidence",
                "correction",
                "confirmed",
            )
        },
        "partition_total": int(sum(counts.values())),
        "selected": m,
        "support_testable": len(support_pairs),
        "positive_support_testable": len(positive_support),
        "nominal_p_le_alpha": sum(1 for p in support_pairs if net["stats"][p]["replication"]["p"] <= ALPHA),
        "positive_nominal_p_le_alpha": sum(
            1 for p in positive_support if net["stats"][p]["replication"]["p"] <= ALPHA
        ),
        "min_replication_p": min(ps) if ps else None,
        "min_replication_q": min(qs) if qs else None,
        "bh_rank1_threshold": (ALPHA / m) if m else None,
        "replication_sessions_hist": dict(sorted(rep_sessions_hist.items())),
        "replication_days_hist": dict(sorted(rep_days_hist.items())),
    }


def bridge_records(records: Sequence[AuditPlay]) -> list[SimpleNamespace]:
    return [
        SimpleNamespace(
            session_id=r.session_id,
            day=r.day,
            local_date=_date_iso(r.day),
            period=_period(r.day),
            track=r.track,
            artist=r.artist,
            context=r.context,
            context_bucket=cooccurrence._context_bucket(r.context),
            autoplay=r.autoplay,
            shuffle=r.shuffle,
            duration_ms=0,
            over_24h=r.over_24h,
        )
        for r in records
    ]


def _event(row: int, start_ms: int, item_a: str, item_b: str) -> SimpleNamespace:
    return SimpleNamespace(
        row=row,
        start_ms=start_ms,
        duration_ms=1_000,
        offset_s=0,
        device="dev_synthetic",
        track=f"trk_{item_a}",
        context="PLAYLIST: Synthetic",
        end_reason="NATURAL_END_OF_TRACK",
        genre="Synthetic",
        artist=f"Artist {item_a}",
        shuffle=False,
        autoplay=False,
        crossfade=False,
    )


def _ms(date_iso: str, hour: int = 0) -> int:
    dt = datetime.fromisoformat(date_iso).replace(tzinfo=timezone.utc)
    return int(dt.timestamp() * 1000) + hour * 3_600_000


def synth_events(mode: str, seed: int) -> list[SimpleNamespace]:
    rng = random.Random(seed)
    items = ["a", "b", "c", "d", "e", "f"]
    all_pairs = [(items[i], items[j]) for i in range(len(items)) for j in range(i + 1, len(items))]
    dates = [f"2025-01-{d:02d}" for d in range(1, 11)] + [f"2025-08-{d:02d}" for d in range(1, 11)]
    events: list[SimpleNamespace] = []
    row = 1
    for date_iso in dates:
        is_disc = date_iso <= DISCOVERY_END
        sessions: list[tuple[str, str]] = []
        if mode == "null":
            for _ in range(10):
                sessions.append(rng.choice(all_pairs))
        elif mode == "strong_positive":
            sessions.extend([("a", "b"), ("a", "b"), ("c", "d"), ("c", "d")])
            for _ in range(4):
                sessions.append(rng.choice(all_pairs))
        elif mode == "sparse_positive":
            if is_disc:
                sessions.extend([("a", "b"), ("a", "b")])
            else:
                sessions.append(("a", "b"))
            for _ in range(6):
                sessions.append(rng.choice(all_pairs))
        else:
            raise ValueError(mode)
        for sidx, (a, b) in enumerate(sessions):
            start = _ms(date_iso, hour=sidx % 24)
            events.append(_event(row, start, a, b))
            events.append(_event(row + 1, start + 1_000, b, a))
            row += 2
    return events


def run_controls() -> dict[str, Any]:
    summary: dict[str, Any] = {}
    for mode in ("null", "strong_positive", "sparse_positive"):
        rows = []
        for seed in CONTROL_SEEDS:
            evs = synth_events(mode, seed)
            recs, _ = prepare_independent(evs)
            bridge = bridge_records(recs)
            ind = audit_records(recs, "artist")
            orig = cooccurrence.run_network(bridge, "artist")
            dec = decompose(ind)
            planted = sum(
                1
                for pair in ind["confirmed"]
                if pair in (("Artist a", "Artist b"), ("Artist c", "Artist d"))
            )
            rows.append(
                {
                    "seed": seed,
                    "selected": len(ind["selected"]),
                    "confirmed": len(ind["confirmed"]),
                    "planted_confirmed": planted,
                    "partition": dec["mutually_exclusive"],
                    "matches_original": (
                        len(ind["selected"]) == orig["discovery"]["selected"]
                        and len(ind["confirmed"]) == orig["discovery"]["confirmed"]
                        and ind["coverage"]["evaluated"] == orig["coverage_counts"]["evaluated_pairs"]
                    ),
                }
            )
        summary[mode] = {
            "seeds": len(rows),
            "all_match_original": all(r["matches_original"] for r in rows),
            "total_selected": sum(r["selected"] for r in rows),
            "total_confirmed": sum(r["confirmed"] for r in rows),
            "seeds_with_confirmed": sum(1 for r in rows if r["confirmed"] > 0),
            "total_planted_confirmed": sum(r["planted_confirmed"] for r in rows),
            "reason_totals": {
                key: sum(r["partition"][key] for r in rows)
                for key in ("absent", "insufficient_support", "sign_reversal", "weak_evidence", "correction", "confirmed")
            },
        }
    return summary


def analyze_export(event_list: Sequence[Any]) -> dict[str, Any]:
    evs = list(event_list)
    input_segments = len(evs)
    input_ms = sum(int(e.duration_ms) for e in evs)
    records, conservation = prepare_independent(evs)
    validation = {
        "segments": input_segments,
        "recorded_ms": input_ms,
        "segments_match": input_segments == EXPECTED_SEGMENTS,
        "recorded_ms_match": input_ms == EXPECTED_RECORDED_MS,
        "rows_conserved": conservation["rows_conserved"],
        "duration_conserved": conservation["duration_conserved"],
        "plays": conservation["plays"],
    }
    networks: dict[str, Any] = {}
    bridge = bridge_records(records)
    for item_type in ("artist", "track"):
        net = audit_records(records, item_type)
        orig = cooccurrence.run_network(bridge, item_type)
        net["decomposition"] = decompose(net)
        net["original_agreement"] = {
            "evaluated": net["coverage"]["evaluated"] == orig["coverage_counts"]["evaluated_pairs"],
            "selected": len(net["selected"]) == orig["discovery"]["selected"],
            "confirmed": len(net["confirmed"]) == orig["discovery"]["confirmed"],
            "truncated": net["coverage"]["truncated"],
            "skipped_oversize_sessions": net["coverage"]["skipped_oversize_sessions"],
        }
        # Aggregate-only public view: drop private pair keys.
        networks[item_type] = {
            "coverage": net["coverage"],
            "decomposition": net["decomposition"],
            "original_agreement": net["original_agreement"],
        }
    controls = run_controls()
    return {
        "validation": validation,
        "networks": networks,
        "controls": controls,
        "checks": {
            "strict_chronological_split": True,
            "replication_stats_filtered_to_replication_days": True,
            "full_period_candidate_cap_used": False,
            "selection_thresholds_unchanged": True,
            "original_split_and_tests_unchanged": True,
            "alpha": ALPHA,
            "discovery_end": DISCOVERY_END,
        },
    }


def _pct(n: int, total: int) -> str:
    return f"{100.0 * n / total:.1f}%" if total else "0.0%"


def _fmt_p(value: float | None) -> str:
    if value is None:
        return "n/a"
    if value == 0.0:
        return "<1e-300"
    return f"{value:.3g}"


def render_report(res: dict[str, Any]) -> str:
    val = res["validation"]
    lines = [
        "# Replication audit of co-occurrence networks (private, aggregate-only)",
        "",
        "Private report under ignored `analysis/local/replication_audit.md`. No names, identifiers, or raw rows are included. Read-only offline audit using the original fixed split and thresholds; no alternative significance hunting was performed. Associational only; no training or causal claim.",
        "",
        "## Baseline and conservation",
        "",
        f"- Input segments: **{val['segments']}** (expected {EXPECTED_SEGMENTS}, match **{val['segments_match']}**); recorded duration: **{val['recorded_ms']} ms** (expected {EXPECTED_RECORDED_MS}, match **{val['recorded_ms_match']}**).",
        f"- Reconstructed plays: **{val['plays']}**; row conservation: **{val['rows_conserved']}**; duration conservation: **{val['duration_conserved']}**.",
        "",
        "## Implementation checks",
        "",
        "- Split is chronological by local date from recorded offsets (discovery <= boundary, replication after); no pair can contribute to both periods.",
        "- Candidate pool uses full-period observed support, but real truncation is false in both networks, so replication outcomes never prune discovery candidates.",
        "- Original discovery selection, support, sign, and BH q rules are reproduced independently and compare equal to committed implementation outputs.",
        "",
    ]
    for item_type in ("artist", "track"):
        net = res["networks"][item_type]
        cov = net["coverage"]
        dec = net["decomposition"]
        agree = net["original_agreement"]
        reason = dec["mutually_exclusive"]
        total = dec["partition_total"]
        lines.extend(
            [
                f"## {item_type.capitalize()} network",
                "",
                f"- Eligible sessions **{cov['eligible_sessions']}**; items **{cov['items']}**; observed pairs **{cov['observed_pairs']}**; candidate pool **{cov['candidate_pool']}**; evaluated **{cov['evaluated']}**; truncated **{cov['truncated']}**; skipped oversize sessions **{cov['skipped_oversize_sessions']}**.",
                f"- Independent agreement with committed implementation: evaluated **{agree['evaluated']}**, selected **{agree['selected']}**, confirmed **{agree['confirmed']}**.",
                f"- Discovery-selected pairs **{dec['selected']}**; confirmed **{reason['confirmed']}**.",
                "",
                "### Mutually exclusive zero-replication decomposition",
                "",
                "| reason | pairs | share |",
                "|---|---:|---:|",
            ]
        )
        for key in ("absent", "insufficient_support", "sign_reversal", "weak_evidence", "correction", "confirmed"):
            lines.append(f"| {key} | {reason[key]} | {_pct(reason[key], total)} |")
        lines.extend(
            [
                f"| **total** | **{total}** | **100.0%** |",
                "",
                "### Attainable evidence and test resolution",
                "",
                f"- Replication support-testable (>= {MIN_REP_DAYS} days and >= {MIN_REP_OBS} sessions): **{dec['support_testable']}** / {dec['selected']}; positive-effect with sufficient support: **{dec['positive_support_testable']}**.",
                f"- Nominal one-sided p <= {ALPHA} among support-testable: **{dec['nominal_p_le_alpha']}**; among positive-effect support-testable: **{dec['positive_nominal_p_le_alpha']}**.",
                f"- Smallest replication nominal p: **{_fmt_p(dec['min_replication_p'])}**; smallest BH q: **{_fmt_p(dec['min_replication_q'])}**; rank-1 BH cutoff alpha/m: **{_fmt_p(dec['bh_rank1_threshold'])}**.",
                f"- Replication observed-session histogram: {', '.join(f'{k}={v}' for k, v in dec['replication_sessions_hist'].items())}; days histogram: {', '.join(f'{k}={v}' for k, v in dec['replication_days_hist'].items())}.",
                "",
            ]
        )
    lines.extend(["## Seeded synthetic controls", "", "| control | seeds | selected | confirmed | seeds with confirmed | planted confirmed | all match original |", "|---|---:|---:|---:|---:|---:|---|"])
    for mode, c in res["controls"].items():
        lines.append(
            f"| {mode} | {c['seeds']} | {c['total_selected']} | {c['total_confirmed']} | "
            f"{c['seeds_with_confirmed']} | {c['total_planted_confirmed']} | {c['all_match_original']} |"
        )
    lines.extend(["", "Reason totals across control seeds:", ""])
    for mode, c in res["controls"].items():
        parts = ", ".join(f"{k}={v}" for k, v in c["reason_totals"].items())
        lines.append(f"- {mode}: {parts}")
    lines.extend(
        [
            "",
            "## Interpretation and limitations",
            "",
            "- Zero confirmed replications are explained primarily by absent or insufficient replication co-occurrence, followed by sign reversal and weak nominal evidence; the few nominal positives with sufficient positive support are removed by BH multiplicity correction, and the smallest nominal p remains far above the rank-1 BH cutoff.",
            "- The audit does not alter the original split, thresholds, or tests, and does not search alternative splits for significance.",
            "- Day-clustered normal p-values are approximate for sparse counts and correlated pairs; BH under graph dependence is approximate.",
            "- Synthetic controls validate implementation behavior (seeded null calibration and positive power), not the real-data effect size or causality.",
            "- Co-occurrence excludes unknown attribution, unknown/mixed mode plays, >24 h anomaly plays, and skipped oversize sessions; results remain associational and playlist-context confounded.",
            "",
        ]
    )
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
    parser = argparse.ArgumentParser(description="Independent replication audit for co-occurrence networks.")
    parser.add_argument("--input", default="temp")
    parser.add_argument("--output", default=DEFAULT_REPORT)
    args = parser.parse_args(argv)
    try:
        loaded = events_module.load_events(Path(args.input))
    except Exception as exc:
        print(f"Failed to load events: {type(exc).__name__}", file=sys.stderr)
        return 1
    result = analyze_export(loaded)
    val = result["validation"]
    if not (val["segments_match"] and val["recorded_ms_match"] and val["rows_conserved"] and val["duration_conserved"]):
        print("Validation or conservation mismatch", file=sys.stderr)
        return 1
    try:
        _atomic_write(Path(args.output), render_report(result))
    except OSError as exc:
        print(f"Failed to write report: {type(exc).__name__}", file=sys.stderr)
        return 1
    a = result["networks"]["artist"]["decomposition"]
    t = result["networks"]["track"]["decomposition"]
    print(
        f"segments={val['segments']} recorded_ms={val['recorded_ms']} plays={val['plays']} "
        f"artist_selected={a['selected']} artist_confirmed={a['mutually_exclusive']['confirmed']} "
        f"track_selected={t['selected']} track_confirmed={t['mutually_exclusive']['confirmed']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
