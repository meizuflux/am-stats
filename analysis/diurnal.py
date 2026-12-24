#!/usr/bin/env python3
"""Reusable classical inference engine for time-of-day genre composition.

This module is deliberately self-contained (standard library only, no file or
network access).  Callers supply already derived local observations; the engine
never reads raw exports, listener records, or identifiers.

Input contract
--------------
An observation is a 4-tuple ``(local_date, hour, genre, weight)`` where

* ``local_date`` is a :class:`datetime.date` (not a ``datetime``),
* ``hour`` is an integer in ``0..23``,
* ``genre`` is a known genre string or ``None`` for unknown/unmatched genre,
* ``weight`` is a non-negative integer exposure unit (play starts or split
  duration in milliseconds -- the engine treats it as an arbitrary additive
  weight).

Zero-weight rows are ignored after validation.  The input iterable may be a
generator.

Protocol implemented
--------------------
1. **Training-only genre panel.**  ``select_top_genres`` ranks known genres by
   total training exposure ``(descending weight, ascending name)`` and keeps the
   top ``top_n`` (default 5).  ``None`` and zero-weight rows never enter the
   panel.  No test-side or future-only genre can enter the panel.
2. **Hourly shares with separate denominators.**  For every hour of day, genre
   shares use the *known-genre* weight as denominator, while the unknown share
   uses total weight (known + unknown).  Known shares are only published for an
   hour whose known weight reaches ``min_hour_known`` (sparse support guard);
   otherwise ``shares`` is empty and ``supported`` is false.  Unknown exposure
   is never silently dropped or folded into a genre.
3. **Fixed six-hour contrasts, month-adjusted.**  The fixed bins are
   ``00-05, 06-11, 12-17, 18-23``.  For each selected genre and bin, the
   contrast is the common-support, within-calendar-month Mantel-Haenszel
   weighted difference ``share(bin) - share(remaining hours)``.  A calendar
   month contributes only when both the bin arm and the remaining-hours arm
   have known weight at least ``min_month_arm_weight``; the month weight is
   ``w_bin * w_rest / (w_bin + w_rest)``.  Contrasts require at least
   ``min_supported_months`` common-support months and at least
   ``min_supported_weeks`` ISO-week blocks, otherwise the estimate is ``None``.
4. **Seeded week-block uncertainty.**  ISO week ``(iso_year, iso_week)`` is the
   resampling unit.  All observations in a week move together, preserving
   within-week and calendar-month dependence.  Each replicate draws as many
   week blocks as there are original blocks, recomputes the month-adjusted
   contrast, and is seeded deterministically from ``DiurnalConfig.seed`` (test
   evaluation uses ``seed + 1``).  Percentile confidence intervals and a
   two-sided bootstrap sign p-value are reported.  If fewer than half (and at
   least five) replicates remain supported, inference is suppressed.
5. **Multiplicity control.**  ``adjust_pvalues`` implements Benjamini-Hochberg
   (``"bh"``, default) or Benjamini-Yekutieli (``"by"``).  Adjustment is applied
   across the family of supported genre x bin contrasts in each result.
6. **Chronological replication.**  ``replicate(train, test, config)`` requires
   explicit, disjoint inputs: train dates must strictly precede test dates and
   no ISO week may appear in both.  The panel is frozen from train, test is
   evaluated with that fixed panel (future-only genres are reported under
   ``other_known_genres`` and are never promoted), and each contrast is marked
   ``replicated`` only when both sides are supported, share a non-zero sign,
   and both confidence intervals exclude zero.

Public API
----------
``Observation``, ``BINS``, ``DiurnalConfig``, ``HourlyRow``, ``Contrast``,
``DiurnalResult``, ``ReplicationRow``, ``ReplicationResult``;
``select_top_genres``, ``adjust_pvalues``, ``chronological_split``, ``fit``,
``replicate``.

Interpretation limits
---------------------
Estimates are associational descriptions of one listener's observed playback
under evolving client/UI policies.  Missing genre joins may be non-random,
weight units are caller-defined, and no causal effect of clock time is claimed.
"""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass, replace
from datetime import date, datetime
import math
import random
from typing import Iterable, Mapping, Sequence

Observation = tuple[date, int, str | None, int]

#: Fixed six-hour bins (local hour ranges), in contrast order.
BINS: tuple[tuple[int, ...], ...] = (
    (0, 1, 2, 3, 4, 5),
    (6, 7, 8, 9, 10, 11),
    (12, 13, 14, 15, 16, 17),
    (18, 19, 20, 21, 22, 23),
)


@dataclass(frozen=True)
class DiurnalConfig:
    """Configuration for panel selection, guards, bootstrap and multiplicity."""

    top_n: int = 5
    min_hour_known: int = 10
    min_month_arm_weight: int = 10
    min_supported_months: int = 2
    min_supported_weeks: int = 4
    bootstrap_replicates: int = 500
    seed: int = 20261224
    confidence: float = 0.95
    adjust_method: str = "bh"

    def __post_init__(self) -> None:
        if not isinstance(self.top_n, int) or isinstance(self.top_n, bool) or self.top_n < 1:
            raise ValueError("top_n must be a positive integer")
        for name in (
            "min_hour_known",
            "min_month_arm_weight",
            "min_supported_months",
            "min_supported_weeks",
        ):
            value = getattr(self, name)
            if not isinstance(value, int) or isinstance(value, bool) or value < 1:
                raise ValueError(f"{name} must be a positive integer")
        if (
            not isinstance(self.bootstrap_replicates, int)
            or isinstance(self.bootstrap_replicates, bool)
            or self.bootstrap_replicates < 10
        ):
            raise ValueError("bootstrap_replicates must be an integer >= 10")
        if not isinstance(self.seed, int) or isinstance(self.seed, bool):
            raise ValueError("seed must be an integer")
        if not isinstance(self.confidence, (int, float)) or isinstance(self.confidence, bool):
            raise ValueError("confidence must be between 0 and 1")
        if not 0.0 < float(self.confidence) < 1.0:
            raise ValueError("confidence must be between 0 and 1")
        if self.adjust_method not in ("bh", "by"):
            raise ValueError("adjust_method must be 'bh' or 'by'")


@dataclass(frozen=True)
class HourlyRow:
    """Per-hour composition with separate known and unknown denominators."""

    hour: int
    total_weight: int
    known_weight: int
    unknown_weight: int
    other_known_weight: int
    unknown_share: float | None  # unknown / total
    known_coverage: float | None  # known / total
    shares: Mapping[str, float]  # selected genre / known; empty if unsupported
    supported: bool


@dataclass(frozen=True)
class Contrast:
    """Month-adjusted six-hour-bin vs remaining-hours contrast for one genre."""

    genre: str
    bin_index: int
    bin_hours: tuple[int, ...]
    estimate: float | None
    ci_low: float | None
    ci_high: float | None
    p_value: float | None
    p_adjusted: float | None
    supported: bool
    supported_months: tuple[str, ...]
    bootstrap_valid: int
    bootstrap_replicates: int
    reason: str | None


@dataclass(frozen=True)
class DiurnalResult:
    """Result of evaluating one sample (training or fixed-panel test)."""

    selected_genres: tuple[str, ...]
    other_known_genres: tuple[str, ...]
    hourly: tuple[HourlyRow, ...]
    contrasts: tuple[Contrast, ...]
    bootstrap_replicates: int
    seed: int
    confidence: float
    adjust_method: str
    n_observations: int
    week_blocks: int
    family_size: int


@dataclass(frozen=True)
class ReplicationRow:
    """Train-versus-test comparison for one genre x bin contrast."""

    genre: str
    bin_index: int
    train_estimate: float | None
    test_estimate: float | None
    train_p_adjusted: float | None
    test_p_adjusted: float | None
    same_sign: bool | None
    train_supported: bool
    test_supported: bool
    replicated: bool


@dataclass(frozen=True)
class ReplicationResult:
    """Chronological replication using a train-frozen genre panel."""

    train: DiurnalResult
    test: DiurnalResult
    rows: tuple[ReplicationRow, ...]
    evaluable: int
    replicated: int


# ---------------------------------------------------------------------------
# Validation and selection
# ---------------------------------------------------------------------------


def _validate_row(row: object, index: int) -> Observation:
    try:
        local_date, hour, genre, weight = row  # type: ignore[misc]
    except (TypeError, ValueError):
        raise ValueError(f"observation {index} must have 4 fields") from None
    if not isinstance(local_date, date) or isinstance(local_date, datetime):
        raise ValueError(f"observation {index} local_date must be a date")
    if not isinstance(hour, int) or isinstance(hour, bool) or not 0 <= hour < 24:
        raise ValueError(f"observation {index} hour must be an integer in 0..23")
    if genre is not None:
        if not isinstance(genre, str) or not genre.strip():
            raise ValueError(f"observation {index} genre must be a non-empty string or None")
    if not isinstance(weight, int) or isinstance(weight, bool) or weight < 0:
        raise ValueError(f"observation {index} weight must be a non-negative integer")
    return local_date, hour, genre, weight


def _parse_observations(
    observations: Iterable[Observation],
) -> list[tuple[date, tuple[int, int], str, int, str | None, int]]:
    rows: list[tuple[date, tuple[int, int], str, int, str | None, int]] = []
    for index, raw in enumerate(observations):
        local_date, hour, genre, weight = _validate_row(raw, index)
        if weight == 0:
            continue
        iso = local_date.isocalendar()
        week = (int(iso[0]), int(iso[1]))
        month = f"{local_date.year:04d}-{local_date.month:02d}"
        rows.append((local_date, week, month, hour, genre, weight))
    return rows


def _top_genres_from_rows(
    rows: Sequence[tuple[date, tuple[int, int], str, int, str | None, int]], top_n: int
) -> tuple[str, ...]:
    totals: dict[str, int] = defaultdict(int)
    for _, _, _, _, genre, weight in rows:
        if genre is not None:
            totals[genre] += weight
    ranked = sorted(totals.items(), key=lambda item: (-item[1], item[0]))
    return tuple(genre for genre, _ in ranked[:top_n])


def select_top_genres(observations: Iterable[Observation], top_n: int = 5) -> tuple[str, ...]:
    """Rank known genres by exposure weight only (ties broken by name)."""

    if not isinstance(top_n, int) or isinstance(top_n, bool) or top_n < 1:
        raise ValueError("top_n must be a positive integer")
    rows = _parse_observations(observations)
    return _top_genres_from_rows(rows, top_n)


def chronological_split(
    observations: Iterable[Observation], cutoff_date: date
) -> tuple[list[Observation], list[Observation]]:
    """Partition validated observations into train (< cutoff) and test (>= cutoff).

    Callers should choose a cutoff at a week boundary (or let :func:`replicate`
    reject a shared ISO week) so that no week block is split across the cut.
    """

    if not isinstance(cutoff_date, date) or isinstance(cutoff_date, datetime):
        raise ValueError("cutoff_date must be a date")
    rows = _parse_observations(observations)
    train: list[Observation] = []
    test: list[Observation] = []
    for local_date, _, _, hour, genre, weight in rows:
        target = train if local_date < cutoff_date else test
        target.append((local_date, hour, genre, weight))
    return train, test


# ---------------------------------------------------------------------------
# Multiple-comparison adjustment
# ---------------------------------------------------------------------------


def adjust_pvalues(
    p_values: Sequence[float | None], method: str = "bh"
) -> tuple[float | None, ...]:
    """Adjust finite p-values with Benjamini-Hochberg or Benjamini-Yekutieli.

    ``None`` entries (unsupported tests) are preserved and excluded from the
    family size.  Order and length of the input are preserved.
    """

    if method not in ("bh", "by"):
        raise ValueError("method must be 'bh' or 'by'")
    values = list(p_values)
    indexed: list[tuple[float, int]] = []
    for index, value in enumerate(values):
        if value is None:
            continue
        if not isinstance(value, (int, float)) or isinstance(value, bool):
            raise ValueError("p-values must be finite numbers or None")
        numeric = float(value)
        if not math.isfinite(numeric) or not 0.0 <= numeric <= 1.0:
            raise ValueError("p-values must lie in [0, 1]")
        indexed.append((numeric, index))

    result: list[float | None] = [None] * len(values)
    m = len(indexed)
    if m == 0:
        return tuple(result)
    factor = sum(1.0 / rank for rank in range(1, m + 1)) if method == "by" else 1.0
    ordered = sorted(indexed, key=lambda item: (item[0], item[1]))
    running = 1.0
    adjusted_ordered: list[float] = [0.0] * m
    for position in range(m - 1, -1, -1):
        p_value, _ = ordered[position]
        rank = position + 1
        raw = p_value * m * factor / rank
        running = min(running, raw)
        adjusted_ordered[position] = min(1.0, running)
    for (_, original_index), adjusted in zip(ordered, adjusted_ordered):
        result[original_index] = adjusted
    return tuple(result)


# ---------------------------------------------------------------------------
# Core estimation
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class _Prepared:
    genres: tuple[str, ...]
    week_keys: tuple[tuple[int, int], ...]
    week_cells: Mapping[tuple[int, int], Mapping[tuple[str, int], tuple[int, ...]]]
    known_genres: frozenset[str]
    n_observations: int


def _prepare(rows: Sequence[tuple[date, tuple[int, int], str, int, str | None, int]], genres: Sequence[str]) -> _Prepared:
    dim = 2 + len(genres)
    genre_index = {genre: index for index, genre in enumerate(genres)}
    mutable_cells: dict[tuple[int, int], dict[tuple[str, int], list[int]]] = defaultdict(dict)
    known_genres: set[str] = set()
    for _, week, month, hour, genre, weight in rows:
        cells = mutable_cells[week]
        key = (month, hour)
        vector = cells.get(key)
        if vector is None:
            vector = [0] * dim
            cells[key] = vector
        if genre is None:
            vector[1] += weight
        else:
            known_genres.add(genre)
            vector[0] += weight
            genre_position = genre_index.get(genre)
            if genre_position is not None:
                vector[2 + genre_position] += weight
    frozen_cells: dict[tuple[int, int], dict[tuple[str, int], tuple[int, ...]]] = {}
    for week, cells in mutable_cells.items():
        frozen_cells[week] = {key: tuple(vector) for key, vector in cells.items()}
    return _Prepared(
        genres=tuple(genres),
        week_keys=tuple(sorted(mutable_cells)),
        week_cells=frozen_cells,
        known_genres=frozenset(known_genres),
        n_observations=len(rows),
    )


def _aggregate(prepared: _Prepared, week_indices: Iterable[int]) -> dict[str, list[list[int]]]:
    dim = 2 + len(prepared.genres)
    aggregate: dict[str, list[list[int]]] = {}
    for week_index in week_indices:
        week = prepared.week_keys[week_index]
        for (month, hour), vector in prepared.week_cells[week].items():
            month_hours = aggregate.get(month)
            if month_hours is None:
                month_hours = [[0] * dim for _ in range(24)]
                aggregate[month] = month_hours
            target = month_hours[hour]
            for position in range(dim):
                target[position] += vector[position]
    return aggregate


def _raw_estimates(
    aggregate: Mapping[str, Sequence[Sequence[int]]],
    n_genres: int,
    config: DiurnalConfig,
) -> dict[tuple[int, int], tuple[float | None, tuple[str, ...]]]:
    dim = 2 + n_genres
    numerators = [[0.0] * 4 for _ in range(n_genres)]
    denominators = [[0.0] * 4 for _ in range(n_genres)]
    months_by_key: dict[tuple[int, int], list[str]] = {
        (genre_index, bin_index): [] for genre_index in range(n_genres) for bin_index in range(4)
    }
    for month in sorted(aggregate):
        hours = aggregate[month]
        month_total = [0] * dim
        for hour in range(24):
            vector = hours[hour]
            for position in range(dim):
                month_total[position] += vector[position]
        for bin_index, bin_hours in enumerate(BINS):
            bin_vector = [0] * dim
            for hour in bin_hours:
                vector = hours[hour]
                for position in range(dim):
                    bin_vector[position] += vector[position]
            rest_vector = [month_total[position] - bin_vector[position] for position in range(dim)]
            bin_known = bin_vector[0]
            rest_known = rest_vector[0]
            if bin_known < config.min_month_arm_weight or rest_known < config.min_month_arm_weight:
                continue
            stratum_weight = bin_known * rest_known / (bin_known + rest_known)
            for genre_index in range(n_genres):
                position = 2 + genre_index
                difference = bin_vector[position] / bin_known - rest_vector[position] / rest_known
                numerators[genre_index][bin_index] += stratum_weight * difference
                denominators[genre_index][bin_index] += stratum_weight
                months_by_key[(genre_index, bin_index)].append(month)

    output: dict[tuple[int, int], tuple[float | None, tuple[str, ...]]] = {}
    for genre_index in range(n_genres):
        for bin_index in range(4):
            key = (genre_index, bin_index)
            denominator = denominators[genre_index][bin_index]
            estimate = (
                numerators[genre_index][bin_index] / denominator if denominator > 0.0 else None
            )
            output[key] = (estimate, tuple(months_by_key[key]))
    return output


def _hourly_rows(
    aggregate: Mapping[str, Sequence[Sequence[int]]],
    genres: Sequence[str],
    config: DiurnalConfig,
) -> tuple[HourlyRow, ...]:
    dim = 2 + len(genres)
    hour_vectors = [[0] * dim for _ in range(24)]
    for month_hours in aggregate.values():
        for hour in range(24):
            vector = month_hours[hour]
            target = hour_vectors[hour]
            for position in range(dim):
                target[position] += vector[position]
    rows: list[HourlyRow] = []
    for hour in range(24):
        vector = hour_vectors[hour]
        known = vector[0]
        unknown = vector[1]
        total = known + unknown
        selected_total = sum(vector[2 + index] for index in range(len(genres)))
        other_known = known - selected_total
        supported = total > 0 and known >= config.min_hour_known
        shares = (
            {genre: vector[2 + index] / known for index, genre in enumerate(genres)}
            if supported
            else {}
        )
        rows.append(
            HourlyRow(
                hour=hour,
                total_weight=total,
                known_weight=known,
                unknown_weight=unknown,
                other_known_weight=other_known,
                unknown_share=(unknown / total) if total > 0 else None,
                known_coverage=(known / total) if total > 0 else None,
                shares=shares,
                supported=supported,
            )
        )
    return tuple(rows)


def _quantile(sorted_values: Sequence[float], probability: float) -> float:
    size = len(sorted_values)
    if size == 1:
        return sorted_values[0]
    position = probability * (size - 1)
    lower = math.floor(position)
    upper = math.ceil(position)
    if lower == upper:
        return sorted_values[lower]
    fraction = position - lower
    return sorted_values[lower] * (1.0 - fraction) + sorted_values[upper] * fraction


def _build_contrasts(
    prepared: _Prepared,
    aggregate: Mapping[str, Sequence[Sequence[int]]],
    config: DiurnalConfig,
    seed: int,
) -> tuple[tuple[Contrast, ...], int]:
    n_genres = len(prepared.genres)
    raw_all = _raw_estimates(aggregate, n_genres, config)
    week_count = len(prepared.week_keys)

    point_supported: dict[tuple[int, int], float] = {}
    reasons: dict[tuple[int, int], str] = {}
    raw_months: dict[tuple[int, int], tuple[str, ...]] = {}
    for genre_index in range(n_genres):
        for bin_index in range(4):
            key = (genre_index, bin_index)
            estimate, months = raw_all[key]
            raw_months[key] = months
            if week_count < config.min_supported_weeks:
                reasons[key] = (
                    f"insufficient week blocks ({week_count} < {config.min_supported_weeks})"
                )
            elif estimate is None or not months:
                reasons[key] = "no common-support months"
            elif len(months) < config.min_supported_months:
                reasons[key] = (
                    f"insufficient common-support months ({len(months)} < "
                    f"{config.min_supported_months})"
                )
            else:
                point_supported[key] = estimate

    bootstrap_values: dict[tuple[int, int], list[float]] = {
        key: [] for key in point_supported
    }
    if point_supported:
        rng = random.Random(seed)
        for _ in range(config.bootstrap_replicates):
            draw = [rng.randrange(week_count) for _ in range(week_count)]
            replicate_aggregate = _aggregate(prepared, draw)
            replicate_raw = _raw_estimates(replicate_aggregate, n_genres, config)
            for key in point_supported:
                replicate_estimate, replicate_months = replicate_raw[key]
                if (
                    replicate_estimate is not None
                    and len(replicate_months) >= config.min_supported_months
                ):
                    bootstrap_values[key].append(replicate_estimate)

    minimum_valid = max(5, config.bootstrap_replicates // 2)
    alpha = 1.0 - config.confidence
    contrasts: list[Contrast] = []
    for genre_index, genre in enumerate(prepared.genres):
        for bin_index, bin_hours in enumerate(BINS):
            key = (genre_index, bin_index)
            months = raw_months[key]
            if key not in point_supported:
                contrasts.append(
                    Contrast(
                        genre=genre,
                        bin_index=bin_index,
                        bin_hours=bin_hours,
                        estimate=None,
                        ci_low=None,
                        ci_high=None,
                        p_value=None,
                        p_adjusted=None,
                        supported=False,
                        supported_months=months,
                        bootstrap_valid=0,
                        bootstrap_replicates=config.bootstrap_replicates,
                        reason=reasons[key],
                    )
                )
                continue
            values = bootstrap_values[key]
            if len(values) < minimum_valid:
                contrasts.append(
                    Contrast(
                        genre=genre,
                        bin_index=bin_index,
                        bin_hours=bin_hours,
                        estimate=None,
                        ci_low=None,
                        ci_high=None,
                        p_value=None,
                        p_adjusted=None,
                        supported=False,
                        supported_months=months,
                        bootstrap_valid=len(values),
                        bootstrap_replicates=config.bootstrap_replicates,
                        reason=(
                            f"insufficient bootstrap support ({len(values)} < {minimum_valid})"
                        ),
                    )
                )
                continue
            ordered = sorted(values)
            low = _quantile(ordered, alpha / 2.0)
            high = _quantile(ordered, 1.0 - alpha / 2.0)
            less = sum(1 for value in values if value <= 0.0)
            greater = sum(1 for value in values if value >= 0.0)
            p_value = min(
                1.0,
                2.0 * (min(less, greater) + 1) / (len(values) + 1),
            )
            contrasts.append(
                Contrast(
                    genre=genre,
                    bin_index=bin_index,
                    bin_hours=bin_hours,
                    estimate=point_supported[key],
                    ci_low=low,
                    ci_high=high,
                    p_value=p_value,
                    p_adjusted=None,
                    supported=True,
                    supported_months=months,
                    bootstrap_valid=len(values),
                    bootstrap_replicates=config.bootstrap_replicates,
                    reason=None,
                )
            )

    adjusted = adjust_pvalues(
        [contrast.p_value for contrast in contrasts], method=config.adjust_method
    )
    contrasts = [
        replace(contrast, p_adjusted=adjusted_p)
        for contrast, adjusted_p in zip(contrasts, adjusted)
    ]
    family_size = sum(1 for contrast in contrasts if contrast.p_value is not None)
    return tuple(contrasts), family_size


def _evaluate(
    rows: Sequence[tuple[date, tuple[int, int], str, int, str | None, int]],
    genres: Sequence[str],
    config: DiurnalConfig,
    seed_offset: int,
) -> DiurnalResult:
    prepared = _prepare(rows, genres)
    seed = config.seed + seed_offset
    aggregate = _aggregate(prepared, range(len(prepared.week_keys)))
    hourly = _hourly_rows(aggregate, prepared.genres, config)
    contrasts, family_size = _build_contrasts(prepared, aggregate, config, seed)
    other_known = tuple(sorted(prepared.known_genres - set(prepared.genres)))
    return DiurnalResult(
        selected_genres=prepared.genres,
        other_known_genres=other_known,
        hourly=hourly,
        contrasts=contrasts,
        bootstrap_replicates=config.bootstrap_replicates,
        seed=seed,
        confidence=config.confidence,
        adjust_method=config.adjust_method,
        n_observations=prepared.n_observations,
        week_blocks=len(prepared.week_keys),
        family_size=family_size,
    )


# ---------------------------------------------------------------------------
# Public entry points
# ---------------------------------------------------------------------------


def fit(
    observations: Iterable[Observation], config: DiurnalConfig | None = None
) -> DiurnalResult:
    """Select the training panel and evaluate hourly composition and contrasts."""

    settings = config or DiurnalConfig()
    rows = _parse_observations(observations)
    if not rows:
        raise ValueError("no positive-weight observations supplied")
    genres = _top_genres_from_rows(rows, settings.top_n)
    return _evaluate(rows, genres, settings, seed_offset=0)


def replicate(
    train_observations: Iterable[Observation],
    test_observations: Iterable[Observation],
    config: DiurnalConfig | None = None,
) -> ReplicationResult:
    """Evaluate train and a strictly later, week-disjoint test with frozen panel."""

    settings = config or DiurnalConfig()
    train_rows = _parse_observations(train_observations)
    test_rows = _parse_observations(test_observations)
    if not train_rows:
        raise ValueError("no positive-weight training observations supplied")
    if not test_rows:
        raise ValueError("no positive-weight test observations supplied")

    train_weeks = {row[1] for row in train_rows}
    test_weeks = {row[1] for row in test_rows}
    overlap = train_weeks & test_weeks
    if overlap:
        raise ValueError("train and test share ISO week blocks")
    if max(row[0] for row in train_rows) >= min(row[0] for row in test_rows):
        raise ValueError("train dates must strictly precede test dates")

    train_genres = _top_genres_from_rows(train_rows, settings.top_n)
    train_result = _evaluate(train_rows, train_genres, settings, seed_offset=0)
    test_result = _evaluate(test_rows, train_genres, settings, seed_offset=1)

    train_map = {(contrast.genre, contrast.bin_index): contrast for contrast in train_result.contrasts}
    test_map = {(contrast.genre, contrast.bin_index): contrast for contrast in test_result.contrasts}
    rows_out: list[ReplicationRow] = []
    evaluable = 0
    replicated_count = 0
    for genre in train_genres:
        for bin_index in range(4):
            train_contrast = train_map[(genre, bin_index)]
            test_contrast = test_map[(genre, bin_index)]
            train_supported = train_contrast.supported
            test_supported = test_contrast.supported
            if train_supported and test_supported:
                evaluable += 1
                train_estimate = train_contrast.estimate
                test_estimate = test_contrast.estimate
                assert train_estimate is not None and test_estimate is not None
                same_sign: bool | None = train_estimate * test_estimate > 0.0
                train_excludes = (
                    train_contrast.ci_low is not None
                    and train_contrast.ci_high is not None
                    and (train_contrast.ci_low > 0.0 or train_contrast.ci_high < 0.0)
                )
                test_excludes = (
                    test_contrast.ci_low is not None
                    and test_contrast.ci_high is not None
                    and (test_contrast.ci_low > 0.0 or test_contrast.ci_high < 0.0)
                )
                replicated = bool(same_sign and train_excludes and test_excludes)
            else:
                same_sign = None
                replicated = False
            if replicated:
                replicated_count += 1
            rows_out.append(
                ReplicationRow(
                    genre=genre,
                    bin_index=bin_index,
                    train_estimate=train_contrast.estimate,
                    test_estimate=test_contrast.estimate,
                    train_p_adjusted=train_contrast.p_adjusted,
                    test_p_adjusted=test_contrast.p_adjusted,
                    same_sign=same_sign,
                    train_supported=train_supported,
                    test_supported=test_supported,
                    replicated=replicated,
                )
            )
    return ReplicationResult(
        train=train_result,
        test=test_result,
        rows=tuple(rows_out),
        evaluable=evaluable,
        replicated=replicated_count,
    )
