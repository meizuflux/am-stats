#!/usr/bin/env python3
"""Measure unified import-pipeline latency and peak RSS.

By default this generates a deterministic synthetic Apple Music export using
``amstats.storage.demo`` into a private temporary directory, runs
``amstats.import_pipeline --profile core`` (including listening.duckdb bulk
staging) with isolated export/event caches, then repeats into a new generation
directory to measure warm-cache latency.  ``--profile full`` benchmarks every
WIP stage, and ``--enable-stage`` can enable individual WIP stages on top of the
core profile.  ``--scale large`` synthesizes a ~100k play-activity-row / ~35k
daily-track-row fixture in the benchmark helper (leaving ``demo.py`` defaults
untouched), and ``--stage-breakdown`` prints per-stage cold/warm timings parsed
from the pipeline's JSONL stage events plus peak RSS.  Only synthetic fixtures
and aggregate timings/counts are printed; private exports are never read unless
explicitly passed with ``--export-dir``.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import os
import shutil
import sys
import tempfile
import time
from datetime import datetime, timedelta
from pathlib import Path

_ANALYSIS_DIR = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.storage import demo  # noqa: E402

LARGE_PLAY_ROWS = 100_000
LARGE_DAILY_ROWS = 35_000
_SCALE_COPY_DAY_STRIDE = 365


def _shift_iso_timestamp(value: str, days: int) -> str:
    if days == 0 or not value:
        return value
    try:
        parsed = datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return value
    return (parsed + timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")


def _shift_compact_date(value: str, days: int) -> str:
    if days == 0 or not value:
        return value
    try:
        parsed = datetime.strptime(value, "%Y%m%d")
    except ValueError:
        return value
    return (parsed + timedelta(days=days)).strftime("%Y%m%d")


def _write_csv_private(path: Path, header: list[str], rows: list[list[str]]) -> None:
    descriptor, temp_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent)
    )
    temporary = Path(temp_name)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="") as handle:
            descriptor = -1
            writer = csv.writer(handle, lineterminator="\n")
            writer.writerow(header)
            writer.writerows(rows)
        os.chmod(temporary, 0o600)
        os.replace(temporary, path)
    except BaseException:
        try:
            if descriptor != -1:
                os.close(descriptor)
        except OSError:
            pass
        try:
            temporary.unlink()
        except OSError:
            pass
        raise


def _scale_play_activity_csv(path: Path, target_rows: int) -> int:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        rows = list(reader)
    if not rows or target_rows <= 0:
        return 0
    event_id_index = header.index("Event ID")
    start_index = header.index("Event Start Timestamp")
    end_index = header.index("Event End Timestamp")
    copies = max(1, math.ceil(target_rows / len(rows)))
    scaled: list[list[str]] = []
    serial = 0
    for copy_index in range(copies):
        delta_days = copy_index * _SCALE_COPY_DAY_STRIDE
        for source_row in rows:
            if serial >= target_rows:
                break
            serial += 1
            row = source_row[:]
            if event_id_index < len(row):
                row[event_id_index] = f"DEMO-{serial:06d}"
            if delta_days:
                if start_index < len(row):
                    row[start_index] = _shift_iso_timestamp(
                        row[start_index], delta_days
                    )
                if end_index < len(row):
                    row[end_index] = _shift_iso_timestamp(row[end_index], delta_days)
            scaled.append(row)
        if serial >= target_rows:
            break
    _write_csv_private(path, header, scaled)
    return len(scaled)


def _scale_daily_tracks_csv(path: Path, target_rows: int) -> int:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        rows = list(reader)
    if not rows or target_rows <= 0:
        return 0
    date_index = header.index("Date Played")
    copies = max(1, math.ceil(target_rows / len(rows)))
    scaled: list[list[str]] = []
    for copy_index in range(copies):
        delta_days = copy_index * _SCALE_COPY_DAY_STRIDE
        for source_row in rows:
            if len(scaled) >= target_rows:
                break
            row = source_row[:]
            if delta_days and date_index < len(row):
                row[date_index] = _shift_compact_date(row[date_index], delta_days)
            scaled.append(row)
        if len(scaled) >= target_rows:
            break
    _write_csv_private(path, header, scaled)
    return len(scaled)


def scale_demo_export(
    export_dir: Path,
    *,
    target_play_rows: int = LARGE_PLAY_ROWS,
    target_daily_rows: int = LARGE_DAILY_ROWS,
) -> dict[str, int]:
    """Expand a generated demo export with deterministic shifted copies."""
    activity_dir = Path(export_dir) / demo.ACTIVITY_DIR_NAME
    play_rows = _scale_play_activity_csv(
        activity_dir / demo.PLAY_ACTIVITY_CSV, target_play_rows
    )
    daily_rows = _scale_daily_tracks_csv(
        activity_dir / demo.DAILY_CSV, target_daily_rows
    )
    return {"play_activity_rows": play_rows, "daily_rows": daily_rows}


def generate_fixture(export_dir: Path, scale: str) -> dict[str, object]:
    summary = dict(
        demo.generate_export(export_dir, seed=demo.DEFAULT_SEED, scale="demo")
    )
    if scale == "large":
        summary.update(scale_demo_export(export_dir))
        summary["scale"] = "large"
    return summary


def run_stage(
    python: str,
    args: list[str],
    env: dict[str, str],
    scratch: Path,
    label: str,
) -> tuple[float, int, float, str]:
    out_path = scratch / f"stage-{label}.out"
    err_path = scratch / f"stage-{label}.err"
    start = time.perf_counter()
    with open(out_path, "wb") as out, open(err_path, "wb") as err:
        pid = os.posix_spawn(
            python,
            [python, *args],
            env,
            file_actions=[
                (os.POSIX_SPAWN_DUP2, out.fileno(), 1),
                (os.POSIX_SPAWN_DUP2, err.fileno(), 2),
            ],
        )
        _, status, rusage = os.wait4(pid, 0)
    wall_ms = (time.perf_counter() - start) * 1000.0
    code = os.waitstatus_to_exitcode(status)
    rss_mb = rusage.ru_maxrss / (1024.0 * 1024.0)
    stdout = out_path.read_text(errors="replace").strip().splitlines()
    stderr = err_path.read_text(errors="replace").strip().splitlines()
    tail = stdout[-1] if stdout else (stderr[-1] if stderr else "")
    return wall_ms, code, rss_mb, tail[:180]


def pipeline_args(
    export_dir: Path,
    generation: Path,
    progress_path: Path,
    *,
    profile: str,
    enable_stages: list[str],
    music_library: Path | None = None,
    itunes_cache: Path | None = None,
) -> list[str]:
    args = [
        "-m", "amstats.import_pipeline",
        "--input", str(export_dir),
        "--output-dir", str(generation),
        "--profile", profile,
        "--progress-jsonl", str(progress_path),
    ]
    for stage_id in enable_stages:
        args.extend(["--enable-stage", stage_id])
    if music_library is not None:
        args.extend(["--music-library", str(music_library)])
    if itunes_cache is not None:
        args.extend(["--itunes-cache", str(itunes_cache)])
    return args


def read_progress(path: Path) -> tuple[dict, list[dict]]:
    events: list[dict] = []
    if not path.is_file():
        return {}, events
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict):
            events.append(event)
    summary = next(
        (event.get("summary", {}) for event in reversed(events) if event.get("type") == "complete"),
        {},
    )
    if not isinstance(summary, dict):
        summary = {}
    return summary, events


def parse_stage_breakdown(events: list[dict]) -> dict[str, dict]:
    """Collapse JSONL ``stage`` events into one terminal record per stage."""
    stages: dict[str, dict] = {}
    for event in events:
        if event.get("type") != "stage":
            continue
        stage = event.get("stage")
        if not isinstance(stage, str) or not stage:
            continue
        record = stages.setdefault(stage, {})
        status = event.get("status")
        if isinstance(status, str):
            record["status"] = status
        duration = event.get("durationMs")
        if isinstance(duration, (int, float)) and not isinstance(duration, bool):
            record["durationMs"] = float(duration)
        if "cached" in event:
            record["cached"] = bool(event.get("cached"))
        reason = event.get("reasonCode")
        if isinstance(reason, str):
            record["reasonCode"] = reason
    return stages


def _format_stage_ms(record: dict | None) -> str:
    if not record or "durationMs" not in record:
        return "-"
    return f"{record['durationMs']:.1f}"


def format_stage_breakdown(
    cold_stages: dict[str, dict],
    warm_stages: dict[str, dict],
    *,
    cold_rss_mb: float,
    warm_rss_mb: float,
) -> list[str]:
    ordered = list(dict.fromkeys([*cold_stages, *warm_stages]))
    lines = [
        "stage breakdown:",
        f"  {'stage':<20} {'cold_ms':>9} {'warm_ms':>9} {'delta_ms':>9}  "
        "cold_status         warm_status",
    ]
    for stage in ordered:
        cold = cold_stages.get(stage)
        warm = warm_stages.get(stage)
        cold_ms = cold.get("durationMs") if cold else None
        warm_ms = warm.get("durationMs") if warm else None
        if isinstance(cold_ms, float) and isinstance(warm_ms, float):
            delta = cold_ms - warm_ms
            delta_text = f"{delta:.1f}"
        else:
            delta_text = "-"
        cold_status = (
            f"{cold.get('status', '?')}"
            f"{'/cached' if cold.get('cached') else ''}"
            if cold
            else "-"
        )
        warm_status = (
            f"{warm.get('status', '?')}"
            f"{'/cached' if warm.get('cached') else ''}"
            if warm
            else "-"
        )
        lines.append(
            f"  {stage:<20} {_format_stage_ms(cold):>9} "
            f"{_format_stage_ms(warm):>9} {delta_text:>9}  "
            f"{cold_status:<19} {warm_status}"
        )
    lines.append(
        f"  peak_rss cold={cold_rss_mb:.1f} MB warm={warm_rss_mb:.1f} MB"
    )
    return lines


def run_pipeline(
    python: str,
    analysis_dir: Path,
    export_dir: Path,
    generation: Path,
    cache_root: Path,
    event_cache_path: Path,
    scratch: Path,
    label: str,
    *,
    profile: str,
    enable_stages: list[str],
    return_details: bool = False,
) -> float | dict[str, object]:
    if generation.exists():
        shutil.rmtree(generation)
    generation.mkdir(parents=True)
    progress_path = scratch / f"progress-{label}.jsonl"
    if progress_path.exists():
        progress_path.unlink()
    env = dict(os.environ)
    env["PYTHONPATH"] = str(analysis_dir)
    env["UV_OFFLINE"] = "1"
    env["AM_STATS_EXPORT_CACHE"] = str(cache_root)
    env["AM_STATS_EVENT_CACHE"] = str(event_cache_path)
    args = pipeline_args(
        export_dir,
        generation,
        progress_path,
        profile=profile,
        enable_stages=enable_stages,
    )
    wall_ms, code, rss_mb, tail = run_stage(python, args, env, scratch, label)
    summary, events = read_progress(progress_path)
    status = "ok" if code == 0 else f"exit={code}"
    cached_stages = [
        event.get("stage")
        for event in events
        if event.get("type") == "stage" and event.get("status") == "done" and event.get("cached")
    ]
    skipped_stages = [
        event.get("stage")
        for event in events
        if event.get("type") == "stage" and event.get("status") == "skipped"
    ]
    print(
        f"{label:4s} profile={profile:4s} {wall_ms:9.1f} ms  "
        f"maxrss {rss_mb:7.1f} MB  {status}  "
        f"events={len(events)} cache_hits={len(cached_stages)} "
        f"skipped={','.join(str(stage) for stage in skipped_stages) or 'none'}"
    )
    if summary:
        print(
            f"{label:4s} summary records artists={summary.get('distinctArtists')} "
            f"songs={summary.get('distinctSongs')} days={summary.get('distinctDays')} "
            f"range={summary.get('startDate')}..{summary.get('endDate')} "
            f"total_ms={summary.get('totalMilliseconds')}"
        )
    if code != 0:
        print(f"{label:4s} failure detail {tail}")
    if return_details:
        return {
            "wall_ms": wall_ms,
            "rss_mb": rss_mb,
            "events": events,
            "stages": parse_stage_breakdown(events),
            "code": code,
        }
    return wall_ms


def is_ignored_mismatch(name: str) -> bool:
    return name in {"reconciliation.json"}


def compare_outputs(cold: Path, warm: Path) -> list[str]:
    mismatches = []
    cold_names = {path.name for path in cold.iterdir() if path.is_file()}
    warm_names = {path.name for path in warm.iterdir() if path.is_file()}
    for name in sorted((cold_names | warm_names) - {"reconciliation.json"}):
        if is_ignored_mismatch(name):
            continue
        first, second = cold / name, warm / name
        if not first.exists() or not second.exists() or first.read_bytes() != second.read_bytes():
            mismatches.append(name)
    for remaining in ("reconciliation.json",):
        if (cold / remaining).exists() or (warm / remaining).exists():
            # Cleanup mirrors ImportService removing the private overlay before publish.
            for directory in (cold, warm):
                path = directory / remaining
                if path.exists():
                    path.unlink()
    return mismatches


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--export-dir", type=Path, default=None,
                        help="Existing export root or .zip archive (default: generate synthetic demo export)")
    parser.add_argument("--python", default=sys.executable,
                        help="Python executable for the pipeline (default: current interpreter)")
    parser.add_argument("--profile", choices=("core", "full"), default="core",
                        help="Pipeline profile to benchmark (default: core)")
    parser.add_argument("--scale", choices=("demo", "large"), default="demo",
                        help="Synthetic fixture scale when generating a fixture (default: demo)")
    parser.add_argument("--stage-breakdown", action="store_true",
                        help="Print per-stage cold/warm timings from JSONL stage events plus peak RSS")
    parser.add_argument("--enable-stage", action="append", default=[], metavar="ID",
                        help="Enable an extra WIP stage on top of --profile core (repeatable)")
    parser.add_argument("--skip-discovery", action="store_true",
                        help="Legacy flag; core profile already excludes optional ML discovery")
    parser.add_argument("--music-library", type=Path, default=None, help="Optional music library snapshot JSON")
    parser.add_argument("--itunes-cache", type=Path, default=None, help="Optional US iTunes lookup cache JSON")
    args = parser.parse_args(argv)
    enable_stages = list(args.enable_stage)
    if args.skip_discovery and "discovery" in enable_stages:
        enable_stages.remove("discovery")

    with tempfile.TemporaryDirectory(prefix="amstats-import-latency-") as tmp:
        root = Path(tmp)
        export_dir = args.export_dir
        if export_dir is None:
            export_dir = root / "export"
            summary = generate_fixture(export_dir, args.scale)
            print(
                "fixture synthetic "
                f"play_activity_rows={summary['play_activity_rows']} "
                f"daily_rows={summary['daily_rows']} "
                f"distinct_songs={summary['distinct_songs']} artists={summary['artists']} "
                f"scale={summary.get('scale', args.scale)}"
            )
        else:
            print("fixture explicit export root")
        cache_root = root / "cache" / "export"
        event_cache = root / "cache" / "events.json.gz"
        scratch = root / "logs"
        scratch.mkdir(parents=True)
        cold = root / "gen-cold"
        warm = root / "gen-warm"
        cold_result = run_pipeline(
            args.python, _ANALYSIS_DIR, export_dir, cold, cache_root, event_cache,
            scratch, "cold", profile=args.profile, enable_stages=enable_stages,
            return_details=True,
        )
        warm_result = run_pipeline(
            args.python, _ANALYSIS_DIR, export_dir, warm, cache_root, event_cache,
            scratch, "warm", profile=args.profile, enable_stages=enable_stages,
            return_details=True,
        )
        assert isinstance(cold_result, dict) and isinstance(warm_result, dict)
        cold_total = float(cold_result["wall_ms"])
        warm_total = float(warm_result["wall_ms"])
        print(
            f"profile={args.profile} cold={cold_total:.1f}ms warm={warm_total:.1f}ms "
            f"speedup={cold_total / warm_total:.2f}x saved={cold_total - warm_total:.1f}ms"
        )
        if args.stage_breakdown:
            assert isinstance(cold_result["stages"], dict)
            assert isinstance(warm_result["stages"], dict)
            for line in format_stage_breakdown(
                cold_result["stages"],
                warm_result["stages"],
                cold_rss_mb=float(cold_result["rss_mb"]),
                warm_rss_mb=float(warm_result["rss_mb"]),
            ):
                print(line)
        mismatches = compare_outputs(cold, warm)
        print("output_mismatches=" + (",".join(mismatches) if mismatches else "none"))
        return 1 if mismatches else 0


if __name__ == "__main__":
    raise SystemExit(main())
