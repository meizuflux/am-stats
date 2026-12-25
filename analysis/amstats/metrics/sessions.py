"""Conservative segment stitching and session reconstruction.

This module consumes event objects by duck typing (see ``events.Event``) and
never assumes any particular concrete Event class.  It only reconstructs
observed segment/play/session geometry; it does not infer intent, preference,
or causal listening behaviour.

Conservative rules
------------------
* A segment may extend an existing play only when the previous segment ended
  for an interruption-like reason (pause, scrub, or suspension), both segments
  share a known track and a known device, and their context/shuffle/autoplay
  flags are equal.  Missing track/device never stitches.
* Repeats after natural completion, skips, exits, errors or unknown reasons
  never stitch.  Crossfade-marked, overlapping, non-positive, and >24 h
  segments never stitch under the default definition.
* Stitching is limited to a non-negative gap no larger than ``stitch_seconds``
  (``stitch_seconds == 0`` disables stitching entirely).
* Plays become a new session when the inactivity gap reaches
  ``gap_minutes``, or when device/context/shuffle/autoplay changes.

All input rows and recorded durations are retained exactly once in output.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parents[2]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.storage import private_io
from dataclasses import dataclass
from pathlib import Path
import sys
from typing import Any, Iterable, Sequence

DAY_MS = 86_400_000


@dataclass(frozen=True)
class Play:
    """One reconstructed play, made of one or more source segments."""

    segments: tuple[Any, ...]
    session_id: int


def _reason_tokens(reason: Any) -> tuple[str, ...]:
    if not isinstance(reason, str):
        return ()
    text = reason.strip().upper()
    for ch in "-/.,;:()[]":
        text = text.replace(ch, "_")
    return tuple(tok for tok in text.replace(" ", "_").split("_") if tok)


def _reason_category(reason: Any) -> str:
    tokens = _reason_tokens(reason)
    for token in tokens:
        if token.startswith(("PAUSE", "SCRUB", "SUSPEND")):
            return "scrub" if token.startswith("SCRUB") else (
                "pause" if token.startswith("PAUSE") else "suspension"
            )
    return "other"


def _is_continuation(reason: Any, allow_scrub: bool = True) -> bool:
    category = _reason_category(reason)
    if category in ("pause", "suspension"):
        return True
    return category == "scrub" and allow_scrub


def _validate_params(gap_minutes: float, stitch_seconds: float) -> tuple[int, int]:
    if isinstance(gap_minutes, bool) or not isinstance(gap_minutes, (int, float)):
        raise ValueError("gap_minutes must be a non-negative finite number")
    if gap_minutes != gap_minutes or gap_minutes in (float("inf"), float("-inf")):
        raise ValueError("gap_minutes must be a non-negative finite number")
    if gap_minutes < 0:
        raise ValueError("gap_minutes must be non-negative")
    if isinstance(stitch_seconds, bool) or not isinstance(
        stitch_seconds, (int, float)
    ):
        raise ValueError("stitch_seconds must be a non-negative finite number")
    if stitch_seconds != stitch_seconds or stitch_seconds in (
        float("inf"),
        float("-inf"),
    ):
        raise ValueError("stitch_seconds must be a non-negative finite number")
    if stitch_seconds < 0:
        raise ValueError("stitch_seconds must be non-negative")
    gap_ms = int(round(gap_minutes * 60_000))
    stitch_ms = int(round(stitch_seconds * 1_000))
    return gap_ms, stitch_ms


def _sort_events(events: Iterable[Any]) -> list[Any]:
    return sorted(events, key=lambda event: (event.start_ms, event.row))


def _segment_end_ms(event: Any) -> int:
    return event.start_ms + event.duration_ms


def _can_stitch(
    prev: Any,
    nxt: Any,
    stitch_ms: int,
    *,
    allow_crossfade: bool,
    allow_scrub: bool,
    allow_gt24h: bool,
) -> bool:
    if stitch_ms <= 0:
        return False
    # Known track and known device are mandatory; missing keys never merge.
    if prev.track is None or nxt.track is None or prev.track != nxt.track:
        return False
    if prev.device is None or nxt.device is None or prev.device != nxt.device:
        return False
    # Exact equality (including both missing) only; one missing is incompatible.
    if prev.context != nxt.context:
        return False
    if prev.shuffle != nxt.shuffle or prev.autoplay != nxt.autoplay:
        return False
    if not _is_continuation(prev.end_reason, allow_scrub=allow_scrub):
        return False
    if not allow_crossfade and (bool(prev.crossfade) or bool(nxt.crossfade)):
        return False
    if prev.duration_ms <= 0 or nxt.duration_ms <= 0:
        return False
    if not allow_gt24h and (
        prev.duration_ms > DAY_MS or nxt.duration_ms > DAY_MS
    ):
        return False
    gap_ms = nxt.start_ms - _segment_end_ms(prev)
    # Negative gap is an overlap; conservative rule never stitches overlaps.
    if gap_ms < 0 or gap_ms > stitch_ms:
        return False
    return True


def _reconstruct_sorted(
    sorted_events: Sequence[Any],
    gap_ms: int,
    stitch_ms: int,
    *,
    allow_crossfade: bool = False,
    allow_scrub: bool = True,
    allow_gt24h: bool = False,
) -> list[Play]:
    raw_plays: list[list[Any]] = []
    for event in sorted_events:
        if raw_plays:
            current = raw_plays[-1]
            if _can_stitch(
                current[-1],
                event,
                stitch_ms,
                allow_crossfade=allow_crossfade,
                allow_scrub=allow_scrub,
                allow_gt24h=allow_gt24h,
            ):
                current.append(event)
                continue
        raw_plays.append([event])

    plays: list[Play] = []
    session_id = 0
    prev_last: Any | None = None
    prev_key: tuple[Any, ...] | None = None
    for segments in raw_plays:
        first = segments[0]
        last = segments[-1]
        key = (first.device, first.context, first.shuffle, first.autoplay)
        if prev_last is None or key != prev_key:
            session_id += 1
        else:
            inactivity_ms = first.start_ms - _segment_end_ms(prev_last)
            if inactivity_ms >= gap_ms:
                session_id += 1
        plays.append(Play(segments=tuple(segments), session_id=session_id))
        prev_last = last
        prev_key = key
    return plays


def reconstruct(
    events: Iterable[Any],
    gap_minutes: float = 30,
    stitch_seconds: float = 30,
    *,
    allow_crossfade: bool = False,
    allow_scrub: bool = True,
    allow_gt24h: bool = False,
) -> list[Play]:
    """Reconstruct conservative plays and sessions from duck-typed events.

    ``gap_minutes`` is the session inactivity threshold and ``stitch_seconds``
    is the maximum interruption gap eligible for stitching.  Output plays are
    ordered by first segment ``(start_ms, row)``; session ids start at 1 and
    increase monotonically so they are unique within a run.
    """

    gap_ms, stitch_ms = _validate_params(gap_minutes, stitch_seconds)
    ordered = _sort_events(events)
    return _reconstruct_sorted(
        ordered,
        gap_ms,
        stitch_ms,
        allow_crossfade=allow_crossfade,
        allow_scrub=allow_scrub,
        allow_gt24h=allow_gt24h,
    )


def _summary(events: Sequence[Any], plays: Sequence[Play]) -> dict[str, Any]:
    segments = [segment for play in plays for segment in play.segments]
    input_rows = sorted(event.row for event in events)
    output_rows = sorted(segment.row for segment in segments)
    input_ms = sum(event.duration_ms for event in events)
    output_ms = sum(segment.duration_ms for segment in segments)
    sessions = {play.session_id for play in plays}
    return {
        "events": len(events),
        "plays": len(plays),
        "sessions": len(sessions),
        "segment_rows": len(segments),
        "total_duration_ms": output_ms,
        "stitched_plays": sum(1 for play in plays if len(play.segments) > 1),
        "stitched_merges": sum(len(play.segments) - 1 for play in plays),
        "max_segments_in_play": max(
            (len(play.segments) for play in plays), default=0
        ),
        "plays_with_crossfade": sum(
            1 for play in plays if any(bool(s.crossfade) for s in play.segments)
        ),
        "plays_over_24h": sum(
            1
            for play in plays
            if any(s.duration_ms > DAY_MS for s in play.segments)
        ),
        "rows_conserved": input_rows == output_rows,
        "duration_conserved": input_ms == output_ms,
        "rows_delta": len(segments) - len(events),
        "duration_delta_ms": output_ms - input_ms,
    }


def build_diagnostics(events: Iterable[Any]) -> dict[str, Any]:
    """Return deterministic aggregate diagnostics for the default definitions."""

    ordered = _sort_events(events)
    input_ms = sum(event.duration_ms for event in ordered)
    over24 = [event for event in ordered if event.duration_ms > DAY_MS]
    remaining = [event for event in ordered if event.duration_ms <= DAY_MS]
    consecutive_overlaps = sum(
        1
        for prev, nxt in zip(ordered, ordered[1:])
        if nxt.start_ms < _segment_end_ms(prev)
    )

    primary_plays = reconstruct(ordered, gap_minutes=30, stitch_seconds=30)
    primary = _summary(ordered, primary_plays)

    merged_reasons = {"pause": 0, "scrub": 0, "suspension": 0}
    for play in primary_plays:
        for prev, _nxt in zip(play.segments, play.segments[1:]):
            category = _reason_category(prev.end_reason)
            if category in merged_reasons:
                merged_reasons[category] += 1

    window_rows: list[dict[str, Any]] = []
    for minutes in (15, 30, 60):
        plays = reconstruct(ordered, gap_minutes=minutes, stitch_seconds=30)
        row = _summary(ordered, plays)
        row["gap_minutes"] = minutes
        window_rows.append(row)

    stitch_rows: list[dict[str, Any]] = []
    for seconds in (0, 30):
        plays = reconstruct(ordered, gap_minutes=30, stitch_seconds=seconds)
        row = _summary(ordered, plays)
        row["stitch_seconds"] = seconds
        stitch_rows.append(row)

    crossfade_plays = reconstruct(
        ordered, gap_minutes=30, stitch_seconds=30, allow_crossfade=True
    )
    crossfade_allowed = _summary(ordered, crossfade_plays)

    scrub_plays = reconstruct(
        ordered, gap_minutes=30, stitch_seconds=30, allow_scrub=False
    )
    scrub_disallowed = _summary(ordered, scrub_plays)

    gt24_plays = reconstruct(
        ordered, gap_minutes=30, stitch_seconds=30, allow_gt24h=True
    )
    gt24_allowed = _summary(ordered, gt24_plays)

    remaining_plays = reconstruct(remaining, gap_minutes=30, stitch_seconds=30)
    remaining_summary = _summary(remaining, remaining_plays)

    return {
        "input": {
            "events": len(ordered),
            "total_duration_ms": input_ms,
            "missing_track_events": sum(1 for e in ordered if e.track is None),
            "missing_device_events": sum(1 for e in ordered if e.device is None),
            "missing_context_events": sum(
                1 for e in ordered if e.context is None
            ),
            "crossfade_events": sum(
                1 for e in ordered if bool(e.crossfade)
            ),
            "over_24h_events": len(over24),
            "over_24h_ms": sum(e.duration_ms for e in over24),
            "nonpositive_duration_events": sum(
                1 for e in ordered if e.duration_ms <= 0
            ),
            "consecutive_overlap_pairs": consecutive_overlaps,
        },
        "primary": primary,
        "merged_reason_counts": merged_reasons,
        "session_windows": window_rows,
        "stitching": stitch_rows,
        "sensitivity": {
            "allow_crossfade": crossfade_allowed,
            "disallow_scrub_stitch": scrub_disallowed,
            "allow_over_24h_stitch": gt24_allowed,
            "excluding_over_24h": remaining_summary,
            "crossfade_blocked_merges": crossfade_allowed["stitched_merges"]
            - primary["stitched_merges"],
            "scrub_dependent_merges": primary["stitched_merges"]
            - scrub_disallowed["stitched_merges"],
            "over_24h_blocked_merges": gt24_allowed["stitched_merges"]
            - primary["stitched_merges"],
            "over_24h_excluded_events": len(ordered) - len(remaining),
            "over_24h_excluded_ms": input_ms - remaining_summary["total_duration_ms"],
            "over_24h_session_delta": primary["sessions"]
            - remaining_summary["sessions"],
            "over_24h_play_delta": primary["plays"] - remaining_summary["plays"],
        },
    }


def _yes(value: bool) -> str:
    return "yes" if value else "no"


def render_report(diag: dict[str, Any]) -> str:
    """Render aggregate-only, deterministic Markdown (no personal metadata)."""

    inp = diag["input"]
    primary = diag["primary"]
    sens = diag["sensitivity"]
    lines = [
        "# Session and play reconstruction diagnostics (read-only)",
        "",
        "Aggregate-only report. Generated privately under `analysis/local/` "
        "from local events; contains no track, artist, genre, device, or "
        "context values. This is descriptive segment reconstruction, not "
        "evidence of intent or causal behaviour.",
        "",
        "## Input",
        "",
        f"- Events (rows): **{inp['events']}**; recorded duration: "
        f"**{inp['total_duration_ms']} ms**.",
        f"- Missing track: **{inp['missing_track_events']}**; missing device: "
        f"**{inp['missing_device_events']}**; missing context: "
        f"**{inp['missing_context_events']}**.",
        f"- Crossfade-marked events: **{inp['crossfade_events']}**.",
        f"- Over-24 h events: **{inp['over_24h_events']}** "
        f"(**{inp['over_24h_ms']} ms**); non-positive duration events: "
        f"**{inp['nonpositive_duration_events']}**.",
        f"- Consecutive overlapping event pairs: "
        f"**{inp['consecutive_overlap_pairs']}**.",
        "",
        "## Primary definition (30 min session gap, 30 s stitch)",
        "",
        f"- Plays: **{primary['plays']}**; sessions: "
        f"**{primary['sessions']}**; segments: "
        f"**{primary['segment_rows']}**; total duration: "
        f"**{primary['total_duration_ms']} ms**.",
        f"- Stitched plays (2+ segments): **{primary['stitched_plays']}**; "
        f"merges: **{primary['stitched_merges']}**; max segments in a play: "
        f"**{primary['max_segments_in_play']}**.",
        f"- Merges by previous end reason: pause "
        f"**{diag['merged_reason_counts']['pause']}**, scrub "
        f"**{diag['merged_reason_counts']['scrub']}**, suspension "
        f"**{diag['merged_reason_counts']['suspension']}**.",
        f"- Exact row conservation: **{_yes(primary['rows_conserved'])}** "
        f"(delta {primary['rows_delta']}); exact duration conservation: "
        f"**{_yes(primary['duration_conserved'])}** "
        f"(delta {primary['duration_delta_ms']} ms).",
        "",
        "## Session window sensitivity",
        "",
        "| gap min | plays | sessions | segments | rows conserved | "
        "time conserved |",
        "|---:|---:|---:|---:|---|---|",
    ]
    for row in diag["session_windows"]:
        lines.append(
            f"| {row['gap_minutes']} | {row['plays']} | {row['sessions']} | "
            f"{row['segment_rows']} | {_yes(row['rows_conserved'])} | "
            f"{_yes(row['duration_conserved'])} |"
        )
    lines.extend(
        [
            "",
            "## Stitching sensitivity",
            "",
            "| stitch s | plays | sessions | stitched plays | merges | "
            "rows conserved | time conserved |",
            "|---:|---:|---:|---:|---:|---|---|",
        ]
    )
    for row in diag["stitching"]:
        lines.append(
            f"| {row['stitch_seconds']} | {row['plays']} | {row['sessions']} | "
            f"{row['stitched_plays']} | {row['stitched_merges']} | "
            f"{_yes(row['rows_conserved'])} | "
            f"{_yes(row['duration_conserved'])} |"
        )
    lines.extend(
        [
            "",
            "## Scrub, crossfade, and >24 h effects",
            "",
            f"- Primary crossfade-containing plays: "
            f"**{primary['plays_with_crossfade']}**; if crossfade stitching "
            f"were allowed: **{sens['allow_crossfade']['plays']}** plays, "
            f"**{sens['allow_crossfade']['stitched_merges']}** merges "
            f"(blocked by default: **{sens['crossfade_blocked_merges']}**).",
            f"- If scrub interruptions were not stitchable: "
            f"**{sens['disallow_scrub_stitch']['plays']}** plays, "
            f"**{sens['disallow_scrub_stitch']['stitched_merges']}** merges "
            f"(scrub-dependent merges: **{sens['scrub_dependent_merges']}**).",
            f"- Primary plays containing >24 h segments: "
            f"**{primary['plays_over_24h']}**; if >24 h stitching were "
            f"allowed: **{sens['allow_over_24h_stitch']['plays']}** plays, "
            f"**{sens['allow_over_24h_stitch']['stitched_merges']}** merges "
            f"(blocked by default: **{sens['over_24h_blocked_merges']}**).",
            f"- Excluding >24 h rows from reconstruction removes "
            f"**{sens['over_24h_excluded_events']}** events / "
            f"**{sens['over_24h_excluded_ms']} ms** and yields "
            f"**{sens['excluding_over_24h']['plays']}** plays and "
            f"**{sens['excluding_over_24h']['sessions']}** sessions "
            f"(primary minus excluded: plays "
            f"**{sens['over_24h_play_delta']}**, sessions "
            f"**{sens['over_24h_session_delta']}**); remaining rows/time "
            f"conserved: "
            f"**{_yes(sens['excluding_over_24h']['rows_conserved'])}** / "
            f"**{_yes(sens['excluding_over_24h']['duration_conserved'])}**.",
            "",
            "Sensitivity variants conserve all input rows and recorded "
            "durations except the explicitly labelled >24 h exclusion subset.",
            "",
        ]
    )
    return "\n".join(lines)


def _atomic_write(path: Path, text: str) -> None:
    private_io.write_text_atomic(path, text)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Conservative play/session reconstruction diagnostics (aggregate-only)."
    )
    parser.add_argument(
        "--input",
        default="temp",
        help="extracted export root (default: temp)",
    )
    parser.add_argument(
        "--output",
        default=str(Path(__file__).resolve().parents[2] / "local" / "sessions.md"),
        help="private aggregate report path (default: analysis/local/sessions.md)",
    )
    args = parser.parse_args(argv)

    import importlib

    try:
        events_module = importlib.import_module("amstats.ingestion.events")
    except ImportError as exc:
        print(
            f"Unable to import analysis/events.py: {exc}", file=sys.stderr
        )
        return 1

    try:
        loaded = events_module.load_events(Path(args.input))
    except Exception as exc:  # safe aggregate error only; no personal rows
        print(f"Failed to load events: {type(exc).__name__}", file=sys.stderr)
        return 1

    diag = build_diagnostics(loaded)
    report = render_report(diag)
    try:
        _atomic_write(Path(args.output), report)
    except OSError as exc:
        print(f"Failed to write report: {type(exc).__name__}", file=sys.stderr)
        return 1

    inp = diag["input"]
    primary = diag["primary"]
    print(
        f"events={inp['events']} duration_ms={inp['total_duration_ms']} "
        f"plays={primary['plays']} sessions={primary['sessions']} "
        f"merges={primary['stitched_merges']} "
        f"rows_conserved={primary['rows_conserved']} "
        f"duration_conserved={primary['duration_conserved']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
