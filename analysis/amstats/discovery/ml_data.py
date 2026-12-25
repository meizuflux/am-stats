"""Eligible ML listening dataset derived from the validated event table.

All statistics describe observed local export records only.  Event duration
conservation is checked before any play-level filtering, and no library
membership, preference, or intent inference is made.

Selection rules (fixed before inspecting real outcomes):
* source rows come from ``events.load_events`` (validated AUDIO PLAY_END
  segments) and are reconstructed with ``sessions.reconstruct`` defaults
  (30 min session gap, 30 s stitch, pause/scrub/suspension continuation only);
* conservation is validated before filtering: every source segment row must
  appear exactly once in the reconstructed plays with identical duration;
* one ``Listen`` represents one reconstructed play, ordered chronologically;
* eligibility requires a known track across all segments (missing track keys
  are never guessed), no structural Item Type
  (AGGREGATE_NON_CATALOG_PLAY_TIME, STREAM, TIMED_METADATA_PING) in any
  segment, no segment or whole-play duration over 24 h, and total recorded
  play duration >= 30 s;
* current library membership is not consulted, because historical listening
  may reference tracks later removed or edited.

Private raw rows, track keys, and labels are never printed by this module.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path
from typing import Any, Iterable

_THIS_DIR = Path(__file__).resolve().parents[2]
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from amstats.storage import event_cache  # noqa: E402
from amstats.ingestion import events as events_module  # noqa: E402
from amstats.metrics import sessions  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402

DAY_MS = 86_400_000
SUBSTANTIAL_PLAY_MS = 30_000
STRUCTURAL_ITEM_TYPES = frozenset(
    {"AGGREGATE_NON_CATALOG_PLAY_TIME", "STREAM", "TIMED_METADATA_PING"}
)


class DatasetError(Exception):
    """Expected, privacy-safe dataset validation error."""


def _item_type(segment: Any) -> str:
    value = getattr(segment, "item_type", None)
    return value.strip().upper() if isinstance(value, str) else ""


def _validate_conservation(source: list[Any], plays: list[Any]) -> dict[str, int]:
    """Verify reconstruction preserves every source row and duration once."""
    source_rows = sorted(int(event.row) for event in source)
    consumed_rows = sorted(
        int(segment.row) for play in plays for segment in play.segments
    )
    if source_rows != consumed_rows:
        raise DatasetError("Reconstruction did not preserve source segment rows")
    if len(set(consumed_rows)) != len(consumed_rows):
        raise DatasetError("Reconstruction duplicated a source segment row")
    source_ms = sum(int(event.duration_ms) for event in source)
    play_ms = sum(
        int(segment.duration_ms)
        for play in plays
        for segment in play.segments
    )
    if source_ms != play_ms:
        raise DatasetError("Reconstruction did not conserve recorded duration")
    expected_order = sorted(
        (int(play.segments[0].start_ms), int(play.segments[0].row))
        for play in plays
    )
    actual_order = [
        (int(play.segments[0].start_ms), int(play.segments[0].row))
        for play in plays
    ]
    if actual_order != expected_order:
        raise DatasetError("Reconstructed plays are not chronologically ordered")
    return {
        "segments": len(source_rows),
        "segment_ms": source_ms,
        "plays": len(plays),
        "play_ms": play_ms,
    }


def _play_to_listen(play: Any) -> Listen | None:
    segments = tuple(play.segments)
    if not segments:
        return None
    duration_ms = sum(int(segment.duration_ms) for segment in segments)
    start_ms = int(segments[0].start_ms)
    end_ms = max(int(seg.start_ms) + int(seg.duration_ms) for seg in segments)
    return Listen(
        track=str(segments[0].track),
        session=int(play.session_id),
        start_ms=start_ms,
        end_ms=end_ms,
        duration_ms=duration_ms,
        autoplay=segments[0].autoplay,
        shuffle=segments[0].shuffle,
    )


def load_with_source(
    root: Path,
    *,
    use_cache: bool = True,
    refresh_cache: bool = False,
    cache_path: str | os.PathLike[str] | None = None,
) -> tuple[list[Listen], list[int], dict[str, Any]]:
    """Load eligible listens, source activity timestamps, and diagnostics.

    Source activity timestamps are the start and end milliseconds of every
    validated event segment and are used only for export-coverage accounting.
    Only the exact unfiltered ``events.Event`` records may be cached; session
    reconstruction, eligibility filtering, and any ML fitting happen fresh on
    every call.
    """
    root_path = Path(root)
    source = event_cache.load_events(
        root_path,
        cache_path=cache_path,
        use_cache=use_cache,
        refresh=refresh_cache,
    )
    plays = sessions.reconstruct(source)
    conservation = _validate_conservation(source, plays)

    counts: dict[str, int] = {
        "source_segments": len(source),
        "source_ms": sum(int(event.duration_ms) for event in source),
        "reconstructed_plays": len(plays),
        "reconstructed_ms": sum(
            int(seg.duration_ms) for play in plays for seg in play.segments
        ),
        "excluded_unknown_track": 0,
        "excluded_structural_item_type": 0,
        "excluded_over_24h": 0,
        "excluded_under_30s": 0,
        "eligible_listens": 0,
        "eligible_ms": 0,
    }

    eligible: list[Listen] = []
    for play in plays:
        segments = tuple(play.segments)
        if not segments:
            counts["excluded_unknown_track"] += 1
            continue
        tracks = {seg.track for seg in segments}
        if None in tracks or len(tracks) != 1:
            counts["excluded_unknown_track"] += 1
            continue
        if any(_item_type(seg) in STRUCTURAL_ITEM_TYPES for seg in segments):
            counts["excluded_structural_item_type"] += 1
            continue
        duration_ms = sum(int(seg.duration_ms) for seg in segments)
        if duration_ms > DAY_MS or any(
            int(seg.duration_ms) > DAY_MS for seg in segments
        ):
            counts["excluded_over_24h"] += 1
            continue
        if duration_ms < SUBSTANTIAL_PLAY_MS:
            counts["excluded_under_30s"] += 1
            continue
        listen = _play_to_listen(play)
        assert listen is not None
        eligible.append(listen)
        counts["eligible_listens"] += 1
        counts["eligible_ms"] += duration_ms

    eligible = sorted(
        eligible,
        key=lambda item: (item.start_ms, item.end_ms, item.session, item.track),
    )
    counts["eligible_tracks"] = len({item.track for item in eligible})
    if eligible:
        counts["eligible_start_ms"] = eligible[0].start_ms
        counts["eligible_end_ms"] = max(item.end_ms for item in eligible)

    source_times = sorted(
        {
            int(value)
            for event in source
            for value in (event.start_ms, event.start_ms + event.duration_ms)
        }
    )
    diagnostics = {
        "conservation": conservation,
        "selection": counts,
        "notes": selection_notes(),
    }
    return eligible, source_times, diagnostics


def load(
    root: Path,
    *,
    use_cache: bool = True,
    refresh_cache: bool = False,
    cache_path: str | os.PathLike[str] | None = None,
) -> list[Listen]:
    """Return eligible reconstructed listens sorted chronologically."""
    listens, _source_times, _diagnostics = load_with_source(
        Path(root),
        use_cache=use_cache,
        refresh_cache=refresh_cache,
        cache_path=cache_path,
    )
    return listens


def selection_notes() -> list[str]:
    """Human-readable fixed selection contract for reports."""
    return [
        "Source is events.load_events: validated AUDIO PLAY_END segments with positive integer recorded duration.",
        "Plays are reconstructed with sessions.reconstruct defaults: 30 min session gap, 30 s stitch, pause/scrub/suspension continuation only.",
        "Conservation is validated before filtering: every source segment row appears exactly once with identical duration and plays are chronologically ordered.",
        "One Listen is one reconstructed play; duration_ms is the sum of recorded segment durations and end_ms is the latest segment end.",
        "Eligibility requires known non-null track across all segments, no structural Item Type (AGGREGATE_NON_CATALOG_PLAY_TIME, STREAM, TIMED_METADATA_PING), no segment or play over 24 h, and total play duration >= 30,000 ms.",
        "No library membership, preference, skip, or intent filtering is applied; unknown shuffle/autoplay flags remain None.",
    ]
