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
    return _make_candidate(
        "volume_comparison",
        p_key,
        title,
        detail,
        evidence,
        q_key,
        support,
        effect,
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
    return _make_candidate(
        "top_five_share",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, period.get("activeDays", 0)),
        share,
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
    return _make_candidate(
        "breadth",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(period.get("milliseconds", 0), active_days),
        effect,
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
    return _make_candidate(
        "rotation",
        period["key"],
        title,
        detail,
        evidence,
        prior["key"],
        support,
        effect,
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
    return _make_candidate(
        "artist_dominance",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, period.get("activeDays", 0)),
        share,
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
    return _make_candidate(
        "artist_rank_change",
        period["key"],
        title,
        detail,
        evidence,
        prior["key"],
        support,
        effect,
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
    return _make_candidate(
        "peak_month",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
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
    return _make_candidate(
        "active_day_intensity",
        key,
        title,
        detail,
        evidence,
        None,
        base_support(total, active_days),
        min(1.0, hours_per_day / 4.0),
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
    return _make_candidate(
        "streak",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        min(1.0, streak_days / 14.0),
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
    return _make_candidate(
        "weekday_rhythm",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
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
    return _make_candidate(
        "daily_consistency",
        key,
        title,
        detail,
        evidence,
        None,
        support,
        effect,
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
    return _make_candidate(
        "year_over_year",
        p_key,
        title,
        detail,
        evidence,
        q_key,
        support,
        effect,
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
            }
        )
    insights.sort(key=lambda row: (-row["score"], row["id"]))
    return {
        "schemaVersion": 1,
        "through": archive["through"],
        "insights": insights,
    }


def write_atomic_json(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp_name, path)
    except BaseException:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass
        raise


def load_archive(path: Path) -> dict[str, Any]:
    try:
        with path.open("r", encoding="utf-8") as handle:
            archive = json.load(handle)
    except FileNotFoundError as exc:
        raise ArchiveError(f"Replay archive not found: {path}") from exc
    except json.JSONDecodeError as exc:
        raise ArchiveError("Replay archive is not valid JSON") from exc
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
    except OSError as error:
        print(f"error: could not read or write Replay insights ({error.strerror or 'I/O error'})", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
