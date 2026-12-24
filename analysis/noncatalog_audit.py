#!/usr/bin/env python3
"""Independent forensic audit of AGGREGATE_NON_CATALOG_PLAY_TIME segments.

Targets positive integer AUDIO PLAY_END rows with
Item Type == AGGREGATE_NON_CATALOG_PLAY_TIME (3,155 rows / 633,285,086 ms in
the local export) and compares Media Duration In Milliseconds against
Track Duration across ALL Library Tracks, weighted by Play Duration Milliseconds.

Read-only, offline, standard library only. Never modifies shared pipeline files
or raw exports. Stdout prints aggregate statistics ONLY (never personal names,
track/album titles, device names, IPs, or raw identifiers). Private drilldowns
are written solely under ignored analysis/local/noncatalog-audit/.
"""

from __future__ import annotations

import argparse
import bisect
import csv
import datetime as dt
import hashlib
import json
import os
import statistics
import sys
import tempfile
import zipfile
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

import dashboard  # noqa: E402
import library  # noqa: E402

TARGET_ITEM_TYPE = "AGGREGATE_NON_CATALOG_PLAY_TIME"
DEFAULT_INPUT = "temp"
DEFAULT_OUT_DIR = "analysis/local/noncatalog-audit"
HOUR_MS = 3_600_000
MINUTE_MS = 60_000

TOLERANCES_MS = (0, 1, 5, 10, 50, 100, 250, 500, 1000, 2000)
NEG_CONTROL_SHIFTS_MS = (7333, -7333, 13777, -13777, 29123)


class NonCatalogAuditError(Exception):
    """Expected, privacy-safe error."""


@dataclass
class NonCatRow:
    idx: int
    play_ms: int
    media_ms: int | None
    media_cat: str
    start_pos_ms: int | None
    end_pos_ms: int | None
    start_utc: dt.datetime | None
    end_utc: dt.datetime | None
    local_dt: dt.datetime | None
    utc_offset_s: int | None
    end_reason: str
    device_bucket: str
    device_os: str
    device_type: str
    app_name: str
    app_version: str
    source_type: str
    container_type: str
    offline: str
    autoplay: str
    shuffle: str
    ownership_type: str
    exact_lib_class: str
    exact_lib_count: int
    exact_lib_proxy: str
    exact_lib_ext: str
    has_nonempty_song: bool
    has_nonempty_album: bool


def _pct(part: int | float, whole: int | float, digits: int = 2) -> float:
    return round(100.0 * part / whole, digits) if whole else 0.0


def _hours(ms: int) -> float:
    return round(ms / HOUR_MS, 4)


def _parse_utc(raw: str | None) -> dt.datetime | None:
    text = (raw or "").strip()
    if not text:
        return None
    norm = text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
    try:
        parsed = dt.datetime.fromisoformat(norm)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(dt.timezone.utc)


def _parse_int_allow_zero(raw: str | None) -> int | None:
    text = (raw or "").strip()
    if not text:
        return None
    try:
        val = int(text)
    except ValueError:
        try:
            fval = float(text)
        except ValueError:
            return None
        if fval != int(fval):
            return None
        val = int(fval)
    return val


def _nearest_rank(sorted_vals: list[int], permille: int) -> int | None:
    if not sorted_vals:
        return None
    rank = max(1, (permille * len(sorted_vals) + 999) // 1000)
    return sorted_vals[min(rank, len(sorted_vals)) - 1]


def _quantiles(values: list[int]) -> dict[str, Any]:
    if not values:
        return {"count": 0}
    s = sorted(values)
    return {
        "count": len(s),
        "min_ms": s[0],
        "p10_ms": _nearest_rank(s, 100),
        "p25_ms": _nearest_rank(s, 250),
        "median_ms": statistics.median(s),
        "p75_ms": _nearest_rank(s, 750),
        "p90_ms": _nearest_rank(s, 900),
        "p95_ms": _nearest_rank(s, 950),
        "p99_ms": _nearest_rank(s, 990),
        "max_ms": s[-1],
        "mean_ms": round(sum(s) / len(s), 2),
        "sum_ms": sum(s),
    }


def _dur_bucket(ms: int | None) -> str:
    if ms is None or ms <= 0:
        return "missing_or_nonpos"
    if ms < 10_000:
        return "<10s"
    if ms < 60_000:
        return "10s-1m"
    if ms < 300_000:
        return "1m-5m"
    if ms < 600_000:
        return "5m-10m"
    if ms < 1_800_000:
        return "10m-30m"
    if ms < 3_600_000:
        return "30m-1h"
    if ms < 7_200_000:
        return "1h-2h"
    if ms < 86_400_000:
        return "2h-24h"
    return ">=24h"


def _ratio_bucket(play_ms: int, media_ms: int | None) -> str:
    if media_ms is None or media_ms <= 0:
        return "media_missing"
    r = play_ms / media_ms
    if r < 0.25:
        return "<0.25"
    if r < 0.75:
        return "0.25-0.75"
    if r < 0.99:
        return "0.75-0.99"
    if r <= 1.01:
        return "0.99-1.01"
    if r <= 1.5:
        return "1.01-1.50"
    if r <= 3.0:
        return "1.50-3.00"
    return ">3.00"


def _has_within_tol(sorted_refs: list[int], target: int, tol_ms: int) -> bool:
    if not sorted_refs:
        return False
    pos = bisect.bisect_left(sorted_refs, target - tol_ms)
    return pos < len(sorted_refs) and sorted_refs[pos] <= target + tol_ms


def tolerance_sweep_with_neg_control(
    rows: list[NonCatRow],
    ref_durations: list[int],
    tolerances: tuple[int, ...] = TOLERANCES_MS,
    shifts: tuple[int, ...] = NEG_CONTROL_SHIFTS_MS,
) -> dict[str, dict[str, Any]]:
    """Measure duration match rate vs negative-control shifted durations."""
    sorted_refs = sorted(set(ref_durations))
    valid_rows = [r for r in rows if r.media_ms is not None and r.media_ms > 0]
    total_ev = len(valid_rows)
    total_ms = sum(r.play_ms for r in valid_rows)
    out: dict[str, dict[str, Any]] = {}
    for tol in tolerances:
        obs_ev = sum(1 for r in valid_rows if _has_within_tol(sorted_refs, r.media_ms, tol))  # type: ignore[arg-type]
        obs_ms = sum(r.play_ms for r in valid_rows if _has_within_tol(sorted_refs, r.media_ms, tol))  # type: ignore[arg-type]
        neg_ev_rates = []
        neg_ms_rates = []
        for shift in shifts:
            nev = sum(
                1
                for r in valid_rows
                if r.media_ms + shift > 0 and _has_within_tol(sorted_refs, r.media_ms + shift, tol)  # type: ignore[operator]
            )
            nms = sum(
                r.play_ms
                for r in valid_rows
                if r.media_ms + shift > 0 and _has_within_tol(sorted_refs, r.media_ms + shift, tol)  # type: ignore[operator]
            )
            neg_ev_rates.append(100.0 * nev / total_ev if total_ev else 0.0)
            neg_ms_rates.append(100.0 * nms / total_ms if total_ms else 0.0)
        mean_neg_ev = sum(neg_ev_rates) / len(neg_ev_rates) if neg_ev_rates else 0.0
        mean_neg_ms = sum(neg_ms_rates) / len(neg_ms_rates) if neg_ms_rates else 0.0
        obs_ev_pct = _pct(obs_ev, total_ev)
        obs_ms_pct = _pct(obs_ms, total_ms)
        out[str(tol)] = {
            "toleranceMs": tol,
            "observedEvents": obs_ev,
            "observedMs": obs_ms,
            "observedHours": _hours(obs_ms),
            "observedEventPct": obs_ev_pct,
            "observedMsPct": obs_ms_pct,
            "negControlMeanEventPct": round(mean_neg_ev, 2),
            "negControlMeanMsPct": round(mean_neg_ms, 2),
            "netLiftEventPct": round(obs_ev_pct - mean_neg_ev, 2),
            "netLiftMsPct": round(obs_ms_pct - mean_neg_ms, 2),
        }
    return out


def _load_json_zip(path: Path) -> Any:
    with zipfile.ZipFile(path) as archive:
        members = [
            item
            for item in archive.infolist()
            if not item.is_dir() and item.filename.lower().endswith(".json")
        ]
        members.sort(key=lambda item: (item.filename.startswith("__MACOSX"), -item.file_size))
        with archive.open(members[0]) as handle:
            return json.load(handle)


def _index_library_durations(tracks: list[dict[str, Any]]) -> tuple[dict[int, list[dict[str, Any]]], list[int], set[tuple[str, str]], set[str]]:
    by_dur: dict[int, list[dict[str, Any]]] = defaultdict(list)
    all_durs: list[int] = []
    ta_set: set[tuple[str, str]] = set()
    tid_set: set[str] = set()
    for t in tracks:
        tn = library.normalize_text(t.get("Title"))
        an = library.normalize_text(t.get("Album"))
        if tn and an:
            ta_set.add((tn, an))
        cid = library.canonical_id(t.get("Track Identifier"))
        if cid:
            tid_set.add(cid)
        dur_ms, _ = library.parse_duration_ms(t.get("Track Duration"))
        if dur_ms is None:
            continue
        all_durs.append(dur_ms)
        by_dur[dur_ms].append(t)
    return dict(by_dur), all_durs, ta_set, tid_set


def _classify_lib_match(
    media_ms: int | None, lib_by_dur: dict[int, list[dict[str, Any]]]
) -> tuple[str, int, str, str]:
    if media_ms is None or media_ms <= 0:
        return "media_missing", 0, "n/a", "n/a"
    matches = lib_by_dur.get(media_ms)
    if not matches:
        return "no_exact_match", 0, "n/a", "n/a"
    has_am_flags = [
        bool(library.canonical_id(t.get("Apple Music Track Identifier"))) for t in matches
    ]
    if all(not f for f in has_am_flags):
        proxy = "no_am_id_proxy"
    elif all(has_am_flags):
        proxy = "has_am_id"
    else:
        proxy = "mixed_am_id"
    exts = sorted({(library.clean_display(t.get("Audio File Extension")).lower() or "(blank)") for t in matches})
    ext_label = exts[0] if len(exts) == 1 else "mixed"
    if len(matches) == 1:
        return "exact_single_track", 1, proxy, ext_label
    return "exact_multi_track", len(matches), proxy, ext_label


def _load_library_activity_durations(
    path: Path, current_ta: set[tuple[str, str]], current_tids: set[str]
) -> tuple[list[int], list[int], int]:
    """Return (all_la_durs, absent_from_current_lib_durs, absent_track_records)."""
    if not path.is_file():
        return [], [], 0
    data = _load_json_zip(path)
    all_durs: list[int] = []
    absent_durs: list[int] = []
    absent_count = 0
    if not isinstance(data, list):
        return [], [], 0
    for rec in data:
        if not isinstance(rec, dict):
            continue
        ts = rec.get("Tracks")
        if not isinstance(ts, list):
            continue
        for t in ts:
            if not isinstance(t, dict):
                continue
            dur_ms, _ = library.parse_duration_ms(t.get("Track Duration"))
            if dur_ms is None:
                continue
            all_durs.append(dur_ms)
            tn = library.normalize_text(t.get("Title"))
            an = library.normalize_text(t.get("Album"))
            tid = library.canonical_id(t.get("Track Identifier"))
            in_curr = (bool(tid) and tid in current_tids) or (bool(tn and an) and (tn, an) in current_ta)
            if not in_curr:
                absent_durs.append(dur_ms)
                absent_count += 1
    return all_durs, absent_durs, absent_count


def _load_import_track_durations(path: Path) -> list[int]:
    if not path.is_file():
        return []
    data = _load_json_zip(path)
    out: list[int] = []
    if not isinstance(data, list):
        return []
    for t in data:
        if not isinstance(t, dict):
            continue
        dur_ms, _ = library.parse_duration_ms(t.get("Track Duration"))
        if dur_ms is not None:
            out.append(dur_ms)
    return out


def _check_running_total_patterns(rows: list[NonCatRow]) -> dict[str, Any]:
    """Test whether Media Duration behaves like a running total across time."""
    chrono = sorted(
        [r for r in rows if r.start_utc is not None and r.media_ms is not None and r.media_ms > 0],
        key=lambda r: (r.start_utc, r.idx),  # type: ignore[arg-type,return-value]
    )

    def analyze_seq(seq: list[NonCatRow]) -> dict[str, int]:
        pairs = 0
        inc_media = 0
        eq_media = 0
        dec_media = 0
        exact_run_sum = 0
        near_run_sum_1s = 0
        eq_play = 0
        near_play_1s = 0
        for i, cur in enumerate(seq):
            assert cur.media_ms is not None
            if cur.media_ms == cur.play_ms:
                eq_play += 1
            if abs(cur.media_ms - cur.play_ms) <= 1000:
                near_play_1s += 1
            if i == 0:
                continue
            prev = seq[i - 1]
            assert prev.media_ms is not None
            pairs += 1
            if cur.media_ms > prev.media_ms:
                inc_media += 1
            elif cur.media_ms == prev.media_ms:
                eq_media += 1
            else:
                dec_media += 1
            if cur.media_ms == prev.media_ms + cur.play_ms:
                exact_run_sum += 1
            if abs(cur.media_ms - (prev.media_ms + cur.play_ms)) <= 1000:
                near_run_sum_1s += 1
        return {
            "rows": len(seq),
            "consecutivePairs": pairs,
            "increasingMedia": inc_media,
            "equalMedia": eq_media,
            "decreasingMedia": dec_media,
            "exactRunningSum": exact_run_sum,
            "nearRunningSum1s": near_run_sum_1s,
            "mediaEqualsPlay": eq_play,
            "mediaNearPlay1s": near_play_1s,
        }

    # Global sequence
    global_res = analyze_seq(chrono)

    # Grouped by (device_bucket, local_date)
    by_dev_day: dict[tuple[str, str], list[NonCatRow]] = defaultdict(list)
    for r in chrono:
        d_key = r.local_dt.date().isoformat() if r.local_dt else r.start_utc.date().isoformat()  # type: ignore[union-attr]
        by_dev_day[(r.device_bucket, d_key)].append(r)

    dd_agg: Counter[str] = Counter()
    dd_media_gt_day_play = 0
    dd_media_eq_day_play = 0
    dd_groups = 0
    for grp in by_dev_day.values():
        dd_groups += 1
        st = analyze_seq(grp)
        dd_agg.update(st)
        day_play = sum(r.play_ms for r in grp)
        max_media = max(r.media_ms or 0 for r in grp)
        if max_media > day_play + 1000:
            dd_media_gt_day_play += 1
        elif abs(max_media - day_play) <= 1000:
            dd_media_eq_day_play += 1

    return {
        "globalSequence": global_res,
        "byDeviceAndDay": {
            "groups": dd_groups,
            **{k: dd_agg[k] for k in global_res},
            "groupsMaxMediaGtDayPlaySum": dd_media_gt_day_play,
            "groupsMaxMediaNearDayPlaySum1s": dd_media_eq_day_play,
        },
    }


def _check_position_and_wallclock(rows: list[NonCatRow]) -> dict[str, Any]:
    pos_counts: Counter[str] = Counter()
    pos_ms: Counter[str] = Counter()
    wall_counts: Counter[str] = Counter()
    wall_ms: Counter[str] = Counter()
    endpos_vs_media: Counter[str] = Counter()
    start_pos_zero = 0
    start_pos_pos = 0
    start_pos_missing = 0

    for r in rows:
        if r.start_pos_ms is None:
            start_pos_missing += 1
        elif r.start_pos_ms == 0:
            start_pos_zero += 1
        elif r.start_pos_ms > 0:
            start_pos_pos += 1

        if r.start_pos_ms is None or r.end_pos_ms is None:
            pk = "missing"
        else:
            delta = r.end_pos_ms - r.start_pos_ms
            if delta < 0:
                pk = "negative_pos_delta"
            elif abs(delta - r.play_ms) <= 1000:
                pk = "pos_delta_matches_play_1s"
            elif delta > r.play_ms + 1000:
                pk = "pos_delta_gt_play_1s"
            else:
                pk = "pos_delta_lt_play_1s"
        pos_counts[pk] += 1
        pos_ms[pk] += r.play_ms

        if r.end_pos_ms is None or r.media_ms is None or r.media_ms <= 0:
            endpos_vs_media["missing"] += 1
        elif abs(r.end_pos_ms - r.media_ms) <= 1000:
            endpos_vs_media["end_pos_near_media_1s"] += 1
        elif r.end_pos_ms > r.media_ms + 1000:
            endpos_vs_media["end_pos_gt_media_1s"] += 1
        else:
            endpos_vs_media["end_pos_lt_media_1s"] += 1

        if r.start_utc is None or r.end_utc is None:
            wk = "missing"
        else:
            wms = int(round((r.end_utc - r.start_utc).total_seconds() * 1000))
            if wms < 0:
                wk = "negative_wall"
            elif wms == 0:
                wk = "zero_wall"
            elif abs(wms - r.play_ms) <= 1000:
                wk = "wall_matches_play_1s"
            elif wms > r.play_ms + 1000:
                wk = "wall_gt_play_1s"
            else:
                wk = "wall_lt_play_1s"
        wall_counts[wk] += 1
        wall_ms[wk] += r.play_ms

    return {
        "startPos": {
            "zero": start_pos_zero,
            "positive": start_pos_pos,
            "missing": start_pos_missing,
        },
        "posDeltaVsPlay": {k: {"events": pos_counts[k], "ms": pos_ms[k], "hours": _hours(pos_ms[k])} for k in sorted(pos_counts)},
        "endPosVsMedia": dict(sorted(endpos_vs_media.items())),
        "wallClockVsPlay": {k: {"events": wall_counts[k], "ms": wall_ms[k], "hours": _hours(wall_ms[k])} for k in sorted(wall_counts)},
    }


def _check_timeline_overlaps(
    noncat_rows: list[NonCatRow],
    other_audio_intervals: list[tuple[dt.datetime, dt.datetime, str]],
) -> dict[str, Any]:
    """Measure overlap of non-catalog rows with catalog & sibling audio intervals."""
    other_sorted = sorted(other_audio_intervals, key=lambda x: x[0])
    other_starts = [x[0] for x in other_sorted]
    other_prefix_max_end: list[dt.datetime] = []
    running_max: dt.datetime | None = None
    for _s, e, _it in other_sorted:
        running_max = e if running_max is None or e > running_max else running_max
        other_prefix_max_end.append(running_max)

    overlap_other_ev = 0
    overlap_other_ms = 0
    overlap_amount_ms = 0
    no_overlap_ev = 0
    no_overlap_ms = 0
    missing_interval_ev = 0

    # Sibling overlap among noncat rows
    nc_valid = sorted(
        [r for r in noncat_rows if r.start_utc is not None and r.end_utc is not None and r.end_utc > r.start_utc],
        key=lambda r: r.start_utc,  # type: ignore[arg-type,return-value]
    )
    sib_overlap_ev = 0
    sib_overlap_ms = 0
    prev_max_end: dt.datetime | None = None
    for r in nc_valid:
        assert r.start_utc is not None and r.end_utc is not None
        if prev_max_end is not None and r.start_utc < prev_max_end:
            sib_overlap_ev += 1
            sib_overlap_ms += r.play_ms
        if prev_max_end is None or r.end_utc > prev_max_end:
            prev_max_end = r.end_utc

    for r in noncat_rows:
        if r.start_utc is None or r.end_utc is None or r.end_utc <= r.start_utc:
            missing_interval_ev += 1
            continue
        # Find candidate other intervals starting before r.end_utc
        hi = bisect.bisect_left(other_starts, r.end_utc)
        found_overlap = 0
        for j in range(hi - 1, -1, -1):
            if other_prefix_max_end[j] <= r.start_utc:
                break
            os_, oe_, _ = other_sorted[j]
            if oe_ > r.start_utc and os_ < r.end_utc:
                ov = min(oe_, r.end_utc) - max(os_, r.start_utc)
                found_overlap += max(0, int(round(ov.total_seconds() * 1000)))
        if found_overlap > 0:
            overlap_other_ev += 1
            overlap_other_ms += r.play_ms
            overlap_amount_ms += found_overlap
        else:
            no_overlap_ev += 1
            no_overlap_ms += r.play_ms

    return {
        "missingOrZeroIntervalEvents": missing_interval_ev,
        "overlapsOtherAudioEvents": overlap_other_ev,
        "overlapsOtherAudioMs": overlap_other_ms,
        "overlapsOtherAudioHours": _hours(overlap_other_ms),
        "totalOverlapDurationMs": overlap_amount_ms,
        "noOverlapOtherAudioEvents": no_overlap_ev,
        "noOverlapOtherAudioMs": no_overlap_ms,
        "noOverlapOtherAudioHours": _hours(no_overlap_ms),
        "overlapsSiblingNonCatalogEvents": sib_overlap_ev,
        "overlapsSiblingNonCatalogMs": sib_overlap_ms,
        "overlapsSiblingNonCatalogHours": _hours(sib_overlap_ms),
    }


def _dimension_summary(rows: list[NonCatRow], getter: Any) -> dict[str, dict[str, Any]]:
    ev: Counter[str] = Counter()
    ms: Counter[str] = Counter()
    for r in rows:
        k = getter(r) or "(blank)"
        ev[k] += 1
        ms[k] += r.play_ms
    total_ms = sum(ms.values())
    return {
        k: {"events": ev[k], "ms": ms[k], "hours": _hours(ms[k]), "msPct": _pct(ms[k], total_ms)}
        for k in sorted(ms, key=lambda x: (-ms[x], -ev[x], x))
    }


def _write_json_atomic(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass
        raise


def run_audit(input_path: str | os.PathLike[str] = DEFAULT_INPUT) -> tuple[dict[str, Any], dict[str, Any]]:
    """Run full forensic audit and return (aggregate_summary, private_drilldown)."""
    activity_dir = library.locate_activity_dir(input_path)
    tracks = library.load_json_zip(activity_dir / library.TRACKS_ZIP)
    if not isinstance(tracks, list):
        raise NonCatalogAuditError("Library Tracks archive did not contain a JSON list")

    lib_by_dur, all_lib_durs, current_ta, current_tids = _index_library_durations(tracks)
    sorted_lib_durs = sorted(set(all_lib_durs))

    la_all_durs, la_absent_durs, la_absent_count = _load_library_activity_durations(
        activity_dir / "Apple Music Library Activity.json.zip", current_ta, current_tids
    )
    sorted_la_absent = sorted(set(la_absent_durs))
    import_durs = _load_import_track_durations(
        activity_dir / "Apple Music Library Import Tracks.json.zip"
    )

    csv_path = activity_dir / library.PLAY_ACTIVITY_CSV
    noncat_rows: list[NonCatRow] = []
    noncat_nonpos_cats: Counter[str] = Counter()
    other_audio_intervals: list[tuple[dt.datetime, dt.datetime, str]] = []
    other_catalog_media_durs: set[int] = set()
    device_map: dict[str, str] = {}
    nonempty_cols: Counter[str] = Counter()

    def bucket_device(raw_id: str) -> str:
        key = raw_id.strip()
        if not key:
            return "(blank)"
        if key not in device_map:
            digest = hashlib.sha256(key.encode("utf-8")).hexdigest()[:8]
            device_map[key] = f"device_{len(device_map) + 1}_{digest}"
        return device_map[key]

    with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader, None)
        if not header:
            raise NonCatalogAuditError("Play Activity CSV is empty")
        ci = {name: idx for idx, name in enumerate(header)}

        def cell(row: list[str], name: str) -> str:
            idx = ci.get(name)
            return row[idx] if idx is not None and idx < len(row) else ""

        row_idx = 0
        for row in reader:
            row_idx += 1
            et = library.clean_display(cell(row, "Event Type"))
            mt = library.clean_display(cell(row, "Media Type"))
            if et != "PLAY_END" or mt != "AUDIO":
                continue
            item_type = library.clean_display(cell(row, "Item Type"))
            play_ms, play_cat = library.parse_duration_ms(cell(row, "Play Duration Milliseconds"))
            if item_type != TARGET_ITEM_TYPE:
                if play_ms is not None:
                    s_utc = _parse_utc(cell(row, "Event Start Timestamp"))
                    e_utc = _parse_utc(cell(row, "Event End Timestamp"))
                    if s_utc is not None and e_utc is not None and e_utc > s_utc:
                        other_audio_intervals.append((s_utc, e_utc, item_type))
                    md_o, _ = library.parse_duration_ms(cell(row, "Media Duration In Milliseconds"))
                    if md_o is not None:
                        other_catalog_media_durs.add(md_o)
                continue

            if play_ms is None:
                noncat_nonpos_cats[play_cat] += 1
                continue

            for idx, col_name in enumerate(header):
                if idx < len(row) and row[idx].strip():
                    nonempty_cols[col_name] += 1

            media_ms, media_cat = library.parse_duration_ms(cell(row, "Media Duration In Milliseconds"))
            start_pos = _parse_int_allow_zero(cell(row, "Start Position In Milliseconds"))
            end_pos = _parse_int_allow_zero(cell(row, "End Position In Milliseconds"))
            s_utc = _parse_utc(cell(row, "Event Start Timestamp"))
            e_utc = _parse_utc(cell(row, "Event End Timestamp"))
            ldt, _ = dashboard.parse_local_event_start(
                cell(row, "Event Start Timestamp"), cell(row, "UTC Offset In Seconds")
            )
            off_s = library.parse_utc_offset_seconds(cell(row, "UTC Offset In Seconds"))
            cls, cnt, proxy, ext = _classify_lib_match(media_ms, lib_by_dur)

            noncat_rows.append(
                NonCatRow(
                    idx=row_idx,
                    play_ms=play_ms,
                    media_ms=media_ms,
                    media_cat=media_cat,
                    start_pos_ms=start_pos,
                    end_pos_ms=end_pos,
                    start_utc=s_utc,
                    end_utc=e_utc,
                    local_dt=ldt,
                    utc_offset_s=off_s,
                    end_reason=library.clean_display(cell(row, "End Reason Type")),
                    device_bucket=bucket_device(cell(row, "Device Identifier")),
                    device_os=library.clean_display(cell(row, "Device OS Name")),
                    device_type=library.clean_display(cell(row, "Device Type")),
                    app_name=library.clean_display(cell(row, "Device App Name")),
                    app_version=library.clean_display(cell(row, "Device App Version")),
                    source_type=library.clean_display(cell(row, "Source Type")),
                    container_type=library.clean_display(cell(row, "Container Type")),
                    offline=library.clean_display(cell(row, "Offline")),
                    autoplay=library.clean_display(cell(row, "Auto Play")),
                    shuffle=library.clean_display(cell(row, "Shuffle Play")),
                    ownership_type=library.clean_display(cell(row, "Ownership Type")),
                    exact_lib_class=cls,
                    exact_lib_count=cnt,
                    exact_lib_proxy=proxy,
                    exact_lib_ext=ext,
                    has_nonempty_song=bool(library.clean_display(cell(row, "Song Name"))),
                    has_nonempty_album=bool(library.clean_display(cell(row, "Album Name"))),
                )
            )

    total_ev = len(noncat_rows)
    total_ms = sum(r.play_ms for r in noncat_rows)

    exact_rows = [r for r in noncat_rows if r.exact_lib_class in ("exact_single_track", "exact_multi_track")]
    no_exact_rows = [r for r in noncat_rows if r.exact_lib_class not in ("exact_single_track", "exact_multi_track")]

    # Repeated media duration counts among no_exact_rows
    no_exact_media_counts: Counter[int] = Counter(
        r.media_ms for r in no_exact_rows if r.media_ms is not None and r.media_ms > 0
    )
    no_exact_media_play_ms: Counter[int] = Counter()
    for r in no_exact_rows:
        if r.media_ms is not None and r.media_ms > 0:
            no_exact_media_play_ms[r.media_ms] += r.play_ms

    # Repeat frequency buckets
    rep_bucket_ev: Counter[str] = Counter()
    rep_bucket_ms: Counter[str] = Counter()
    for r in no_exact_rows:
        if r.media_ms is None or r.media_ms <= 0:
            bk = "missing_or_nonpos"
        else:
            c = no_exact_media_counts[r.media_ms]
            bk = "1" if c == 1 else ("2-4" if c <= 4 else ("5-9" if c <= 9 else ("10-24" if c <= 24 else "25+")))
        rep_bucket_ev[bk] += 1
        rep_bucket_ms[bk] += r.play_ms

    # Top concentration of repeated durations in no_exact_rows
    ranked_durs = sorted(no_exact_media_play_ms.items(), key=lambda x: (-x[1], -no_exact_media_counts[x[0]]))
    no_exact_ms_total = sum(r.play_ms for r in no_exact_rows)
    top_conc = {}
    for k in (10, 25, 50, 100):
        s = sum(v for _, v in ranked_durs[:k])
        top_conc[f"top_{k}_durations"] = {"ms": s, "hours": _hours(s), "pctOfNoExactMs": _pct(s, no_exact_ms_total)}

    # Disjoint strata summing EXACTLY to total_ev / total_ms
    strata_ev: Counter[str] = Counter()
    strata_ms: Counter[str] = Counter()
    for r in noncat_rows:
        if r.exact_lib_class == "exact_single_track":
            sk = (
                "exact_lib_single_no_am_id_proxy"
                if r.exact_lib_proxy == "no_am_id_proxy"
                else "exact_lib_single_has_am_id"
            )
        elif r.exact_lib_class == "exact_multi_track":
            sk = "exact_lib_multi_collision"
        elif r.media_ms is None or r.media_ms <= 0:
            sk = "no_exact_media_missing_or_nonpos"
        elif _has_within_tol(sorted_la_absent, r.media_ms, 0):
            sk = "no_exact_la_deleted_exact"
        elif _has_within_tol(sorted_lib_durs, r.media_ms, 1000):
            sk = "no_exact_near_lib_1000ms"
        elif r.media_ms > HOUR_MS:
            sk = "no_exact_extreme_media_gt_1h"
        elif no_exact_media_counts[r.media_ms] >= 5:
            sk = "no_exact_repeated_media_ge5"
        elif no_exact_media_counts[r.media_ms] >= 2:
            sk = "no_exact_repeated_media_2to4"
        else:
            sk = "no_exact_singleton_le_1h"
        strata_ev[sk] += 1
        strata_ms[sk] += r.play_ms

    # Tolerance sweeps with negative controls
    tol_lib_all = tolerance_sweep_with_neg_control(noncat_rows, all_lib_durs)
    tol_lib_no_exact = tolerance_sweep_with_neg_control(no_exact_rows, all_lib_durs, tolerances=(1, 5, 10, 50, 100, 250, 500, 1000, 2000))
    tol_la_absent = tolerance_sweep_with_neg_control(no_exact_rows, la_absent_durs, tolerances=(0, 10, 100, 1000))
    tol_la_all = tolerance_sweep_with_neg_control(no_exact_rows, la_all_durs, tolerances=(0, 100, 1000))
    tol_import = tolerance_sweep_with_neg_control(no_exact_rows, import_durs, tolerances=(0, 100, 1000))
    tol_other_cat = tolerance_sweep_with_neg_control(no_exact_rows, list(other_catalog_media_durs), tolerances=(0, 100, 1000))

    # Rounding modulo checks
    def rounding_stats(vals: list[int]) -> dict[str, Any]:
        n = len(vals)
        return {
            "count": n,
            "mod1000_zero": sum(1 for v in vals if v % 1000 == 0),
            "mod1000_zero_pct": _pct(sum(1 for v in vals if v % 1000 == 0), n),
            "mod100_zero": sum(1 for v in vals if v % 100 == 0),
            "mod100_zero_pct": _pct(sum(1 for v in vals if v % 100 == 0), n),
            "mod10_zero": sum(1 for v in vals if v % 10 == 0),
            "mod10_zero_pct": _pct(sum(1 for v in vals if v % 10 == 0), n),
        }

    # Play vs media duration
    p_vs_m_ev: Counter[str] = Counter()
    p_vs_m_ms: Counter[str] = Counter()
    ratio_ev: Counter[str] = Counter()
    ratio_ms: Counter[str] = Counter()
    dur_bucket_ev: Counter[str] = Counter()
    dur_bucket_ms: Counter[str] = Counter()
    for r in no_exact_rows:
        if r.media_ms is None or r.media_ms <= 0:
            pk = "media_missing"
        elif r.play_ms == r.media_ms:
            pk = "play_eq_media"
        elif r.play_ms < r.media_ms:
            pk = "play_lt_media"
        else:
            pk = "play_gt_media"
        p_vs_m_ev[pk] += 1
        p_vs_m_ms[pk] += r.play_ms
        rk = _ratio_bucket(r.play_ms, r.media_ms)
        ratio_ev[rk] += 1
        ratio_ms[rk] += r.play_ms
        db = _dur_bucket(r.media_ms)
        dur_bucket_ev[db] += 1
        dur_bucket_ms[db] += r.play_ms

    # Compare exact matches' proxy & file extensions
    exact_proxy_stats = _dimension_summary(exact_rows, lambda r: r.exact_lib_proxy)
    exact_ext_stats = _dimension_summary(exact_rows, lambda r: r.exact_lib_ext)
    exact_class_stats = _dimension_summary(exact_rows, lambda r: r.exact_lib_class)

    # Check exact-match media duration quantiles vs no-exact
    exact_media_vals = [r.media_ms for r in exact_rows if r.media_ms is not None and r.media_ms > 0]
    no_exact_media_vals = [r.media_ms for r in no_exact_rows if r.media_ms is not None and r.media_ms > 0]

    # Exact duplicate (start_utc, media_ms, play_ms) among noncat
    sig_seen: set[tuple[Any, ...]] = set()
    exact_sig_dups = 0
    exact_sig_dup_ms = 0
    for r in noncat_rows:
        sig = (r.start_utc, r.media_ms, r.play_ms, r.device_bucket)
        if sig in sig_seen:
            exact_sig_dups += 1
            exact_sig_dup_ms += r.play_ms
        else:
            sig_seen.add(sig)

    summary: dict[str, Any] = {
        "targetPopulation": {
            "itemType": TARGET_ITEM_TYPE,
            "positiveRows": total_ev,
            "totalMs": total_ms,
            "totalHours": _hours(total_ms),
            "nonPositiveExcludedByCategory": dict(sorted(noncat_nonpos_cats.items())),
            "rowsWithNonemptySong": sum(1 for r in noncat_rows if r.has_nonempty_song),
            "rowsWithNonemptyAlbum": sum(1 for r in noncat_rows if r.has_nonempty_album),
            "duplicateEventSignatures": exact_sig_dups,
            "duplicateEventSignatureMs": exact_sig_dup_ms,
        },
        "libraryDurationReference": {
            "totalLibraryTracks": len(tracks),
            "tracksWithPositiveDuration": len(all_lib_durs),
            "uniquePositiveDurations": len(sorted_lib_durs),
            "libraryActivityAbsentTrackRecords": la_absent_count,
            "libraryActivityAbsentUniqueDurations": len(sorted_la_absent),
            "importTracksPositiveDurations": len(import_durs),
            "otherCatalogPlayActivityUniqueDurations": len(other_catalog_media_durs),
        },
        "exactMatchSplit": {
            "exactMatchedRows": len(exact_rows),
            "exactMatchedMs": sum(r.play_ms for r in exact_rows),
            "exactMatchedHours": _hours(sum(r.play_ms for r in exact_rows)),
            "exactMatchedMsPct": _pct(sum(r.play_ms for r in exact_rows), total_ms),
            "noExactMatchRows": len(no_exact_rows),
            "noExactMatchMs": no_exact_ms_total,
            "noExactMatchHours": _hours(no_exact_ms_total),
            "noExactMatchMsPct": _pct(no_exact_ms_total, total_ms),
            "exactByClass": exact_class_stats,
            "exactByAmIdProxyNote": "Absence of Apple Music Track Identifier is a proxy only, not proof of upload.",
            "exactByAmIdProxy": exact_proxy_stats,
            "exactByAudioExtension": exact_ext_stats,
        },
        "disjointStrata": {
            "conservationExact": sum(strata_ev.values()) == total_ev and sum(strata_ms.values()) == total_ms,
            "strata": {
                k: {
                    "events": strata_ev[k],
                    "ms": strata_ms[k],
                    "hours": _hours(strata_ms[k]),
                    "msPct": _pct(strata_ms[k], total_ms),
                }
                for k in sorted(strata_ms, key=lambda x: -strata_ms[x])
            },
        },
        "noExactForensics": {
            "mediaDurationQuantiles": _quantiles(no_exact_media_vals),
            "exactMatchMediaDurationQuantiles": _quantiles(exact_media_vals),
            "playDurationQuantiles": _quantiles([r.play_ms for r in no_exact_rows]),
            "mediaDurationBuckets": {
                k: {"events": dur_bucket_ev[k], "ms": dur_bucket_ms[k], "hours": _hours(dur_bucket_ms[k]), "msPct": _pct(dur_bucket_ms[k], no_exact_ms_total)}
                for k in ("missing_or_nonpos", "<10s", "10s-1m", "1m-5m", "5m-10m", "10m-30m", "30m-1h", "1h-2h", "2h-24h", ">=24h")
                if dur_bucket_ev[k]
            },
            "playVsMedia": {
                k: {"events": p_vs_m_ev[k], "ms": p_vs_m_ms[k], "hours": _hours(p_vs_m_ms[k])}
                for k in sorted(p_vs_m_ev)
            },
            "playOverMediaRatioBuckets": {
                k: {"events": ratio_ev[k], "ms": ratio_ms[k], "hours": _hours(ratio_ms[k])}
                for k in ("<0.25", "0.25-0.75", "0.75-0.99", "0.99-1.01", "1.01-1.50", "1.50-3.00", ">3.00", "media_missing")
                if ratio_ev[k]
            },
            "repeatFrequencyBuckets": {
                k: {"events": rep_bucket_ev[k], "ms": rep_bucket_ms[k], "hours": _hours(rep_bucket_ms[k]), "msPct": _pct(rep_bucket_ms[k], no_exact_ms_total)}
                for k in ("1", "2-4", "5-9", "10-24", "25+", "missing_or_nonpos")
                if rep_bucket_ev[k]
            },
            "distinctNonNullMediaDurations": len(no_exact_media_counts),
            "topDurationConcentration": top_conc,
            "runningTotalCheck": _check_running_total_patterns(no_exact_rows),
            "positionAndWallClock": _check_position_and_wallclock(no_exact_rows),
            "exactMatchPositionAndWallClock": _check_position_and_wallclock(exact_rows),
            "timelineOverlaps": _check_timeline_overlaps(no_exact_rows, other_audio_intervals),
            "exactMatchTimelineOverlaps": _check_timeline_overlaps(exact_rows, other_audio_intervals),
            "rounding": {
                "noExactMedia": rounding_stats(no_exact_media_vals),
                "exactMedia": rounding_stats(exact_media_vals),
                "libraryTrackDuration": rounding_stats(all_lib_durs),
            },
        },
        "toleranceAndNegativeControls": {
            "shiftsMs": list(NEG_CONTROL_SHIFTS_MS),
            "allNonCatVsAllLibrary": tol_lib_all,
            "noExactVsAllLibrary": tol_lib_no_exact,
            "noExactVsLibraryActivityAbsent": tol_la_absent,
            "noExactVsLibraryActivityAll": tol_la_all,
            "noExactVsImportTracks": tol_import,
            "noExactVsOtherCatalogPlayActivity": tol_other_cat,
        },
        "concentrationNoExact": {
            "byYear": _dimension_summary(no_exact_rows, lambda r: str(r.local_dt.year) if r.local_dt else "(unknown)"),
            "byYearMonth": _dimension_summary(no_exact_rows, lambda r: r.local_dt.strftime("%Y-%m") if r.local_dt else "(unknown)"),
            "byDeviceBucket": _dimension_summary(no_exact_rows, lambda r: r.device_bucket),
            "byDeviceOs": _dimension_summary(no_exact_rows, lambda r: r.device_os),
            "byDeviceType": _dimension_summary(no_exact_rows, lambda r: r.device_type),
            "byAppVersion": _dimension_summary(no_exact_rows, lambda r: r.app_version),
            "bySourceType": _dimension_summary(no_exact_rows, lambda r: r.source_type),
            "byContainerType": _dimension_summary(no_exact_rows, lambda r: r.container_type),
            "byEndReason": _dimension_summary(no_exact_rows, lambda r: r.end_reason),
            "byOffline": _dimension_summary(no_exact_rows, lambda r: r.offline),
            "byAutoPlay": _dimension_summary(no_exact_rows, lambda r: r.autoplay),
            "byShuffle": _dimension_summary(no_exact_rows, lambda r: r.shuffle),
            "byOwnershipType": _dimension_summary(no_exact_rows, lambda r: r.ownership_type),
            "byUtcOffset": _dimension_summary(no_exact_rows, lambda r: str(r.utc_offset_s) if r.utc_offset_s is not None else "(blank)"),
        },
        "concentrationExact": {
            "byYear": _dimension_summary(exact_rows, lambda r: str(r.local_dt.year) if r.local_dt else "(unknown)"),
            "byDeviceOs": _dimension_summary(exact_rows, lambda r: r.device_os),
            "byDeviceType": _dimension_summary(exact_rows, lambda r: r.device_type),
            "bySourceType": _dimension_summary(exact_rows, lambda r: r.source_type),
            "byOffline": _dimension_summary(exact_rows, lambda r: r.offline),
        },
        "nonemptyColumnsCount": len(nonempty_cols),
        "nonemptyColumns": {k: nonempty_cols[k] for k in sorted(nonempty_cols)},
    }

    # Build private drilldown (written ONLY under ignored analysis/local/noncatalog-audit/)
    top_dur_drill = []
    for media_ms, pms in ranked_durs[:100]:
        sub = [r for r in no_exact_rows if r.media_ms == media_ms]
        years = sorted({str(r.local_dt.year) for r in sub if r.local_dt})
        oses = sorted({r.device_os for r in sub if r.device_os})
        la_hit = _has_within_tol(sorted_la_absent, media_ms, 0)
        near_lib = _has_within_tol(sorted_lib_durs, media_ms, 1000)
        top_dur_drill.append(
            {
                "mediaDurationMs": media_ms,
                "mediaDurationMin": round(media_ms / MINUTE_MS, 3),
                "events": len(sub),
                "totalPlayMs": pms,
                "totalPlayHours": _hours(pms),
                "years": years,
                "deviceOses": oses,
                "exactMatchLaAbsent": la_hit,
                "nearLib1000ms": near_lib,
            }
        )

    top_event_outliers = []
    for r in sorted(no_exact_rows, key=lambda x: (-x.play_ms, -(x.media_ms or 0)))[:50]:
        top_event_outliers.append(
            {
                "csvRow": r.idx,
                "localDate": r.local_dt.date().isoformat() if r.local_dt else None,
                "playMs": r.play_ms,
                "playMin": round(r.play_ms / MINUTE_MS, 3),
                "mediaMs": r.media_ms,
                "mediaMin": round(r.media_ms / MINUTE_MS, 3) if r.media_ms else None,
                "startPosMs": r.start_pos_ms,
                "endPosMs": r.end_pos_ms,
                "deviceBucket": r.device_bucket,
                "deviceOs": r.device_os,
                "deviceType": r.device_type,
                "endReason": r.end_reason,
                "offline": r.offline,
            }
        )

    private_drilldown = {
        "note": "Private local drilldown — NEVER commit or paste into logs/chat.",
        "topRepeatedOrHeavyNoExactDurations": top_dur_drill,
        "topNoExactPlayDurationEvents": top_event_outliers,
    }
    return summary, private_drilldown


def format_summary(summary: dict[str, Any]) -> str:
    tp = summary["targetPopulation"]
    em = summary["exactMatchSplit"]
    ds = summary["disjointStrata"]
    nf = summary["noExactForensics"]
    rt = nf["runningTotalCheck"]
    ov = nf["timelineOverlaps"]
    pw = nf["positionAndWallClock"]
    tc = summary["toleranceAndNegativeControls"]
    lines = [
        f"Target: {tp['itemType']} positive_rows={tp['positiveRows']}, total_ms={tp['totalMs']} ({tp['totalHours']:.3f}h), nonpos_excluded={tp['nonPositiveExcludedByCategory']}",
        f"Exact match vs ALL Library Tracks: exact={em['exactMatchedRows']} rows / {em['exactMatchedHours']:.3f}h ({em['exactMatchedMsPct']:.2f}%), no_exact={em['noExactMatchRows']} rows / {em['noExactMatchHours']:.3f}h ({em['noExactMatchMsPct']:.2f}%)",
        f"Exact proxy (NOT proof of upload): { {k: (v['events'], v['hours']) for k, v in em['exactByAmIdProxy'].items()} }",
        f"Disjoint strata conserved={ds['conservationExact']}:",
    ]
    for k, v in ds["strata"].items():
        lines.append(f"  {k:<36}: {v['events']:>4} ev, {v['hours']:>7.3f}h ({v['msPct']:>5.2f}%)")
    lines.extend([
        f"No-exact media quantiles: {nf['mediaDurationQuantiles']}",
        f"No-exact media buckets: { {k: (v['events'], v['hours']) for k, v in nf['mediaDurationBuckets'].items()} }",
        f"No-exact repeat buckets: { {k: (v['events'], v['hours']) for k, v in nf['repeatFrequencyBuckets'].items()} }",
        f"No-exact top concentration: {nf['topDurationConcentration']}",
        f"Running-total check (global): {rt['globalSequence']}",
        f"Running-total check (device+day): {rt['byDeviceAndDay']}",
        f"Position delta vs play (no-exact): { {k: (v['events'], v['hours']) for k, v in pw['posDeltaVsPlay'].items()} }",
        f"Wall clock vs play (no-exact): { {k: (v['events'], v['hours']) for k, v in pw['wallClockVsPlay'].items()} }",
        f"Timeline overlaps (no-exact): other_audio={ov['overlapsOtherAudioEvents']} ev ({ov['overlapsOtherAudioHours']:.2f}h), sibling={ov['overlapsSiblingNonCatalogEvents']} ev ({ov['overlapsSiblingNonCatalogHours']:.2f}h), no_overlap={ov['noOverlapOtherAudioEvents']} ev ({ov['noOverlapOtherAudioHours']:.2f}h)",
        f"Tolerance sweep no-exact vs ALL library (0/10/100/1000ms): { {t: tc['noExactVsAllLibrary'][t] for t in ('10', '100', '1000')} }",
        f"Tolerance sweep no-exact vs LA absent (0/100/1000ms): { {t: tc['noExactVsLibraryActivityAbsent'][t] for t in ('0', '100', '1000')} }",
        f"Tolerance sweep no-exact vs Import Tracks (0/1000ms): { {t: tc['noExactVsImportTracks'][t] for t in ('0', '1000')} }",
        f"Rounding mod1000==0: no_exact={nf['rounding']['noExactMedia']['mod1000_zero_pct']}%, exact={nf['rounding']['exactMedia']['mod1000_zero_pct']}%, lib={nf['rounding']['libraryTrackDuration']['mod1000_zero_pct']}%",
        f"No-exact by year: { {k: (v['events'], v['hours']) for k, v in summary['concentrationNoExact']['byYear'].items()} }",
        f"No-exact by OS: { {k: (v['events'], v['hours']) for k, v in summary['concentrationNoExact']['byDeviceOs'].items()} }",
        f"No-exact by offline: { {k: (v['events'], v['hours']) for k, v in summary['concentrationNoExact']['byOffline'].items()} }",
    ])
    return "\n".join(lines)


def _write_private_md(path: Path, summary: dict[str, Any], drill: dict[str, Any]) -> None:
    lines = [
        "# Private AGGREGATE_NON_CATALOG_PLAY_TIME Forensic Drilldown (DO NOT COMMIT)",
        "",
        "Contains private duration signatures and row indices. Stored strictly under ignored `analysis/local/noncatalog-audit/`.",
        "",
        "## Top 50 Unmatched Media Durations by Total Play Hours",
        "",
        "| Rank | Media Min | Media ms | Events | Play Hours | Years | OS | LA Absent Exact | Near Lib 1s |",
        "| ---: | ---: | ---: | ---: | ---: | --- | --- | --- | --- |",
    ]
    for i, item in enumerate(drill["topRepeatedOrHeavyNoExactDurations"][:50], start=1):
        lines.append(
            f"| {i} | {item['mediaDurationMin']:.2f} | {item['mediaDurationMs']} | {item['events']} | "
            f"{item['totalPlayHours']:.3f} | {','.join(item['years'])} | {','.join(item['deviceOses'])} | "
            f"{item['exactMatchLaAbsent']} | {item['nearLib1000ms']} |"
        )
    lines.extend([
        "",
        "## Top 30 Single Unmatched Events by Play Duration",
        "",
        "| Rank | CSV Row | Date | Play Min | Media Min | Start Pos | End Pos | Device | OS | Reason | Offline |",
        "| ---: | ---: | --- | ---: | ---: | ---: | ---: | --- | --- | --- | --- |",
    ])
    for i, item in enumerate(drill["topNoExactPlayDurationEvents"][:30], start=1):
        lines.append(
            f"| {i} | {item['csvRow']} | {item['localDate']} | {item['playMin']:.2f} | "
            f"{item['mediaMin'] if item['mediaMin'] is not None else ''} | {item['startPosMs']} | {item['endPosMs']} | "
            f"{item['deviceBucket']} | {item['deviceOs']} | {item['endReason']} | {item['offline']} |"
        )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Forensic audit of AGGREGATE_NON_CATALOG_PLAY_TIME segments.")
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or Activity directory (default: temp).")
    parser.add_argument("--out-dir", default=DEFAULT_OUT_DIR, help="Ignored local output directory.")
    args = parser.parse_args(argv)
    try:
        summary, drill = run_audit(args.input)
        out_dir = Path(args.out_dir)
        _write_json_atomic(out_dir / "summary.json", summary)
        _write_json_atomic(out_dir / "private_drilldown.json", drill)
        _write_private_md(out_dir / "private_drilldown.md", summary, drill)
    except NonCatalogAuditError as exc:
        print(f"Non-catalog audit failed: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        print(f"Non-catalog audit failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    print(format_summary(summary))
    print(f"Wrote outputs to {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
