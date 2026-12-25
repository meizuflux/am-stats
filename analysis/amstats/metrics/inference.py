#!/usr/bin/env python3
"""Classical inference integration for local time-of-day genre composition.

This module consumes the shared frozen ``events.Event`` table and reconstructed
``sessions.Play`` objects (duck-typed), applies the pre-specified protocol in
``analysis/docs/inference-review.md``, and writes only aggregate or private outputs
under ``analysis/local/``.  It never re-reads raw CSV files downstream.

Protocol reconciliation
-----------------------
* ``diurnal.py`` reports known-genre shares with unknown exposure kept under a
  separate denominator, risk differences for fixed six-hour bins, and i.i.d.
  week-block resampling.  The review instead specifies all-eligible-play
  denominators, Mantel-Haenszel risk ratios plus standardized share differences,
  circular moving-block week resampling, and training-only top-5 thresholds.
  This module keeps ``diurnal.adjust_pvalues``/``diurnal.BINS`` as shared
  utilities and implements the review estimator explicitly; the two estimators
  are reported as related descriptive/sensitivity views rather than conflated.
* The review's structural-stratum eligibility rule requires ``Item Type`` (or
  an additive equivalent) to exclude ``AGGREGATE_NON_CATALOG_PLAY_TIME``,
  ``STREAM`` and ``TIMED_METADATA_PING``.  The shared ``Event`` contract now
  preserves this as trailing optional ``item_type`` (``str | None = None``,
  populated from the actual CSV field).  ``context`` still carries Container
  Type only.  A deterministic non-empty item type on every event is required
  for the structural gate; missing/blank values leave the gate failed and
  confirmatory inference blocked, while exploratory inclusive tables remain
  explicitly non-confirmatory.

Public API
----------
``PlayRecord``, ``GateStatus``, ``ExposureSpec``, ``ContrastEstimate``,
``EstimationResult``, ``ReplicationAssessment``;
``build_plays``, ``check_gates``, ``filter_plays``, ``select_top_genres``,
``build_observations``, ``partition_chronological``, ``estimate_contrasts``,
``run_chronological_analysis``, ``assess_replication``, ``analyze``.

All estimates are associational descriptions of one listener's observed
playback.  No causal interpretation is claimed.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass, field, replace
from datetime import date, timedelta
import math
import random
import sys
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats import common  # noqa: E402
from amstats.storage import private_io  # noqa: E402
from amstats.metrics import diurnal  # noqa: E402
from amstats.ingestion import events as events_module  # noqa: E402
from amstats.metrics import sessions  # noqa: E402

DAY_MS = 86_400_000
HOUR_MS = 3_600_000
DEFAULT_GAP_MINUTES = 30
DEFAULT_STITCH_SECONDS = 30
DEFAULT_SEED = 20_240_101
DEFAULT_BOOTSTRAP = 2000
DEFAULT_BLOCK_LENGTH = 4

# Recorded aggregate snapshot from the prior blocked run before Event.item_type
# was integrated; used only for explicit gate-change reporting.
PRIOR_BLOCKED_SNAPSHOT = {
    "item_type_missing_events": 172_949,
    "structural_events_known": 0,
    "structural_gate": "FAIL",
    "coverage": "1/20",
    "missingness": "FLAGGED (2/4 bins)",
    "status": "BLOCKED",
}

STRUCTURAL_ITEM_TYPES = frozenset(
    {"AGGREGATE_NON_CATALOG_PLAY_TIME", "STREAM", "TIMED_METADATA_PING"}
)

TRAIN_START = date(2024, 1, 1)
TRAIN_END = date(2024, 12, 31)
VALIDATION_START = date(2025, 1, 1)
VALIDATION_END = date(2025, 12, 31)
TEST_START = date(2026, 1, 1)
TEST_END = date(2026, 10, 30)
BOUNDARY_DATES = (VALIDATION_START, TEST_START)
BIN_LABELS = ("00-06", "06-12", "12-18", "18-24")
SHIFTED_BIN_LABELS = ("03-09", "09-15", "15-21", "21-03")
_EPOCH_DATE = date(1970, 1, 1)


def _iso_week(day: date) -> tuple[int, int]:
    iso = day.isocalendar()
    return int(iso[0]), int(iso[1])


PURGE_WEEKS = frozenset(_iso_week(day) for day in BOUNDARY_DATES)


def _month_key(day: date) -> str:
    return f"{day.year:04d}-{day.month:02d}"


def _date_from_local_ms(local_ms: int) -> date:
    return common.date_from_local_ms(local_ms)


def _hour_from_local_ms(local_ms: int) -> int:
    return int((local_ms % DAY_MS) // HOUR_MS)


def _boundary_local_ms(day: date) -> int:
    return (day - _EPOCH_DATE).days * DAY_MS


@dataclass(frozen=True)
class PlayRecord:
    """Duck-typed reconstructed play with deterministic derived timing/genre."""

    session_id: int
    start_ms: int
    end_ms: int
    local_start_ms: int
    local_end_ms: int
    start_date: date
    month: str
    week: tuple[int, int]
    start_hour: int
    end_hour: int
    segments_local: tuple[tuple[int, int], ...]
    duration_recorded_ms: int
    duration_union_ms: int
    genre: str | None
    artist: str | None
    genre_consistent: bool
    mode_consistent: bool
    shuffle: bool | None
    autoplay: bool | None
    context: str | None
    end_reason: str
    completed: bool
    crossfade: bool
    over_24h: bool
    valid_offset: bool
    item_type: str | None
    structural: bool | None
    row_count: int


_MISSING = object()


def _has_item_type(segments: Sequence[Any]) -> tuple[str | None, bool | None]:
    values: list[str] = []
    for segment in segments:
        value = getattr(segment, "item_type", _MISSING)
        if value is _MISSING or not isinstance(value, str) or not value.strip():
            return None, None
        values.append(value.strip())
    if not values:
        return None, None
    first = values[0]
    structural = any(value in STRUCTURAL_ITEM_TYPES for value in values)
    return first, structural


def build_plays(
    event_rows: Iterable[Any],
    *,
    gap_minutes: float = DEFAULT_GAP_MINUTES,
    stitch_seconds: float = DEFAULT_STITCH_SECONDS,
) -> list[PlayRecord]:
    """Reconstruct plays/sessions and derive timing, genre and mode fields."""

    event_list = list(event_rows)
    plays = sessions.reconstruct(
        event_list, gap_minutes=gap_minutes, stitch_seconds=stitch_seconds
    )

    # Deterministic global interval-union allocation: earlier-starting segment
    # owns overlap; every recorded millisecond is assigned at most once.
    entries: list[tuple[int, int, int, int, int]] = []
    for play_index, play in enumerate(plays):
        for segment_index, segment in enumerate(play.segments):
            start = int(segment.start_ms)
            duration = max(0, int(segment.duration_ms))
            entries.append(
                (start, int(segment.row), play_index, segment_index, duration)
            )
    entries.sort()
    effective: dict[tuple[int, int], int] = {}
    cursor: int | None = None
    for start, _row, play_index, segment_index, duration in entries:
        end = start + duration
        if cursor is None or start >= cursor:
            effective_ms = duration
            cursor = end
        else:
            effective_ms = max(0, end - cursor)
            cursor = max(cursor, end)
        effective[(play_index, segment_index)] = effective_ms

    records: list[PlayRecord] = []
    for play_index, play in enumerate(plays):
        segments = tuple(play.segments)
        if not segments:
            continue
        first = segments[0]
        last = segments[-1]

        segments_local: list[tuple[int, int]] = []
        valid_offset = True
        for segment in segments:
            offset = getattr(segment, "offset_s", None)
            if (
                not isinstance(offset, int)
                or isinstance(offset, bool)
                or abs(offset) > 14 * 3600
            ):
                valid_offset = False
                offset = 0
            local_start = int(segment.start_ms) + offset * 1000
            segments_local.append((local_start, int(segment.duration_ms)))

        local_start_ms = segments_local[0][0]
        local_end_ms = max(start + duration for start, duration in segments_local)

        genres = {getattr(segment, "genre", None) for segment in segments}
        if len(genres) == 1:
            genre = next(iter(genres))
            genre_consistent = True
        else:
            genre = None
            genre_consistent = False

        artists = {getattr(segment, "artist", None) for segment in segments}
        artist = next(iter(artists)) if len(artists) == 1 else None

        shuffle_values = {getattr(segment, "shuffle", None) for segment in segments}
        autoplay_values = {getattr(segment, "autoplay", None) for segment in segments}
        mode_consistent = len(shuffle_values) == 1 and len(autoplay_values) == 1
        shuffle = next(iter(shuffle_values)) if len(shuffle_values) == 1 else None
        autoplay = next(iter(autoplay_values)) if len(autoplay_values) == 1 else None
        if not isinstance(shuffle, bool):
            shuffle = None if shuffle is None else shuffle
        if not isinstance(autoplay, bool):
            autoplay = None if autoplay is None else autoplay

        contexts = {getattr(segment, "context", None) for segment in segments}
        context = next(iter(contexts)) if len(contexts) == 1 else None

        end_reason_raw = getattr(last, "end_reason", "")
        end_reason = end_reason_raw if isinstance(end_reason_raw, str) else str(end_reason_raw)
        completed = end_reason.strip().upper() == "NATURAL_END_OF_TRACK"
        crossfade = any(bool(getattr(segment, "crossfade", False)) for segment in segments)
        over_24h = any(int(segment.duration_ms) > DAY_MS for segment in segments)
        recorded_ms = sum(int(segment.duration_ms) for segment in segments)
        union_ms = sum(
            effective[(play_index, index)] for index in range(len(segments))
        )
        item_type, structural = _has_item_type(segments)
        start_date = _date_from_local_ms(local_start_ms)
        records.append(
            PlayRecord(
                session_id=int(play.session_id),
                start_ms=int(first.start_ms),
                end_ms=int(last.start_ms + last.duration_ms),
                local_start_ms=local_start_ms,
                local_end_ms=local_end_ms,
                start_date=start_date,
                month=_month_key(start_date),
                week=_iso_week(start_date),
                start_hour=_hour_from_local_ms(local_start_ms),
                end_hour=_hour_from_local_ms(local_end_ms),
                segments_local=tuple(segments_local),
                duration_recorded_ms=recorded_ms,
                duration_union_ms=union_ms,
                genre=genre if isinstance(genre, str) and genre.strip() else None,
                artist=artist if isinstance(artist, str) and artist.strip() else None,
                genre_consistent=genre_consistent,
                mode_consistent=mode_consistent,
                shuffle=shuffle if isinstance(shuffle, bool) else None,
                autoplay=autoplay if isinstance(autoplay, bool) else None,
                context=context if isinstance(context, str) and context.strip() else None,
                end_reason=end_reason,
                completed=completed,
                crossfade=crossfade,
                over_24h=over_24h,
                valid_offset=valid_offset,
                item_type=item_type,
                structural=structural,
                row_count=len(segments),
            )
        )
    return records


@dataclass(frozen=True)
class GateStatus:
    """Pre-fit interface and provenance gates."""

    events_count: int
    events_ms: int
    plays_count: int
    plays_ms: int
    rows_conserved: bool
    duration_conserved: bool
    interface_pass: bool
    item_type_supported: bool
    item_type_missing_events: int
    structural_events_known: int
    structural_gate_pass: bool
    blocked: bool
    reasons: tuple[str, ...]


def check_gates(event_rows: Iterable[Any], plays: Sequence[PlayRecord]) -> GateStatus:
    """Verify conservation/interface and structural provenance gates."""

    event_list = list(event_rows)
    event_ms = sum(int(segment.duration_ms) for segment in event_list)
    play_ms = sum(play.duration_recorded_ms for play in plays)
    event_rows_ids = {int(segment.row) for segment in event_list}
    play_row_ids = set()
    # PlayRecord doesn't retain source row ids; reconstruct conservation via
    # caller-provided events and play duration/segment counts as a cross-check.
    play_row_count = sum(play.row_count for play in plays)
    rows_conserved = len(event_rows_ids) == len(event_list) == play_row_count
    duration_conserved = event_ms == play_ms
    sorted_ok = all(
        (event_list[index].start_ms, event_list[index].row)
        <= (event_list[index + 1].start_ms, event_list[index + 1].row)
        for index in range(len(event_list) - 1)
    )
    interface_pass = bool(rows_conserved and duration_conserved and sorted_ok)

    missing_item_type = 0
    structural_known = 0
    for segment in event_list:
        value = getattr(segment, "item_type", _MISSING)
        if value is _MISSING or not isinstance(value, str) or not value.strip():
            missing_item_type += 1
        elif value.strip() in STRUCTURAL_ITEM_TYPES:
            structural_known += 1
    item_type_supported = missing_item_type == 0
    structural_gate_pass = bool(item_type_supported)
    reasons: list[str] = []
    if not sorted_ok:
        reasons.append("events are not sorted by (start_ms, row)")
    if not rows_conserved:
        reasons.append("event/play row partitioning is not conserved")
    if not duration_conserved:
        reasons.append("event/play recorded duration is not conserved")
    if not item_type_supported:
        reasons.append(
            "Event/Play contract lacks deterministic Item Type structural marker; "
            "AGGREGATE_NON_CATALOG_PLAY_TIME, STREAM and TIMED_METADATA_PING "
            "cannot be excluded per protocol"
        )
    blocked = not (interface_pass and structural_gate_pass)
    return GateStatus(
        events_count=len(event_list),
        events_ms=event_ms,
        plays_count=len(plays),
        plays_ms=play_ms,
        rows_conserved=rows_conserved,
        duration_conserved=duration_conserved,
        interface_pass=interface_pass,
        item_type_supported=item_type_supported,
        item_type_missing_events=missing_item_type,
        structural_events_known=structural_known,
        structural_gate_pass=structural_gate_pass,
        blocked=blocked,
        reasons=tuple(reasons),
    )


def _mode_consistent(play: PlayRecord) -> bool:
    return play.mode_consistent


def play_matches_mode(play: PlayRecord, mode: str) -> bool:
    """Match pre-specified mode labels; mixed flags never enter named modes."""

    if mode == "INCLUSIVE":
        return True
    if not play.mode_consistent:
        return False
    autoplay = play.autoplay
    shuffle = play.shuffle
    if mode == "AUTO_OFF":
        return autoplay is False and isinstance(shuffle, bool)
    if mode == "MANUAL_STRICT":
        return autoplay is False and shuffle is False
    if mode == "SHUFFLE_OFF":
        return shuffle is False
    if mode == "BOTH_ON":
        return autoplay is True and shuffle is True
    if mode == "ALL_KNOWN_MODE":
        return isinstance(autoplay, bool) and isinstance(shuffle, bool)
    if mode == "UNKNOWN_MODE":
        return autoplay is None or shuffle is None
    raise ValueError(f"unknown mode selector: {mode}")


def filter_plays(
    plays: Iterable[PlayRecord],
    *,
    mode: str | None = None,
    exclude_over24h: bool = True,
    exclude_crossfade: bool = False,
    exclude_structural: bool = True,
    exclude_unknown_genre: bool = False,
    exclude_mixed_genre: bool = True,
    completed_only: bool = False,
    exclude_invalid_offset: bool = True,
) -> list[PlayRecord]:
    """Apply explicit, ordered eligibility filters."""

    output: list[PlayRecord] = []
    for play in plays:
        if exclude_invalid_offset and not play.valid_offset:
            continue
        if exclude_over24h and play.over_24h:
            continue
        if exclude_crossfade and play.crossfade:
            continue
        if exclude_structural and play.structural is True:
            continue
        if exclude_mixed_genre and not play.genre_consistent:
            continue
        if exclude_unknown_genre and play.genre is None:
            continue
        if completed_only and not play.completed:
            continue
        if mode is not None and not play_matches_mode(play, mode):
            continue
        output.append(play)
    return output


def select_top_genres(
    plays: Iterable[PlayRecord],
    *,
    min_count: int = 30,
    min_share: float = 0.01,
    top_n: int = 5,
) -> tuple[str, ...]:
    """Select training top genres by eligible play count, thresholds frozen."""

    counts: Counter[str] = Counter()
    for play in plays:
        if play.genre is not None:
            counts[play.genre] += 1
    total_known = sum(counts.values())
    if total_known <= 0:
        return ()
    qualified = [
        (genre, count)
        for genre, count in counts.items()
        if count >= min_count and (count / total_known) >= min_share
    ]
    qualified.sort(key=lambda item: (-item[1], item[0]))
    return tuple(genre for genre, _ in qualified[:top_n])


@dataclass(frozen=True)
class ExposureSpec:
    """Definition of exposure weight and local bin assignment."""

    name: str
    unit: str = "count"  # count | duration
    binning: str = "start"  # start | end | split
    duration_basis: str = "recorded"  # recorded | union
    shift_hours: int = 0

    def __post_init__(self) -> None:
        if self.unit not in ("count", "duration"):
            raise ValueError("unit must be 'count' or 'duration'")
        if self.binning not in ("start", "end", "split"):
            raise ValueError("binning must be 'start', 'end' or 'split'")
        if self.duration_basis not in ("recorded", "union"):
            raise ValueError("duration_basis must be 'recorded' or 'union'")
        if self.shift_hours not in (0, 3):
            raise ValueError("shift_hours must be 0 or 3")
        if self.unit == "count" and self.binning == "split":
            raise ValueError("split binning requires duration exposure")


def _bin_index(hour: int, shift_hours: int) -> int:
    return ((hour - shift_hours) % 24) // 6


def _split_segment_duration(
    segments_local: Sequence[tuple[int, int]], shift_hours: int
) -> list[int]:
    """Distribute segment milliseconds across fixed six-hour local bins."""

    weights = [0, 0, 0, 0]
    six_hours_ms = 6 * HOUR_MS
    for local_start, duration in segments_local:
        remaining = max(0, int(duration))
        cursor = int(local_start) - shift_hours * HOUR_MS
        while remaining > 0:
            phase = (cursor % six_hours_ms)
            step = min(remaining, six_hours_ms - phase)
            bin_index = int((cursor % DAY_MS) // six_hours_ms)
            weights[bin_index] += step
            cursor += step
            remaining -= step
    return weights


def build_observations(
    plays: Iterable[PlayRecord], spec: ExposureSpec
) -> list[tuple[str, tuple[int, int], int, str | None, float]]:
    """Convert plays into estimator rows (month, ISO week, bin, genre, weight)."""

    rows: list[tuple[str, tuple[int, int], int, str | None, float]] = []
    for play in plays:
        if spec.binning == "split":
            bin_weights = _split_segment_duration(play.segments_local, spec.shift_hours)
        else:
            if spec.binning == "start":
                hour = play.start_hour
            else:
                hour = play.end_hour
            bin_index = _bin_index(hour, spec.shift_hours)
            if spec.unit == "count":
                weight = 1
            else:
                weight = (
                    play.duration_recorded_ms
                    if spec.duration_basis == "recorded"
                    else play.duration_union_ms
                )
            bin_weights = [0, 0, 0, 0]
            if weight > 0:
                bin_weights[bin_index] = weight
        for bin_index, weight in enumerate(bin_weights):
            if weight > 0:
                rows.append(
                    (play.month, play.week, bin_index, play.genre, float(weight))
                )
    return rows


# ---------------------------------------------------------------------------
# Month-stratified Mantel-Haenszel estimator and moving-block bootstrap
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class ContrastEstimate:
    """One genre x six-hour-bin contrast with bootstrap uncertainty."""

    genre: str | None
    bin_index: int
    rr: float | None
    rr_ci_low: float | None
    rr_ci_high: float | None
    diff: float | None
    diff_ci_low: float | None
    diff_ci_high: float | None
    p_value: float | None
    q_value_bh: float | None
    q_value_by: float | None
    supported: bool
    reason: str | None
    month_strata: int
    skipped_months: int
    zero_cells: int
    bootstrap_valid: int


@dataclass(frozen=True)
class EstimationResult:
    """Result for one exposure specification and frozen genre panel."""

    panel: tuple[str, ...]
    exposure_name: str
    months: tuple[str, ...]
    week_count: int
    bootstrap_replicates: int
    block_length: int
    seed: int
    contrasts: tuple[ContrastEstimate, ...]
    unknown_contrasts: tuple[ContrastEstimate, ...]
    family_size: int
    observation_rows: int
    bin_labels: tuple[str, ...] = BIN_LABELS


def _percentile(sorted_values: Sequence[float], probability: float) -> float:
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


def _build_week_cells(
    observations: Sequence[tuple[str, tuple[int, int], int, str | None, float]],
    panel: tuple[str, ...],
) -> tuple[tuple[str, ...], tuple[tuple[int, int], ...], list[dict[int, list[float]]]]:
    dim = 2 + len(panel)
    flat_len = 4 * dim
    months = tuple(sorted({row[0] for row in observations}))
    month_index = {month: index for index, month in enumerate(months)}
    genre_index = {genre: index for index, genre in enumerate(panel)}
    week_map: dict[tuple[int, int], dict[int, list[float]]] = {}
    for month, week, bin_index, genre, weight in observations:
        month_pos = month_index[month]
        cells = week_map.setdefault(week, {})
        vector = cells.get(month_pos)
        if vector is None:
            vector = [0.0] * flat_len
            cells[month_pos] = vector
        base = bin_index * dim
        vector[base] += weight
        if genre is None:
            vector[base + 1] += weight
        else:
            genre_pos = genre_index.get(genre)
            if genre_pos is not None:
                vector[base + 2 + genre_pos] += weight
    weeks = tuple(sorted(week_map))
    return months, weeks, [week_map[week] for week in weeks]


def _stats_from_totals(
    totals: Sequence[Sequence[float]],
    month_numbers: Sequence[int],
    dim: int,
    n_cats: int,
    month_weight_map: Mapping[int, float] | None,
    detail: bool,
) -> tuple[
    list[list[float | None]],
    list[list[float | None]],
    list[list[int]] | None,
    list[list[int]] | None,
    list[int] | None,
]:
    cat_indices = [1] + [2 + index for index in range(n_cats - 1)]
    rr: list[list[float | None]] = [[None] * 4 for _ in range(n_cats)]
    diff: list[list[float | None]] = [[None] * 4 for _ in range(n_cats)]
    months_used = [[0] * 4 for _ in range(n_cats)] if detail else None
    zero_cells = [[0] * 4 for _ in range(n_cats)] if detail else None
    skipped = [0] * 4 if detail else None
    numerator = [[0.0] * 4 for _ in range(n_cats)]
    denominator = [[0.0] * 4 for _ in range(n_cats)]
    diff_sum = [[0.0] * 4 for _ in range(n_cats)]
    diff_weight = [[0.0] * 4 for _ in range(n_cats)]
    for month_pos, base in enumerate(totals):
        bin_totals = [base[bin_index * dim] for bin_index in range(4)]
        total_all = sum(bin_totals)
        if total_all <= 0.0:
            continue
        cat_bins = [
            [base[bin_index * dim + cat_index] for bin_index in range(4)]
            for cat_index in cat_indices
        ]
        cat_totals = [sum(values) for values in cat_bins]
        if month_weight_map is not None:
            month_weight = float(month_weight_map.get(month_numbers[month_pos], 0.0))
        else:
            month_weight = total_all
        for bin_index in range(4):
            bin_total = bin_totals[bin_index]
            rest_total = total_all - bin_total
            if bin_total <= 0.0 or rest_total <= 0.0:
                if skipped is not None:
                    skipped[bin_index] += 1
                continue
            table_total = bin_total + rest_total
            for cat_pos in range(n_cats):
                cat_bin = cat_bins[cat_pos][bin_index]
                cat_rest = cat_totals[cat_pos] - cat_bin
                not_cat_bin = bin_total - cat_bin
                not_cat_rest = rest_total - cat_rest
                numerator[cat_pos][bin_index] += cat_bin * not_cat_rest / table_total
                denominator[cat_pos][bin_index] += cat_rest * not_cat_bin / table_total
                if month_weight > 0.0:
                    diff_sum[cat_pos][bin_index] += month_weight * (
                        cat_bin / bin_total - cat_rest / rest_total
                    )
                    diff_weight[cat_pos][bin_index] += month_weight
                if months_used is not None and zero_cells is not None:
                    months_used[cat_pos][bin_index] += 1
                    zero_cells[cat_pos][bin_index] += (
                        (1 if cat_bin <= 0.0 else 0)
                        + (1 if not_cat_bin <= 0.0 else 0)
                        + (1 if cat_rest <= 0.0 else 0)
                        + (1 if not_cat_rest <= 0.0 else 0)
                    )
    for cat_pos in range(n_cats):
        for bin_index in range(4):
            den = denominator[cat_pos][bin_index]
            if den > 0.0:
                rr[cat_pos][bin_index] = numerator[cat_pos][bin_index] / den
            if diff_weight[cat_pos][bin_index] > 0.0:
                diff[cat_pos][bin_index] = (
                    diff_sum[cat_pos][bin_index] / diff_weight[cat_pos][bin_index]
                )
    return rr, diff, months_used, zero_cells, skipped


def _precompute_circular_blocks(
    week_cells: Sequence[Mapping[int, Sequence[float]]],
    length: int,
    dim: int,
) -> list[tuple[tuple[int, tuple[float, ...]], ...]]:
    flat_len = 4 * dim
    n_weeks = len(week_cells)
    blocks: list[tuple[tuple[int, tuple[float, ...]], ...]] = []
    for start in range(n_weeks):
        aggregate: dict[int, list[float]] = {}
        for step in range(length):
            week = week_cells[(start + step) % n_weeks]
            for month_pos, vector in week.items():
                target = aggregate.get(month_pos)
                if target is None:
                    aggregate[month_pos] = list(vector)
                else:
                    for index in range(flat_len):
                        target[index] += vector[index]
        blocks.append(
            tuple((month_pos, tuple(vector)) for month_pos, vector in aggregate.items())
        )
    return blocks


def estimate_contrasts(
    observations: Sequence[tuple[str, tuple[int, int], int, str | None, float]],
    panel: Sequence[str],
    *,
    exposure_name: str = "count_start",
    bootstrap_replicates: int = DEFAULT_BOOTSTRAP,
    block_length: int = DEFAULT_BLOCK_LENGTH,
    seed: int = DEFAULT_SEED,
    confidence: float = 0.95,
    month_weight_map: Mapping[int, float] | None = None,
    bin_labels: Sequence[str] = BIN_LABELS,
) -> EstimationResult:
    """Compute month-stratified MH RR, standardized share difference and MBB CIs."""

    if bootstrap_replicates < 10:
        raise ValueError("bootstrap_replicates must be >= 10")
    if block_length < 1:
        raise ValueError("block_length must be >= 1")
    if not 0.0 < confidence < 1.0:
        raise ValueError("confidence must be between 0 and 1")
    panel_tuple = tuple(panel)
    n_selected = len(panel_tuple)
    n_cats = 1 + n_selected  # unknown + selected genres
    dim = 2 + n_selected
    flat_len = 4 * dim
    months, weeks, week_cells = _build_week_cells(observations, panel_tuple)
    n_months = len(months)
    month_numbers = [int(month[5:7]) for month in months]
    n_weeks = len(weeks)

    totals_full = [[0.0] * flat_len for _ in range(n_months)]
    for week_cells_dict in week_cells:
        for month_pos, vector in week_cells_dict.items():
            target = totals_full[month_pos]
            for index in range(flat_len):
                target[index] += vector[index]

    point_rr, point_diff, point_months, point_zero, point_skipped = _stats_from_totals(
        totals_full, month_numbers, dim, n_cats, month_weight_map, detail=True
    )

    min_valid = max(5, bootstrap_replicates // 2)
    boot_rr: list[list[list[float]]] = [
        [[] for _ in range(4)] for _ in range(n_cats)
    ]
    boot_diff: list[list[list[float]]] = [
        [[] for _ in range(4)] for _ in range(n_cats)
    ]
    if n_weeks > 0:
        remainder = n_weeks % block_length
        n_full = n_weeks // block_length
        full_blocks = _precompute_circular_blocks(week_cells, block_length, dim)
        rem_blocks = (
            _precompute_circular_blocks(week_cells, remainder, dim)
            if remainder
            else None
        )
        rng = random.Random(seed)
        for _ in range(bootstrap_replicates):
            totals = [[0.0] * flat_len for _ in range(n_months)]
            for _block in range(n_full):
                start = rng.randrange(n_weeks)
                for month_pos, vector in full_blocks[start]:
                    target = totals[month_pos]
                    for index in range(flat_len):
                        target[index] += vector[index]
            if rem_blocks is not None:
                start = rng.randrange(n_weeks)
                for month_pos, vector in rem_blocks[start]:
                    target = totals[month_pos]
                    for index in range(flat_len):
                        target[index] += vector[index]
            rr_b, diff_b, _m, _z, _s = _stats_from_totals(
                totals, month_numbers, dim, n_cats, month_weight_map, detail=False
            )
            for cat_pos in range(n_cats):
                for bin_index in range(4):
                    value = rr_b[cat_pos][bin_index]
                    if value is not None and math.isfinite(value):
                        boot_rr[cat_pos][bin_index].append(value)
                    value_d = diff_b[cat_pos][bin_index]
                    if value_d is not None and math.isfinite(value_d):
                        boot_diff[cat_pos][bin_index].append(value_d)

    alpha = 1.0 - confidence

    def build_estimate(
        cat_pos: int, genre: str | None, bin_index: int, is_selected: bool
    ) -> ContrastEstimate:
        rr_value = point_rr[cat_pos][bin_index]
        diff_value = point_diff[cat_pos][bin_index]
        rr_boot = sorted(boot_rr[cat_pos][bin_index])
        diff_boot = sorted(boot_diff[cat_pos][bin_index])
        month_strata = point_months[cat_pos][bin_index] if point_months else 0
        zero = point_zero[cat_pos][bin_index] if point_zero else 0
        skipped_months = point_skipped[bin_index] if point_skipped else 0
        if rr_value is None or diff_value is None:
            reason = "no common-support month strata"
            return ContrastEstimate(
                genre, bin_index, None, None, None, None, None, None, None, None,
                None, False, reason, month_strata, skipped_months, zero, len(rr_boot),
            )
        if len(rr_boot) < min_valid:
            reason = (
                f"insufficient bootstrap replicates ({len(rr_boot)} < {min_valid})"
            )
            return ContrastEstimate(
                genre, bin_index, None, None, None, None, None, None, None, None,
                None, False, reason, month_strata, skipped_months, zero, len(rr_boot),
            )
        rr_ci_low = _percentile(rr_boot, alpha / 2.0)
        rr_ci_high = _percentile(rr_boot, 1.0 - alpha / 2.0)
        if len(diff_boot) >= min_valid:
            diff_ci_low = _percentile(diff_boot, alpha / 2.0)
            diff_ci_high = _percentile(diff_boot, 1.0 - alpha / 2.0)
        else:
            diff_ci_low = None
            diff_ci_high = None
        less = sum(1 for value in rr_boot if value <= 1.0)
        greater = sum(1 for value in rr_boot if value >= 1.0)
        p_value = min(
            1.0, 2.0 * (min(less, greater) + 1) / (len(rr_boot) + 1)
        )
        return ContrastEstimate(
            genre=genre,
            bin_index=bin_index,
            rr=rr_value,
            rr_ci_low=rr_ci_low,
            rr_ci_high=rr_ci_high,
            diff=diff_value,
            diff_ci_low=diff_ci_low,
            diff_ci_high=diff_ci_high,
            p_value=p_value,
            q_value_bh=None,
            q_value_by=None,
            supported=True,
            reason=None,
            month_strata=month_strata,
            skipped_months=skipped_months,
            zero_cells=zero,
            bootstrap_valid=len(rr_boot),
        )

    contrasts: list[ContrastEstimate] = []
    for genre_index, genre in enumerate(panel_tuple):
        for bin_index in range(4):
            contrasts.append(
                build_estimate(1 + genre_index, genre, bin_index, True)
            )
    unknown_contrasts = [
        build_estimate(0, None, bin_index, False) for bin_index in range(4)
    ]

    p_values = [contrast.p_value for contrast in contrasts]
    adjusted_bh = diurnal.adjust_pvalues(p_values, method="bh")
    adjusted_by = diurnal.adjust_pvalues(p_values, method="by")
    contrasts = [
        replace(contrast, q_value_bh=bh, q_value_by=by)
        for contrast, bh, by in zip(contrasts, adjusted_bh, adjusted_by)
    ]
    family_size = sum(1 for contrast in contrasts if contrast.p_value is not None)
    return EstimationResult(
        panel=panel_tuple,
        exposure_name=exposure_name,
        months=months,
        week_count=n_weeks,
        bootstrap_replicates=bootstrap_replicates,
        block_length=block_length,
        seed=seed,
        contrasts=tuple(contrasts),
        unknown_contrasts=tuple(unknown_contrasts),
        family_size=family_size,
        observation_rows=len(observations),
        bin_labels=tuple(bin_labels),
    )


# ---------------------------------------------------------------------------
# Chronological purge, folds and replication
# ---------------------------------------------------------------------------


def _play_crosses_boundary(play: PlayRecord) -> bool:
    for boundary in BOUNDARY_DATES:
        boundary_ms = _boundary_local_ms(boundary)
        if play.local_start_ms < boundary_ms < play.local_end_ms:
            return True
    return False


def partition_chronological(
    plays: Iterable[PlayRecord],
) -> dict[str, list[PlayRecord]]:
    """Assign plays to pre-specified 2024/2025/2026 folds with boundary purges."""

    blocks: dict[str, list[PlayRecord]] = {
        "train": [],
        "validation": [],
        "test": [],
        "purged": [],
        "outside": [],
    }
    for play in plays:
        if play.week in PURGE_WEEKS or _play_crosses_boundary(play):
            blocks["purged"].append(play)
            continue
        day = play.start_date
        if TRAIN_START <= day <= TRAIN_END:
            blocks["train"].append(play)
        elif VALIDATION_START <= day <= VALIDATION_END:
            blocks["validation"].append(play)
        elif TEST_START <= day <= TEST_END:
            blocks["test"].append(play)
        else:
            blocks["outside"].append(play)
    return blocks


def run_chronological_analysis(
    plays: Sequence[PlayRecord],
    spec: ExposureSpec,
    *,
    bootstrap_replicates: int = DEFAULT_BOOTSTRAP,
    block_length: int = DEFAULT_BLOCK_LENGTH,
    seed: int = DEFAULT_SEED,
    confidence: float = 0.95,
    month_weight_map: Mapping[int, float] | None = None,
    gate_pass: bool = False,
    gate_note: str | None = None,
) -> dict[str, Any]:
    """Run training-only panels and chronological block estimates."""

    blocks = partition_chronological(plays)
    train = blocks["train"]
    validation = blocks["validation"]
    test = blocks["test"]
    panel_primary = select_top_genres(train)
    panel_expanded = select_top_genres(train + validation)
    train_obs = build_observations(train, spec)
    validation_obs = build_observations(validation, spec)
    test_obs = build_observations(test, spec)
    pooled_obs = build_observations(train + validation + test, spec)

    train_result = estimate_contrasts(
        train_obs, panel_primary, exposure_name=f"{spec.name}:train",
        bootstrap_replicates=bootstrap_replicates, block_length=block_length,
        seed=seed, confidence=confidence, month_weight_map=month_weight_map,
    )
    validation_result = estimate_contrasts(
        validation_obs, panel_primary, exposure_name=f"{spec.name}:validation",
        bootstrap_replicates=bootstrap_replicates, block_length=block_length,
        seed=seed, confidence=confidence, month_weight_map=month_weight_map,
    )
    test_result = estimate_contrasts(
        test_obs, panel_expanded, exposure_name=f"{spec.name}:test",
        bootstrap_replicates=bootstrap_replicates, block_length=block_length,
        seed=seed, confidence=confidence, month_weight_map=month_weight_map,
    )
    test_frozen_result = (
        test_result
        if panel_expanded == panel_primary
        else estimate_contrasts(
            test_obs, panel_primary, exposure_name=f"{spec.name}:test_frozen",
            bootstrap_replicates=bootstrap_replicates, block_length=block_length,
            seed=seed, confidence=confidence, month_weight_map=month_weight_map,
        )
    )
    pooled_result = estimate_contrasts(
        pooled_obs, panel_primary, exposure_name=f"{spec.name}:pooled",
        bootstrap_replicates=bootstrap_replicates, block_length=block_length,
        seed=seed, confidence=confidence, month_weight_map=month_weight_map,
    )
    replication = assess_replication(
        train_result, validation_result, test_result, pooled_result,
        gate_pass=gate_pass, gate_note=gate_note,
    )
    return {
        "partition": blocks,
        "spec": spec,
        "panel_primary": panel_primary,
        "panel_expanded": panel_expanded,
        "train": train_result,
        "validation": validation_result,
        "test": test_result,
        "test_frozen": test_frozen_result,
        "pooled": pooled_result,
        "replication": replication,
    }


@dataclass(frozen=True)
class ReplicationAssessment:
    """Per-contrast chronological replication and confirmatory flags."""

    rows: tuple[dict[str, Any], ...]
    panel_overlap: tuple[str, ...]
    statistically_confirmable: int
    note: str


def assess_replication(
    train: EstimationResult,
    validation: EstimationResult,
    test: EstimationResult,
    pooled: EstimationResult,
    *,
    gate_pass: bool = False,
    gate_note: str | None = None,
) -> ReplicationAssessment:
    """Apply pre-specified direction/CI/pooled-BH replication rules."""

    def index(result: EstimationResult) -> dict[tuple[str, int], ContrastEstimate]:
        return {
            (contrast.genre or "", contrast.bin_index): contrast
            for contrast in result.contrasts
            if contrast.genre is not None
        }

    train_map = index(train)
    val_map = index(validation)
    test_map = index(test)
    pooled_map = index(pooled)
    rows: list[dict[str, Any]] = []
    statistically_confirmable = 0
    for key in sorted(pooled_map, key=lambda item: (item[0], item[1])):
        genre, bin_index = key
        t_est = train_map.get(key)
        v_est = val_map.get(key)
        s_est = test_map.get(key)
        p_est = pooled_map.get(key)
        supported = all(
            estimate is not None and estimate.supported
            for estimate in (t_est, v_est, s_est, p_est)
        )
        direction_consistent = False
        pooled_ci_excludes = False
        test_ci_excludes = False
        pooled_q = p_est.q_value_bh if p_est is not None else None
        if supported:
            assert t_est and v_est and s_est and p_est
            signs = [
                1 if (estimate.rr is not None and estimate.rr > 1.0) else -1
                for estimate in (t_est, v_est, s_est)
            ]
            direction_consistent = all(
                estimate.rr is not None and estimate.rr != 1.0
                for estimate in (t_est, v_est, s_est)
            ) and (signs[0] == signs[1] == signs[2])
            pooled_ci_excludes = (
                p_est.rr_ci_low is not None
                and p_est.rr_ci_high is not None
                and (p_est.rr_ci_low > 1.0 or p_est.rr_ci_high < 1.0)
            )
            test_ci_excludes = (
                s_est.rr_ci_low is not None
                and s_est.rr_ci_high is not None
                and (s_est.rr_ci_low > 1.0 or s_est.rr_ci_high < 1.0)
            )
        rule_holds = bool(
            supported
            and direction_consistent
            and pooled_ci_excludes
            and test_ci_excludes
            and pooled_q is not None
            and pooled_q <= 0.05
        )
        if rule_holds:
            statistically_confirmable += 1
        rows.append(
            {
                "genre": genre,
                "bin_index": bin_index,
                "train": t_est,
                "validation": v_est,
                "test": s_est,
                "pooled": p_est,
                "direction_consistent": direction_consistent,
                "pooled_ci_excludes": pooled_ci_excludes,
                "test_ci_excludes": test_ci_excludes,
                "rule_holds": rule_holds,
                "confirmatory": bool(rule_holds and gate_pass),
            }
        )
    overlap = tuple(
        genre
        for genre in pooled.panel
        if genre in train.panel and genre in validation.panel and genre in test.panel
    )
    note = gate_note or (
        "confirmatory flags false because upstream gate is not satisfied"
        if not gate_pass
        else "confirmatory flags require all pre-specified rules"
    )
    return ReplicationAssessment(
        rows=tuple(rows),
        panel_overlap=overlap,
        statistically_confirmable=statistically_confirmable,
        note=note,
    )


# ---------------------------------------------------------------------------
# Private report generation
# ---------------------------------------------------------------------------


def _fmt_num(value: float | None, digits: int = 3) -> str:
    return common.fmt_num(value, digits, missing="NA", non_finite="NA")


def _fmt_ci(low: float | None, high: float | None, digits: int = 3) -> str:
    return f"[{_fmt_num(low, digits)}, {_fmt_num(high, digits)}]"


def _fmt_rr_ci(estimate: ContrastEstimate) -> str:
    return (
        f"{_fmt_num(estimate.rr)} "
        f"{_fmt_ci(estimate.rr_ci_low, estimate.rr_ci_high)}"
    )


def _fmt_diff_ci(estimate: ContrastEstimate) -> str:
    if estimate.diff is None:
        return "NA"
    return (
        f"{estimate.diff * 100.0:+.2f} pp "
        f"[{(estimate.diff_ci_low or 0.0) * 100.0:+.2f}, "
        f"{(estimate.diff_ci_high or 0.0) * 100.0:+.2f}]"
    )


def _contrast_table(result: EstimationResult) -> list[str]:
    lines = [
        f"Panel: {', '.join(result.panel) if result.panel else '(none)'} | "
        f"months={len(result.months)} weeks={result.week_count} | "
        f"B={result.bootstrap_replicates} L={result.block_length} "
        f"seed={result.seed} | family={result.family_size}",
        "",
        "| Genre | Bin | RR_MH | RR 95% week-MBB CI | Month-std diff | "
        "Diff 95% CI | p | q BH | q BY | strata | zero cells |",
        "|---|---|---:|---|---:|---|---:|---:|---:|---:|---:|",
    ]
    for contrast in result.contrasts:
        lines.append(
            f"| {contrast.genre} | {result.bin_labels[contrast.bin_index]} | "
            f"{_fmt_rr_ci(contrast)} | {_fmt_diff_ci(contrast)} | "
            f"{_fmt_num(contrast.p_value, 4)} | "
            f"{_fmt_num(contrast.q_value_bh, 4)} | "
            f"{_fmt_num(contrast.q_value_by, 4)} | "
            f"{contrast.month_strata} | {contrast.zero_cells} |"
        )
    if result.family_size == 0:
        lines.append(
            "| (no supported contrasts) | | | | | | | | | | |"
        )
    return lines


def _unknown_table(result: EstimationResult) -> list[str]:
    lines = [
        "| Bin | Missing-genre share contrast (bin - rest) | 95% CI | p | "
        "strata | zero cells | valid B |",
        "|---|---:|---|---:|---:|---:|---:|",
    ]
    for contrast in result.unknown_contrasts:
        lines.append(
            f"| {result.bin_labels[contrast.bin_index]} | {_fmt_diff_ci(contrast)} | "
            f"{_fmt_num(contrast.p_value, 4)} | {contrast.month_strata} | "
            f"{contrast.zero_cells} | {contrast.bootstrap_valid} |"
        )
    return lines


def _mode_summary(plays: Sequence[PlayRecord]) -> dict[str, Any]:
    modes = (
        "AUTO_OFF", "MANUAL_STRICT", "SHUFFLE_OFF", "BOTH_ON",
        "ALL_KNOWN_MODE", "UNKNOWN_MODE", "INCLUSIVE",
    )
    counts: dict[str, dict[str, int]] = {}
    for mode in modes:
        selected = [play for play in plays if play_matches_mode(play, mode)]
        counts[mode] = {
            "plays": len(selected),
            "recorded_ms": sum(play.duration_recorded_ms for play in selected),
            "unknown_genre_plays": sum(1 for play in selected if play.genre is None),
        }
    return counts


def _eligibility_stats(plays: Sequence[PlayRecord]) -> dict[str, int]:
    return {
        "plays": len(plays),
        "sessions": len({play.session_id for play in plays}),
        "recorded_ms": sum(play.duration_recorded_ms for play in plays),
        "union_ms": sum(play.duration_union_ms for play in plays),
        "over24_plays": sum(1 for play in plays if play.over_24h),
        "crossfade_plays": sum(1 for play in plays if play.crossfade),
        "mixed_mode_plays": sum(1 for play in plays if not play.mode_consistent),
        "mixed_genre_plays": sum(1 for play in plays if not play.genre_consistent),
        "invalid_offset_plays": sum(1 for play in plays if not play.valid_offset),
        "unknown_genre_plays": sum(1 for play in plays if play.genre is None),
        "structural_known_plays": sum(1 for play in plays if play.structural is True),
        "structural_unknown_plays": sum(1 for play in plays if play.structural is None),
        "stitched_plays": sum(1 for play in plays if play.row_count > 1),
        "completed_plays": sum(1 for play in plays if play.completed),
    }


def _bin_unknown_shares(plays: Sequence[PlayRecord]) -> list[tuple[int, int, float]]:
    totals = [0] * 4
    unknown = [0] * 4
    for play in plays:
        bin_index = _bin_index(play.start_hour, 0)
        totals[bin_index] += 1
        if play.genre is None:
            unknown[bin_index] += 1
    return [
        (bin_index, totals[bin_index], (unknown[bin_index] / totals[bin_index]) if totals[bin_index] else 0.0)
        for bin_index in range(4)
    ]


def _coverage_gate(
    plays: Sequence[PlayRecord], panel: Sequence[str]
) -> tuple[int, int, list[str]]:
    """Outcome-blind top5 x bin coverage gate on training plays."""

    failures: list[str] = []
    total_cells = 0
    passing_cells = 0
    if not panel:
        return 0, 0, ["empty panel"]
    months = sorted({play.month for play in plays})
    if not months:
        return 0, 0, ["no training months"]
    for genre in panel:
        for bin_index in range(4):
            total_cells += 1
            cell_months: Counter[str] = Counter()
            count = 0
            for play in plays:
                if play.genre == genre and _bin_index(play.start_hour, 0) == bin_index:
                    count += 1
                    cell_months[play.month] += 1
            coverage = len(cell_months) / len(months)
            ok = count >= 30 and coverage >= 0.80
            if ok:
                passing_cells += 1
            else:
                failures.append(
                    f"{genre} {BIN_LABELS[bin_index]}: n={count}, "
                    f"month_coverage={coverage:.0%}"
                )
    return total_cells, passing_cells, failures


def _render_report(data: dict[str, Any]) -> str:
    gate: GateStatus = data["gate"]
    status: str = data["inference_status"]
    lines: list[str] = [
        "# Classical inference: local time-of-day genre composition (private)",
        "",
        "Generated read-only from the shared event/session tables. This file is "
        "under ignored `analysis/local/`, may contain private genre labels and "
        "estimates, and must not be copied into committed docs or chat. All "
        "effects are associational; no causal or population claims are made.",
        "",
        f"**Inference status:** {status}",
        "",
        "## 1. Pre-fit gates and protocol reconciliation",
        "",
        "| Gate | Result | Evidence |",
        "|---|---|---|",
        f"| Interface conservation | {'PASS' if gate.interface_pass else 'FAIL'} | "
        f"events={gate.events_count}, event_ms={gate.events_ms}, "
        f"plays={gate.plays_count}, play_ms={gate.plays_ms}, "
        f"rows_conserved={gate.rows_conserved}, "
        f"duration_conserved={gate.duration_conserved} |",
        f"| Structural stratum exclusion | "
        f"{'PASS' if gate.structural_gate_pass else 'FAIL'} | "
        f"item_type_missing_events={gate.item_type_missing_events}, "
        f"structural_known_events={gate.structural_events_known}; "
        + (
            "Event.item_type populated from actual Item Type and structural "
            "strata excluded"
            if gate.structural_gate_pass
            else "Event.item_type missing/blank; structural strata cannot be "
            "excluded deterministically"
        )
        + " |",
        "| Mode mapping | DOCUMENTED | exact ON/OFF booleans; unknown/"
        "unsupported/blank stay None; mixed segment flags excluded from named "
        "mode cells |",
        "| Top-5 protocol | TRAINING-ONLY | eligible training plays, known "
        "genre, >=1% known training plays, >=30 plays, lexicographic tie-break, "
        "at most five |",
        "| Boundary leakage control | APPLIED | ISO-week purge at 2024/25 and "
        "2025/26 boundaries plus interval-crossing purges; train-only panels |",
        "",
    ]
    # Insert coverage/missingness gate rows before boundary row for readability.
    coverage = data["coverage"]
    coverage_pass = coverage["total"] > 0 and coverage["passing"] == coverage["total"]
    missingness = data["missingness"]
    missingness_reliable = bool(missingness["reliable"])
    gate_rows = [
        f"| Outcome-blind cell coverage | {'PASS' if coverage_pass else 'FAIL'} | "
        f"{coverage['passing']}/{coverage['total']} top-5 x bin training cells "
        f"pass >=30 plays and nonzero in >=80% training months |",
        f"| Missingness | {'PASS' if missingness_reliable else 'FLAGGED'} | "
        f"unknown contrast 95% CIs beyond +/-5 pp in "
        f"{missingness['unreliable_bins']}/{missingness['supported_bins']} "
        f"AUTO_OFF bins; known-only sensitivity "
        f"{'reliable' if missingness_reliable else 'unreliable'} |",
    ]
    boundary_idx = next(i for i, line in enumerate(lines) if line.startswith("| Boundary leakage"))
    lines[boundary_idx:boundary_idx] = gate_rows
    lines.extend(
        [
            "",
            "### Gate change versus prior blocked run",
            "",
            "| Metric | Prior blocked run | Current run |",
            "|---|---:|---:|",
            f"| Item-type missing events | "
            f"{PRIOR_BLOCKED_SNAPSHOT['item_type_missing_events']:,} | "
            f"{gate.item_type_missing_events:,} |",
            f"| Known structural events | "
            f"{PRIOR_BLOCKED_SNAPSHOT['structural_events_known']:,} | "
            f"{gate.structural_events_known:,} |",
            f"| Structural gate | {PRIOR_BLOCKED_SNAPSHOT['structural_gate']} | "
            f"{'PASS' if gate.structural_gate_pass else 'FAIL'} |",
            f"| Coverage gate cells | {PRIOR_BLOCKED_SNAPSHOT['coverage']} | "
            f"{coverage['passing']}/{coverage['total']} |",
            f"| Missingness gate | {PRIOR_BLOCKED_SNAPSHOT['missingness']} | "
            f"{'PASS' if missingness_reliable else 'FLAGGED'} "
            f"({missingness['unreliable_bins']}/{missingness['supported_bins']} bins) |",
            f"| Confirmatory status | {PRIOR_BLOCKED_SNAPSHOT['status']} | "
            f"{status.split(' —')[0]} |",
        ]
    )
    if gate.reasons:
        lines.append("Blocking reasons:")
        for reason in gate.reasons:
            lines.append(f"- {reason}")
        lines.append("")
    lines.extend(
        [
            "Protocol conflict resolved conservatively: `diurnal.py` uses a "
            "known-genre denominator and i.i.d. week blocks; the review "
            "specifies an all-eligible denominator, month-stratified MH risk "
            "ratio, fixed-bin standardized share difference, and circular "
            "moving-block week bootstrap. This report uses the review "
            "estimator and keeps `diurnal.adjust_pvalues`/fixed bins shared.",
            "",
            "## 2. Eligibility and mode counts (aggregate inputs)",
            "",
            "| Metric | Plays | Recorded ms | Unknown genre plays |",
            "|---|---:|---:|---:|",
        ]
    )
    for mode, values in data["mode_counts"].items():
        lines.append(
            f"| {mode} | {values['plays']:,} | {values['recorded_ms']:,} | "
            f"{values['unknown_genre_plays']:,} |"
        )
    lines.append("")
    lines.append("Mode selectors overlap by design (AUTO_OFF includes strict manual; INCLUSIVE includes all flags).")
    elig = data["eligibility"]
    lines.extend(
        [
            "",
            f"- Reconstructed plays: **{elig['plays']:,}**; sessions: "
            f"**{elig['sessions']:,}**; recorded ms: **{elig['recorded_ms']:,}**; "
            f"global interval-union ms: **{elig['union_ms']:,}**.",
            f"- Over-24 h plays: **{elig['over24_plays']}**; crossfade plays: "
            f"**{elig['crossfade_plays']:,}**; mixed-mode plays: "
            f"**{elig['mixed_mode_plays']}**; mixed-genre plays: "
            f"**{elig['mixed_genre_plays']}**; invalid-offset plays: "
            f"**{elig['invalid_offset_plays']}**; unknown genre plays: "
            f"**{elig['unknown_genre_plays']:,}** "
            f"({elig['unknown_genre_plays'] / elig['plays']:.2%} of plays).",
            f"- Stitched plays (2+ segments): **{elig['stitched_plays']:,}**; "
            f"completed-only plays: **{elig['completed_plays']:,}**; "
            f"known-structural plays flagged: **{elig['structural_known_plays']}** "
            f"(excluded from analysis pools when structural gate passes); "
            f"structural status unknown: **{elig['structural_unknown_plays']:,}**.",
            "",
            "## 3. Chronological folds and panels",
            "",
        ]
    )
    part = data["partition_counts"]
    lines.extend(
        [
            "| Block | Plays | Weeks | Months |",
            "|---|---:|---:|---:|",
        ]
    )
    for name in ("train", "validation", "test", "purged", "outside"):
        info = part[name]
        lines.append(
            f"| {name} | {info['plays']:,} | {info['weeks']:,} | "
            f"{info['months']:,} |"
        )
    lines.extend(
        [
            "",
            f"- Primary training panel (2024 AUTO_OFF eligible, structural "
            f"strata excluded when gate passes): "
            f"{', '.join(data['panel_primary']) or '(none)'}.",
            f"- Expanded training panel (2024-2025): "
            f"{', '.join(data['panel_expanded']) or '(none)'}.",
            f"- Panel overlap: {', '.join(data['panel_overlap']) or '(none)'}.",
            f"- Outcome-blind cell-coverage gate on primary training panel: "
            f"**{data['coverage']['passing']}/{data['coverage']['total']} cells pass** "
            f"(requires >=30 plays and nonzero in >=80% training months).",
        ]
    )
    for failure in data["coverage"]["failures"]:
        lines.append(f"  - fail: {failure}")
    lines.extend(["", "## 4. Genre missingness", ""])
    for mode, rows in data["missingness"]["by_mode_bin"].items():
        lines.append(f"**{mode}** unknown-genre share by start bin:")
        lines.append("")
        lines.append("| Bin | Plays | Unknown share |")
        lines.append("|---|---:|---:|")
        for bin_index, total, share in rows:
            lines.append(f"| {BIN_LABELS[bin_index]} | {total:,} | {share:.2%} |")
        lines.append("")
    lines.append(
        f"Flagged mode-bin cells over 20% unknown: "
        f"**{data['missingness']['flagged_cells']}**; "
        f"month-bin cells over 20% unknown (AUTO_OFF): "
        f"**{data['missingness']['flagged_month_bins']}**."
    )
    lines.extend(
        [
            "",
            "Month-stratified missingness contrasts (unknown share vs rest, "
            "AUTO_OFF inclusive count):",
            "",
        ]
    )
    lines.extend(_unknown_table(data["pooled_auto_off"]))
    lines.extend(
        [
            "",
            "Tipping bound: observed unknown exposure is reported above; no "
            "genre imputation is performed. A top-genre share difference could "
            "only be erased by reallocating unknown plays if the unknown share "
            "in the relevant bin/rest pair is large enough to cover the gap; "
            "known-only sensitivity is reported below and is labelled "
            "unreliable when the unknown contrast CI extends beyond +/-5 pp.",
            "",
            "## 5. Exploratory pooled results (NON-CONFIRMATORY if gate failed)",
            "",
            "These tables are reported for every pre-specified contrast, "
            "including nulls, with BH/BY adjustment. If any upstream gate "
            "failed, no row below is a confirmatory claim.",
            "",
        ]
    )
    for label, result in data["pooled_results"].items():
        lines.extend([f"### {label}", ""])
        lines.extend(_contrast_table(result))
        lines.append("")

    lines.extend(["## 6. Chronological replication (AUTO_OFF count)", ""])
    chrono = data["chronological"]
    lines.append(
        f"Training panel: {', '.join(chrono['panel_primary']) or '(none)'}; "
        f"expanded panel: {', '.join(chrono['panel_expanded']) or '(none)'}; "
        f"overlap: {', '.join(chrono['replication'].panel_overlap) or '(none)'}."
    )
    lines.append("")
    for name in ("train", "validation", "test", "pooled"):
        result = chrono[name]
        lines.append(
            f"**{name}** months={len(result.months)} weeks={result.week_count} "
            f"family={result.family_size}"
        )
        lines.append("")
        lines.extend(_contrast_table(result))
        lines.append("")
    lines.extend(
        [
            f"Statistically rule-passing contrasts (before gate): "
            f"**{chrono['replication'].statistically_confirmable}**; "
            f"confirmatory: **{sum(1 for row in chrono['replication'].rows if row['confirmatory'])}** "
            f"({chrono['replication'].note}).",
            "",
            "## 7. Sensitivity variants (exploratory)",
            "",
        ]
    )
    for label, result in data["sensitivity_results"].items():
        lines.extend([f"### {label}", ""])
        lines.extend(_contrast_table(result))
        lines.append("")
    lines.extend(
        [
            "## 8. Limitations",
            "",
            "- Single listener observational playback; no causal or preference "
            "claim and no generalization beyond the export.",
            "- Structural anomaly exclusion depends on a deterministic Item "
            "Type on every event; when missing/blank the primary eligible set "
            "cannot be formed and exploratory inclusive estimates may include "
            "aggregate, STREAM, or metadata rows.",
            "- Genre/artist attribution is an evolving current-snapshot join; "
            "missing labels are retained in the all-eligible denominator and "
            "reported separately. Known-only results are sensitivity only.",
            "- Month strata absorb calendar level shifts but not weekday, "
            "holiday, device, context, or client-policy confounding.",
            "- Week-block bootstrap intervals are wide with limited week counts; "
            "borderline intervals are not interpreted as discoveries.",
            "- Exposure definitions (counts, recorded duration, global union, "
            "split bins) answer different descriptive questions; no favorable "
            "definition is selected after seeing outcomes.",
            "",
        ]
    )
    return "\n".join(lines)


def analyze(
    root: str | Path = "temp",
    output: str | Path = "analysis/local/inference.md",
    *,
    bootstrap_replicates: int = DEFAULT_BOOTSTRAP,
    block_length: int = DEFAULT_BLOCK_LENGTH,
    seed: int = DEFAULT_SEED,
    run_sensitivities: bool = True,
) -> dict[str, Any]:
    """Run the real local analysis, write private Markdown, return aggregate summary."""

    event_list = events_module.load_events(Path(root))
    plays = build_plays(event_list)
    gate = check_gates(event_list, plays)
    partition = partition_chronological(plays)
    mode_counts = _mode_summary(plays)

    part_counts: dict[str, dict[str, int]] = {}
    for name, block in partition.items():
        part_counts[name] = {
            "plays": len(block),
            "weeks": len({play.week for play in block}),
            "months": len({play.month for play in block}),
        }

    # Provisional/primary base: AUTO_OFF, over-24h excluded. If structural
    # marker exists, structural rows are excluded; otherwise gate blocks
    # confirmatory status and inclusive numbers are exploratory only.
    auto_off_base = filter_plays(
        plays, mode="AUTO_OFF", exclude_over24h=True,
        exclude_structural=gate.structural_gate_pass,
    )
    partition_base = partition_chronological(auto_off_base)
    panel_primary = select_top_genres(partition_base["train"])
    panel_expanded = select_top_genres(
        partition_base["train"] + partition_base["validation"]
    )
    coverage_total, coverage_passing, coverage_failures = _coverage_gate(
        partition_base["train"], panel_primary
    )

    # Missingness table by mode/bin (all eligibility minus >24h).
    missingness_modes = ("AUTO_OFF", "MANUAL_STRICT", "INCLUSIVE")
    missingness_by_mode_bin: dict[str, list[tuple[int, int, float]]] = {}
    flagged_cells = 0
    flagged_month_bins = 0
    for mode in missingness_modes:
        selected = filter_plays(
            plays, mode=mode, exclude_over24h=True,
            exclude_structural=gate.structural_gate_pass,
        )
        selected = [
            play for play in selected
            if partition_chronological([play])["train"]
            or partition_chronological([play])["validation"]
            or partition_chronological([play])["test"]
        ]
        rows = _bin_unknown_shares(selected)
        missingness_by_mode_bin[mode] = rows
        flagged_cells += sum(1 for _b, total, share in rows if total > 0 and share > 0.20)
        if mode == "AUTO_OFF":
            month_bin: dict[tuple[str, int], list[int]] = {}
            for play in selected:
                key = (play.month, _bin_index(play.start_hour, 0))
                entry = month_bin.setdefault(key, [0, 0])
                entry[0] += 1
                if play.genre is None:
                    entry[1] += 1
            flagged_month_bins = sum(
                1 for total, unknown in month_bin.values()
                if total > 0 and unknown / total > 0.20
            )

    count_spec = ExposureSpec("count_start", unit="count", binning="start")

    def pooled_estimate(selected: Sequence[PlayRecord], spec: ExposureSpec, name: str) -> EstimationResult:
        blocks = partition_chronological(selected)
        obs = build_observations(
            blocks["train"] + blocks["validation"] + blocks["test"], spec
        )
        labels = SHIFTED_BIN_LABELS if spec.shift_hours == 3 else BIN_LABELS
        return estimate_contrasts(
            obs, panel_primary, exposure_name=name,
            bootstrap_replicates=bootstrap_replicates, block_length=block_length,
            seed=seed, bin_labels=labels,
        )

    analysis_coverage_pass = (
        coverage_total > 0 and coverage_passing == coverage_total
    )
    if not gate.interface_pass:
        gate_note = "confirmatory flags false because interface conservation gate failed"
    elif not gate.structural_gate_pass:
        gate_note = "confirmatory flags false because structural gate is blocked"
    elif not analysis_coverage_pass:
        gate_note = "confirmatory flags false because outcome-blind coverage gate failed"
    else:
        gate_note = None
    analysis_gate_pass = bool(
        gate.interface_pass and gate.structural_gate_pass and analysis_coverage_pass
    )

    pooled_auto_off = pooled_estimate(auto_off_base, count_spec, "AUTO_OFF_count_start")
    unknown_supported = [
        contrast for contrast in pooled_auto_off.unknown_contrasts
        if contrast.supported and contrast.diff_ci_low is not None
        and contrast.diff_ci_high is not None
    ]
    unreliable_bins = sum(
        1 for contrast in unknown_supported
        if contrast.diff_ci_low < -0.05 or contrast.diff_ci_high > 0.05
    )
    missingness_reliable = bool(unknown_supported) and unreliable_bins == 0
    pooled_results: dict[str, EstimationResult] = {
        "AUTO_OFF count start (over-24h excluded)": pooled_auto_off,
    }
    mode_filters = {
        "MANUAL_STRICT count start (secondary descriptive)": "MANUAL_STRICT",
        "INCLUSIVE all modes count start": "INCLUSIVE",
    }
    for label, mode in mode_filters.items():
        selected = filter_plays(
            plays, mode=mode, exclude_over24h=True,
            exclude_structural=gate.structural_gate_pass,
        )
        pooled_results[label] = pooled_estimate(selected, count_spec, mode)

    # Chronological replication for AUTO_OFF count (frozen primary panel),
    # with expanded training panel for test; scales B/L identical.
    chrono = run_chronological_analysis(
        auto_off_base, count_spec, bootstrap_replicates=bootstrap_replicates,
        block_length=block_length, seed=seed,
        gate_pass=analysis_gate_pass, gate_note=gate_note,
    )

    sensitivity_results: dict[str, EstimationResult] = {}
    if run_sensitivities:
        duration_split = ExposureSpec(
            "duration_split", unit="duration", binning="split",
            duration_basis="recorded",
        )
        sensitivity_specs = [
            ("AUTO_OFF duration split across bins (recorded ms)",
             duration_split, False, False, False),
            ("AUTO_OFF duration start bin (recorded ms)",
             ExposureSpec("duration_start", unit="duration", binning="start"),
             False, False, False),
            ("AUTO_OFF count end bin", ExposureSpec(
                "count_end", unit="count", binning="end"), False, False, False),
            ("AUTO_OFF count shifted bins [03,09,..]", ExposureSpec(
                "count_shifted", unit="count", binning="start", shift_hours=3),
             False, False, False),
            ("AUTO_OFF count known-genre denominator only"
             + ("" if missingness_reliable else
                " [UNRELIABLE: missingness CI beyond +/-5 pp]"),
             count_spec, False, False, True),
            ("AUTO_OFF count exclude crossfade plays",
             count_spec, False, True, False),
            ("AUTO_OFF count include over-24h plays (anomaly inclusion)",
             count_spec, True, False, False),
        ]
        for label, spec, include_over24, exclude_crossfade, known_only in sensitivity_specs:
            selected = filter_plays(
                plays, mode="AUTO_OFF",
                exclude_over24h=not include_over24,
                exclude_crossfade=exclude_crossfade,
                exclude_structural=gate.structural_gate_pass,
                exclude_unknown_genre=known_only,
            )
            sensitivity_results[label] = pooled_estimate(selected, spec, label)

    if gate.blocked:
        inference_status = (
            "BLOCKED — structural provenance gate failed; pooled/sensitivity "
            "tables below are exploratory only, not confirmatory"
        )
    elif not analysis_coverage_pass:
        inference_status = (
            "DOWNGRADED — outcome-blind cell-coverage gate failed; confirmatory "
            "tier downgraded to descriptive/exploratory"
        )
    elif not missingness_reliable:
        inference_status = (
            "ENABLED WITH MISSINGNESS FLAG — known-only sensitivity unreliable; "
            "confirmatory flags still require replication rules"
        )
    else:
        inference_status = (
            "ENABLED — gates passed; confirmatory flags require replication rules"
        )
    data = {
        "gate": gate,
        "inference_status": inference_status,
        "mode_counts": mode_counts,
        "eligibility": _eligibility_stats(plays),
        "partition_counts": part_counts,
        "panel_primary": panel_primary,
        "panel_expanded": panel_expanded,
        "panel_overlap": tuple(g for g in panel_primary if g in panel_expanded),
        "coverage": {
            "total": coverage_total,
            "passing": coverage_passing,
            "failures": coverage_failures,
        },
        "missingness": {
            "by_mode_bin": missingness_by_mode_bin,
            "flagged_cells": flagged_cells,
            "flagged_month_bins": flagged_month_bins,
            "reliable": missingness_reliable,
            "unreliable_bins": unreliable_bins,
            "supported_bins": len(unknown_supported),
        },
        "pooled_auto_off": pooled_auto_off,
        "pooled_results": pooled_results,
        "chronological": chrono,
        "sensitivity_results": sensitivity_results,
    }
    report = _render_report(data)
    output_path = Path(output)
    private_io.write_text_atomic(output_path, report)

    # Return aggregate-only console summary (no private genre names/labels).
    summary_status = (
        "blocked" if gate.blocked
        else "downgraded" if not analysis_coverage_pass
        else "flagged" if not missingness_reliable
        else "enabled"
    )
    return {
        "status": summary_status,
        "events": gate.events_count,
        "event_ms": gate.events_ms,
        "plays": gate.plays_count,
        "plays_ms": gate.plays_ms,
        "interface_pass": gate.interface_pass,
        "structural_gate_pass": gate.structural_gate_pass,
        "item_type_missing_events": gate.item_type_missing_events,
        "mode_counts": mode_counts,
        "pooled_runs": len(pooled_results),
        "sensitivity_runs": len(sensitivity_results),
        "family_size": pooled_auto_off.family_size,
        "weeks": pooled_auto_off.week_count,
        "months": len(pooled_auto_off.months),
        "coverage_pass": coverage_passing,
        "coverage_total": coverage_total,
        "missingness_reliable": missingness_reliable,
        "output": str(output_path),
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Private local diurnal genre-composition inference report."
    )
    parser.add_argument("--input", default="temp", help="local export root")
    parser.add_argument(
        "--output", default="analysis/local/inference.md",
        help="private ignored Markdown report path",
    )
    parser.add_argument("--bootstrap", type=int, default=DEFAULT_BOOTSTRAP)
    parser.add_argument("--block-length", type=int, default=DEFAULT_BLOCK_LENGTH)
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    parser.add_argument("--no-sensitivities", action="store_true")
    args = parser.parse_args(argv)
    summary = analyze(
        args.input,
        args.output,
        bootstrap_replicates=args.bootstrap,
        block_length=args.block_length,
        seed=args.seed,
        run_sensitivities=not args.no_sensitivities,
    )
    print(
        "inference_status={status} events={events} event_ms={event_ms} "
        "plays={plays} plays_ms={plays_ms} interface_pass={interface_pass} "
        "structural_gate_pass={structural_gate_pass} "
        "item_type_missing_events={item_type_missing_events} "
        "coverage_pass={coverage_pass}/{coverage_total} "
        "missingness_reliable={missingness_reliable} "
        "family_size={family_size} weeks={weeks} months={months} "
        "pooled_runs={pooled_runs} sensitivity_runs={sensitivity_runs}".format(
            **summary
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
