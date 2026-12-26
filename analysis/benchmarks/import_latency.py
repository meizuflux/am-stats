#!/usr/bin/env python3
"""Measure unified import-pipeline latency and peak RSS.

By default this generates a deterministic synthetic Apple Music export using
``amstats.storage.demo`` into a private temporary directory, runs
``amstats.import_pipeline --profile core`` (including listening.duckdb bulk
staging) with isolated export/event caches, then repeats into a new generation
directory to measure warm-cache latency.  ``--profile full`` benchmarks every
WIP stage, and ``--enable-stage`` can enable individual WIP stages on top of the
core profile.  Only synthetic fixtures and aggregate timings/counts are printed;
private exports are never read unless explicitly passed with ``--export-dir``.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import tempfile
import time
from pathlib import Path

_ANALYSIS_DIR = Path(__file__).resolve().parents[1]
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.storage import demo  # noqa: E402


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
) -> float:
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
            summary = demo.generate_export(export_dir, seed=demo.DEFAULT_SEED, scale="demo")
            print(
                "fixture synthetic "
                f"play_activity_rows={summary['play_activity_rows']} "
                f"daily_rows={summary['daily_rows']} "
                f"distinct_songs={summary['distinct_songs']} artists={summary['artists']}"
            )
        else:
            print("fixture explicit export root")
        cache_root = root / "cache" / "export"
        event_cache = root / "cache" / "events.json.gz"
        scratch = root / "logs"
        scratch.mkdir(parents=True)
        cold = root / "gen-cold"
        warm = root / "gen-warm"
        cold_total = run_pipeline(
            args.python, _ANALYSIS_DIR, export_dir, cold, cache_root, event_cache,
            scratch, "cold", profile=args.profile, enable_stages=enable_stages,
        )
        warm_total = run_pipeline(
            args.python, _ANALYSIS_DIR, export_dir, warm, cache_root, event_cache,
            scratch, "warm", profile=args.profile, enable_stages=enable_stages,
        )
        print(
            f"profile={args.profile} cold={cold_total:.1f}ms warm={warm_total:.1f}ms "
            f"speedup={cold_total / warm_total:.2f}x saved={cold_total - warm_total:.1f}ms"
        )
        mismatches = compare_outputs(cold, warm)
        print("output_mismatches=" + (",".join(mismatches) if mismatches else "none"))
        return 1 if mismatches else 0


if __name__ == "__main__":
    raise SystemExit(main())
