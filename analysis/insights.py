#!/usr/bin/env python3
"""Deterministic descriptive insights for the private Replay archive.

Reads ``analysis/local/replay.json`` and atomically writes
``analysis/local/insights.json``.  The module uses only the Python standard
library, makes no network requests, and keeps all personal values out of
stdout/stderr (the CLI prints aggregate counts only).
"""

from __future__ import annotations

import argparse
import calendar
import json
import os
import private_io
import re
import sys
import tempfile
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path
from typing import Any

DEFAULT_INPUT = Path("analysis/local/replay.json")
DEFAULT_OUTPUT = Path("analysis/local/insights.json")

# Comparable-support thresholds for matched-calendar comparisons.
MIN_WINDOW_DAYS = 5
MIN_ACTIVE_DAYS = 3
MAX_TOP = 10
MIN_ROTATION_ITEMS = 5
MIN_RANK_SHIFT = 2
MIN_RECORD_HISTORY = 2
MIN_PEAK_MONTHS = 2

KEY_RE = re.compile(r"^(\d{4})(?:-(0[1-9]|1[0-2]))?$")
ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")

MONTH_NAMES = (
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
)

# kind -> (novelty, diversity), each in [0, 1].
KIND_PARAMS: dict[str, tuple[float, float]] = {
    "volume_comparison": (0.65, 0.75),
    "top_five_share": (0.45, 0.65),
    "breadth": (0.35, 0.60),
    "rotation": (0.80, 0.75),
    "artist_dominance": (0.45, 0.65),
    "artist_rank_change": (0.75, 0.70),
    "peak_month": (0.60, 0.70),
    "active_day_intensity": (0.40, 0.60),
    "streak": (0.55, 0.65),
    "volume_record": (0.90, 0.80),
    "streak_record": (0.85, 0.80),
    "weekday_rhythm": (0.50, 0.65),
    "daily_consistency": (0.55, 0.65),
    "year_over_year": (0.70, 0.70),
}

SCORE_WEIGHTS = {"support": 0.30, "effect": 0.35, "novelty": 0.20, "diversity": 0.15}
DIVERSITY_DECAY = 0.95
PRESENTATION_VERSION = 1
MAX_ARTIST_MOVERS = 5


class ArchiveError(ValueError):
    """Raised when the Replay archive does not match the shared contract."""


@dataclass
class Candidate:
    id: str
    kind: str
    period: str
    title: str
    detail: str
    evidence: str
    comparison: str | None
    support: float
    effect: float
    novelty: float
    diversity: float
    raw_score: float
    presentation: dict[str, Any] | None = None


# ---------------------------------------------------------------------------
# Dates, labels, formatting


def parse_iso(value: Any) -> date | None:
    if not isinstance(value, str) or not ISO_RE.match(value):
        return None
    try:
        return date.fromisoformat(value)
    except ValueError:
        return None


def is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def period_granularity(key: str) -> str:
    return "year" if len(key) == 4 else "month"


def calendar_bounds(key: str) -> tuple[date, date]:
    year = int(key[:4])
    if len(key) == 4:
        return date(year, 1, 1), date(year, 12, 31)
    month = int(key[5:7])
    last = calendar.monthrange(year, month)[1]
    return date(year, month, 1), date(year, month, last)


def previous_key(key: str) -> str | None:
    if len(key) == 4:
        year = int(key) - 1
        return f"{year:04d}" if year >= 1 else None
    year, month = int(key[:4]), int(key[5:7])
    if month == 1:
        year -= 1
        month = 12
    else:
        month -= 1
    return f"{year:04d}-{month:02d}" if year >= 1 else None


def period_label(key: str) -> str:
    if len(key) == 4:
        return key
    return f"{MONTH_NAMES[int(key[5:7]) - 1]} {key[:4]}"


def format_duration(milliseconds: float) -> str:
    hours = milliseconds / 3_600_000
    if milliseconds < 3_600_000:
        minutes = int(round(milliseconds / 60_000))
        return f"{minutes} minute" if minutes == 1 else f"{minutes} minutes"
    if abs(hours - 1.0) < 0.05:
        return "1 hour"
    return f"{hours:.1f} hours"


def format_pct(value: float, digits: int = 1) -> str:
    return f"{value * 100:.{digits}f}%"


def clamp(value: float, low: float = 0.0, high: float = 1.0) -> float:
    return max(low, min(high, value))


def round6(value: float) -> float:
    return round(float(value), 6)


# ---------------------------------------------------------------------------
# Structured presentation payload (additive, optional for older readers)
#
# Every insight keeps its legacy `title`, `detail`, `evidence`, `score` and
# `comparison` fields unchanged. `presentation` adds a human-facing layer:
#   version     int, currently 1
#   kicker      short category label
#   statement   at-a-glance headline sentence
#   context     period/filter context line
#   delta       {text, direction: up|down|flat, caption}
#   stat        {value, label, caption?}
#   comparison  {unit, current:{label,value,valueText}, prior:{...}}
#   metrics     up to 5 {label, value, caption?, deltaText?, direction?}
#   visual      {type: comparison|bars|share|day_strip|movement, ...}
#   drivers     1-3 factual plain-language observations
#   artists     optional {title, subtitle, movers:[...], comparedCount, capped}
# `artists` is only emitted for strict matched comparisons (equal day count
# and prior retained cutoff == matched cutoff) or single-period ranked mixes.
# All numbers in presentation are derived from archive fields only.


def _compact_duration(milliseconds: float) -> str:
    if milliseconds <= 0:
        return "0m"
    if milliseconds < 3_600_000:
        return f"{max(1, int(round(milliseconds / 60_000)))}m"
    hours = milliseconds / 3_600_000
    if hours >= 10:
        rounded = round(hours)
        if abs(hours - rounded) < 0.05:
            return f"{int(rounded)}h"
    return f"{hours:.1f}h"


def _share_text(share: float) -> str:
    return format_pct(clamp(share), 0 if share >= 0.1 else 1)


def _pct_change(current: float, prior: float) -> float | None:
    if prior <= 0:
        return None
    return (current - prior) / prior * 100.0


def _delta_payload(pct: float | None, caption: str | None = None, flat: float = 2.0) -> dict[str, Any] | None:
    if pct is None:
        return None
    if abs(pct) < flat:
        return {"text": "0%", "direction": "flat", "caption": caption}
    return {"text": f"{pct:+.0f}%", "direction": "up" if pct > 0 else "down", "caption": caption}


def _metric(
    label: str,
    value: str,
    caption: str | None = None,
    delta_text: str | None = None,
    direction: str | None = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {"label": label, "value": value}
    if caption:
        item["caption"] = caption
    if delta_text is not None:
        item["deltaText"] = delta_text
        item["direction"] = direction or "flat"
    return item


def _comparison_pair(
    unit: str,
    current_label: str,
    current_value: float,
    current_text: str,
    prior_label: str,
    prior_value: float,
    prior_text: str,
) -> dict[str, Any]:
    return {
        "unit": unit,
        "current": {
            "label": current_label,
            "value": round6(current_value),
            "valueText": current_text,
        },
        "prior": {
            "label": prior_label,
            "value": round6(prior_value),
            "valueText": prior_text,
        },
    }


def _presentation(
    *,
    kicker: str,
    statement: str,
    context: str | None = None,
    delta: dict[str, Any] | None = None,
    stat: dict[str, Any] | None = None,
    comparison: dict[str, Any] | None = None,
    metrics: list[dict[str, Any]] | None = None,
    visual: dict[str, Any] | None = None,
    drivers: list[str] | None = None,
    artists: dict[str, Any] | None = None,
) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "version": PRESENTATION_VERSION,
        "kicker": kicker,
        "statement": statement,
    }
    if context:
        payload["context"] = context
    if delta:
        payload["delta"] = delta
    if stat:
        payload["stat"] = stat
    if comparison:
        payload["comparison"] = comparison
    if metrics:
        payload["metrics"] = metrics[:5]
    if visual:
        payload["visual"] = visual
    if drivers:
        clean = [text for text in drivers if text]
        if clean:
            payload["drivers"] = clean[:3]
    if artists and artists.get("movers"):
        payload["artists"] = artists
    return payload


def _volume_metrics(
    cur_ms: int,
    prev_ms: int,
    cur_plays: int,
    prev_plays: int,
    cur_active: int,
    prev_active: int,
) -> list[dict[str, Any]]:
    time_pct = _pct_change(cur_ms, prev_ms)
    active_pct = _pct_change(cur_active, prev_active)
    plays_pct = _pct_change(cur_plays, prev_plays) if cur_plays > 0 and prev_plays > 0 else None
    cur_day = cur_ms / cur_active
    prev_day = prev_ms / prev_active
    day_pct = _pct_change(cur_day, prev_day)

    def delta(pct: float | None) -> tuple[str | None, str | None]:
        if pct is None:
            return None, None
        payload = _delta_payload(pct)
        assert payload is not None
        return payload["text"], payload["direction"]

    text, direction = delta(time_pct)
    metrics = [_metric("Listening time", _compact_duration(cur_ms), f"vs {_compact_duration(prev_ms)} prior", text, direction)]
    text, direction = delta(active_pct)
    metrics.append(_metric("Active days", str(cur_active), f"vs {prev_active} prior", text, direction))
    text, direction = delta(plays_pct)
    metrics.append(_metric("Plays", f"{cur_plays:,}", f"vs {prev_plays:,} prior", text, direction))
    text, direction = delta(day_pct)
    metrics.append(
        _metric("Per active day", _compact_duration(cur_day), f"vs {_compact_duration(prev_day)} prior", text, direction)
    )
    if cur_plays > 0 and prev_plays > 0:
        cur_per_play = cur_ms / cur_plays
        prev_per_play = prev_ms / prev_plays
        text, direction = delta(_pct_change(cur_per_play, prev_per_play))
        metrics.append(
            _metric(
                "Per play",
                f"{cur_per_play / 60_000:.1f} min",
                f"vs {prev_per_play / 60_000:.1f} min prior",
                text,
                direction,
            )
        )
    return metrics


def _volume_drivers(
    cur_ms: int,
    prev_ms: int,
    cur_plays: int,
    prev_plays: int,
    cur_active: int,
    prev_active: int,
    window_days: int,
    prior_window_days: int,
) -> list[str]:
    drivers: list[str] = []
    if cur_active == prev_active:
        drivers.append(f"Active days held even at {cur_active} across the matched {window_days}-day window.")
    elif cur_active > prev_active:
        drivers.append(
            f"You were active on {cur_active} days, {cur_active - prev_active} more than the "
            f"{prev_active} in the prior {'window' if prior_window_days == window_days else 'period'}."
        )
    else:
        drivers.append(
            f"You were active on {cur_active} days, {prev_active - cur_active} fewer than the "
            f"{prev_active} in the prior {'window' if prior_window_days == window_days else 'period'}."
        )
    cur_day = cur_ms / cur_active
    prev_day = prev_ms / prev_active
    day_pct = _pct_change(cur_day, prev_day)
    assert day_pct is not None
    if abs(day_pct) < 2:
        drivers.append(f"Time per active day was about flat at {_compact_duration(cur_day)}.")
    else:
        drivers.append(
            f"Time per active day moved from {_compact_duration(prev_day)} to "
            f"{_compact_duration(cur_day)} ({day_pct:+.0f}%)."
        )
    if cur_plays > 0 and prev_plays > 0:
        cur_ppd = cur_plays / cur_active
        prev_ppd = prev_plays / prev_active
        cur_per_play = cur_ms / cur_plays
        prev_per_play = prev_ms / prev_plays
        ppd_pct = _pct_change(cur_ppd, prev_ppd)
        play_pct = _pct_change(cur_per_play, prev_per_play)
        assert ppd_pct is not None and play_pct is not None
        play_clause = (
            "stayed flat"
            if abs(ppd_pct) < 2
            else f"moved {ppd_pct:+.0f}%"
        )
        drivers.append(
            f"Plays per active day {play_clause} at {cur_ppd:.1f} (prior {prev_ppd:.1f}), "
            f"while average time per play moved from {prev_per_play / 60_000:.1f} to "
            f"{cur_per_play / 60_000:.1f} minutes ({play_pct:+.0f}%)."
        )
    return drivers[:3]


def _artist_entry_base(
    name: str,
    *,
    status: str,
    prior_rank: int | None,
    current_rank: int | None,
    prior_share: float | None,
    current_share: float | None,
    prior_ms: int | None,
    current_ms: int | None,
) -> dict[str, Any]:
    if status == "top" and current_share is not None:
        return {
            "name": name,
            "status": "top",
            "priorRank": None,
            "currentRank": current_rank,
            "priorShare": None,
            "currentShare": round6(clamp(current_share)),
            "shareDeltaPct": 0.0,
            "direction": "flat",
            "rankText": f"#{current_rank}",
            "shareText": _share_text(current_share),
            "timeText": _compact_duration(current_ms or 0),
            "deltaText": None,
        }
    if prior_share is not None and current_share is not None:
        delta_pts = (current_share - prior_share) * 100.0
        delta_text = f"{delta_pts:+.1f} pts" if abs(delta_pts) < 10 else f"{delta_pts:+.0f} pts"
        share_direction = "flat" if abs(delta_pts) < 0.5 else ("up" if delta_pts > 0 else "down")
        share_text = f"{_share_text(prior_share)} → {_share_text(current_share)}"
    elif current_share is not None:
        delta_pts = current_share * 100.0
        delta_text = f"{_share_text(current_share)} new"
        share_direction = "up"
        share_text = f"— → {_share_text(current_share)}"
    else:
        delta_pts = -(prior_share or 0.0) * 100.0
        delta_text = f"was {_share_text(prior_share or 0.0)}"
        share_direction = "down"
        share_text = f"{_share_text(prior_share or 0.0)} → —"
    if prior_rank is not None and current_rank is not None:
        if prior_rank == current_rank:
            rank_text = f"#{current_rank}"
        else:
            rank_text = f"#{prior_rank} → #{current_rank}"
    elif current_rank is not None:
        rank_text = f"New in top {MAX_TOP}"
    else:
        rank_text = f"Left top {MAX_TOP}"
    if prior_ms is not None and current_ms is not None:
        time_text = f"{_compact_duration(prior_ms)} → {_compact_duration(current_ms)}"
    elif current_ms is not None:
        time_text = f"{_compact_duration(current_ms)}"
    elif prior_ms is not None:
        time_text = f"was {_compact_duration(prior_ms)}"
    else:
        time_text = ""
    return {
        "name": name,
        "status": status,
        "priorRank": prior_rank,
        "currentRank": current_rank,
        "priorShare": round6(clamp(prior_share)) if prior_share is not None else None,
        "currentShare": round6(clamp(current_share)) if current_share is not None else None,
        "shareDeltaPct": round6(delta_pts),
        "direction": share_direction,
        "rankText": rank_text,
        "shareText": share_text,
        "timeText": time_text,
        "deltaText": delta_text,
    }


def _artist_mix(period: dict[str, Any], *, limit: int = 5, title: str = "Top artists") -> dict[str, Any] | None:
    key = period["key"]
    total = period.get("milliseconds", 0)
    artists = _ranked(period, "artists")[:limit]
    if not is_int(total) or total <= 0 or not artists:
        return None
    movers: list[dict[str, Any]] = []
    for index, entry in enumerate(artists):
        share = clamp(entry["milliseconds"] / total)
        movers.append(
            _artist_entry_base(
                entry["name"],
                status="top",
                prior_rank=None,
                current_rank=index + 1,
                prior_share=None,
                current_share=share,
                prior_ms=None,
                current_ms=entry["milliseconds"],
            )
        )
    return {
        "title": title,
        "subtitle": f"{period_label(key)} · share of listening time",
        "movers": movers,
        "comparedCount": len(artists),
        "capped": period.get("artistCount", 0) > len(_ranked(period, "artists")),
    }


def _artist_comparison(
    period: dict[str, Any],
    prior: dict[str, Any],
    *,
    window_days: int,
    prior_window_days: int,
    prior_cutoff: date,
) -> dict[str, Any] | None:
    """Strict matched-window artist movers. Returns None when not comparable."""
    if window_days != prior_window_days:
        return None
    p_first, _ = _dates(period)
    q_first, q_last = _dates(prior)
    if prior_cutoff != q_last:
        return None
    if p_first != calendar_bounds(period["key"])[0] or q_first != calendar_bounds(prior["key"])[0]:
        return None
    cur_all = _ranked(period, "artists")
    prev_all = _ranked(prior, "artists")
    cur = cur_all[:MAX_TOP]
    prev = prev_all[:MAX_TOP]
    if not cur or not prev:
        return None
    cur_total = period.get("milliseconds", 0)
    prev_total = prior.get("milliseconds", 0)
    if not is_int(cur_total) or not is_int(prev_total) or cur_total <= 0 or prev_total <= 0:
        return None
    cur_map = {entry["name"]: (index + 1, entry["milliseconds"]) for index, entry in enumerate(cur)}
    prev_map = {entry["name"]: (index + 1, entry["milliseconds"]) for index, entry in enumerate(prev)}
    entries: list[tuple[tuple[float, float, str], dict[str, Any]]] = []
    for name in sorted(set(cur_map) | set(prev_map)):
        current = cur_map.get(name)
        previous = prev_map.get(name)
        cur_share = clamp(current[1] / cur_total) if current and current[1] > 0 else None
        prev_share = clamp(previous[1] / prev_total) if previous and previous[1] > 0 else None
        if cur_share is None and prev_share is None:
            continue
        if current and previous and cur_share is not None and prev_share is not None:
            delta_pts = (cur_share - prev_share) * 100.0
            rank_delta = abs(previous[0] - current[0])
            if abs(delta_pts) < 0.5 and rank_delta == 0:
                status = "steady"
            elif delta_pts > 0 or (abs(delta_pts) < 0.5 and current[0] < previous[0]):
                status = "up"
            else:
                status = "down"
            sort_key = (-abs(delta_pts), -rank_delta, name)
        elif current and cur_share is not None:
            status = "new"
            sort_key = (-cur_share * 100.0, -1.0, name)
        else:
            status = "dropped"
            sort_key = (-(prev_share or 0.0) * 100.0, -1.0, name)
        entry = _artist_entry_base(
            name,
            status=status,
            prior_rank=previous[0] if previous else None,
            current_rank=current[0] if current else None,
            prior_share=prev_share,
            current_share=cur_share,
            prior_ms=previous[1] if previous else None,
            current_ms=current[1] if current else None,
        )
        entries.append((sort_key, entry))
    if not entries:
        return None
    entries.sort(key=lambda item: item[0])
    changed = any(
        entry["status"] != "steady" and (abs(entry["shareDeltaPct"]) >= 0.5 or entry["priorRank"] != entry["currentRank"])
        for _, entry in entries
    )
    if changed:
        movers = [entry for _, entry in entries[:MAX_ARTIST_MOVERS]]
        title = "Artist movers"
    else:
        steady = sorted(
            entries,
            key=lambda item: (-(item[1]["currentShare"] or 0.0), item[1]["currentRank"] or MAX_TOP + 1, item[1]["name"]),
        )
        movers = [entry for _, entry in steady[:3]]
        title = "Top artists"
    return {
        "title": title,
        "subtitle": f"{period_label(prior['key'])} → {period_label(period['key'])} · matched {window_days}-day window",
        "movers": movers,
        "comparedCount": len(entries),
        "capped": len(cur_all) < period.get("artistCount", 0)
        or len(prev_all) < prior.get("artistCount", 0),
    }


def _artist_rank_entries(
    period: dict[str, Any], prior: dict[str, Any]
) -> dict[str, Any] | None:
    cur_all = _ranked(period, "artists")
    prev_all = _ranked(prior, "artists")
    cur = cur_all[:MAX_TOP]
    prev = prev_all[:MAX_TOP]
    if not cur or not prev:
        return None
    cur_total = period.get("milliseconds", 0)
    prev_total = prior.get("milliseconds", 0)
    if not is_int(cur_total) or cur_total <= 0 or not is_int(prev_total) or prev_total <= 0:
        return None
    cur_map = {entry["name"]: (index + 1, entry["milliseconds"]) for index, entry in enumerate(cur)}
    prev_map = {entry["name"]: (index + 1, entry["milliseconds"]) for index, entry in enumerate(prev)}
    ranked_entries: list[tuple[tuple[float, int, str], dict[str, Any]]] = []
    for name in sorted(set(cur_map) | set(prev_map)):
        current = cur_map.get(name)
        previous = prev_map.get(name)
        cur_share = clamp(current[1] / cur_total) if current and current[1] > 0 else None
        prev_share = clamp(previous[1] / prev_total) if previous and previous[1] > 0 else None
        if cur_share is None and prev_share is None:
            continue
        if current and previous:
            delta_pts = (cur_share - prev_share) * 100.0
            if previous[0] == current[0] and abs(delta_pts) < 0.5:
                status = "steady"
            elif current[0] < previous[0] or delta_pts > 0:
                status = "up"
            else:
                status = "down"
            move = abs(previous[0] - current[0])
            sort_key = (0.0, -float(move), -abs(delta_pts), name)
        elif current:
            status = "new"
            sort_key = (1.0, -float(MAX_TOP), -abs((cur_share or 0.0) * 100.0), name)
        else:
            status = "dropped"
            sort_key = (1.0, -float(MAX_TOP), -abs((prev_share or 0.0) * 100.0), name)
        entry = _artist_entry_base(
            name,
            status=status,
            prior_rank=previous[0] if previous else None,
            current_rank=current[0] if current else None,
            prior_share=prev_share,
            current_share=cur_share,
            prior_ms=previous[1] if previous else None,
            current_ms=current[1] if current else None,
        )
        ranked_entries.append((sort_key, entry))
    if not ranked_entries:
        return None
    ranked_entries.sort(key=lambda item: item[0])
    movers = [entry for _, entry in ranked_entries[:MAX_ARTIST_MOVERS]]
    return {
        "title": "Artist rankings",
        "subtitle": f"{period_label(prior['key'])} → {period_label(period['key'])} · top {MAX_TOP} by listening time",
        "movers": movers,
        "comparedCount": len(ranked_entries),
        "capped": len(cur_all) < period.get("artistCount", 0)
        or len(prev_all) < prior.get("artistCount", 0),
    }


# ---------------------------------------------------------------------------
# Validation


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise ArchiveError(message)


def _require_int(container: dict[str, Any], field: str, minimum: int = 0) -> None:
    _require(field in container, f"missing field: {field}")
    value = container[field]
    _require(is_int(value) and value >= minimum, f"invalid integer field: {field}")


def _validate_rank_list(period: dict[str, Any], field: str) -> None:
    _require(field in period and isinstance(period[field], list), f"invalid list field: {field}")
    for entry in period[field]:
        _require(isinstance(entry, dict), f"invalid entry in {field}")
        _require(isinstance(entry.get("name"), str), f"invalid rank name in {field}")
        _require_int(entry, "milliseconds")
        plays = entry.get("plays")
        _require(plays is None or (is_int(plays) and plays >= 0), f"invalid rank plays in {field}")


def validate_archive(archive: Any) -> None:
    """Validate the shared Replay archive contract without mutating it."""
    _require(isinstance(archive, dict), "archive must be a JSON object")
    _require(is_int(archive.get("schemaVersion")) and archive["schemaVersion"] == 1, "schemaVersion must be 1")
    through = parse_iso(archive.get("through"))
    _require(through is not None, "through must be an ISO date")
    periods = archive.get("periods")
    _require(isinstance(periods, list) and len(periods) > 0, "periods must be a non-empty list")

    seen_keys: set[str] = set()
    for period in periods:
        _require(isinstance(period, dict), "period must be an object")
        key = period.get("key")
        _require(isinstance(key, str) and KEY_RE.match(key) is not None, "invalid period key")
        _require(key not in seen_keys, "duplicate period key")
        seen_keys.add(key)

        first = parse_iso(period.get("firstDay"))
        last = parse_iso(period.get("lastDay"))
        _require(first is not None and last is not None, "firstDay and lastDay must be ISO dates")
        _require(first <= last and last <= through, "period dates must be ordered and <= through")
        cal_start, cal_end = calendar_bounds(key)
        _require(cal_start <= first and last <= cal_end, "period dates must lie within the key period")
        _require(isinstance(period.get("partial"), bool), "partial must be a boolean")

        for field in (
            "milliseconds",
            "plays",
            "skips",
            "activeDays",
            "artistCount",
            "songCount",
            "streakDays",
            "genreMilliseconds",
        ):
            _require_int(period, field)

        for field in ("streakStart", "streakEnd"):
            _require(field in period, f"missing field: {field}")
            value = period[field]
            _require(value is None or parse_iso(value) is not None, f"invalid date field: {field}")
        if period["streakStart"] is not None and period["streakEnd"] is not None:
            _require(period["streakStart"] <= period["streakEnd"], "streakStart must be <= streakEnd")

        for field in ("artists", "songs", "albums", "genres"):
            _validate_rank_list(period, field)

        daily = period.get("daily")
        _require(isinstance(daily, list), "invalid list field: daily")
        seen_days: set[str] = set()
        for row in daily:
            _require(isinstance(row, dict), "invalid daily entry")
            day = parse_iso(row.get("date"))
            _require(day is not None, "invalid daily date")
            _require(first <= day <= last, "daily date outside period")
            _require(row["date"] not in seen_days, "duplicate daily date")
            seen_days.add(row["date"])
            _require_int(row, "milliseconds")
            _require_int(row, "plays")


# ---------------------------------------------------------------------------
# Period helpers


def _dates(period: dict[str, Any]) -> tuple[date, date]:
    first = parse_iso(period["firstDay"])
    last = parse_iso(period["lastDay"])
    assert first is not None and last is not None
    return first, last


def has_full_coverage(period: dict[str, Any], through: date | None = None) -> bool:
    """True only for a complete, non-partial calendar period in the archive."""
    if period.get("partial") is True:
        return False
    first, last = _dates(period)
    cal_start, cal_end = calendar_bounds(period["key"])
    if first != cal_start or last != cal_end:
        return False
    if through is not None and last > through:
        return False
    return True


def is_effectively_partial(period: dict[str, Any]) -> bool:
    first, last = _dates(period)
    cal_start, cal_end = calendar_bounds(period["key"])
    return bool(period.get("partial")) or first != cal_start or last != cal_end


def _ranked(period: dict[str, Any], field: str) -> list[dict[str, Any]]:
    entries = [entry for entry in period.get(field, []) if isinstance(entry, dict)]
    entries = [
        entry
        for entry in entries
        if isinstance(entry.get("name"), str)
        and is_int(entry.get("milliseconds"))
        and entry.get("milliseconds", -1) >= 0
    ]
    return sorted(entries, key=lambda entry: (-entry["milliseconds"], entry["name"]))


def _daily_rows(period: dict[str, Any]) -> list[tuple[date, int, int]]:
    """Valid observed daily rows, sorted by date, without duplicates."""
    first, last = _dates(period)
    rows: list[tuple[date, int, int]] = []
    seen: set[date] = set()
    for row in period.get("daily", []):
        if not isinstance(row, dict):
            continue
        day = parse_iso(row.get("date"))
        milliseconds = row.get("milliseconds")
        plays = row.get("plays")
        if day is None or day in seen or not (first <= day <= last):
            continue
        if not is_int(milliseconds) or milliseconds < 0:
            continue
        if not is_int(plays) or plays < 0:
            plays = 0
        seen.add(day)
        rows.append((day, milliseconds, plays))
    rows.sort(key=lambda item: item[0])
    return rows


def _window_stats(
    rows: list[tuple[date, int, int]], start: date, end: date
) -> tuple[int, int, int]:
    milliseconds = 0
    plays = 0
    active_days = 0
    for day, row_ms, row_plays in rows:
        if start <= day <= end:
            milliseconds += row_ms
            plays += row_plays
            if row_ms > 0:
                active_days += 1
    return milliseconds, plays, active_days


def base_support(milliseconds: int, active_days: int) -> float:
    """Support from both listening volume and active-day count."""
    time_support = min(1.0, (milliseconds / 3_600_000) / 5.0)
    day_support = min(1.0, active_days / 10.0)
    return round6(0.5 * time_support + 0.5 * day_support)


def _coverage_sentence(period: dict[str, Any], extra: str | None = None) -> str:
    if is_effectively_partial(period):
        sentence = "Coverage: this period is partial, so totals reflect only the retained days."
    else:
        sentence = "Coverage: this is a complete period in the retained archive."
    if extra:
        sentence = f"{sentence} {extra}"
    return sentence


def _make_candidate(
    kind: str,
    period_key: str,
    title: str,
    detail: str,
    evidence: str,
    comparison: str | None,
    support: float,
    effect: float,
    presentation: dict[str, Any] | None = None,
) -> Candidate:
    novelty, diversity = KIND_PARAMS[kind]
    support = round6(clamp(support))
    effect = round6(clamp(effect))
    raw_score = round6(
        100.0
        * (
            SCORE_WEIGHTS["support"] * support
            + SCORE_WEIGHTS["effect"] * effect
            + SCORE_WEIGHTS["novelty"] * novelty
            + SCORE_WEIGHTS["diversity"] * diversity
        )
    )
    return Candidate(
        id=f"{kind}:{period_key}",
        kind=kind,
        period=period_key,
        title=title,
        detail=detail,
        evidence=evidence,
        comparison=comparison,
        support=support,
        effect=effect,
        novelty=novelty,
        diversity=diversity,
        raw_score=raw_score,
        presentation=presentation,
    )


# ---------------------------------------------------------------------------
# Insight builders


def _volume_comparison(
    period: dict[str, Any], prior: dict[str, Any]
) -> Candidate | None:
    # A partial prior period cannot supply a full matched baseline. A partial
    # current period is allowed below when it starts on day one.
    if prior.get("partial") is True:
        return None
    p_key = period["key"]
    q_key = prior["key"]
    if q_key != previous_key(p_key):
        return None
    if period_granularity(p_key) != period_granularity(q_key):
        return None

    p_first, p_last = _dates(period)
    q_first, q_last = _dates(prior)
    p_start, p_end = calendar_bounds(p_key)
    q_start, q_end = calendar_bounds(q_key)
    if p_first != p_start:
        return None
    if not has_full_coverage(prior):
        return None
    if not is_effectively_partial(period) and p_last != p_end:
        return None
    if p_last > p_end:
        return None

    window_days = (p_last - p_first).days + 1
    # Match the same calendar month/day in the prior period, clipping leap-day
    # and shorter-month cutoffs to the prior period's last day.
    if period_granularity(p_key) == "month":
        q_cutoff = q_first.replace(
            day=min(p_last.day, calendar.monthrange(q_first.year, q_first.month)[1])
        )
    else:
        q_cutoff = q_first.replace(
            month=p_last.month,
            day=min(p_last.day, calendar.monthrange(q_first.year, p_last.month)[1]),
        )
    if q_cutoff > q_end:
        q_cutoff = q_end
    if q_cutoff > q_last:
        return None
    prior_window_days = (q_cutoff - q_first).days + 1

    p_rows = _daily_rows(period)
    q_rows = _daily_rows(prior)
    if not p_rows or not q_rows:
        return None
    cur_ms, cur_plays, cur_active = _window_stats(p_rows, p_first, p_last)
    prev_ms, prev_plays, prev_active = _window_stats(q_rows, q_first, q_cutoff)
    if window_days < MIN_WINDOW_DAYS:
        return None
    if cur_active < MIN_ACTIVE_DAYS or prev_active < MIN_ACTIVE_DAYS:
        return None
    if cur_ms <= 0 or prev_ms <= 0:
        return None

    change = (cur_ms - prev_ms) / prev_ms
    pct = change * 100.0
    partial_current = is_effectively_partial(period)
    q_label = period_label(q_key)
    p_label = period_label(p_key)

    if abs(pct) < 2.0:
        verb_phrase = "held about steady"
        direction = "flat"
    elif pct > 0:
        verb_phrase = f"rose {abs(pct):.0f}%"
        direction = "up"
    else:
        verb_phrase = f"fell {abs(pct):.0f}%"
        direction = "down"

    if partial_current:
        title = (
            f"Your listening in {p_label} so far {verb_phrase} versus the same "
            f"stretch of {q_label}"
        )
    else:
        title = f"Your listening in {p_label} {verb_phrase} versus {q_label}"

    if p_first == p_start and p_last == p_end:
        p_window = "the full period"
    else:
        p_window = f"{p_first.isoformat()} through {p_last.isoformat()}"
    detail = (
        f"You logged {format_duration(cur_ms)} across {cur_active} active days in {p_window} "
        f"({p_first.isoformat()} to {p_last.isoformat()}), compared with "
        f"{format_duration(prev_ms)} across {prev_active} active days in the matched "
        f"{q_label} window through {q_cutoff.isoformat()}: "
        f"{pct:+.1f}% ({direction})."
    )
    if partial_current:
        detail += (
            f" This period is still in progress; both sides cover the same "
            f"{window_days}-day calendar cutoff, and later days are excluded."
        )
    else:
        detail += (
            f" Both sides use daily rows from the start of each period through the "
            f"{window_days}-day matched cutoff."
        )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"currentMs={cur_ms}; priorMs={prev_ms}; changePct={pct:+.2f}; "
        f"currentActiveDays={cur_active}; priorActiveDays={prev_active}; "
        f"currentPlays={cur_plays}; priorPlays={prev_plays}; "
        f"windowDays={window_days}; priorWindowDays={prior_window_days}; "
        f"priorCutoff={q_cutoff.isoformat()}"
    )
    support = min(
        base_support(cur_ms, cur_active),
        base_support(prev_ms, prev_active),
    ) * (0.7 + 0.3 * min(1.0, window_days / 14.0))
    effect = min(1.0, abs(change) / 0.5)
    if direction == "flat":
        statement = f"Listening time held about steady versus {q_label}" + (" so far" if partial_current else "")
    elif direction == "up":
        statement = f"Listening time rose {abs(pct):.0f}% versus {q_label}" + (" so far" if partial_current else "")
    else:
        statement = f"Listening time fell {abs(pct):.0f}% versus {q_label}" + (" so far" if partial_current else "")
    window_text = (
        f"matched {window_days}-day window"
        if prior_window_days == window_days
        else f"{window_days}-day window vs {prior_window_days}-day prior"
    )
    context = f"{p_label} vs {q_label} · {window_text}"
    if partial_current:
        context += " · in progress"
    comparison = _comparison_pair(
        "hours",
        f"{p_label}{' so far' if partial_current else ''}",
        cur_ms / 3_600_000,
        _compact_duration(cur_ms),
        f"{q_label} {'same stretch' if prior_window_days == window_days else 'matched cutoff'}",
        prev_ms / 3_600_000,
        _compact_duration(prev_ms),
    )
    presentation = _presentation(
        kicker="Listening time",
        statement=statement,
        context=context,
        delta=_delta_payload(pct, caption=f"vs {q_label}"),
        comparison=comparison,
        metrics=_volume_metrics(cur_ms, prev_ms, cur_plays, prev_plays, cur_active, prev_active),
        visual={"type": "comparison"},
        drivers=_volume_drivers(
            cur_ms, prev_ms, cur_plays, prev_plays, cur_active, prev_active, window_days, prior_window_days
        ),
        artists=_artist_comparison(
            period,
            prior,
            window_days=window_days,
            prior_window_days=prior_window_days,
            prior_cutoff=q_cutoff,
        ),
    )
    return _make_candidate(
        "volume_comparison",
        p_key,
        title,
        detail,
        evidence,
        q_key,
        support,
        effect,
        presentation,
    )


def _top_five_share(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    total = period.get("milliseconds", 0)
    artists = _ranked(period, "artists")
    if not is_int(total) or total <= 0 or not artists:
        return None
    top = artists[:5]
    top_ms = sum(entry["milliseconds"] for entry in top)
    share = clamp(top_ms / total)
    label = period_label(key)
    count = len(top)
    title = f"Your top five artists took {format_pct(share, 0)} of your listening time in {label}"
    if count < 5:
        title = (
            f"Your {count} retained artists took {format_pct(share, 0)} of your "
            f"listening time in {label}"
        )
    detail = (
        f"Your {count} most-listened retained artists accounted for "
        f"{format_duration(top_ms)} of {format_duration(total)} reported, "
        f"{format_pct(share)} of the period total."
    )
    caveat_bits: list[str] = []
    if count < 5:
        caveat_bits.append(
            f"Only {count} artists are retained for this period, so the share covers "
            f"all of them rather than a full top five."
        )
    artist_count = period.get("artistCount", 0)
    if is_int(artist_count) and artist_count > len(artists):
        caveat_bits.append(
            "The retained artist list is capped, while the share denominator remains "
            "the full period milliseconds."
        )
    detail += " " + _coverage_sentence(period, " ".join(caveat_bits))
    top_names = ", ".join(entry["name"] for entry in top)
    evidence = (
        f"topFiveMs={top_ms}; periodMs={total}; sharePct={share * 100:.2f}; "
        f"topEntries={count}; listedArtists={len(artists)}; artistCount={artist_count}; "
        f"topNames={top_names}"
    )
    segments: list[dict[str, Any]] = []
    for entry in top:
        entry_share = clamp(entry["milliseconds"] / total)
        segments.append(
            {
                "label": entry["name"],
                "valueText": _share_text(entry_share),
                "fraction": round6(entry_share),
                "detail": _compact_duration(entry["milliseconds"]),
            }
        )
    remainder = clamp(1.0 - share)
    if remainder > 0.005:
        segments.append(
            {
                "label": "Everyone else",
                "valueText": _share_text(remainder),
                "fraction": round6(remainder),
                "detail": _compact_duration(max(0, total - top_ms)),
                "emphasis": False,
            }
        )
    lead = top[0]
    lead_share = clamp(lead["milliseconds"] / total)
    drivers = [
        f"{lead['name']} alone supplied {_share_text(lead_share)} of your listening time.",
        f"The top {count} artists together accounted for {format_duration(top_ms)} of {format_duration(total)} reported.",
    ]
    if count < 5:
        drivers.append(f"Only {count} artists are retained for this period, so this covers all of them.")
    presentation = _presentation(
        kicker="Artist mix",
        statement=f"Your top {count} artists took {format_pct(share, 0)} of listening time",
        context=f"{label} · {count} of {len(artists)} retained artists",
        stat={
            "value": format_pct(share, 0),
            "label": f"from your top {count} artists",
            "caption": f"{format_duration(top_ms)} of {format_duration(total)}",
        },
        metrics=[
            _metric("Top artist", _share_text(lead_share), lead["name"]),
            _metric("Top 5 share", format_pct(share, 0), _compact_duration(top_ms)),
            _metric("Listed artists", str(len(artists)), f"of {artist_count} counted"),
            _metric("Total time", _compact_duration(total), label),
        ],
        visual={"type": "share", "caption": "Share of listening time", "segments": segments},
        drivers=drivers,
        artists=_artist_mix(period, limit=5, title="Top artists"),
    )
    return _make_candidate(
        "top_five_share",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, period.get("activeDays", 0)),
        share,
        presentation,
    )


def _breadth(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    active_days = period.get("activeDays", 0)
    artist_count = period.get("artistCount", 0)
    song_count = period.get("songCount", 0)
    if not is_int(active_days) or active_days <= 0:
        return None
    if not (is_int(artist_count) and artist_count > 0) and not (
        is_int(song_count) and song_count > 0
    ):
        return None
    artist_rate = (artist_count / active_days) if is_int(artist_count) else 0.0
    song_rate = (song_count / active_days) if is_int(song_count) else 0.0
    label = period_label(key)
    title = (
        f"You heard {artist_count} artists and {song_count} songs across "
        f"{active_days} active days in {label}"
    )
    detail = (
        f"That works out to {artist_rate:.1f} artists and {song_rate:.1f} songs per "
        f"active day, based on the period's reported distinct counts and "
        f"{active_days} active days as the denominator."
    )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"artistCount={artist_count}; songCount={song_count}; activeDays={active_days}; "
        f"artistsPerActiveDay={artist_rate:.3f}; songsPerActiveDay={song_rate:.3f}; "
        f"periodMs={period.get('milliseconds', 0)}; plays={period.get('plays', 0)}"
    )
    effect_parts = [min(1.0, artist_rate / 8.0)]
    if song_rate > 0:
        effect_parts.append(min(1.0, song_rate / 15.0))
    effect = sum(effect_parts) / len(effect_parts)
    presentation = _presentation(
        kicker="Listening breadth",
        statement=f"{artist_count} artists and {song_count} songs across {active_days} active days",
        context=f"{label} · distinct counts per active day",
        stat={
            "value": f"{artist_rate:.1f}",
            "label": "artists per active day",
            "caption": f"{artist_count} artists over {active_days} days",
        },
        metrics=[
            _metric("Artists", str(artist_count), f"over {active_days} active days"),
            _metric("Songs", str(song_count), f"over {active_days} active days"),
            _metric("Artists / day", f"{artist_rate:.1f}", "distinct per active day"),
            _metric("Songs / day", f"{song_rate:.1f}", "distinct per active day"),
        ],
        visual={
            "type": "bars",
            "caption": "Distinct titles per active day",
            "bars": [
                {
                    "label": "Artists per active day",
                    "valueText": f"{artist_rate:.1f}",
                    "fraction": round6(min(1.0, artist_rate / max(1.0, max(artist_rate, song_rate)))),
                    "detail": f"{artist_count} distinct artists",
                },
                {
                    "label": "Songs per active day",
                    "valueText": f"{song_rate:.1f}",
                    "fraction": round6(min(1.0, song_rate / max(1.0, max(artist_rate, song_rate)))),
                    "detail": f"{song_count} distinct songs",
                },
            ],
        },
        drivers=[
            f"You averaged {artist_rate:.1f} distinct artists and {song_rate:.1f} distinct songs for every active day in {label}.",
            f"Across {active_days} active days you logged {format_duration(period.get('milliseconds', 0))} and {period.get('plays', 0)} plays.",
        ],
    )
    return _make_candidate(
        "breadth",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(period.get("milliseconds", 0), active_days),
        effect,
        presentation,
    )


def _rotation(period: dict[str, Any], prior: dict[str, Any]) -> Candidate | None:
    if not has_full_coverage(period) or not has_full_coverage(prior):
        return None
    if prior["key"] != previous_key(period["key"]):
        return None
    cur = _ranked(period, "songs")
    prev = _ranked(prior, "songs")
    n = min(MAX_TOP, len(cur), len(prev))
    if n < MIN_ROTATION_ITEMS:
        return None
    cur_names = [entry["name"] for entry in cur[:n]]
    prev_names = {entry["name"] for entry in prev[:n]}
    entered = [name for name in cur_names if name not in prev_names]
    retained = n - len(entered)
    turnover = len(entered) / n
    cur_label = period_label(period["key"])
    prev_label = period_label(prior["key"])
    if len(entered) == 0:
        title = f"Your top {n} songs held steady from {prev_label} to {cur_label}"
    elif len(entered) == n:
        title = f"All of your top {n} songs in {cur_label} were new to the top {n}"
    else:
        title = (
            f"You turned over {len(entered)} of your top {n} songs in {cur_label} "
            f"from the previous period"
        )
    detail = (
        f"Comparing the retained song rankings for {prev_label} and {cur_label}, "
        f"{len(entered)} of the top {n} songs were not in the prior period's top {n}; "
        f"{retained} stayed in both lists, for {format_pct(turnover)} turnover."
    )
    detail += (
        " Both periods are complete calendar periods, so the fixed-size top lists are "
        "comparable."
    )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"topN={n}; entered={len(entered)}; retained={retained}; turnoverPct="
        f"{turnover * 100:.2f}; currentListed={len(cur)}; priorListed={len(prev)}; "
        f"priorPeriod={prior['key']}"
    )
    support = min(
        base_support(period.get("milliseconds", 0), period.get("activeDays", 0)),
        base_support(prior.get("milliseconds", 0), prior.get("activeDays", 0)),
    ) * (0.6 + 0.4 * (n / MAX_TOP))
    effect = min(1.0, turnover / 0.5)
    retired = n - retained
    segments = []
    if retained > 0:
        segments.append(
            {
                "label": "Stayed in top list",
                "valueText": f"{retained} of {n}",
                "fraction": round6(retained / n),
                "detail": "same songs",
            }
        )
    if len(entered) > 0:
        segments.append(
            {
                "label": "New to top list",
                "valueText": f"{len(entered)} of {n}",
                "fraction": round6(len(entered) / n),
                "detail": "turned over",
                "emphasis": True,
            }
        )
    drivers = []
    if entered:
        listed = ", ".join(entered[:3])
        drivers.append(f"New to the top {n} in {cur_label}: {listed}{'…' if len(entered) > 3 else ''}.")
    else:
        drivers.append(f"All {n} songs in your {cur_label} top list also appeared in the {prev_label} top list.")
    if retired > 0:
        drivers.append(f"{retired} of the prior top {n} songs fell out of the current list.")
    drivers.append(f"Both {prev_label} and {cur_label} are complete calendar periods, so the fixed top {n} lists are comparable.")
    presentation = _presentation(
        kicker="Song rotation",
        statement=(
            f"All {n} top songs were new in {cur_label}"
            if len(entered) == n
            else (
                f"Your top {n} songs held steady from {prev_label} to {cur_label}"
                if len(entered) == 0
                else f"{len(entered)} of your top {n} songs turned over in {cur_label}"
            )
        ),
        context=f"{prev_label} → {cur_label} · top {n} songs by listening time",
        stat={
            "value": f"{len(entered)} of {n}",
            "label": "top songs were newly in the list",
            "caption": f"{format_pct(turnover, 0)} turnover vs {prev_label}",
        },
        metrics=[
            _metric("New to top list", str(len(entered)), f"of top {n}"),
            _metric("Stayed", str(retained), f"of top {n}"),
            _metric("Turnover", format_pct(turnover, 0), f"{prev_label} → {cur_label}"),
        ],
        visual={"type": "share", "caption": f"Top {n} songs in {cur_label}", "segments": segments},
        drivers=drivers,
    )
    return _make_candidate(
        "rotation",
        period["key"],
        title,
        detail,
        evidence,
        prior["key"],
        support,
        effect,
        presentation,
    )


def _artist_dominance(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    total = period.get("milliseconds", 0)
    artists = _ranked(period, "artists")
    if not is_int(total) or total <= 0 or not artists:
        return None
    top = artists[0]
    top_ms = top["milliseconds"]
    if top_ms <= 0:
        return None
    share = clamp(top_ms / total)
    label = period_label(key)
    name = top["name"].strip() or "Your top artist"
    title = f"{name} was your top artist in {label}, taking {format_pct(share, 0)} of your time"
    detail = (
        f"{name} accounted for {format_duration(top_ms)} of "
        f"{format_duration(total)} reported listening time ({format_pct(share)})."
    )
    tie = False
    if len(artists) > 1 and artists[1]["milliseconds"] == top_ms:
        tie = True
        detail += (
            " The top spot is tied in milliseconds; alphabetical order selects the "
            "displayed first artist deterministically."
        )
    if period.get("artistCount", 0) > len(artists):
        detail += " The retained artist list is capped, while the denominator is the full period total."
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"topArtistMs={top_ms}; periodMs={total}; sharePct={share * 100:.2f}; "
        f"artistCount={period.get('artistCount', 0)}; listedArtists={len(artists)}; "
        f"tie={str(tie).lower()}"
    )
    segments = [
        {
            "label": name,
            "valueText": _share_text(share),
            "fraction": round6(share),
            "detail": _compact_duration(top_ms),
            "emphasis": True,
        }
    ]
    rest_share = clamp(1.0 - share)
    if rest_share > 0.005:
        segments.append(
            {
                "label": "Everyone else",
                "valueText": _share_text(rest_share),
                "fraction": round6(rest_share),
                "detail": _compact_duration(max(0, total - top_ms)),
            }
        )
    drivers = [
        f"{name} logged {format_duration(top_ms)} across {period.get('activeDays', 0)} active days, {_share_text(share)} of the period total.",
    ]
    if len(artists) > 1:
        runner = artists[1]
        runner_share = clamp(runner["milliseconds"] / total)
        gap_pts = (share - runner_share) * 100
        drivers.append(
            f"The next artist was {runner['name']} at {_share_text(runner_share)}, a {gap_pts:.1f}-point gap."
        )
    if tie:
        drivers.append("The top spot is tied in listening time; alphabetical order picks the displayed artist.")
    elif period.get("artistCount", 0) > len(artists):
        drivers.append("The retained artist list is capped, while the share denominator is the full period total.")
    presentation = _presentation(
        kicker="Top artist",
        statement=f"{name} was your top artist, taking {format_pct(share, 0)} of listening time",
        context=f"{label} · share of reported listening time",
        stat={
            "value": format_pct(share, 0),
            "label": "of listening time went to your top artist",
            "caption": f"{name} · {format_duration(top_ms)}",
        },
        metrics=[
            _metric("Top artist share", format_pct(share, 0), name),
            _metric("Top artist time", _compact_duration(top_ms), "out of " + _compact_duration(total)),
            _metric("Total time", _compact_duration(total), f"{period.get('activeDays', 0)} active days"),
            _metric("Listed artists", str(len(artists)), f"of {period.get('artistCount', len(artists))} counted"),
        ],
        visual={"type": "share", "caption": "Share of listening time", "segments": segments},
        drivers=drivers,
        artists=_artist_mix(period, limit=4, title="Artist share"),
    )
    return _make_candidate(
        "artist_dominance",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, period.get("activeDays", 0)),
        share,
        presentation,
    )


def _artist_rank_change(period: dict[str, Any], prior: dict[str, Any]) -> Candidate | None:
    if not has_full_coverage(period) or not has_full_coverage(prior):
        return None
    if prior["key"] != previous_key(period["key"]):
        return None
    cur = _ranked(period, "artists")[:MAX_TOP]
    prev = _ranked(prior, "artists")[:MAX_TOP]
    if len(cur) < 5 or len(prev) < 5:
        return None
    prev_rank = {entry["name"]: index + 1 for index, entry in enumerate(prev)}
    moves: list[tuple[int, int, int, str]] = []
    for index, entry in enumerate(cur):
        name = entry["name"]
        if name not in prev_rank:
            continue
        old = prev_rank[name]
        new = index + 1
        delta = old - new
        if abs(delta) >= MIN_RANK_SHIFT:
            moves.append((abs(delta), new, name, old, new))
    if not moves:
        return None
    # Largest move first; tie by better current rank, then name.
    moves.sort(key=lambda item: (-item[0], item[1], item[2]))
    abs_delta, _, name, old_rank, new_rank = moves[0]
    cur_label = period_label(period["key"])
    prev_label = period_label(prior["key"])
    direction = "climbed" if new_rank < old_rank else "slipped"
    title = (
        f"{name} {direction} from #{old_rank} to #{new_rank} among your artists "
        f"in {cur_label}"
    )
    total = period.get("milliseconds", 0)
    cur_entry = next(entry for entry in cur if entry["name"] == name)
    share = clamp(cur_entry["milliseconds"] / total) if total > 0 else 0.0
    detail = (
        f"{name} moved {abs_delta} place{'s' if abs_delta != 1 else ''} "
        f"{'up' if new_rank < old_rank else 'down'} in your top {MAX_TOP} artists "
        f"from {prev_label} to {cur_label}, logging "
        f"{format_duration(cur_entry['milliseconds'])} ({format_pct(share)} of "
        f"the period total) in the current list."
    )
    detail += (
        " Both periods are complete calendar periods, so the fixed-size artist "
        "rankings are comparable."
    )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"priorRank={old_rank}; currentRank={new_rank}; rankDelta={old_rank - new_rank}; "
        f"absRankDelta={abs_delta}; currentArtistMs={cur_entry['milliseconds']}; "
        f"periodMs={total}; sharePct={share * 100:.2f}; priorPeriod={prior['key']}"
    )
    support = min(
        base_support(period.get("milliseconds", 0), period.get("activeDays", 0)),
        base_support(prior.get("milliseconds", 0), prior.get("activeDays", 0)),
    )
    effect = min(1.0, abs_delta / 5.0)
    # Movement rows highlight the largest rank shifts in the top lists.
    movement_rows: list[dict[str, Any]] = []
    for _, _, mover_name, mover_old, mover_new in moves[:4]:
        mover_entry = next(entry for entry in cur if entry["name"] == mover_name)
        mover_prior = next(entry for entry in prev if entry["name"] == mover_name)
        mover_share = clamp(mover_entry["milliseconds"] / total) if total > 0 else 0.0
        mover_prior_share = clamp(mover_prior["milliseconds"] / prior.get("milliseconds", 0)) if prior.get("milliseconds", 0) > 0 else 0.0
        movement_rows.append(
            {
                "label": mover_name,
                "fromText": f"#{mover_old}",
                "toText": f"#{mover_new}",
                "direction": "up" if mover_new < mover_old else "down",
                "detail": f"{_share_text(mover_prior_share)} → {_share_text(mover_share)} of listening time",
            }
        )
    other_names = [m[2] for m in moves[1:3]]
    drivers = [
        f"{name} moved {abs_delta} place{'s' if abs_delta != 1 else ''} {'up' if new_rank < old_rank else 'down'} in your top {MAX_TOP} artists.",
        f"{name} took {format_pct(share)} of {cur_label} listening time ({format_duration(cur_entry['milliseconds'])}).",
    ]
    if other_names:
        drivers.append(f"Other shifts: {', '.join(other_names)} also moved at least {MIN_RANK_SHIFT} places.")
    presentation = _presentation(
        kicker="Artist momentum",
        statement=f"{name} {'climbed' if new_rank < old_rank else 'slipped'} from #{old_rank} to #{new_rank} among your artists",
        context=f"{prev_label} → {cur_label} · top {MAX_TOP} artist rankings",
        stat={
            "value": f"#{old_rank} → #{new_rank}",
            "label": f"{name} in your top {MAX_TOP} artists",
            "caption": f"{abs_delta} place{'s' if abs_delta != 1 else ''} {'up' if new_rank < old_rank else 'down'}",
        },
        delta={
            "text": f"{abs_delta} place{'s' if abs_delta != 1 else ''}",
            "direction": "up" if new_rank < old_rank else "down",
            "caption": "in top artists",
        },
        metrics=[
            _metric("Current rank", f"#{new_rank}", f"was #{old_rank} in {prev_label}"),
            _metric("Share now", format_pct(share, 0), format_duration(cur_entry["milliseconds"])),
            _metric("Rank change", f"{'+' if new_rank < old_rank else '-'}{abs_delta}", "places"),
        ],
        visual={
            "type": "movement",
            "caption": f"Biggest rank moves into {cur_label}",
            "rows": movement_rows,
        },
        drivers=drivers,
        artists=_artist_rank_entries(period, prior),
    )
    return _make_candidate(
        "artist_rank_change",
        period["key"],
        title,
        detail,
        evidence,
        prior["key"],
        support,
        effect,
        presentation,
    )


def _peak_month(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    if period_granularity(key) != "year":
        return None
    total = period.get("milliseconds", 0)
    if not is_int(total) or total <= 0:
        return None
    by_month: dict[str, int] = {}
    active_by_month: dict[str, int] = {}
    for day, milliseconds, _ in _daily_rows(period):
        month_key = f"{day.year:04d}-{day.month:02d}"
        by_month[month_key] = by_month.get(month_key, 0) + milliseconds
        if milliseconds > 0:
            active_by_month[month_key] = active_by_month.get(month_key, 0) + 1
    months = [month for month, ms in by_month.items() if ms > 0]
    if len(months) < MIN_PEAK_MONTHS:
        return None
    ranked = sorted(months, key=lambda month: (-by_month[month], month))
    peak = ranked[0]
    peak_ms = by_month[peak]
    share = clamp(peak_ms / total)
    label = period_label(key)
    partial = is_effectively_partial(period)
    title = (
        f"Your peak listening month in {label} so far was {period_label(peak)}"
        if partial
        else f"Your peak listening month in {label} was {period_label(peak)}"
    )
    detail = (
        f"{period_label(peak)} accounted for {format_pct(share)} of your reported "
        f"listening time in {label}: {format_duration(peak_ms)} across "
        f"{active_by_month.get(peak, 0)} active days."
    )
    tie = len(ranked) > 1 and by_month[ranked[1]] == peak_ms
    if len(ranked) > 1:
        runner_up = ranked[1]
        detail += (
            f" The next month was {period_label(runner_up)} at "
            f"{format_pct(by_month[runner_up] / total)}."
        )
    if tie:
        detail += " The top month is tied in milliseconds; the earliest month wins deterministically."
    daily_total = sum(by_month.values())
    extras: list[str] = []
    if daily_total != total:
        extras.append(
            f"Observed daily rows sum to {daily_total} ms ({format_pct(daily_total / total)} "
            f"of the period total); the share denominator is the reported period total."
        )
    if partial:
        extras.append(
            f"Only {len(months)} observed months are available so far, so this is not a "
            "full-year peak."
        )
    elif len(months) < 12:
        extras.append(
            f"Daily rows cover {len(months)} of 12 months; unobserved months are not ranked."
        )
    detail += " " + _coverage_sentence(period, " ".join(extras))
    evidence = (
        f"peakMonth={peak}; peakMs={peak_ms}; periodMs={total}; dailyObservedMs={daily_total}; "
        f"sharePct={share * 100:.2f}; observedMonths={len(months)}; "
        f"peakActiveDays={active_by_month.get(peak, 0)}; tie={str(tie).lower()}"
    )
    uniform = 1.0 / len(months)
    concentration = clamp((share - uniform) / max(1e-9, 1.0 - uniform))
    effect = 0.25 + 0.75 * concentration
    support = base_support(total, period.get("activeDays", 0)) * min(1.0, len(months) / 3.0)
    bars: list[dict[str, Any]] = []
    for index, month_key in enumerate(ranked[:3]):
        month_share = clamp(by_month[month_key] / total)
        bars.append(
            {
                "label": f"{period_label(month_key)}",
                "valueText": _share_text(month_share),
                "fraction": round6(by_month[month_key] / peak_ms),
                "detail": f"{_compact_duration(by_month[month_key])} · {active_by_month.get(month_key, 0)} active days",
                "emphasis": index == 0,
            }
        )
    if daily_total > 0:
        average_ms = daily_total / len(months)
        bars.append(
            {
                "label": "Average month",
                "valueText": _share_text(clamp(average_ms / total)),
                "fraction": round6(clamp(average_ms / peak_ms)),
                "detail": _compact_duration(average_ms),
            }
        )
    drivers = [
        f"{period_label(peak)} led with {format_duration(peak_ms)} across {active_by_month.get(peak, 0)} active days.",
    ]
    if len(ranked) > 1:
        runner_up = ranked[1]
        gap = (peak_ms - by_month[runner_up]) / 1_000 / 60
        if tie:
            drivers.append(f"{period_label(runner_up)} matched it in milliseconds; the earlier month is listed first.")
        else:
            drivers.append(
                f"{period_label(runner_up)} came next at {_share_text(clamp(by_month[runner_up] / total))}, "
                f"{gap:,.0f} minutes behind."
            )
    if partial:
        drivers.append(f"Only {len(months)} months are retained so far, so this is not a full-year peak.")
    elif len(months) < 12:
        drivers.append(f"Daily rows cover {len(months)} of 12 months; unobserved months are not ranked.")
    presentation = _presentation(
        kicker="Peak month",
        statement=f"{period_label(peak)} was your peak listening month in {label}",
        context=f"{label} · {len(months)} observed months",
        stat={
            "value": format_pct(share, 0),
            "label": "of the year's listening landed in one month",
            "caption": f"{period_label(peak)} · {format_duration(peak_ms)}",
        },
        metrics=[
            _metric("Peak month", period_label(peak), f"{_share_text(share)} of {label}"),
            _metric("Peak month time", _compact_duration(peak_ms), f"{active_by_month.get(peak, 0)} active days"),
            _metric("Months observed", str(len(months)), "with recorded daily rows"),
            _metric("Period total", _compact_duration(total), label),
        ],
        visual={"type": "bars", "caption": "Top months by listening time", "bars": bars},
        drivers=drivers,
    )
    return _make_candidate(
        "peak_month",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
        presentation,
    )


def _active_day_intensity(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    total = period.get("milliseconds", 0)
    active_days = period.get("activeDays", 0)
    plays = period.get("plays", 0)
    if not is_int(total) or total <= 0:
        return None
    if not is_int(active_days) or active_days <= 0:
        return None
    if not is_int(plays) or plays < 0:
        plays = 0
    hours_per_day = total / 3_600_000 / active_days
    ms_per_day = total / active_days
    plays_per_day = plays / active_days
    label = period_label(key)
    title = (
        f"You averaged {hours_per_day:.1f} hours of listening on each active day "
        f"in {label}"
    )
    detail = (
        f"Across {active_days} active days you logged {format_duration(total)} and "
        f"{plays} plays, averaging {hours_per_day:.1f} hours and "
        f"{plays_per_day:.1f} plays per active day."
    )
    detail += " Active days, not calendar days, are the denominator."
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"totalMs={total}; activeDays={active_days}; msPerActiveDay={ms_per_day:.2f}; "
        f"hoursPerActiveDay={hours_per_day:.3f}; plays={plays}; "
        f"playsPerActiveDay={plays_per_day:.3f}"
    )
    rows = _daily_rows(period)
    recent_active = [(day, row_ms) for day, row_ms, _ in rows if row_ms > 0][-14:]
    days = []
    if recent_active:
        peak_row_ms = max(row_ms for _, row_ms in recent_active)
        for day, row_ms in recent_active:
            days.append(
                {
                    "label": str(day.day),
                    "valueText": _compact_duration(row_ms),
                    "fraction": round6(row_ms / peak_row_ms if peak_row_ms > 0 else 0.0),
                    "emphasis": row_ms == peak_row_ms,
                }
            )
    avg_play_min = (total / plays / 60_000) if plays > 0 else None
    drivers = [
        f"You logged {format_duration(total)} across {active_days} active days, averaging {hours_per_day:.1f} hours per active day.",
        f"Plays averaged {plays_per_day:.1f} per active day"
        + (f", about {avg_play_min:.1f} minutes per play." if avg_play_min is not None else "."),
    ]
    if recent_active:
        drivers.append(f"The chart shows your {len(recent_active)} most recent active days with recorded daily rows.")
    presentation = _presentation(
        kicker="Daily intensity",
        statement=f"You averaged {hours_per_day:.1f} hours on each active day in {label}",
        context=f"{label} · active days as the denominator",
        stat={
            "value": f"{hours_per_day:.1f}h",
            "label": "average listening per active day",
            "caption": f"{active_days} active days · {format_duration(total)} total",
        },
        metrics=[
            _metric("Per active day", f"{hours_per_day:.1f} h", f"over {active_days} active days"),
            _metric("Plays / active day", f"{plays_per_day:.1f}", f"{plays:,} plays total"),
            _metric("Per play", f"{avg_play_min:.1f} min" if avg_play_min is not None else "—", "average play length"),
            _metric("Active days", str(active_days), f"of {len(_daily_rows(period))} with daily rows"),
        ],
        visual=(
            {
                "type": "day_strip",
                "caption": "Recent active days",
                "legend": "Daily listening time",
                "days": days,
            }
            if days
            else None
        ),
        drivers=drivers,
    )
    return _make_candidate(
        "active_day_intensity",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, active_days),
        min(1.0, hours_per_day / 4.0),
        presentation,
    )


def _streak(period: dict[str, Any]) -> Candidate | None:
    key = period["key"]
    streak_days = period.get("streakDays", 0)
    if not is_int(streak_days) or streak_days < 2:
        return None
    first, last = _dates(period)
    start = parse_iso(period.get("streakStart"))
    end = parse_iso(period.get("streakEnd"))
    dates_valid = False
    if start is not None and end is not None:
        if start <= end and (end - start).days + 1 == streak_days:
            dates_valid = True
    label = period_label(key)
    title = f"Your longest active-day streak in {label} was {streak_days} days"
    if dates_valid:
        detail = (
            f"You listened on {streak_days} consecutive calendar days from "
            f"{start.isoformat()} to {end.isoformat()} within {label}."
        )
    else:
        detail = (
            f"You listened on {streak_days} consecutive calendar days within {label}; "
            "the streak start and end dates were unavailable or inconsistent."
        )
    touches_boundary = False
    if dates_valid:
        touches_boundary = start == first or end == last
        if touches_boundary:
            detail += (
                " The streak touches a period boundary, so it may continue beyond the "
                "retained window and is not treated as a record."
            )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"streakDays={streak_days}; activeDays={period.get('activeDays', 0)}; "
        f"streakStart={start.isoformat() if dates_valid else 'null'}; "
        f"streakEnd={end.isoformat() if dates_valid else 'null'}; "
        f"datesValid={str(dates_valid).lower()}; "
        f"touchesBoundary={str(touches_boundary).lower()}"
    )
    support = base_support(period.get("milliseconds", 0), period.get("activeDays", 0))
    support = min(1.0, support * (0.65 + 0.35 * min(1.0, streak_days / 5.0)))
    active_days = period.get("activeDays", 0)
    segments: list[dict[str, Any]] = []
    if is_int(active_days) and active_days > 0 and streak_days <= active_days:
        segments.append(
            {
                "label": "Inside longest streak",
                "valueText": f"{streak_days} of {active_days} days",
                "fraction": round6(streak_days / active_days),
                "detail": f"{streak_days} consecutive active days",
                "emphasis": True,
            }
        )
        remaining = active_days - streak_days
        if remaining > 0:
            segments.append(
                {
                    "label": "Other active days",
                    "valueText": f"{remaining} of {active_days} days",
                    "fraction": round6(remaining / active_days),
                    "detail": "not in the longest run",
                }
            )
    elif is_int(active_days) and active_days > 0:
        segments.append(
            {
                "label": "Longest streak",
                "valueText": f"{streak_days} days",
                "fraction": 1.0,
                "emphasis": True,
            }
        )
    if dates_valid:
        streak_caption = f"{start.isoformat()} → {end.isoformat()}"
    else:
        streak_caption = f"in {label}"
    drivers = []
    if dates_valid:
        drivers.append(f"The run lasted {streak_days} consecutive calendar days, from {start.isoformat()} to {end.isoformat()}.")
    else:
        drivers.append(f"The period records a longest run of {streak_days} consecutive active days.")
    if is_int(active_days) and active_days > 0:
        drivers.append(f"Streak days made up {_share_text(clamp(streak_days / active_days))} of the {active_days} active days in {label}.")
    if touches_boundary:
        drivers.append("The streak touches a period boundary, so it may continue beyond the retained window.")
    elif dates_valid:
        drivers.append("The streak sits inside the period boundaries.")
    presentation = _presentation(
        kicker="Listening streak",
        statement=f"Your longest streak in {label} was {streak_days} consecutive days",
        context=f"{label} · active days with any recorded listening",
        stat={
            "value": f"{streak_days} days",
            "label": "longest active-day streak",
            "caption": streak_caption,
        },
        metrics=[
            _metric("Streak length", f"{streak_days} days", "consecutive active days"),
            _metric("Active days", str(active_days) if is_int(active_days) else "—", f"in {label}"),
            _metric("Coverage", _share_text(clamp(streak_days / active_days)) if is_int(active_days) and active_days > 0 else "—", "of active days in streak"),
        ],
        visual=(
            {"type": "share", "caption": f"Active days in {label}", "segments": segments}
            if segments
            else None
        ),
        drivers=drivers,
    )
    return _make_candidate(
        "streak",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        min(1.0, streak_days / 14.0),
        presentation,
    )


def _complete_chain(
    period: dict[str, Any], by_key: dict[str, dict[str, Any]]
) -> list[dict[str, Any]]:
    """Consecutive complete periods ending at ``period``, newest first."""
    chain = [period]
    cursor = previous_key(period["key"])
    while cursor is not None and cursor in by_key:
        candidate = by_key[cursor]
        if not has_full_coverage(candidate):
            break
        chain.append(candidate)
        cursor = previous_key(cursor)
    return chain


def _records(
    period: dict[str, Any], by_key: dict[str, dict[str, Any]]
) -> list[Candidate]:
    if not has_full_coverage(period):
        return []
    chain = _complete_chain(period, by_key)
    history = chain[1:]
    if len(history) < MIN_RECORD_HISTORY:
        return []
    chain_start = chain[-1]["key"]
    prior_count = len(history)
    granularity = "month" if period_granularity(period["key"]) == "month" else "year"
    label = period_label(period["key"])
    start_label = period_label(chain_start)
    results: list[Candidate] = []
    coverage_extra = (
        f"Compared with {prior_count} immediately preceding consecutive complete "
        f"{granularity}s back to {start_label}; earlier, partial, or missing periods "
        "are excluded from the record comparison."
    )

    current_ms = period.get("milliseconds", 0)
    if is_int(current_ms) and current_ms > 0:
        best_prior = sorted(history, key=lambda p: (-p.get("milliseconds", 0), p["key"]))[0]
        best_ms = best_prior.get("milliseconds", 0)
        if current_ms > best_ms:
            margin = (current_ms - best_ms) / best_ms if best_ms > 0 else 1.0
            title = (
                f"{label} was your highest-volume complete {granularity} since {start_label}"
            )
            if best_ms > 0:
                detail = (
                    f"You logged {format_duration(current_ms)} in {label}, "
                    f"{format_pct(margin)} above your previous best of "
                    f"{format_duration(best_ms)} in {period_label(best_prior['key'])}."
                )
            else:
                detail = (
                    f"You logged {format_duration(current_ms)} in {label}, while the "
                    f"previous best complete {granularity} in the comparison window had no "
                    f"positive listening time."
                )
            detail += " " + _coverage_sentence(period, coverage_extra)
            evidence = (
                f"currentMs={current_ms}; previousBestMs={best_ms}; "
                f"previousBestPeriod={best_prior['key']}; marginPct="
                f"{(margin * 100 if best_ms > 0 else 0):.2f}; chainStart={chain_start}; "
                f"priorCompletePeriods={prior_count}; granularity={granularity}"
            )
            support = 0.5 * min(1.0, len(chain) / 6.0) + 0.5 * base_support(
                current_ms, period.get("activeDays", 0)
            )
            effect = 0.55 + 0.45 * min(1.0, margin / 0.25 if best_ms > 0 else 1.0)
            record_pct = margin * 100.0 if best_ms > 0 else None
            record_drivers = [
                (
                    f"Your previous best was {format_duration(best_ms)} in {period_label(best_prior['key'])}."
                    if best_ms > 0
                    else f"No earlier complete {granularity} in the comparison window logged positive listening time."
                ),
                f"The comparison walks back through {prior_count} consecutive complete {granularity}s to {start_label}.",
                f"{label} logged {format_duration(current_ms)} across {period.get('activeDays', 0)} active days.",
            ]
            record_metrics = [
                _metric("This period", _compact_duration(current_ms), label),
                _metric(
                    "Previous best",
                    _compact_duration(best_ms),
                    f"{period_label(best_prior['key'])}",
                    *(
                        (_delta_payload(record_pct)["text"], _delta_payload(record_pct)["direction"])
                        if record_pct is not None
                        else (None, None)
                    ),
                ),
                _metric("Active days", str(period.get("activeDays", 0)), f"in {label}"),
                _metric("Plays", f"{period.get('plays', 0):,}", f"in {label}"),
            ]
            record_presentation = _presentation(
                kicker="Volume record",
                statement=(
                    f"{label} was your highest-volume {granularity} since {start_label}"
                    if best_ms > 0
                    else f"{label} was the first complete {granularity} with listening since {start_label}"
                ),
                context=f"{label} vs previous best in {period_label(best_prior['key'])} · {prior_count} prior complete {granularity}s",
                delta=(
                    _delta_payload(record_pct, caption=f"vs {period_label(best_prior['key'])}")
                    if record_pct is not None
                    else None
                ),
                comparison=_comparison_pair(
                    "hours",
                    label,
                    current_ms / 3_600_000,
                    _compact_duration(current_ms),
                    f"Previous best · {period_label(best_prior['key'])}",
                    best_ms / 3_600_000,
                    _compact_duration(best_ms),
                ),
                metrics=record_metrics,
                visual={"type": "comparison"},
                drivers=record_drivers,
            )
            results.append(
                _make_candidate(
                    "volume_record",
                    period["key"],
                    title,
                    detail,
                    evidence,
                    best_prior["key"],
                    support,
                    effect,
                    record_presentation,
                )
            )

    cur_streak = period.get("streakDays", 0)
    if is_int(cur_streak) and cur_streak >= 2:
        best_prior = sorted(
            history,
            key=lambda p: (-(p.get("streakDays", 0) if is_int(p.get("streakDays", 0)) else 0), p["key"]),
        )[0]
        best_streak = best_prior.get("streakDays", 0)
        if not is_int(best_streak):
            best_streak = 0
        if cur_streak > best_streak:
            margin_days = cur_streak - best_streak
            title = (
                f"Your {cur_streak}-day streak in {label} was the longest in complete "
                f"{granularity}s since {start_label}"
            )
            detail = (
                f"{label} reached {cur_streak} consecutive active days, topping the "
                f"previous best of {best_streak} days in "
                f"{period_label(best_prior['key'])} by {margin_days} day"
                f"{'s' if margin_days != 1 else ''}."
            )
            detail += " " + _coverage_sentence(period, coverage_extra)
            evidence = (
                f"currentStreakDays={cur_streak}; previousBestStreakDays={best_streak}; "
                f"previousBestPeriod={best_prior['key']}; marginDays={margin_days}; "
                f"chainStart={chain_start}; priorCompletePeriods={prior_count}; "
                f"granularity={granularity}"
            )
            support = 0.5 * min(1.0, len(chain) / 6.0) + 0.5 * base_support(
                period.get("milliseconds", 0), period.get("activeDays", 0)
            )
            effect = 0.55 + 0.45 * min(
                1.0, margin_days / max(1, best_streak) if best_streak > 0 else 1.0
            )
            streak_drivers = [
                f"Your previous best was {best_streak} consecutive days in {period_label(best_prior['key'])}.",
                f"{label} reached {cur_streak} consecutive active days, a gain of {margin_days} day{'s' if margin_days != 1 else ''}.",
                f"The comparison walks back through {prior_count} consecutive complete {granularity}s to {start_label}.",
            ]
            streak_presentation = _presentation(
                kicker="Streak record",
                statement=f"{label} set a {cur_streak}-day streak, the longest since {start_label}",
                context=f"{label} vs previous best in {period_label(best_prior['key'])} · {prior_count} prior complete {granularity}s",
                delta={
                    "text": f"+{margin_days} day{'s' if margin_days != 1 else ''}",
                    "direction": "up",
                    "caption": f"vs {best_streak} in {period_label(best_prior['key'])}",
                },
                comparison=_comparison_pair(
                    "days",
                    label,
                    float(cur_streak),
                    f"{cur_streak} days",
                    f"Previous best · {period_label(best_prior['key'])}",
                    float(best_streak),
                    f"{best_streak} days",
                ),
                metrics=[
                    _metric("This streak", f"{cur_streak} days", "consecutive active days"),
                    _metric("Previous best", f"{best_streak} days", period_label(best_prior["key"])),
                    _metric("Gain", f"+{margin_days} day{'s' if margin_days != 1 else ''}", "over previous best"),
                ],
                visual={"type": "comparison"},
                drivers=streak_drivers,
            )
            results.append(
                _make_candidate(
                    "streak_record",
                    period["key"],
                    title,
                    detail,
                    evidence,
                    best_prior["key"],
                    support,
                    effect,
                    streak_presentation,
                )
            )
    return results


def _year_ago_key(key: str) -> str | None:
    year = int(key[:4]) - 1
    if year < 1:
        return None
    return f"{year:04d}{key[4:]}"


def _weekday_rhythm(period: dict[str, Any]) -> Candidate | None:
    """Weekend versus weekday listening share from observed daily rows."""
    rows = _daily_rows(period)
    observed_days = len(rows)
    active = [(day, ms) for day, ms, _ in rows if ms > 0]
    if observed_days < MIN_WINDOW_DAYS or len(active) < MIN_ACTIVE_DAYS:
        return None
    weekend_ms = 0
    weekday_ms = 0
    weekend_active = 0
    weekday_active = 0
    by_weekday: dict[int, int] = {}
    for day, ms in active:
        by_weekday[day.weekday()] = by_weekday.get(day.weekday(), 0) + ms
        if day.weekday() >= 5:
            weekend_ms += ms
            weekend_active += 1
        else:
            weekday_ms += ms
            weekday_active += 1
    if weekend_active == 0 or weekday_active == 0:
        return None
    observed_ms = weekend_ms + weekday_ms
    if observed_ms <= 0:
        return None
    weekend_share = weekend_ms / observed_ms
    weekday_share = weekday_ms / observed_ms
    active_total = weekend_active + weekday_active
    weekend_active_share = weekend_active / active_total
    shift = weekend_share - weekend_active_share
    peak_index = sorted(
        by_weekday, key=lambda index: (-by_weekday[index], index)
    )[0]
    day_names = (
        "Monday",
        "Tuesday",
        "Wednesday",
        "Thursday",
        "Friday",
        "Saturday",
        "Sunday",
    )
    peak_day = day_names[peak_index]
    peak_ms = by_weekday[peak_index]
    peak_share = clamp(peak_ms / observed_ms)
    key = period["key"]
    label = period_label(key)
    title = (
        f"Weekends accounted for {format_pct(weekend_share, 0)} of your observed "
        f"listening time in {label}"
    )
    detail = (
        f"Across {active_total} active days with daily rows, you logged "
        f"{format_duration(weekend_ms)} on weekends and "
        f"{format_duration(weekday_ms)} on weekdays, a {format_pct(weekend_share)} "
        f"weekend share versus {format_pct(weekend_active_share)} of those active "
        f"days falling on a weekend. {peak_day} was your highest-volume day of the "
        f"week with {format_duration(peak_ms)} ({format_pct(peak_share)} of observed "
        "daily listening)."
    )
    daily_total = sum(ms for _, ms, _ in rows)
    period_total = period.get("milliseconds", 0)
    extras: list[str] = []
    if is_int(period_total) and period_total > 0 and daily_total != period_total:
        extras.append(
            f"Observed daily rows sum to {daily_total} ms ({format_pct(daily_total / period_total)} "
            "of the period total)."
        )
    if is_effectively_partial(period):
        extras.append("Weekday and weekend shares use only the retained daily rows.")
    detail += " " + _coverage_sentence(period, " ".join(extras))
    evidence = (
        f"weekendMs={weekend_ms}; weekdayMs={weekday_ms}; observedDailyMs={observed_ms}; "
        f"weekendSharePct={weekend_share * 100:.2f}; weekdaySharePct={weekday_share * 100:.2f}; "
        f"weekendActiveDays={weekend_active}; weekdayActiveDays={weekday_active}; "
        f"weekendActiveSharePct={weekend_active_share * 100:.2f}; "
        f"observedDays={observed_days}; peakWeekday={peak_day}; peakWeekdayMs={peak_ms}; "
        f"peakWeekdaySharePct={peak_share * 100:.2f}"
    )
    support = base_support(observed_ms, active_total) * min(1.0, observed_days / 10.0)
    effect = min(1.0, abs(shift) / 0.5)
    weekday_days = []
    max_weekday_ms = max(by_weekday.values()) if by_weekday else 0
    for index in range(7):
        value = by_weekday.get(index, 0)
        weekday_days.append(
            {
                "label": day_names[index][:3],
                "valueText": _compact_duration(value),
                "fraction": round6((value / max_weekday_ms) if max_weekday_ms > 0 else 0.0),
                "emphasis": index >= 5,
                "tone": "weekend" if index >= 5 else "weekday",
            }
        )
    heavier = "Weekends" if weekend_share >= weekday_share else "Weekdays"
    drivers = [
        f"Weekends carried {_share_text(weekend_share)} of listening time across {_share_text(weekend_active_share)} of active days.",
        f"{peak_day} was your highest-volume day, with {format_duration(peak_ms)} ({_share_text(peak_share)} of observed daily listening).",
    ]
    if weekday_active > 0 and weekend_active > 0:
        drivers.append(
            f"{heavier} averaged {format_duration((weekend_ms if heavier == 'Weekends' else weekday_ms) / max(1, (weekend_active if heavier == 'Weekends' else weekday_active)))} per active day."
        )
    heavy_share = weekend_share if heavier == "Weekends" else weekday_share
    heavy_active_share = weekend_active_share if heavier == "Weekends" else 1.0 - weekend_active_share
    presentation = _presentation(
        kicker="Weekly rhythm",
        statement=f"{heavier} took {_share_text(max(weekend_share, weekday_share))} of your observed listening time",
        context=f"{label} · {active_total} active days with daily rows",
        stat={
            "value": format_pct(heavy_share, 0),
            "label": f"of observed listening time fell on {heavier.lower()}",
            "caption": f"vs {format_pct(heavy_active_share, 0)} of active days on {heavier.lower()}",
        },
        metrics=[
            _metric("Weekend time", _compact_duration(weekend_ms), f"{weekend_active} active days"),
            _metric("Weekday time", _compact_duration(weekday_ms), f"{weekday_active} active days"),
            _metric("Peak day", peak_day, f"{_compact_duration(peak_ms)} · {_share_text(peak_share)}"),
            _metric("Observed span", str(observed_days), "days with daily rows"),
        ],
        visual={
            "type": "day_strip",
            "caption": "Listening by day of week",
            "legend": "Amber bars are weekends",
            "days": weekday_days,
        },
        drivers=drivers,
    )
    return _make_candidate(
        "weekday_rhythm",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
        presentation,
    )


def _daily_consistency(period: dict[str, Any]) -> Candidate | None:
    """Within-period spread of observed active-day listening totals."""
    rows = _daily_rows(period)
    active = [ms for _, ms, _ in rows if ms > 0]
    if len(active) < MIN_WINDOW_DAYS:
        return None
    observed_ms = sum(active)
    if observed_ms <= 0:
        return None
    mean_ms = observed_ms / len(active)
    variance = sum((value - mean_ms) ** 2 for value in active) / len(active)
    std_ms = variance ** 0.5
    cv = std_ms / mean_ms if mean_ms > 0 else 0.0
    min_ms = min(active)
    max_ms = max(active)
    if cv <= 0.25:
        descriptor = "steady"
    elif cv >= 0.6:
        descriptor = "varied"
    else:
        descriptor = "moderately varied"
    key = period["key"]
    label = period_label(key)
    title = (
        f"Your daily listening was {descriptor} across {len(active)} active days "
        f"in {label}"
    )
    detail = (
        f"On days with daily rows, you averaged {format_duration(mean_ms)} per active "
        f"day, ranging from {format_duration(min_ms)} to {format_duration(max_ms)} "
        f"with a coefficient of variation of {format_pct(cv)}. Lower variation means "
        "active-day totals stayed closer to the mean; higher variation means they "
        "spread further apart."
    )
    reported_active = period.get("activeDays", 0)
    extras: list[str] = []
    if is_int(reported_active) and reported_active != len(active):
        extras.append(
            f"Daily rows cover {len(active)} active days versus {reported_active} "
            "reported active days."
        )
    detail += " " + _coverage_sentence(period, " ".join(extras))
    evidence = (
        f"observedActiveDays={len(active)}; reportedActiveDays={reported_active}; "
        f"dailyObservedMs={observed_ms}; meanActiveDayMs={mean_ms:.2f}; "
        f"stdDevMs={std_ms:.2f}; coefficientOfVariationPct={cv * 100:.2f}; "
        f"minActiveDayMs={min_ms}; maxActiveDayMs={max_ms}; "
        f"classification={descriptor}"
    )
    support = base_support(observed_ms, len(active)) * min(1.0, len(active) / 10.0)
    effect = min(1.0, cv)
    drivers = [
        f"Active-day totals ranged from {format_duration(min_ms)} to {format_duration(max_ms)}, around a {format_duration(mean_ms)} average.",
        f"Variation was {format_pct(cv)} of the average active day, classed as {descriptor}.",
    ]
    if is_int(reported_active) and reported_active != len(active):
        drivers.append(f"Daily rows cover {len(active)} active days versus {reported_active} reported.")
    presentation = _presentation(
        kicker="Daily consistency",
        statement=f"Daily listening was {descriptor} across {len(active)} active days in {label}",
        context=f"{label} · spread of active-day totals",
        stat={
            "value": descriptor.capitalize(),
            "label": "daily listening rhythm",
            "caption": f"{format_pct(cv)} variation across {len(active)} active days",
        },
        metrics=[
            _metric("Average day", _compact_duration(mean_ms), f"across {len(active)} active days"),
            _metric("Lightest day", _compact_duration(min_ms), "lowest active-day total"),
            _metric("Heaviest day", _compact_duration(max_ms), "highest active-day total"),
            _metric("Variation", format_pct(cv, 0), descriptor),
        ],
        visual={
            "type": "bars",
            "caption": "Active-day range",
            "bars": [
                {
                    "label": "Lightest day",
                    "valueText": _compact_duration(min_ms),
                    "fraction": round6(min_ms / max_ms if max_ms > 0 else 0.0),
                    "detail": "minimum active-day total",
                },
                {
                    "label": "Average day",
                    "valueText": _compact_duration(mean_ms),
                    "fraction": round6(mean_ms / max_ms if max_ms > 0 else 0.0),
                    "detail": "mean active-day total",
                    "emphasis": True,
                },
                {
                    "label": "Heaviest day",
                    "valueText": _compact_duration(max_ms),
                    "fraction": 1.0 if max_ms > 0 else 0.0,
                    "detail": "maximum active-day total",
                },
            ],
        },
        drivers=drivers,
    )
    return _make_candidate(
        "daily_consistency",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
        presentation,
    )


def _year_over_year(
    period: dict[str, Any], prior: dict[str, Any]
) -> Candidate | None:
    """Same-month comparison against the prior year when coverage is comparable."""
    p_key = period["key"]
    q_key = prior["key"]
    if period_granularity(p_key) != "month":
        return None
    if q_key != _year_ago_key(p_key):
        return None
    if prior.get("partial") is True or not has_full_coverage(prior):
        return None
    p_first, p_last = _dates(period)
    q_first, q_last = _dates(prior)
    p_start, p_end = calendar_bounds(p_key)
    if p_first != p_start:
        return None
    if not is_effectively_partial(period) and p_last != p_end:
        return None
    if p_last > p_end:
        return None
    window_days = (p_last - p_first).days + 1
    q_cutoff = q_first.replace(
        day=min(p_last.day, calendar.monthrange(q_first.year, q_first.month)[1])
    )
    if q_cutoff > q_last:
        return None
    prior_window_days = (q_cutoff - q_first).days + 1
    p_rows = _daily_rows(period)
    q_rows = _daily_rows(prior)
    if not p_rows or not q_rows:
        return None
    cur_ms, cur_plays, cur_active = _window_stats(p_rows, p_first, p_last)
    prev_ms, prev_plays, prev_active = _window_stats(q_rows, q_first, q_cutoff)
    if window_days < MIN_WINDOW_DAYS:
        return None
    if cur_active < MIN_ACTIVE_DAYS or prev_active < MIN_ACTIVE_DAYS:
        return None
    if cur_ms <= 0 or prev_ms <= 0:
        return None
    change = (cur_ms - prev_ms) / prev_ms
    pct = change * 100.0
    partial_current = is_effectively_partial(period)
    p_label = period_label(p_key)
    q_label = period_label(q_key)
    if abs(pct) < 2.0:
        verb_phrase = "held about steady"
        direction = "flat"
    elif pct > 0:
        verb_phrase = f"rose {abs(pct):.0f}%"
        direction = "up"
    else:
        verb_phrase = f"fell {abs(pct):.0f}%"
        direction = "down"
    if partial_current:
        title = (
            f"Your listening in {p_label} so far {verb_phrase} versus the same "
            f"stretch of {q_label}"
        )
    else:
        title = f"Your listening in {p_label} {verb_phrase} versus {q_label}"
    detail = (
        f"You logged {format_duration(cur_ms)} across {cur_active} active days in "
        f"{p_label}, compared with {format_duration(prev_ms)} across {prev_active} "
        f"active days in the matched {q_label} window through {q_cutoff.isoformat()}: "
        f"{pct:+.1f}% ({direction}). This compares the same calendar month one year "
        f"apart over {window_days} calendar days on each side."
    )
    if partial_current:
        detail += (
            " The current month is still in progress; both sides cover the same "
            f"{window_days}-day cutoff and later days are excluded."
        )
    detail += " " + _coverage_sentence(period)
    evidence = (
        f"currentMs={cur_ms}; priorMs={prev_ms}; changePct={pct:+.2f}; "
        f"currentActiveDays={cur_active}; priorActiveDays={prev_active}; "
        f"currentPlays={cur_plays}; priorPlays={prev_plays}; "
        f"windowDays={window_days}; priorWindowDays={prior_window_days}; "
        f"priorCutoff={q_cutoff.isoformat()}; priorPeriod={q_key}; yearsApart=1"
    )
    support = min(
        base_support(cur_ms, cur_active),
        base_support(prev_ms, prev_active),
    ) * (0.7 + 0.3 * min(1.0, window_days / 14.0))
    effect = min(1.0, abs(change) / 0.5)
    if direction == "flat":
        statement = f"Listening time held about steady versus {q_label}" + (" so far" if partial_current else "")
    elif direction == "up":
        statement = f"Listening time rose {abs(pct):.0f}% versus {q_label}" + (" so far" if partial_current else "")
    else:
        statement = f"Listening time fell {abs(pct):.0f}% versus {q_label}" + (" so far" if partial_current else "")
    window_text = (
        f"matched {window_days}-day window"
        if prior_window_days == window_days
        else f"{window_days}-day window vs {prior_window_days}-day prior"
    )
    context = f"{p_label} vs {q_label} · {window_text}"
    if partial_current:
        context += " · in progress"
    comparison = _comparison_pair(
        "hours",
        f"{p_label}{' so far' if partial_current else ''}",
        cur_ms / 3_600_000,
        _compact_duration(cur_ms),
        f"{q_label} {'same stretch' if prior_window_days == window_days else 'matched cutoff'}",
        prev_ms / 3_600_000,
        _compact_duration(prev_ms),
    )
    presentation = _presentation(
        kicker="Year over year",
        statement=statement,
        context=context,
        delta=_delta_payload(pct, caption=f"vs {q_label}"),
        comparison=comparison,
        metrics=_volume_metrics(cur_ms, prev_ms, cur_plays, prev_plays, cur_active, prev_active),
        visual={"type": "comparison"},
        drivers=_volume_drivers(
            cur_ms, prev_ms, cur_plays, prev_plays, cur_active, prev_active, window_days, prior_window_days
        ),
        artists=_artist_comparison(
            period,
            prior,
            window_days=window_days,
            prior_window_days=prior_window_days,
            prior_cutoff=q_cutoff,
        ),
    )
    return _make_candidate(
        "year_over_year",
        p_key,
        title,
        detail,
        evidence,
        q_key,
        support,
        effect,
        presentation,
    )


# ---------------------------------------------------------------------------
# Ranking and generation


def deduplicate(candidates: list[Candidate]) -> list[Candidate]:
    """Keep the strongest candidate per id, kind/period, and normalized text."""
    ordered = sorted(
        candidates,
        key=lambda c: (-c.raw_score, -c.support, -c.effect, c.id),
    )
    seen_ids: set[str] = set()
    seen_signatures: set[tuple[str, str]] = set()
    unique: list[Candidate] = []
    for candidate in ordered:
        signature = (candidate.kind, candidate.period)
        if candidate.id in seen_ids or signature in seen_signatures:
            continue
        seen_ids.add(candidate.id)
        seen_signatures.add(signature)
        unique.append(candidate)
    seen_text: set[tuple[str, str]] = set()
    kept: list[Candidate] = []
    for candidate in unique:
        text_key = (
            " ".join(candidate.title.lower().split()),
            " ".join(candidate.detail.lower().split()),
        )
        if text_key in seen_text:
            continue
        seen_text.add(text_key)
        kept.append(candidate)
    return kept


def rank_scored_candidates(candidates: list[Candidate]) -> list[tuple[float, Candidate]]:
    """Deduplicate, score diversity across kinds, and order deterministically."""
    unique = deduplicate(candidates)
    ordered = sorted(
        unique,
        key=lambda c: (-c.raw_score, -c.support, -c.effect, c.id),
    )
    kind_counts: dict[str, int] = {}
    scored: list[tuple[float, Candidate]] = []
    for candidate in ordered:
        seen = kind_counts.get(candidate.kind, 0)
        kind_counts[candidate.kind] = seen + 1
        score = round6(candidate.raw_score * (DIVERSITY_DECAY**seen))
        scored.append((score, candidate))
    scored.sort(key=lambda item: (-item[0], -item[1].support, -item[1].effect, item[1].id))
    return scored


def rank_candidates(candidates: list[Candidate]) -> list[Candidate]:
    return [candidate for _, candidate in rank_scored_candidates(candidates)]


def build_candidates(archive: dict[str, Any]) -> list[Candidate]:
    periods = archive["periods"]
    through = parse_iso(archive["through"])
    by_key = {period["key"]: period for period in periods}
    ordered = sorted(periods, key=lambda p: p["key"])
    candidates: list[Candidate] = []

    for period in ordered:
        key = period["key"]
        prior = by_key.get(previous_key(key) or "")
        if prior is not None:
            comparison = _volume_comparison(period, prior)
            if comparison is not None:
                candidates.append(comparison)
            rotation = _rotation(period, prior)
            if rotation is not None:
                candidates.append(rotation)
            rank_change = _artist_rank_change(period, prior)
            if rank_change is not None:
                candidates.append(rank_change)
        year_prior = by_key.get(_year_ago_key(key) or "")
        if year_prior is not None:
            yoy = _year_over_year(period, year_prior)
            if yoy is not None:
                candidates.append(yoy)
        for builder in (
            _top_five_share,
            _breadth,
            _artist_dominance,
            _peak_month,
            _active_day_intensity,
            _streak,
            _weekday_rhythm,
            _daily_consistency,
        ):
            insight = builder(period)
            if insight is not None:
                candidates.append(insight)
        candidates.extend(_records(period, by_key))
    return candidates


def generate_insights(archive: dict[str, Any]) -> dict[str, Any]:
    """Validate a Replay archive and return a schema-v1 insight archive."""
    validate_archive(archive)
    candidates = build_candidates(archive)
    ranked = rank_scored_candidates(candidates)
    period_keys = {period["key"] for period in archive["periods"]}
    insights: list[dict[str, Any]] = []
    for score, candidate in ranked:
        if candidate.period not in period_keys:
            continue
        insights.append(
            {
                "id": candidate.id,
                "kind": candidate.kind,
                "period": candidate.period,
                "title": candidate.title,
                "detail": candidate.detail,
                "evidence": candidate.evidence,
                "score": score,
                "comparison": candidate.comparison,
                "presentation": candidate.presentation,
            }
        )
    insights.sort(key=lambda row: (-row["score"], row["id"]))
    return {
        "schemaVersion": 1,
        "through": archive["through"],
        "insights": insights,
    }


def write_atomic_json(path: Path, payload: dict[str, Any]) -> None:
    private_io.write_json_atomic(path, payload)


def load_archive(path: Path) -> dict[str, Any]:
    try:
        with path.open("r", encoding="utf-8") as handle:
            archive = json.load(handle)
    except FileNotFoundError as exc:
        raise ArchiveError("Replay archive not found") from exc
    except (UnicodeError, json.JSONDecodeError, RecursionError) as exc:
        raise ArchiveError("Replay archive is not valid JSON") from exc
    except OSError as exc:
        raise ArchiveError("Could not read Replay archive") from exc
    validate_archive(archive)
    return archive


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate deterministic Replay insights from analysis/local/replay.json."
    )
    parser.add_argument("--input", type=Path, default=DEFAULT_INPUT)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args(argv)
    try:
        import export_cache

        key = None
        try:
            if args.input.is_file():
                key = export_cache.compute_key(
                    "insights",
                    1,
                    inputs=[("replay", args.input)],
                    options={"input": str(args.input), "output": str(args.output)},
                    modules=[sys.modules[__name__]],
                )
                cached = export_cache.load_cached(
                    "insights", 1, key, ["json", "stdout"]
                )
                if cached is not None:
                    export_cache.write_atomic_bytes(args.output, cached["json"])
                    sys.stdout.write(cached["stdout"].decode("utf-8"))
                    return 0
        except export_cache.CacheError:
            key = None
        archive = load_archive(args.input)
        result = generate_insights(archive)
        write_atomic_json(args.output, result)
        kinds: dict[str, int] = {}
        for row in result["insights"]:
            kinds[row["kind"]] = kinds.get(row["kind"], 0) + 1
        kind_summary = ", ".join(f"{name}={kinds[name]}" for name in sorted(kinds))
        stdout_text = (
            f"Wrote {len(result['insights'])} insights for {len(archive['periods'])} periods "
            f"through {archive['through']} ({kind_summary or 'none'}).\n"
        )
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "insights",
                1,
                key,
                {
                    "json": Path(args.output).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except ArchiveError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    except UnicodeError:
        print("error: Replay archive is not valid JSON", file=sys.stderr)
        return 2
    except OSError as error:
        print(f"error: could not read or write Replay insights ({error.strerror or 'I/O error'})", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
