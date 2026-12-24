#!/usr/bin/env python3
"""Independent weekly descriptive listening timeline from the common event table.

Read-only, offline, standard-library-only descriptive profile built on the
shared ``events`` loader and ``sessions`` reconstruction. It reports local
Monday-week coverage, concentration, effective diversity, equal-exposure
turnover with bootstrap uncertainty, playback-mode shares, explicit gaps, and
a >24 h sensitivity. It performs no training, change-point detection, era
tests, or causal inference.

Private reports are written under ignored ``analysis/local/``. Stdout contains
aggregate diagnostics only: no names, labels, identifiers, or rows.

Run from the repository root:
    uv run --project analysis python analysis/weekly_profile.py --input temp
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import statistics
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable, Sequence

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import event_cache  # noqa: E402
import events as events_module  # noqa: E402
import library  # noqa: E402
import sessions  # noqa: E402

DEFAULT_INPUT = "temp"
DEFAULT_OUT_DIR = "analysis/local"
REPORT_STEM = "weekly_profile"
SCHEMA_VERSION = 1

EXPECTED_SEGMENTS = 172_949
EXPECTED_RECORDED_MS = 13_280_322_659
DAY_MS = 86_400_000
HOUR_MS = 3_600_000
WEEK_MS = 7 * DAY_MS

DEFAULT_GAP_MINUTES = 30.0
DEFAULT_STITCH_SECONDS = 30.0
DEFAULT_MIN_SUPPORT = 20
DEFAULT_REPLICATES = 100
DEFAULT_SEED = 20_240_101

MODE_CATEGORIES = (
    "auto_off_shuffle_off",
    "auto_off_shuffle_on",
    "auto_on_shuffle_off",
    "auto_on_shuffle_on",
    "unknown_mode",
)

MODE_SUMMARY_FIELDS = (
    "manual_strict_share",
    "auto_off_share",
    "shuffle_off_share",
    "autoplay_on_share",
    "shuffle_on_share",
    "unknown_mode_share",
)

LIMITATIONS = (
    "Descriptive single-listener profile only; no training, era detection, change-point tests, or causal claims.",
    "Local weeks use the recorded UTC offset of each play's first segment; no timezone database or DST inference is made.",
    "A play is assigned wholly to the local Monday week of its first segment; plays crossing a week boundary are not split.",
    "Unknown artist/genre remains unknown; coverage and known-only composition are reported separately and never imputed.",
    "Turnover compares immediately adjacent calendar weeks only; gaps and sparse weeks are never bridged or compared to a non-adjacent week.",
    "Equal-exposure turnover subsamples known-label plays without replacement to the smaller week's count; intervals reflect that subsampling only and collapse when both weeks already have equal counts.",
    "Concentration and effective diversity are computed among known-label plays; values depend on labeling coverage and should be read with coverage columns.",
    "Over-24 h sensitivity recomputes weekly metrics excluding plays whose total or any segment duration exceeds 24 h; only affected weeks and adjacent turnover pairs are shown.",
)


class WeeklyProfileError(Exception):
    """User-facing error without raw row content or personal identifiers."""


@dataclass(frozen=True)
class PlayRecord:
    """One reconstructed play projected to the fields needed for weekly summaries."""

    week_start: str
    local_date: str
    artist: str | None
    genre: str | None
    shuffle: bool | None
    autoplay: bool | None
    duration_ms: int
    segments: int
    over_24h: bool
    mode: str


def _date_from_local_ms(local_ms: int) -> date:
    base = datetime(1970, 1, 1, tzinfo=timezone.utc)
    return (base + timedelta(milliseconds=local_ms)).date()


def local_monday(utc_ms: int, offset_s: int) -> date:
    """Local calendar date from UTC ms + recorded offset, mapped to Monday."""
    local = _date_from_local_ms(utc_ms + offset_s * 1000)
    return local - timedelta(days=local.weekday())


def _local_date(utc_ms: int, offset_s: int) -> date:
    return _date_from_local_ms(utc_ms + offset_s * 1000)


def _common_attribute(segments: Sequence[Any], name: str) -> Any:
    values = [getattr(segment, name, None) for segment in segments]
    first = values[0]
    if all(value == first for value in values[1:]):
        return first
    return None


def _mode_category(shuffle: bool | None, autoplay: bool | None) -> str:
    if shuffle is None or autoplay is None:
        return "unknown_mode"
    auto = "on" if autoplay else "off"
    shuf = "on" if shuffle else "off"
    return f"auto_{auto}_shuffle_{shuf}"


def _play_record(play: Any) -> PlayRecord:
    segments = tuple(play.segments)
    if not segments:
        raise WeeklyProfileError("reconstructed play has no segments")
    first = segments[0]
    week_start = local_monday(first.start_ms, first.offset_s)
    local_date = _local_date(first.start_ms, first.offset_s)
    artist = _common_attribute(segments, "artist")
    genre = _common_attribute(segments, "genre")
    if isinstance(artist, str):
        artist = artist.strip() or None
    if isinstance(genre, str):
        genre = genre.strip() or None
    shuffle = _common_attribute(segments, "shuffle")
    autoplay = _common_attribute(segments, "autoplay")
    duration_ms = sum(int(segment.duration_ms) for segment in segments)
    over_24h = duration_ms > DAY_MS or any(
        int(segment.duration_ms) > DAY_MS for segment in segments
    )
    return PlayRecord(
        week_start=week_start.isoformat(),
        local_date=local_date.isoformat(),
        artist=artist if isinstance(artist, str) and artist else None,
        genre=genre if isinstance(genre, str) and genre else None,
        shuffle=shuffle if isinstance(shuffle, bool) else None,
        autoplay=autoplay if isinstance(autoplay, bool) else None,
        duration_ms=duration_ms,
        segments=len(segments),
        over_24h=over_24h,
        mode=_mode_category(
            shuffle if isinstance(shuffle, bool) else None,
            autoplay if isinstance(autoplay, bool) else None,
        ),
    )


def _composition_metrics(labels: Sequence[str]) -> dict[str, Any] | None:
    n = len(labels)
    if n == 0:
        return None
    counts = Counter(labels)
    ordered = sorted(counts.values(), reverse=True)
    shares = [count / n for count in ordered]
    hhi = sum(share * share for share in shares)
    entropy = -sum(share * math.log(share) for share in shares if share > 0)
    return {
        "distinct": len(counts),
        "top1_share": round(shares[0], 6),
        "top5_share": round(sum(shares[:5]), 6),
        "top10_share": round(sum(shares[:10]), 6),
        "hhi": round(hhi, 6),
        "effective": round(1.0 / hhi, 6) if hhi > 0 else None,
        "effective_shannon": round(math.exp(entropy), 6),
    }


def _top_labels(labels: Sequence[str], limit: int = 5) -> list[dict[str, Any]]:
    n = len(labels)
    if n == 0:
        return []
    counts = Counter(labels)
    ranked = sorted(counts.items(), key=lambda item: (-item[1], item[0]))[:limit]
    return [
        {
            "label": label,
            "plays": count,
            "share": round(count / n, 6),
        }
        for label, count in ranked
    ]


def _mode_summary(play_counts: Counter[str], ms_counts: Counter[str]) -> dict[str, Any]:
    total_plays = sum(play_counts.values())
    total_ms = sum(ms_counts.values())

    def share(counter: Counter[str], total: int, keys: Sequence[str]) -> float | None:
        if total <= 0:
            return None
        return round(sum(counter.get(key, 0) for key in keys) / total, 6)

    manual_keys = ("auto_off_shuffle_off",)
    auto_off_keys = ("auto_off_shuffle_off", "auto_off_shuffle_on")
    shuffle_off_keys = ("auto_off_shuffle_off", "auto_on_shuffle_off")
    autoplay_on_keys = ("auto_on_shuffle_off", "auto_on_shuffle_on")
    shuffle_on_keys = ("auto_off_shuffle_on", "auto_on_shuffle_on")
    unknown_keys = ("unknown_mode",)
    by_plays = {
        category: {
            "plays": play_counts.get(category, 0),
            "share": (
                round(play_counts.get(category, 0) / total_plays, 6)
                if total_plays > 0
                else None
            ),
        }
        for category in MODE_CATEGORIES
    }
    by_ms = {
        category: {
            "ms": ms_counts.get(category, 0),
            "share": (
                round(ms_counts.get(category, 0) / total_ms, 6)
                if total_ms > 0
                else None
            ),
        }
        for category in MODE_CATEGORIES
    }
    summary = {
        "manual_strict_share": share(play_counts, total_plays, manual_keys),
        "auto_off_share": share(play_counts, total_plays, auto_off_keys),
        "shuffle_off_share": share(play_counts, total_plays, shuffle_off_keys),
        "autoplay_on_share": share(play_counts, total_plays, autoplay_on_keys),
        "shuffle_on_share": share(play_counts, total_plays, shuffle_on_keys),
        "unknown_mode_share": share(play_counts, total_plays, unknown_keys),
    }
    return {"by_plays": by_plays, "by_duration_ms": by_ms, "summary": summary}


def _empty_week(week_start: date) -> dict[str, Any]:
    return {
        "week_start": week_start.isoformat(),
        "week_end": (week_start + timedelta(days=6)).isoformat(),
        "observed": False,
        "gap": True,
        "plays": 0,
        "segments": 0,
        "recorded_ms": 0,
        "hours": 0.0,
        "active_days": 0,
        "over_24h_plays": 0,
        "support_adequate": False,
        "coverage": None,
        "artist": None,
        "genre": None,
        "modes": None,
        "top_artists": [],
        "top_genres": [],
        "turnover_status": "unobserved_week",
        "turnover": None,
    }


def _week_summary(
    week_start: date, records: Sequence[PlayRecord], min_support: int
) -> dict[str, Any]:
    if not records:
        return _empty_week(week_start)
    n = len(records)
    ms = sum(record.duration_ms for record in records)
    artists = [record.artist for record in records if record.artist is not None]
    genres = [record.genre for record in records if record.genre is not None]
    both = [
        record
        for record in records
        if record.artist is not None and record.genre is not None
    ]
    known_artist = len(artists)
    known_genre = len(genres)
    play_modes: Counter[str] = Counter()
    ms_modes: Counter[str] = Counter()
    for record in records:
        play_modes[record.mode] += 1
        ms_modes[record.mode] += record.duration_ms
    return {
        "week_start": week_start.isoformat(),
        "week_end": (week_start + timedelta(days=6)).isoformat(),
        "observed": True,
        "gap": False,
        "plays": n,
        "segments": sum(record.segments for record in records),
        "recorded_ms": ms,
        "hours": round(ms / HOUR_MS, 4),
        "active_days": len({record.local_date for record in records}),
        "over_24h_plays": sum(1 for record in records if record.over_24h),
        "support_adequate": n >= min_support and known_artist >= min_support,
        "minimum_support_plays": min_support,
        "coverage": {
            "known_artist_plays": known_artist,
            "known_artist_share": round(known_artist / n, 6),
            "known_genre_plays": known_genre,
            "known_genre_share": round(known_genre / n, 6),
            "known_both_plays": len(both),
            "known_both_share": round(len(both) / n, 6),
            "unknown_artist_plays": n - known_artist,
            "unknown_genre_plays": n - known_genre,
        },
        "artist": _composition_metrics(artists),
        "genre": _composition_metrics(genres),
        "modes": _mode_summary(play_modes, ms_modes),
        "top_artists": _top_labels(artists),
        "top_genres": _top_labels(genres),
        "turnover_status": None,
        "turnover": None,
    }


def _quantile(sorted_values: Sequence[float], q: float) -> float:
    if not sorted_values:
        return 0.0
    if len(sorted_values) == 1:
        return sorted_values[0]
    position = (len(sorted_values) - 1) * q
    lower_index = int(math.floor(position))
    upper_index = int(math.ceil(position))
    if lower_index == upper_index:
        return sorted_values[lower_index]
    fraction = position - lower_index
    return sorted_values[lower_index] * (1.0 - fraction) + sorted_values[
        upper_index
    ] * fraction


def _distribution(values: Sequence[float]) -> dict[str, float]:
    ordered = sorted(values)
    return {
        "median": round(statistics.median(ordered), 6),
        "p2_5": round(_quantile(ordered, 0.025), 6),
        "p97_5": round(_quantile(ordered, 0.975), 6),
    }


def _sample_counts(rng: random.Random, population: Sequence[str], k: int) -> dict[str, int]:
    """Exact Counter(rng.sample(list(population), k)) without copies/draw overhead."""
    n = len(population)
    if k == n:
        return Counter(population)
    getrandbits = rng.getrandbits
    counts: dict[str, int] = {}
    if k > 5:
        setsize = 21 + 4 ** math.ceil(math.log(k * 3, 4))
    else:
        setsize = 21
    bits_n = n.bit_length()
    if n <= setsize:
        pool = list(population)
        for i in range(k):
            remaining = n - i
            bits = remaining.bit_length()
            j = getrandbits(bits)
            while j >= remaining:
                j = getrandbits(bits)
            label = pool[j]
            counts[label] = counts.get(label, 0) + 1
            pool[j] = pool[remaining - 1]
    else:
        selected: set[int] = set()
        for _ in range(k):
            j = getrandbits(bits_n)
            while j >= n:
                j = getrandbits(bits_n)
            while j in selected:
                j = getrandbits(bits_n)
                while j >= n:
                    j = getrandbits(bits_n)
            selected.add(j)
            label = population[j]
            counts[label] = counts.get(label, 0) + 1
    return counts


def _turnover_stats(
    previous_labels: Sequence[str],
    current_labels: Sequence[str],
    *,
    replicates: int,
    seed: int,
    key: str,
) -> dict[str, Any]:
    """Equal-size without-replacement subsampling turnover for one label axis."""
    n = min(len(previous_labels), len(current_labels))
    rng = random.Random(f"{seed}:{key}")
    tv_values: list[float] = []
    jaccard_values: list[float] = []
    new_values: list[float] = []
    departed_values: list[float] = []
    prev_share_sum: dict[str, float] = defaultdict(float)
    cur_share_sum: dict[str, float] = defaultdict(float)

    for _ in range(replicates):
        prev_counts = _sample_counts(rng, previous_labels, n)
        cur_counts = _sample_counts(rng, current_labels, n)
        prev_total = n
        cur_total = n
        prev_shares = {
            label: count / prev_total for label, count in prev_counts.items()
        }
        cur_shares = {
            label: count / cur_total for label, count in cur_counts.items()
        }
        labels = set(prev_shares) | set(cur_shares)
        tv = 0.5 * sum(
            abs(prev_shares.get(label, 0.0) - cur_shares.get(label, 0.0))
            for label in labels
        )
        tv_values.append(tv)
        union = set(prev_shares) | set(cur_shares)
        intersection = set(prev_shares) & set(cur_shares)
        jaccard_values.append(
            1.0 - (len(intersection) / len(union)) if union else 0.0
        )
        new_values.append(
            sum(share for label, share in cur_shares.items() if label not in prev_shares)
        )
        departed_values.append(
            sum(share for label, share in prev_shares.items() if label not in cur_shares)
        )
        for label, share in prev_shares.items():
            prev_share_sum[label] += share
        for label, share in cur_shares.items():
            cur_share_sum[label] += share

    drivers: list[dict[str, Any]] = []
    for label in sorted(set(prev_share_sum) | set(cur_share_sum)):
        previous_share = prev_share_sum.get(label, 0.0) / replicates
        current_share = cur_share_sum.get(label, 0.0) / replicates
        delta = current_share - previous_share
        if abs(delta) < 1e-12:
            continue
        drivers.append(
            {
                "label": label,
                "previous_share": round(previous_share, 6),
                "current_share": round(current_share, 6),
                "delta": round(delta, 6),
            }
        )
    drivers.sort(key=lambda item: (-abs(item["delta"]), item["label"]))
    return {
        "n": n,
        "replicates": replicates,
        "turnover": _distribution(tv_values),
        "jaccard": _distribution(jaccard_values),
        "new_share": _distribution(new_values),
        "departed_share": _distribution(departed_values),
        "drivers": drivers[:5],
    }


def _turnover_for_week(
    week_start: date,
    meta_by_start: dict[str, dict[str, Any]],
    records_by_week: dict[str, list[PlayRecord]],
    *,
    replicates: int,
    seed: int,
    min_support: int,
) -> tuple[str, dict[str, Any] | None]:
    current_key = week_start.isoformat()
    previous_start = week_start - timedelta(days=7)
    previous_key = previous_start.isoformat()
    current_meta = meta_by_start[current_key]
    if not current_meta["observed"]:
        return "unobserved_week", None
    if previous_key not in meta_by_start:
        return "no_previous_week", None
    previous_meta = meta_by_start[previous_key]
    if not previous_meta["observed"]:
        return "gap_previous_week", None
    prev_records = records_by_week.get(previous_key, [])
    cur_records = records_by_week.get(current_key, [])
    prev_artists = [r.artist for r in prev_records if r.artist is not None]
    cur_artists = [r.artist for r in cur_records if r.artist is not None]
    prev_genres = [r.genre for r in prev_records if r.genre is not None]
    cur_genres = [r.genre for r in cur_records if r.genre is not None]
    n = min(len(prev_artists), len(cur_artists))
    if (
        not previous_meta["support_adequate"]
        or not current_meta["support_adequate"]
        or n < min_support
    ):
        return (
            "insufficient_support",
            {
                "n": n,
                "minimum_support": min_support,
                "previous_support_adequate": previous_meta["support_adequate"],
                "current_support_adequate": current_meta["support_adequate"],
            },
        )
    artist_stats = _turnover_stats(
        prev_artists,
        cur_artists,
        replicates=replicates,
        seed=seed,
        key=f"artist:{previous_key}:{current_key}",
    )
    genre_stats = _turnover_stats(
        prev_genres,
        cur_genres,
        replicates=replicates,
        seed=seed,
        key=f"genre:{previous_key}:{current_key}",
    ) if prev_genres and cur_genres else None
    return "ok", {
        "previous_week_start": previous_key,
        "current_week_start": current_key,
        "artist": artist_stats,
        "genre": genre_stats,
    }


def _gap_runs(week_starts: Sequence[date], meta_by_start: dict[str, dict[str, Any]]) -> list[dict[str, Any]]:
    runs: list[dict[str, Any]] = []
    start: date | None = None
    count = 0
    for week_start in week_starts:
        observed = meta_by_start[week_start.isoformat()]["observed"]
        if not observed:
            if start is None:
                start = week_start
                count = 1
            else:
                count += 1
        elif start is not None:
            runs.append(
                {
                    "start_week": start.isoformat(),
                    "end_week": (start + timedelta(days=7 * (count - 1))).isoformat(),
                    "missing_weeks": count,
                }
            )
            start = None
            count = 0
    if start is not None:
        runs.append(
            {
                "start_week": start.isoformat(),
                "end_week": (start + timedelta(days=7 * (count - 1))).isoformat(),
                "missing_weeks": count,
            }
        )
    return runs


def _overall_summary(
    records: Sequence[PlayRecord],
    weeks: Sequence[dict[str, Any]],
    gaps: Sequence[dict[str, Any]],
    min_support: int,
) -> dict[str, Any]:
    n = len(records)
    artists = [record.artist for record in records if record.artist is not None]
    genres = [record.genre for record in records if record.genre is not None]
    play_modes: Counter[str] = Counter()
    ms_modes: Counter[str] = Counter()
    for record in records:
        play_modes[record.mode] += 1
        ms_modes[record.mode] += record.duration_ms
    observed_weeks = [week for week in weeks if week["observed"]]
    observed_count = len(observed_weeks)
    total_weeks = len(weeks)
    turnover_counts = Counter(
        week["turnover_status"]
        for week in observed_weeks
        if week.get("turnover_status") is not None
    )
    return {
        "plays": n,
        "segments": sum(record.segments for record in records),
        "recorded_ms": sum(record.duration_ms for record in records),
        "hours": round(sum(record.duration_ms for record in records) / HOUR_MS, 4),
        "over_24h_plays": sum(1 for record in records if record.over_24h),
        "total_weeks_in_span": total_weeks,
        "observed_weeks": observed_count,
        "gap_weeks": total_weeks - observed_count,
        "support_adequate_weeks": sum(
            1 for week in observed_weeks if week["support_adequate"]
        ),
        "minimum_support_plays": min_support,
        "coverage": {
            "known_artist_plays": len(artists),
            "known_artist_share": round(len(artists) / n, 6) if n else None,
            "known_genre_plays": len(genres),
            "known_genre_share": round(len(genres) / n, 6) if n else None,
            "known_both_plays": sum(
                1
                for record in records
                if record.artist is not None and record.genre is not None
            ),
        },
        "artist": _composition_metrics(artists),
        "genre": _composition_metrics(genres),
        "modes": _mode_summary(play_modes, ms_modes),
        "top_artists": _top_labels(artists, limit=10),
        "top_genres": _top_labels(genres, limit=10),
        "turnover_status_counts": {
            status: turnover_counts.get(status, 0)
            for status in (
                "ok",
                "insufficient_support",
                "gap_previous_week",
                "no_previous_week",
            )
        },
        "gaps": list(gaps),
        "longest_gap_weeks": max(
            (gap["missing_weeks"] for gap in gaps), default=0
        ),
    }


def _week_starts_for(records: Sequence[PlayRecord]) -> list[date]:
    if not records:
        return []
    first = min(record.week_start for record in records)
    last = max(record.week_start for record in records)
    start = date.fromisoformat(first)
    end = date.fromisoformat(last)
    weeks: list[date] = []
    current = start
    while current <= end:
        weeks.append(current)
        current += timedelta(days=7)
    return weeks


def _build_timeline(
    records: Sequence[PlayRecord],
    *,
    min_support: int,
    replicates: int,
    seed: int,
    week_starts: Sequence[date] | None = None,
    only_turnover_weeks: set[str] | None = None,
) -> dict[str, Any]:
    if week_starts is None:
        week_starts = _week_starts_for(records)
    records_by_week: dict[str, list[PlayRecord]] = defaultdict(list)
    for record in records:
        records_by_week[record.week_start].append(record)

    meta_by_start: dict[str, dict[str, Any]] = {}
    for week_start in week_starts:
        key = week_start.isoformat()
        meta_by_start[key] = _week_summary(
            week_start, records_by_week.get(key, []), min_support
        )

    for week_start in week_starts:
        key = week_start.isoformat()
        if only_turnover_weeks is not None and key not in only_turnover_weeks:
            continue
        status, turnover = _turnover_for_week(
            week_start,
            meta_by_start,
            records_by_week,
            replicates=replicates,
            seed=seed,
            min_support=min_support,
        )
        meta_by_start[key]["turnover_status"] = status
        meta_by_start[key]["turnover"] = turnover

    weeks = [meta_by_start[week_start.isoformat()] for week_start in week_starts]
    gaps = _gap_runs(week_starts, meta_by_start)
    summary = _overall_summary(records, weeks, gaps, min_support)
    return {"summary": summary, "weeks": weeks, "gaps": gaps}


def _reconcile(events: Sequence[Any], plays: Sequence[Any]) -> dict[str, Any]:
    segment_rows: list[int] = []
    played_rows: list[int] = []
    segments_ms = 0
    played_ms = 0
    for event in events:
        segment_rows.append(int(event.row))
        segments_ms += int(event.duration_ms)
    for play in plays:
        for segment in play.segments:
            played_rows.append(int(segment.row))
            played_ms += int(segment.duration_ms)
    segment_rows.sort()
    played_rows.sort()
    rows_conserved = segment_rows == played_rows
    ms_conserved = segments_ms == played_ms
    if not rows_conserved or not ms_conserved:
        raise WeeklyProfileError(
            "reconstructed plays do not conserve input segments/duration"
        )
    return {
        "expected_segments": EXPECTED_SEGMENTS,
        "observed_segments": len(events),
        "segments_match_expected": len(events) == EXPECTED_SEGMENTS,
        "segments_conserved": rows_conserved,
        "expected_recorded_ms": EXPECTED_RECORDED_MS,
        "observed_recorded_ms": segments_ms,
        "recorded_ms_match_expected": segments_ms == EXPECTED_RECORDED_MS,
        "duration_conserved": ms_conserved,
        "plays_total": len(plays),
        "segments_per_play": round(len(events) / len(plays), 4) if plays else None,
    }


def _compact_week(week: dict[str, Any]) -> dict[str, Any]:
    artist = week.get("artist")
    genre = week.get("genre")
    coverage = week.get("coverage")
    turnover = week.get("turnover")
    artist_turnover = (
        turnover.get("artist", {}).get("turnover")
        if isinstance(turnover, dict)
        else None
    )
    return {
        "observed": week["observed"],
        "plays": week["plays"],
        "segments": week["segments"],
        "recorded_ms": week["recorded_ms"],
        "hours": week["hours"],
        "support_adequate": week["support_adequate"],
        "known_artist_share": (
            coverage["known_artist_share"] if coverage is not None else None
        ),
        "known_genre_share": (
            coverage["known_genre_share"] if coverage is not None else None
        ),
        "artist_top1_share": artist["top1_share"] if artist else None,
        "artist_effective": artist["effective"] if artist else None,
        "genre_effective": genre["effective"] if genre else None,
        "manual_strict_share": (
            week["modes"]["summary"]["manual_strict_share"]
            if week.get("modes")
            else None
        ),
        "turnover_status": week.get("turnover_status"),
        "artist_turnover_median": (
            artist_turnover["median"] if artist_turnover else None
        ),
    }


def build_profile(
    events: Sequence[Any],
    plays: Sequence[Any] | None = None,
    *,
    gap_minutes: float = DEFAULT_GAP_MINUTES,
    stitch_seconds: float = DEFAULT_STITCH_SECONDS,
    min_support: int = DEFAULT_MIN_SUPPORT,
    replicates: int = DEFAULT_REPLICATES,
    seed: int = DEFAULT_SEED,
    include_over_24h_sensitivity: bool = True,
) -> dict[str, Any]:
    """Build the weekly descriptive profile from duck-typed events/plays."""
    if isinstance(min_support, bool) or not isinstance(min_support, int) or min_support < 1:
        raise WeeklyProfileError("min_support must be a positive integer")
    if isinstance(replicates, bool) or not isinstance(replicates, int) or replicates < 1:
        raise WeeklyProfileError("replicates must be a positive integer")
    if isinstance(seed, bool) or not isinstance(seed, int):
        raise WeeklyProfileError("seed must be an integer")
    event_list = list(events)
    if plays is None:
        play_list = sessions.reconstruct(
            event_list, gap_minutes=gap_minutes, stitch_seconds=stitch_seconds
        )
    else:
        play_list = list(plays)
    reconciliation = _reconcile(event_list, play_list)
    records = [_play_record(play) for play in play_list]
    primary = _build_timeline(
        records,
        min_support=min_support,
        replicates=replicates,
        seed=seed,
    )
    week_starts = [
        date.fromisoformat(week["week_start"]) for week in primary["weeks"]
    ]

    sensitivity: dict[str, Any] = {
        "excluded_plays": 0,
        "excluded_recorded_ms": 0,
        "affected_week_count": 0,
        "affected_weeks": [],
        "changed_turnover_weeks": [],
        "summary": None,
    }
    if include_over_24h_sensitivity:
        over_records = [record for record in records if record.over_24h]
        base_records = [record for record in records if not record.over_24h]
        if over_records:
            affected_starts = {record.week_start for record in over_records}
            turnover_weeks: set[str] = set()
            for week_start in week_starts:
                key = week_start.isoformat()
                previous_key = (week_start - timedelta(days=7)).isoformat()
                if key in affected_starts or previous_key in affected_starts:
                    turnover_weeks.add(key)
            sens = _build_timeline(
                base_records,
                min_support=min_support,
                replicates=replicates,
                seed=seed,
                week_starts=week_starts,
                only_turnover_weeks=turnover_weeks,
            )
            primary_weeks = {
                week["week_start"]: week for week in primary["weeks"]
            }
            sens_weeks = {
                week["week_start"]: week for week in sens["weeks"]
            }
            affected_weeks: list[dict[str, Any]] = []
            for key in sorted(affected_starts):
                if key not in primary_weeks or key not in sens_weeks:
                    continue
                affected_weeks.append(
                    {
                        "week_start": key,
                        "primary": _compact_week(primary_weeks[key]),
                        "excluding_over_24h": _compact_week(sens_weeks[key]),
                    }
                )
            changed_turnover: list[str] = []
            for key in sorted(turnover_weeks):
                primary_week = primary_weeks.get(key)
                sens_week = sens_weeks.get(key)
                if primary_week is None or sens_week is None:
                    continue
                if (
                    primary_week.get("turnover") != sens_week.get("turnover")
                    or primary_week.get("turnover_status")
                    != sens_week.get("turnover_status")
                ):
                    changed_turnover.append(key)
            sens_summary = sens["summary"]
            sensitivity = {
                "excluded_plays": len(over_records),
                "excluded_recorded_ms": sum(
                    record.duration_ms for record in over_records
                ),
                "affected_week_count": len(affected_weeks),
                "affected_weeks": affected_weeks,
                "changed_turnover_weeks": changed_turnover,
                "summary": {
                    "plays": sens_summary["plays"],
                    "segments": sens_summary["segments"],
                    "recorded_ms": sens_summary["recorded_ms"],
                    "hours": sens_summary["hours"],
                    "observed_weeks": sens_summary["observed_weeks"],
                    "gap_weeks": sens_summary["gap_weeks"],
                    "support_adequate_weeks": sens_summary["support_adequate_weeks"],
                    "known_artist_share": sens_summary["coverage"]["known_artist_share"],
                    "known_genre_share": sens_summary["coverage"]["known_genre_share"],
                    "artist_effective": (
                        sens_summary["artist"]["effective"]
                        if sens_summary["artist"]
                        else None
                    ),
                    "mode_summary": (
                        sens_summary["modes"]["summary"]
                        if sens_summary["modes"]
                        else None
                    ),
                },
            }
        else:
            sensitivity["summary"] = {
                "plays": primary["summary"]["plays"],
                "segments": primary["summary"]["segments"],
                "recorded_ms": primary["summary"]["recorded_ms"],
                "hours": primary["summary"]["hours"],
                "observed_weeks": primary["summary"]["observed_weeks"],
                "gap_weeks": primary["summary"]["gap_weeks"],
                "support_adequate_weeks": primary["summary"]["support_adequate_weeks"],
                "known_artist_share": primary["summary"]["coverage"]["known_artist_share"],
                "known_genre_share": primary["summary"]["coverage"]["known_genre_share"],
                "artist_effective": (
                    primary["summary"]["artist"]["effective"]
                    if primary["summary"]["artist"]
                    else None
                ),
                "mode_summary": (
                    primary["summary"]["modes"]["summary"]
                    if primary["summary"]["modes"]
                    else None
                ),
            }

    return {
        "schema_version": SCHEMA_VERSION,
        "module": "weekly_profile",
        "parameters": {
            "local_week_start": "monday",
            "week_assignment": "first_segment_local_start",
            "gap_minutes": gap_minutes,
            "stitch_seconds": stitch_seconds,
            "minimum_support_plays": min_support,
            "turnover_replicates": replicates,
            "seed": seed,
            "turnover_point_metric": "total_variation_0.5_sum_abs_share_diff",
            "over_24h_primary_included": True,
        },
        "reconciliation": reconciliation,
        "summary": primary["summary"],
        "gaps": primary["gaps"],
        "weeks": primary["weeks"],
        "sensitivity_excluding_over_24h": sensitivity,
        "limitations": list(LIMITATIONS),
    }


def _fmt_int(value: int | float | None) -> str:
    if value is None:
        return "-"
    return f"{int(round(value)):,}"


def _fmt_pct(value: float | None) -> str:
    if value is None:
        return "-"
    return f"{value * 100:.2f}%"


def _fmt_num(value: float | None, digits: int = 2) -> str:
    if value is None:
        return "-"
    return f"{value:.{digits}f}"


def _md_cell(value: Any) -> str:
    if value is None:
        return "-"
    text = str(value)
    return text.replace("\\", "\\\\").replace("|", "\\|").replace("\n", " ")


def _fmt_turnover_cell(week: dict[str, Any]) -> str:
    status = week.get("turnover_status")
    turnover = week.get("turnover")
    if status == "ok" and isinstance(turnover, dict):
        artist = turnover.get("artist", {}).get("turnover")
        if artist:
            return (
                f"{artist['median']:.3f} "
                f"[{artist['p2_5']:.3f}, {artist['p97_5']:.3f}]"
            )
        return "-"
    if status is None:
        return "-"
    return status


def _driver_text(items: Sequence[dict[str, Any]]) -> str:
    if not items:
        return "-"
    return ", ".join(
        f"{item['label']} ({item['delta']:+.2f})" for item in items[:3]
    )


def render_markdown(report: dict[str, Any]) -> str:
    summary = report["summary"]
    rec = report["reconciliation"]
    params = report["parameters"]
    lines: list[str] = []
    add = lines.append
    add("# Private weekly listening profile")
    add("")
    add(
        "Read-only descriptive timeline from the local Apple Music Play Activity "
        "export. Private file under ignored `analysis/local/`; contains aggregate "
        "timelines and top-driver labels, no raw rows or source identifiers. "
        "No training, change-point detection, or causal claims."
    )
    add("")
    add("## 1. Reconciliation and coverage")
    add("")
    add("| Item | Value |")
    add("|---|---:|")
    add(f"| Input segments | {_fmt_int(rec['observed_segments'])} |")
    add(f"| Expected baseline segments | {_fmt_int(rec['expected_segments'])} |")
    add(f"| Segments match expected | {'yes' if rec['segments_match_expected'] else 'no'} |")
    add(f"| Recorded duration ms | {_fmt_int(rec['observed_recorded_ms'])} |")
    add(f"| Expected baseline duration ms | {_fmt_int(rec['expected_recorded_ms'])} |")
    add(f"| Duration match expected | {'yes' if rec['recorded_ms_match_expected'] else 'no'} |")
    add(f"| Segments conserved through plays | {'yes' if rec['segments_conserved'] else 'no'} |")
    add(f"| Duration conserved through plays | {'yes' if rec['duration_conserved'] else 'no'} |")
    add(f"| Reconstructed plays | {_fmt_int(rec['plays_total'])} |")
    add(f"| Calendar weeks in span | {_fmt_int(summary['total_weeks_in_span'])} |")
    add(f"| Observed weeks | {_fmt_int(summary['observed_weeks'])} |")
    add(f"| Gap weeks | {_fmt_int(summary['gap_weeks'])} |")
    add(f"| Support-adequate observed weeks | {_fmt_int(summary['support_adequate_weeks'])} |")
    add(f"| Longest gap (weeks) | {_fmt_int(summary['longest_gap_weeks'])} |")
    add(f"| Total recorded hours | {_fmt_num(summary['hours'], 2)} |")
    add(f"| Known-artist coverage (plays) | {_fmt_pct(summary['coverage']['known_artist_share'])} |")
    add(f"| Known-genre coverage (plays) | {_fmt_pct(summary['coverage']['known_genre_share'])} |")
    if summary.get("artist"):
        add(f"| Overall effective artists (known) | {_fmt_num(summary['artist']['effective'])} |")
        add(f"| Overall top-1 artist share | {_fmt_pct(summary['artist']['top1_share'])} |")
    if summary.get("genre"):
        add(f"| Overall effective genres (known) | {_fmt_num(summary['genre']['effective'])} |")
    modes = summary.get("modes")
    if modes:
        for key in MODE_SUMMARY_FIELDS:
            add(f"| Mode share: {key} | {_fmt_pct(modes['summary'][key])} |")
    add(
        f"| Over-24 h primary plays | {_fmt_int(summary['over_24h_plays'])} |"
    )
    add(f"| Turnover at minimum support {params['minimum_support_plays']} plays | "
        + ", ".join(f"{k}={v}" for k, v in summary["turnover_status_counts"].items())
        + " |")
    add("")
    add(
        f"Parameters: local Monday weeks assigned by first segment local start; "
        f"`gap_minutes={params['gap_minutes']}`, "
        f"`stitch_seconds={params['stitch_seconds']}`, "
        f"seed `{params['seed']}`, turnover replicates `{params['turnover_replicates']}`."
    )
    add("")
    add("## 2. Overall top drivers (private labels)")
    add("")
    add("| Rank | Artist | Plays | Share (known artists) | Genre | Plays | Share (known genres) |")
    add("|---:|---|---:|---:|---|---:|---:|")
    top_artists = summary.get("top_artists", [])
    top_genres = summary.get("top_genres", [])
    for index in range(max(len(top_artists), len(top_genres))):
        artist_cell = _md_cell(top_artists[index]["label"]) if index < len(top_artists) else "-"
        artist_plays = _fmt_int(top_artists[index]["plays"]) if index < len(top_artists) else "-"
        artist_share = _fmt_pct(top_artists[index]["share"]) if index < len(top_artists) else "-"
        genre_cell = _md_cell(top_genres[index]["label"]) if index < len(top_genres) else "-"
        genre_plays = _fmt_int(top_genres[index]["plays"]) if index < len(top_genres) else "-"
        genre_share = _fmt_pct(top_genres[index]["share"]) if index < len(top_genres) else "-"
        add(
            f"| {index + 1} | {artist_cell} | {artist_plays} | {artist_share} | "
            f"{genre_cell} | {genre_plays} | {genre_share} |"
        )
    add("")
    add("## 3. Explicit gap runs (not bridged)")
    add("")
    if report["gaps"]:
        add("| Gap start | Gap end | Missing weeks |")
        add("|---|---|---:|")
        for gap in report["gaps"]:
            add(f"| {gap['start_week']} | {gap['end_week']} | {gap['missing_weeks']} |")
    else:
        add("No missing calendar weeks in the observed span.")
    add("")
    add("## 4. Weekly timeline")
    add("")
    add(
        "Turnover is equal-exposure known-artist total-variation distance vs the "
        "immediately previous calendar week, with 2.5/97.5 percentile subsampling "
        "interval; `gap_previous_week`/`insufficient_support` are never bridged."
    )
    add("")
    add(
        "| Week (Mon) | Status | Plays | Hours | Known A | Known G | Top1 A | Eff A | "
        "Manual | AutoOff | Turnover (artist) | Top artist | Top genre |"
    )
    add("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---|---|")
    for week in report["weeks"]:
        key = week["week_start"]
        if not week["observed"]:
            add(
                f"| {key} | GAP | 0 | 0.00 | - | - | - | - | - | - | "
                "unobserved_week | - | - |"
            )
            continue
        coverage = week["coverage"]
        artist = week["artist"]
        modes = week["modes"]["summary"]
        top_artist = (
            f"{week['top_artists'][0]['label']} ({week['top_artists'][0]['share'] * 100:.1f}%)"
            if week["top_artists"]
            else "-"
        )
        top_genre = (
            f"{week['top_genres'][0]['label']} ({week['top_genres'][0]['share'] * 100:.1f}%)"
            if week["top_genres"]
            else "-"
        )
        status = "observed" if week["support_adequate"] else "observed (sparse)"
        add(
            f"| {key} | {status} | {_fmt_int(week['plays'])} | "
            f"{_fmt_num(week['hours'], 2)} | "
            f"{_fmt_pct(coverage['known_artist_share'])} | "
            f"{_fmt_pct(coverage['known_genre_share'])} | "
            f"{_fmt_pct(artist['top1_share'] if artist else None)} | "
            f"{_fmt_num(artist['effective'] if artist else None)} | "
            f"{_fmt_pct(modes['manual_strict_share'])} | "
            f"{_fmt_pct(modes['auto_off_share'])} | "
            f"{_fmt_turnover_cell(week)} | "
            f"{_md_cell(top_artist)} | {_md_cell(top_genre)} |"
        )
    add("")
    add("## 5. Weekly turnover drivers (private labels)")
    add("")
    ok_weeks = [
        week
        for week in report["weeks"]
        if week.get("turnover_status") == "ok" and week.get("turnover")
    ]
    if not ok_weeks:
        add("No adjacent weeks met minimum support for turnover.")
    else:
        ordered = sorted(
            ok_weeks,
            key=lambda week: (
                -week["turnover"]["artist"]["turnover"]["median"],
                week["week_start"],
            ),
        )
        add(
            "| Week (Mon) | Artist turnover median [p2.5, p97.5] | "
            "Artist drivers (current - previous share) | Genre turnover median | "
            "Genre drivers |"
        )
        add("|---|---:|---|---:|---|")
        for week in ordered[:20]:
            artist_turn = week["turnover"]["artist"]
            genre_block = week["turnover"].get("genre")
            genre_median = (
                _fmt_num(genre_block["turnover"]["median"], 3)
                if genre_block
                else "-"
            )
            add(
                f"| {week['week_start']} | "
                f"{_fmt_num(artist_turn['turnover']['median'], 3)} "
                f"[{_fmt_num(artist_turn['turnover']['p2_5'], 3)}, "
                f"{_fmt_num(artist_turn['turnover']['p97_5'], 3)}] | "
                f"{_md_cell(_driver_text(artist_turn['drivers']))} | "
                f"{genre_median} | "
                f"{_md_cell(_driver_text(genre_block['drivers']) if genre_block else '-')} |"
            )
    add("")
    add("## 6. >24 h sensitivity")
    add("")
    sens = report["sensitivity_excluding_over_24h"]
    add(
        f"- Plays excluded: **{_fmt_int(sens['excluded_plays'])}**; duration excluded: "
        f"**{_fmt_int(sens['excluded_recorded_ms'])} ms**."
    )
    if sens.get("summary"):
        add(
            f"- Remaining: **{_fmt_int(sens['summary']['plays'])} plays**, "
            f"**{_fmt_num(sens['summary']['hours'], 2)} h**, "
            f"observed weeks **{_fmt_int(sens['summary']['observed_weeks'])}**, "
            f"gap weeks **{_fmt_int(sens['summary']['gap_weeks'])}**."
        )
        add(
            f"- Known-artist share **{_fmt_pct(sens['summary']['known_artist_share'])}**; "
            f"known-genre share **{_fmt_pct(sens['summary']['known_genre_share'])}**; "
            f"overall effective artists **{_fmt_num(sens['summary']['artist_effective'])}**."
        )
    add(
        f"- Affected weeks: **{_fmt_int(sens['affected_week_count'])}**; "
        f"turnover weeks changed: **{len(sens['changed_turnover_weeks'])}**."
    )
    add("")
    if sens["affected_weeks"]:
        add(
            "| Week (Mon) | Plays (primary / ex>24h) | Hours (primary / ex>24h) | "
            "Eff artists (primary / ex>24h) | Top1 artist share (primary / ex>24h) | "
            "Turnover median (primary / ex>24h) |"
        )
        add("|---|---:|---:|---:|---:|---:|")
        for item in sens["affected_weeks"]:
            primary = item["primary"]
            alt = item["excluding_over_24h"]
            add(
                f"| {item['week_start']} | "
                f"{_fmt_int(primary['plays'])} / {_fmt_int(alt['plays'])} | "
                f"{_fmt_num(primary['hours'], 2)} / {_fmt_num(alt['hours'], 2)} | "
                f"{_fmt_num(primary['artist_effective'])} / {_fmt_num(alt['artist_effective'])} | "
                f"{_fmt_pct(primary['artist_top1_share'])} / {_fmt_pct(alt['artist_top1_share'])} | "
                f"{_fmt_num(primary['artist_turnover_median'], 3)} / "
                f"{_fmt_num(alt['artist_turnover_median'], 3)} |"
            )
        add("")
    add("## 7. Definitions and limitations")
    add("")
    for limitation in report["limitations"]:
        add(f"- {limitation}")
    add("")
    return "\n".join(lines)


def write_reports(
    report: dict[str, Any], out_dir: str | os.PathLike[str] = DEFAULT_OUT_DIR
) -> tuple[Path, Path]:
    directory = Path(out_dir)
    directory.mkdir(parents=True, exist_ok=True)
    json_path = directory / f"{REPORT_STEM}.json"
    md_path = directory / f"{REPORT_STEM}.md"
    for path, content in (
        (
            json_path,
            json.dumps(report, indent=2, sort_keys=True, allow_nan=False) + "\n",
        ),
        (md_path, render_markdown(report)),
    ):
        tmp = path.with_name(path.name + f".tmp.{os.getpid()}")
        try:
            tmp.write_text(content, encoding="utf-8")
            os.replace(tmp, path)
        finally:
            if tmp.exists():
                tmp.unlink()
    return md_path, json_path


def format_summary(report: dict[str, Any]) -> str:
    summary = report["summary"]
    rec = report["reconciliation"]
    sens = report["sensitivity_excluding_over_24h"]
    modes = summary["modes"]["summary"]
    statuses = summary["turnover_status_counts"]
    lines = [
        "weekly_profile: aggregate-only summary",
        (
            f"reconciliation: segments={rec['observed_segments']} "
            f"recorded_ms={rec['observed_recorded_ms']} "
            f"expected_segments_match={rec['segments_match_expected']} "
            f"expected_ms_match={rec['recorded_ms_match_expected']} "
            f"plays={rec['plays_total']} conserved="
            f"{rec['segments_conserved'] and rec['duration_conserved']}"
        ),
        (
            f"weeks: total={summary['total_weeks_in_span']} "
            f"observed={summary['observed_weeks']} gaps={summary['gap_weeks']} "
            f"support_adequate={summary['support_adequate_weeks']} "
            f"longest_gap={summary['longest_gap_weeks']}"
        ),
        (
            f"coverage: known_artist={_fmt_pct(summary['coverage']['known_artist_share'])} "
            f"known_genre={_fmt_pct(summary['coverage']['known_genre_share'])}"
        ),
        (
            f"modes: manual_strict={_fmt_pct(modes['manual_strict_share'])} "
            f"auto_off={_fmt_pct(modes['auto_off_share'])} "
            f"shuffle_off={_fmt_pct(modes['shuffle_off_share'])} "
            f"autoplay_on={_fmt_pct(modes['autoplay_on_share'])} "
            f"unknown={_fmt_pct(modes['unknown_mode_share'])}"
        ),
        (
            "turnover_status: "
            + " ".join(f"{key}={value}" for key, value in statuses.items())
        ),
        (
            f"over_24h_sensitivity: excluded_plays={sens['excluded_plays']} "
            f"affected_weeks={sens['affected_week_count']} "
            f"changed_turnover_weeks={len(sens['changed_turnover_weeks'])} "
            f"remaining_plays={sens['summary']['plays'] if sens['summary'] else 0}"
        ),
    ]
    return "\n".join(lines)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Weekly descriptive listening profile (offline, aggregate stdout)."
    )
    parser.add_argument("--input", default=DEFAULT_INPUT)
    parser.add_argument("--out-dir", default=DEFAULT_OUT_DIR)
    parser.add_argument("--gap-minutes", type=float, default=DEFAULT_GAP_MINUTES)
    parser.add_argument("--stitch-seconds", type=float, default=DEFAULT_STITCH_SECONDS)
    parser.add_argument("--min-support", type=int, default=DEFAULT_MIN_SUPPORT)
    parser.add_argument("--replicates", type=int, default=DEFAULT_REPLICATES)
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    args = parser.parse_args(argv)
    try:
        import export_cache

        md_path = Path(args.out_dir) / f"{REPORT_STEM}.md"
        json_path = Path(args.out_dir) / f"{REPORT_STEM}.json"
        key = None
        try:
            activity_dir = events_module.dashboard.locate_activity_dir(Path(args.input))
            key = export_cache.compute_key(
                "weekly_profile",
                1,
                inputs=[
                    ("play_activity", activity_dir / library.PLAY_ACTIVITY_CSV),
                    ("tracks", activity_dir / library.TRACKS_ZIP),
                    ("daily_tracks", activity_dir / library.DAILY_TRACKS_CSV),
                ],
                options={
                    "input": str(args.input),
                    "out_dir": str(args.out_dir),
                    "gap_minutes": args.gap_minutes,
                    "stitch_seconds": args.stitch_seconds,
                    "min_support": args.min_support,
                    "replicates": args.replicates,
                    "seed": args.seed,
                },
                modules=[
                    sys.modules[__name__],
                    events_module,
                    event_cache,
                    sessions,
                    library,
                    events_module.dashboard,
                    events_module.history,
                    events_module.segments,
                    events_module.dashboard.music_metadata,
                ],
            )
            cached = export_cache.load_cached(
                "weekly_profile", 1, key, ["json", "md", "stdout"]
            )
            if cached is not None:
                export_cache.write_atomic_bytes(json_path, cached["json"])
                export_cache.write_atomic_bytes(md_path, cached["md"])
                sys.stdout.write(cached["stdout"].decode("utf-8"))
                return 0
        except export_cache.CacheError:
            key = None
        event_list = event_cache.load_events(Path(args.input))
        report = build_profile(
            event_list,
            gap_minutes=args.gap_minutes,
            stitch_seconds=args.stitch_seconds,
            min_support=args.min_support,
            replicates=args.replicates,
            seed=args.seed,
        )
        md_path, json_path = write_reports(report, args.out_dir)
        stdout_text = format_summary(report) + "\n" + f"reports: {md_path} {json_path}" + "\n"
        sys.stdout.write(stdout_text)
        if key is not None:
            export_cache.store_cached(
                "weekly_profile",
                1,
                key,
                {
                    "json": Path(json_path).read_bytes(),
                    "md": Path(md_path).read_bytes(),
                    "stdout": stdout_text.encode("utf-8"),
                },
            )
    except (
        WeeklyProfileError,
        events_module.EventsError,
        ValueError,
        OSError,
    ) as exc:
        print(f"weekly_profile: error: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
