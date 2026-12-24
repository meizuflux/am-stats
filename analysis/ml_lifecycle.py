#!/usr/bin/env python3
"""Song lifecycle analysis: time from first observed substantial play to
30-day dormancy using Kaplan-Meier survival estimates.

The dataset is built by ``ml_data.load`` with fixed eligibility rules.
Each track contributes one observation beginning at its first eligible
reconstructed play in the observed export.  A track reaches dormancy when a
full 30-day window after its most recent eligible play contains no further
eligible play of that track.  If that endpoint is reached, the event time is
the first dormancy time minus the first play start.  Otherwise the track is
right-censored at the end of observed export coverage.

Export gaps are handled conservatively.  Activity coverage spells are built
from all validated source event segment endpoints, split whenever consecutive
activity timestamps differ by more than the coverage gap threshold (default
7 days; sensitivity 3 and 14 days).  A dormancy event is counted only when the
whole interval from the first play to the dormancy endpoint lies inside one
coverage spell; observations crossing a coverage gap or reaching the end of
the export are censored at the end of the starting spell.  Long gaps are
treated as unobserved rather than assumed silent.

Limitations: single-user observational export, no library membership filter,
first observed play is not necessarily the true first-ever play, track
identity is the exact normalized Song+Album key, 30-day dormancy is an
operational inactivity definition not abandonment or preference, and export
coverage gaps/left truncation can bias survival estimates.

The private report is written under ignored analysis/local/ by default.
Stdout contains aggregate counts only; no personal rows, IDs, or labels.

Run from the repository root:
    uv run --project analysis --extra ml python analysis/ml_lifecycle.py \
        --input temp --output analysis/local/ml_lifecycle.md
"""

from __future__ import annotations

import argparse
import bisect
import math
import os
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import ml_data  # noqa: E402
from ml_contract import Listen  # noqa: E402

DAY_MS = 86_400_000
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/ml_lifecycle.md"
DEFAULT_DORMANCY_DAYS = 30.0
DEFAULT_GAP_DAYS = 7.0
SENSITIVITY_GAP_DAYS = (3.0, 7.0, 14.0)
HORIZON_DAYS = (30.0, 90.0, 180.0, 365.0)


class LifecycleError(Exception):
    """Expected, privacy-safe lifecycle error."""


def build_coverage_spells(
    timestamps: Iterable[int], gap_days: float = DEFAULT_GAP_DAYS
) -> list[tuple[int, int]]:
    """Build observed activity spells from timestamp endpoints."""
    if gap_days <= 0 or not math.isfinite(gap_days):
        raise LifecycleError("gap_days must be a positive finite number")
    gap_ms = int(round(gap_days * DAY_MS))
    ordered = sorted({int(value) for value in timestamps})
    if not ordered:
        return []
    spells: list[tuple[int, int]] = []
    start = ordered[0]
    previous = ordered[0]
    for value in ordered[1:]:
        if value - previous > gap_ms:
            spells.append((start, previous))
            start = value
        previous = value
    spells.append((start, previous))
    return spells


def _spell_for_time(
    spells: Sequence[tuple[int, int]], starts: Sequence[int], value: int
) -> tuple[int, int] | None:
    index = bisect.bisect_right(starts, value) - 1
    if index >= 0 and spells[index][0] <= value <= spells[index][1]:
        return spells[index]
    return None


def track_observation(
    play_times: Sequence[int],
    spells: Sequence[tuple[int, int]],
    *,
    dormancy_days: float = DEFAULT_DORMANCY_DAYS,
    data_end_ms: int | None = None,
) -> tuple[float, bool, str] | None:
    """Return (duration_days, event, censor_reason) for one track."""
    times = sorted(int(value) for value in play_times)
    if not times:
        return None
    dormancy_ms = int(round(dormancy_days * DAY_MS))
    if dormancy_ms <= 0:
        raise LifecycleError("dormancy_days must be positive")
    spell_starts = [start for start, _end in spells]
    start_time = times[0]
    spell = _spell_for_time(spells, spell_starts, start_time)
    if spell is None:
        return (0.0, False, "outside_coverage")
    spell_end = spell[1]
    end_limit = spell_end if data_end_ms is None else min(spell_end, data_end_ms)

    index = 0
    while True:
        target = times[index] + dormancy_ms
        has_next = index + 1 < len(times)
        if has_next and times[index + 1] <= target:
            index += 1
            continue
        break
    if target <= end_limit:
        return ((target - start_time) / DAY_MS, True, "dormancy")
    called_end = int(data_end_ms) if data_end_ms is not None else end_limit
    if spell_end >= called_end and end_limit >= called_end:
        reason = "end_of_export"
    else:
        reason = "coverage_gap"
    censor_at = max(start_time, end_limit)
    return ((censor_at - start_time) / DAY_MS, False, reason)


def kaplan_meier(
    observations: Sequence[tuple[float, bool]],
    *,
    horizons: Sequence[float] = HORIZON_DAYS,
) -> dict[str, Any]:
    """Kaplan-Meier survival curve with Greenwood pointwise 95% intervals."""
    times = sorted({float(t) for t, event in observations if event and t >= 0.0})
    curve: list[dict[str, Any]] = []
    survival = 1.0
    greenwood = 0.0
    for t in times:
        at_risk = sum(1 for d, _e in observations if d >= t)
        events = sum(1 for d, e in observations if d == t and e)
        if at_risk <= 0 or events <= 0:
            continue
        if events >= at_risk:
            survival = 0.0
            greenwood = math.inf
        else:
            survival *= 1.0 - events / at_risk
            greenwood += events / (at_risk * (at_risk - events))
        if survival <= 0.0 or not math.isfinite(greenwood):
            lower = upper = 0.0
        else:
            se = survival * math.sqrt(greenwood)
            lower = max(0.0, survival - 1.96 * se)
            upper = min(1.0, survival + 1.96 * se)
        curve.append(
            {
                "time_days": round(t, 6),
                "at_risk": at_risk,
                "events": events,
                "survival": survival,
                "ci_lower": lower,
                "ci_upper": upper,
            }
        )

    def step(time_days: float) -> dict[str, Any]:
        at_risk = sum(1 for d, _e in observations if d >= time_days)
        events_by = sum(
            1 for d, e in observations if e and d <= time_days and d >= 0.0
        )
        censored_by = sum(
            1 for d, e in observations if (not e) and d <= time_days
        )
        relevant = [point for point in curve if point["time_days"] <= time_days]
        if not relevant:
            return {
                "time_days": time_days,
                "at_risk": at_risk,
                "events_by": events_by,
                "censored_by": censored_by,
                "survival": 1.0,
                "ci_lower": 1.0,
                "ci_upper": 1.0,
            }
        last = relevant[-1]
        return {
            "time_days": time_days,
            "at_risk": at_risk,
            "events_by": events_by,
            "censored_by": censored_by,
            "survival": last["survival"],
            "ci_lower": last["ci_lower"],
            "ci_upper": last["ci_upper"],
        }

    median = next(
        (point["time_days"] for point in curve if point["survival"] <= 0.5), None
    )
    return {
        "observations": len(observations),
        "events": sum(1 for _d, e in observations if e),
        "censored": sum(1 for _d, e in observations if not e),
        "curve": curve,
        "horizons": [step(float(h)) for h in horizons],
        "median_days": median,
        "max_followup_days": max((d for d, _e in observations), default=0.0),
    }


def _observations_for_gap(
    tracks: Mapping[str, Sequence[int]],
    source_times: Sequence[int],
    *,
    gap_days: float,
    dormancy_days: float,
) -> tuple[list[tuple[float, bool]], dict[str, Any]]:
    spells = build_coverage_spells(source_times, gap_days)
    data_end = max(source_times) if source_times else None
    observations: list[tuple[float, bool]] = []
    reasons: dict[str, int] = defaultdict(int)
    for play_times in tracks.values():
        result = track_observation(
            play_times,
            spells,
            dormancy_days=dormancy_days,
            data_end_ms=data_end,
        )
        if result is None:
            continue
        duration, event, reason = result
        observations.append((duration, event))
        reasons[reason] += 1
    return observations, {
        "spells": len(spells),
        "gaps": max(0, len(spells) - 1),
        "reasons": dict(sorted(reasons.items())),
    }


def analyze(
    listens: Sequence[Listen],
    source_times: Sequence[int],
    diagnostics: Mapping[str, Any] | None = None,
    *,
    gap_days: float = DEFAULT_GAP_DAYS,
    dormancy_days: float = DEFAULT_DORMANCY_DAYS,
) -> dict[str, Any]:
    """Run lifecycle analysis from eligible listens and source activity clock."""
    tracks: dict[str, list[int]] = defaultdict(list)
    for listen in listens:
        tracks[listen.track].append(int(listen.start_ms))
    if not source_times and tracks:
        source_times = sorted(
            {value for times in tracks.values() for value in times}
        )
        source_times = sorted(
            set(source_times)
            | {int(listen.end_ms) for listen in listens}
            | {int(listen.start_ms) for listen in listens}
        )

    observations, coverage = _observations_for_gap(
        tracks,
        source_times,
        gap_days=gap_days,
        dormancy_days=dormancy_days,
    )
    km = kaplan_meier(observations)

    sensitivity: list[dict[str, Any]] = []
    seen_gaps: set[float] = set()
    for gap in tuple(SENSITIVITY_GAP_DAYS) + (float(gap_days),):
        if gap in seen_gaps:
            continue
        seen_gaps.add(gap)
        obs, cov = _observations_for_gap(
            tracks,
            source_times,
            gap_days=gap,
            dormancy_days=dormancy_days,
        )
        alt = kaplan_meier(obs)
        sensitivity.append(
            {
                "gap_days": gap,
                "spells": cov["spells"],
                "gaps": cov["gaps"],
                "events": alt["events"],
                "censored": alt["censored"],
                "median_days": alt["median_days"],
                "survival_90d": next(
                    point["survival"]
                    for point in alt["horizons"]
                    if point["time_days"] == 90.0
                ),
            }
        )
    sensitivity.sort(key=lambda item: item["gap_days"])

    reasons = coverage["reasons"]
    source_span_days = (
        (max(source_times) - min(source_times)) / DAY_MS if source_times else 0.0
    )
    gaps_by_threshold = {}
    if source_times:
        ordered = sorted({int(v) for v in source_times})
        diffs = [
            ordered[i + 1] - ordered[i] for i in range(len(ordered) - 1)
        ]
        for label, threshold_days in (
            ("over_24h", 1.0),
            ("over_7d", 7.0),
            ("over_30d", 30.0),
        ):
            threshold_ms = int(threshold_days * DAY_MS)
            matching = [d for d in diffs if d > threshold_ms]
            gaps_by_threshold[label] = {
                "count": len(matching),
                "total_days": round(sum(matching) / DAY_MS, 3),
                "max_days": round(max(matching) / DAY_MS, 3) if matching else 0.0,
            }

    return {
        "parameters": {
            "dormancy_days": dormancy_days,
            "coverage_gap_days": gap_days,
            "substantial_play_ms": ml_data.SUBSTANTIAL_PLAY_MS,
        },
        "diagnostics": dict(diagnostics) if diagnostics is not None else {},
        "cohort": {
            "tracks": len(tracks),
            "eligible_listens": len(listens),
            "first_play_observations": len(observations),
            "dormancy_events": km["events"],
            "censored": km["censored"],
            "censored_coverage_gap": reasons.get("coverage_gap", 0),
            "censored_end_of_export": reasons.get("end_of_export", 0),
            "censored_outside_coverage": reasons.get("outside_coverage", 0),
        },
        "coverage": {
            "source_span_days": round(source_span_days, 3),
            "spells": coverage["spells"],
            "gaps": coverage["gaps"],
            "gaps_by_threshold": gaps_by_threshold,
        },
        "kaplan_meier": km,
        "sensitivity_gap_days": sensitivity,
        "limitations": [
            "Single-user observational export; no causal, preference, abandonment, or clinical claim is made.",
            "Track identity is the exact normalized Song Name + Album Name key from the shared event table; missing tracks and anonymous rows are excluded.",
            "The clock starts at the first observed eligible substantial play; earlier unobserved history is left-truncated and is not reconstructed.",
            "Dormancy is operational: 30 days without another eligible substantial play of the same track, not intent or dislike.",
            "Long activity gaps are treated as unobserved export coverage; observations crossing a gap are right-censored at the end of their starting spell.",
            "Source activity spells use a coverage gap threshold; sensitivity to 3, 7 and 14 days is reported.",
            "Current library membership is not used, so removed or edited historical tracks are not filtered out.",
            "Kaplan-Meier assumes censoring is non-informative with respect to dormancy timing; export gaps and end-of-export censoring may violate this, so estimates are descriptive.",
            "Greenwood pointwise intervals are approximate and become unstable in small risk sets and at late follow-up.",
        ],
    }


def _fmt_num(value: Any, digits: int = 3) -> str:
    if value is None:
        return "not reached"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, int):
        return f"{value:,}"
    if isinstance(value, float):
        if not math.isfinite(value):
            return "n/a"
        return f"{value:,.{digits}f}"
    return str(value)


def _fmt_pct(value: Any, digits: int = 1) -> str:
    if value is None or not isinstance(value, (int, float)):
        return "n/a"
    return f"{100.0 * value:.{digits}f}%"


def render_markdown(report: Mapping[str, Any]) -> str:
    params = report["parameters"]
    diag = report.get("diagnostics", {})
    selection = diag.get("selection", {})
    conservation = diag.get("conservation", {})
    cohort = report["cohort"]
    coverage = report["coverage"]
    km = report["kaplan_meier"]
    lines: list[str] = []
    lines.append("# Song lifecycle: time to 30-day dormancy")
    lines.append("")
    lines.append(
        "Private aggregate report. No personal rows, track labels, or identifiers are included. "
        "Descriptive survival analysis only; no causal or preference claims."
    )
    lines.append("")
    lines.append("## 1. Dataset selection and conservation")
    lines.append("")
    if conservation:
        lines.append(
            f"- Conservation validated before filtering: **{_fmt_num(conservation.get('segments'))}** source segments "
            f"({_fmt_num(conservation.get('segment_ms'))} ms) reconstructed into "
            f"**{_fmt_num(conservation.get('plays'))}** plays ({_fmt_num(conservation.get('play_ms'))} ms); row coverage and duration match exactly."
        )
    if selection:
        lines.append(
            f"- Source segments: {_fmt_num(selection.get('source_segments'))}; reconstructed plays: "
            f"{_fmt_num(selection.get('reconstructed_plays'))}; eligible listens: "
            f"**{_fmt_num(selection.get('eligible_listens'))}**; eligible tracks: "
            f"**{_fmt_num(selection.get('eligible_tracks'))}**."
        )
        lines.append(
            f"- Sequential exclusions: unknown track {_fmt_num(selection.get('excluded_unknown_track'))}, "
            f"structural Item Type {_fmt_num(selection.get('excluded_structural_item_type'))}, "
            f"over 24 h {_fmt_num(selection.get('excluded_over_24h'))}, "
            f"under 30 s {_fmt_num(selection.get('excluded_under_30s'))}."
        )
    for note in diag.get("notes", []):
        lines.append(f"- {note}")
    lines.append("")
    lines.append("## 2. Cohort and export coverage")
    lines.append("")
    lines.append(
        f"- Dormancy definition: {_fmt_num(params['dormancy_days'])} days without a subsequent eligible substantial play "
        f"(threshold {_fmt_num(params['substantial_play_ms'])} ms)."
    )
    lines.append(
        f"- First-play observations: **{_fmt_num(cohort['first_play_observations'])}** tracks; "
        f"dormancy events: **{_fmt_num(cohort['dormancy_events'])}**; censored: "
        f"**{_fmt_num(cohort['censored'])}** (coverage gap {_fmt_num(cohort['censored_coverage_gap'])}, "
        f"end of export {_fmt_num(cohort['censored_end_of_export'])}, "
        f"outside coverage {_fmt_num(cohort['censored_outside_coverage'])})."
    )
    lines.append(
        f"- Source activity span: {_fmt_num(coverage['source_span_days'])} days; "
        f"coverage spells at {_fmt_num(params['coverage_gap_days'])}-day gap threshold: "
        f"**{_fmt_num(coverage['spells'])}** spells, **{_fmt_num(coverage['gaps'])}** gaps."
    )
    for label, block in coverage["gaps_by_threshold"].items():
        lines.append(
            f"- Source timestamp gaps {label}: {_fmt_num(block['count'])}, total "
            f"{_fmt_num(block['total_days'])} days, largest {_fmt_num(block['max_days'])} days."
        )
    lines.append("")
    lines.append("## 3. Kaplan-Meier survival (dormancy-free)")
    lines.append("")
    lines.append(
        f"- Median time to dormancy: **{_fmt_num(km['median_days'])} days** "
        f"({_fmt_num(km['events'])} events / {_fmt_num(km['observations'])} tracks; "
        f"max follow-up {_fmt_num(km['max_followup_days'])} days)."
    )
    lines.append("")
    lines.append(
        "| Horizon (days) | At risk | Events by horizon | Censored by horizon | Survival | 95% CI |"
    )
    lines.append("|---:|---:|---:|---:|---:|---|")
    for row in km["horizons"]:
        lines.append(
            f"| {_fmt_num(row['time_days'], 0)} | {_fmt_num(row['at_risk'])} | "
            f"{_fmt_num(row['events_by'])} | {_fmt_num(row['censored_by'])} | "
            f"{_fmt_pct(row['survival'])} | "
            f"{_fmt_pct(row['ci_lower'])} to {_fmt_pct(row['ci_upper'])} |"
        )
    lines.append("")
    lines.append(
        "Survival is the estimated probability that a track observed at its first substantial play "
        "has not yet reached 30-day dormancy by the horizon. Censoring includes export coverage gaps "
        "and the end of the export; Greenwood intervals are approximate."
    )
    lines.append("")
    lines.append("## 4. Sensitivity to coverage gap threshold")
    lines.append("")
    lines.append(
        "| Coverage gap (days) | Spells | Gaps | Events | Censored | Median (days) | 90-day survival |"
    )
    lines.append("|---:|---:|---:|---:|---:|---:|---:|")
    for row in report["sensitivity_gap_days"]:
        lines.append(
            f"| {_fmt_num(row['gap_days'], 1)} | {_fmt_num(row['spells'])} | "
            f"{_fmt_num(row['gaps'])} | {_fmt_num(row['events'])} | "
            f"{_fmt_num(row['censored'])} | {_fmt_num(row['median_days'])} | "
            f"{_fmt_pct(row['survival_90d'])} |"
        )
    lines.append("")
    lines.append("## 5. Limitations")
    lines.append("")
    for item in report["limitations"]:
        lines.append(f"- {item}")
    lines.append("")
    return "\n".join(lines)


def write_atomic(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + f".tmp.{os.getpid()}")
    try:
        temporary.write_text(content, encoding="utf-8")
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def run(
    input_path: str | os.PathLike[str],
    output_path: str | os.PathLike[str] = DEFAULT_OUTPUT,
    *,
    gap_days: float = DEFAULT_GAP_DAYS,
) -> dict[str, Any]:
    listens, source_times, diagnostics = ml_data.load_with_source(
        Path(input_path)
    )
    report = analyze(
        listens,
        source_times,
        diagnostics,
        gap_days=gap_days,
    )
    write_atomic(Path(output_path), render_markdown(report))
    return report


def format_summary(report: Mapping[str, Any]) -> str:
    cohort = report["cohort"]
    km = report["kaplan_meier"]
    return (
        f"ml_lifecycle: eligible_listens={cohort['eligible_listens']} "
        f"eligible_tracks={cohort['tracks']} "
        f"events={km['events']} censored={km['censored']} "
        f"median_days={_fmt_num(km['median_days'])} "
        f"coverage_spells={report['coverage']['spells']}"
    )


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    parser.add_argument("--gap-days", type=float, default=DEFAULT_GAP_DAYS)
    parser.add_argument(
        "--dormancy-days", type=float, default=DEFAULT_DORMANCY_DAYS
    )
    args = parser.parse_args(argv)
    try:
        import export_cache

        output = Path(args.output)
        key = None
        try:
            activity_dir = ml_data.events_module.dashboard.locate_activity_dir(Path(args.input))
            modules = [sys.modules[__name__], ml_data]
            for name in ("event_cache", "events", "sessions", "dashboard", "library"):
                module = sys.modules.get(name)
                if module is not None:
                    modules.append(module)
            key = export_cache.compute_key(
                "ml_lifecycle",
                1,
                inputs=[
                    ("play_activity", activity_dir / ml_data.events_module.library.PLAY_ACTIVITY_CSV),
                    ("tracks", activity_dir / ml_data.events_module.library.TRACKS_ZIP),
                    ("daily_tracks", activity_dir / ml_data.events_module.library.DAILY_TRACKS_CSV),
                ],
                options={
                    "input": str(args.input),
                    "output": str(args.output),
                    "gap_days": args.gap_days,
                    "dormancy_days": args.dormancy_days,
                },
                modules=modules,
            )
            cached = export_cache.load_cached(
                "ml_lifecycle", 1, key, ["report", "stdout"]
            )
            if cached is not None:
                output.parent.mkdir(parents=True, exist_ok=True)
                export_cache.write_atomic_bytes(output, cached["report"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except Exception:
            key = None
        listens, source_times, diagnostics = ml_data.load_with_source(
            Path(args.input)
        )
        report = analyze(
            listens,
            source_times,
            diagnostics,
            gap_days=args.gap_days,
            dormancy_days=args.dormancy_days,
        )
        write_atomic(Path(args.output), render_markdown(report))
        stdout_text = format_summary(report) + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "ml_lifecycle",
                1,
                key,
                {
                    "report": Path(output).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except (LifecycleError, ml_data.DatasetError, OSError, ValueError) as exc:
        print(f"ml_lifecycle: error: {exc}", file=sys.stderr)
        return 2
    except Exception as exc:  # events.EventsError without importing raw details
        print(f"ml_lifecycle: error: {type(exc).__name__}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
