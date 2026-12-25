#!/usr/bin/env python3
"""Measure synthetic import-pipeline stage latency and peak RSS.

By default this generates a deterministic synthetic Apple Music export using
``amstats.storage.demo`` into a private temporary directory, runs the same
stage order as ``ImportService.commands`` with isolated export/event caches,
then repeats into a new generation directory to measure warm-cache latency.
Only synthetic fixtures and aggregate timings/counts are printed; private
exports are never read unless explicitly passed with ``--export-dir``.
"""

from __future__ import annotations

import argparse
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


def stages(export_dir: Path, generation: Path, skip_discovery: bool) -> list[tuple[str, list[str], bool]]:
    def mod(module: str, *args: str) -> list[str]:
        return ["-m", module, *args]

    plan: list[tuple[str, list[str], bool]] = [
        ("dashboard", mod(
            "amstats.identity.reconcile",
            "--input", str(export_dir),
            "--output", str(generation / "reconciliation.json"),
            "--dashboard-output", str(generation / "dashboard.json"),
            "--days-output", str(generation / "days.json"),
        ), False),
        ("replay", mod(
            "amstats.reports.replay",
            "--input", str(export_dir),
            "--output", str(generation / "replay.json"),
        ), False),
        ("insights", mod(
            "amstats.reports.insights",
            "--input", str(generation / "replay.json"),
            "--output", str(generation / "insights.json"),
        ), False),
        ("statistics", mod(
            "amstats.metrics.statistics_export",
            "--input", str(export_dir),
            "--output", str(generation / "statistics.json"),
            "--weekdays",
        ), False),
        ("songs", mod(
            "amstats.metrics.song_explorer",
            "--input", str(export_dir),
            "--output", str(generation / "songs.json"),
        ), False),
        ("song_behavior", mod(
            "amstats.metrics.song_behavior",
            "--input", str(export_dir),
            "--output", str(generation / "song_behavior.json"),
        ), False),
        ("eras", mod(
            "amstats.reports.eras",
            "--input", str(export_dir),
            "--output-prefix", str(generation / "eras"),
        ), False),
        ("library_insights", mod(
            "amstats.reports.library_insights",
            "--input", str(export_dir),
            "--output", str(generation / "library_insights.json"),
        ), True),
        ("topography", mod(
            "amstats.metrics.topography",
            "--input", str(export_dir),
            "--output", str(generation / "topography.json"),
        ), True),
    ]
    if not skip_discovery:
        plan.append(("discovery", mod(
            "amstats.discovery.discovery",
            "--input", str(export_dir),
            "--output", str(generation / "discovery.json"),
        ), True))
    return plan


def run_pipeline(
    python: str,
    analysis_dir: Path,
    export_dir: Path,
    generation: Path,
    cache_root: Path,
    event_cache_path: Path,
    scratch: Path,
    label: str,
    skip_discovery: bool,
) -> float:
    if generation.exists():
        shutil.rmtree(generation)
    generation.mkdir(parents=True)
    env = dict(os.environ)
    env["PYTHONPATH"] = str(analysis_dir)
    env["UV_OFFLINE"] = "1"
    env["AM_STATS_EXPORT_CACHE"] = str(cache_root)
    env["AM_STATS_EVENT_CACHE"] = str(event_cache_path)
    total = 0.0
    for name, args, optional in stages(export_dir, generation, skip_discovery):
        wall_ms, code, rss_mb, tail = run_stage(python, args, env, scratch, f"{label}-{name}")
        total += wall_ms
        status = "ok" if code == 0 else f"exit={code}"
        print(f"{label:4s} {name:17s} {wall_ms:9.1f} ms  maxrss {rss_mb:7.1f} MB  {status}  {tail}")
    # Match ImportService cleanup of the private reconciliation overlay before publish.
    reconciliation = generation / "reconciliation.json"
    if reconciliation.exists():
        reconciliation.unlink()
    print(f"{label:4s} TOTAL             {total:9.1f} ms")
    return total


def compare_outputs(cold: Path, warm: Path) -> list[str]:
    mismatches = []
    for path in sorted(cold.iterdir()):
        if path.name == "reconciliation.json":
            continue
        other = warm / path.name
        if not other.exists() or path.read_bytes() != other.read_bytes():
            mismatches.append(path.name)
    return mismatches


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--export-dir", type=Path, default=None,
                        help="Existing export root (default: generate synthetic demo export)")
    parser.add_argument("--python", default=sys.executable,
                        help="Python executable for pipeline stages (default: current interpreter)")
    parser.add_argument("--skip-discovery", action="store_true",
                        help="Omit the optional ML discovery stage like ImportService --skip-discovery")
    args = parser.parse_args(argv)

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
            scratch, "cold", args.skip_discovery,
        )
        warm_total = run_pipeline(
            args.python, _ANALYSIS_DIR, export_dir, warm, cache_root, event_cache,
            scratch, "warm", args.skip_discovery,
        )
        print(f"speedup={cold_total / warm_total:.2f}x saved={cold_total - warm_total:.1f}ms")
        mismatches = compare_outputs(cold, warm)
        print("output_mismatches=" + (",".join(mismatches) if mismatches else "none"))
        return 1 if mismatches else 0


if __name__ == "__main__":
    raise SystemExit(main())
