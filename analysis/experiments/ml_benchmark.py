#!/usr/bin/env python3
"""Deterministic next-track evaluation harness for local ml models.

Only aggregate metrics are written. Personal listening rows, track keys, and
session identifiers never appear in stdout or the JSON report.
"""

from __future__ import annotations

import argparse
import bisect
import json
import math
import os
import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.storage import private_io
import sys
import tempfile
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Protocol

from amstats.discovery.ml_contract import Listen

TRAIN_FRACTION = 0.70
VALIDATION_FRACTION = 0.15
CUTOFF = 10
SCHEMA_VERSION = 1
DEFAULT_OUTPUT_DIR = Path(__file__).resolve().parent.parent / "local"


class Model(Protocol):
    def fit(self, train: list[Listen]) -> None: ...

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]: ...


class RepeatFirst:
    """Baseline that repeats the prefix track when it belongs to train catalog."""

    def __init__(self) -> None:
        self._train_tracks: list[str] = []
        self._train_set: set[str] = set()

    def fit(self, train: list[Listen]) -> None:
        counts = Counter(item.track for item in train)
        self._train_tracks = sorted(
            counts, key=lambda track: (-counts[track], track)
        )
        self._train_set = set(self._train_tracks)

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        order: list[str] = []
        if prefix:
            track = prefix[-1].track
            if track in self._train_set:
                order.append(track)
        for track in self._train_tracks:
            if len(order) >= k:
                break
            if track not in order:
                order.append(track)
        return order[:k]


@dataclass(frozen=True, slots=True)
class SplitResult:
    train: tuple[Listen, ...]
    validation: tuple[Listen, ...]
    test: tuple[Listen, ...]
    input_events: int
    purged_crossing_sessions: int
    purged_crossing_events: int
    purged_training_overlap_events: int
    purged_validation_overlap_events: int


@dataclass(frozen=True, slots=True)
class Query:
    session: int
    prefix: tuple[Listen, ...]
    target: Listen


def _chrono_key(item: Listen) -> tuple[Any, ...]:
    return (
        item.start_ms,
        item.end_ms,
        item.session,
        item.track,
        item.duration_ms,
        bool(item.autoplay),
        bool(item.shuffle),
    )


def _overlap_starts(intervals: Iterable[Listen]) -> tuple[list[int], list[int]]:
    positive = sorted(
        (item for item in intervals if item.end_ms > item.start_ms),
        key=lambda item: item.start_ms,
    )
    starts: list[int] = []
    prefix_max_end: list[int] = []
    running: int | None = None
    for item in positive:
        starts.append(item.start_ms)
        running = item.end_ms if running is None else max(running, item.end_ms)
        prefix_max_end.append(running)
    return starts, prefix_max_end


def _overlaps(index: tuple[list[int], list[int]], item: Listen) -> bool:
    if item.end_ms <= item.start_ms:
        return False
    starts, prefix_max_end = index
    if not starts:
        return False
    upto = bisect.bisect_left(starts, item.end_ms)
    return upto > 0 and prefix_max_end[upto - 1] > item.start_ms


def split_listens(listens: Iterable[Listen]) -> SplitResult:
    """Chronological 70/15/15 quantile split with leakage purges."""
    items = list(listens)
    indexed = sorted(
        enumerate(items),
        key=lambda pair: (_chrono_key(pair[1]), pair[0]),
    )
    total = len(indexed)
    cut_train = int(total * TRAIN_FRACTION)
    cut_validation = int(total * (TRAIN_FRACTION + VALIDATION_FRACTION))

    initial: dict[str, list[Listen]] = {"train": [], "validation": [], "test": []}
    session_labels: dict[int, set[str]] = defaultdict(set)
    for position, (_, item) in enumerate(indexed):
        if position < cut_train:
            label = "train"
        elif position < cut_validation:
            label = "validation"
        else:
            label = "test"
        initial[label].append(item)
        session_labels[item.session].add(label)

    crossing = {
        session for session, labels in session_labels.items() if len(labels) > 1
    }
    crossing_events = sum(
        1 for item in items if item.session in crossing
    )
    train = [item for item in initial["train"] if item.session not in crossing]
    validation = [
        item for item in initial["validation"] if item.session not in crossing
    ]
    test = [item for item in initial["test"] if item.session not in crossing]

    heldout_index = _overlap_starts(validation + test)
    purged_train = [item for item in train if not _overlaps(heldout_index, item)]
    purged_training_overlap_events = len(train) - len(purged_train)
    train = purged_train

    test_index = _overlap_starts(test)
    kept_validation = [
        item for item in validation if not _overlaps(test_index, item)
    ]
    purged_validation_overlap_events = len(validation) - len(kept_validation)
    validation = kept_validation

    train.sort(key=_chrono_key)
    validation.sort(key=_chrono_key)
    test.sort(key=_chrono_key)
    return SplitResult(
        train=tuple(train),
        validation=tuple(validation),
        test=tuple(test),
        input_events=total,
        purged_crossing_sessions=len(crossing),
        purged_crossing_events=crossing_events,
        purged_training_overlap_events=purged_training_overlap_events,
        purged_validation_overlap_events=purged_validation_overlap_events,
    )


def build_queries(heldout: Iterable[Listen]) -> list[Query]:
    """One query per eligible session: prefix is first play, target second."""
    by_session: dict[int, list[Listen]] = defaultdict(list)
    for item in heldout:
        by_session[item.session].append(item)
    queries: list[Query] = []
    for session in sorted(by_session):
        events = sorted(by_session[session], key=_chrono_key)
        if len(events) < 2:
            continue
        queries.append(
            Query(
                session=session,
                prefix=(events[0],),
                target=events[1],
            )
        )
    queries.sort(key=lambda query: (_chrono_key(query.target), query.session))
    return queries


def _clean_recommendations(
    raw: Iterable[str] | None,
    train_tracks: set[str],
    cutoff: int,
) -> list[str]:
    if raw is None:
        return []
    cleaned: list[str] = []
    seen: set[str] = set()
    for track in raw:
        if track in seen or track not in train_tracks:
            continue
        seen.add(track)
        cleaned.append(track)
        if len(cleaned) >= cutoff:
            break
    return cleaned


def _mean(values: list[float]) -> float:
    return round(sum(values) / len(values), 6) if values else 0.0


def _query_metrics(records: list[tuple[float, float, bool, bool]]) -> dict[str, Any]:
    return {
        "support": len(records),
        "recall_at_10": _mean([record[0] for record in records]),
        "ndcg_at_10": _mean([record[1] for record in records]),
    }


def _evaluate_ranker(
    ranker: Model,
    train: list[Listen],
    train_tracks: set[str],
    train_counts: Counter[str],
    queries: list[Query],
    cutoff: int,
) -> dict[str, Any]:
    ranker.fit(list(train))
    total_train_plays = sum(train_counts.values())
    records: list[tuple[float, float, bool, bool]] = []
    recommended_union: set[str] = set()
    novelty_values: list[float] = []
    recommendation_count = 0
    repeat_support = 0
    repeat_hits = 0
    different_records: list[tuple[float, float, bool, bool]] = []

    for query in queries:
        recommendations = _clean_recommendations(
            ranker.recommend(list(query.prefix), k=cutoff),
            train_tracks,
            cutoff,
        )
        recommendation_count += len(recommendations)
        recommended_union.update(recommendations)
        if total_train_plays > 0:
            for track in recommendations:
                probability = train_counts[track] / total_train_plays
                value = -math.log2(probability)
                novelty_values.append(0.0 if value == 0 else value)

        target_track = query.target.track
        rank = (
            recommendations.index(target_track) + 1
            if target_track in recommendations
            else None
        )
        recall = 1.0 if rank is not None else 0.0
        ndcg = 1.0 / math.log2(rank + 1) if rank is not None else 0.0
        is_warm = target_track in train_tracks
        autoplay_off = query.target.autoplay is False
        records.append((recall, ndcg, is_warm, autoplay_off))

        prefix_track = query.prefix[-1].track
        if target_track == prefix_track:
            repeat_support += 1
            if target_track in recommendations:
                repeat_hits += 1
            continue

        reranked = _clean_recommendations(
            ranker.recommend(list(query.prefix), k=cutoff + 1),
            train_tracks,
            cutoff + 1,
        )
        reranked = [track for track in reranked if track != prefix_track]
        reranked = reranked[:cutoff]
        diff_rank = (
            reranked.index(target_track) + 1
            if target_track in reranked
            else None
        )
        different_records.append(
            (
                1.0 if diff_rank is not None else 0.0,
                1.0 / math.log2(diff_rank + 1)
                if diff_rank is not None
                else 0.0,
                is_warm,
                autoplay_off,
            )
        )

    coverage = (
        len(recommended_union) / len(train_tracks) if train_tracks else 0.0
    )
    result = _query_metrics(records)
    warm_metrics = _query_metrics(
        [record for record in records if record[2]]
    )
    cold_metrics = _query_metrics(
        [record for record in records if not record[2]]
    )
    result.update(
        {
            "cutoff": cutoff,
            "catalog_coverage": round(coverage, 6),
            "novelty": _mean(novelty_values),
            "recommendation_count": recommendation_count,
            "warm": warm_metrics,
            "cold": cold_metrics,
            "repeat_targets": {
                "support": repeat_support,
                "hits_at_10": repeat_hits,
                "hit_rate_at_10": round(
                    repeat_hits / repeat_support, 6
                )
                if repeat_support
                else 0.0,
            },
            "different_targets": {
                "support": len(different_records),
                "cold_targets": sum(
                    1 for record in different_records if not record[2]
                ),
                "recall_at_10": _mean(
                    [record[0] for record in different_records]
                ),
                "ndcg_at_10": _mean(
                    [record[1] for record in different_records]
                ),
            },
            "breakdowns": {
                "warm": warm_metrics,
                "cold": cold_metrics,
                "autoplay_off": _query_metrics(
                    [record for record in records if record[3]]
                ),
            },
        }
    )
    return result


def _fit_events_for_split(
    split: SplitResult, split_name: str
) -> tuple[list[Listen], int, int]:
    """Return fitting events plus purged crossing-session/overlap counts.

    Validation keeps the train-only protocol. The explicit final test split
    refits on train+validation after purging events whose session crosses into
    test or whose time interval overlaps test (the boundary purge).
    """
    if split_name == "validation":
        return list(split.train), 0, 0
    heldout = list(split.test)
    test_sessions = {item.session for item in heldout}
    candidates = [
        item
        for item in list(split.train) + list(split.validation)
        if item.session not in test_sessions
    ]
    purged_crossing = (
        len(split.train) + len(split.validation) - len(candidates)
    )
    test_index = _overlap_starts(heldout)
    fitted = [
        item for item in candidates if not _overlaps(test_index, item)
    ]
    purged_overlap = len(candidates) - len(fitted)
    fitted.sort(key=_chrono_key)
    return fitted, purged_crossing, purged_overlap


def evaluate(
    rankers: dict[str, Model],
    split: SplitResult,
    *,
    split_name: str,
    cutoff: int = CUTOFF,
) -> dict[str, Any]:
    if split_name not in {"validation", "test"}:
        raise ValueError("split must be 'validation' or 'test'")
    train, purged_fit_crossing, purged_fit_overlap = _fit_events_for_split(
        split, split_name
    )
    heldout = (
        list(split.validation)
        if split_name == "validation"
        else list(split.test)
    )
    queries = build_queries(heldout)
    train_tracks = {item.track for item in train}
    train_counts = Counter(item.track for item in train)
    warm_targets = sum(1 for q in queries if q.target.track in train_tracks)
    autoplay_off_queries = sum(
        1 for q in queries if q.target.autoplay is False
    )

    all_rankers = dict(rankers)
    if "RepeatFirst" not in all_rankers:
        all_rankers["RepeatFirst"] = RepeatFirst()
    model_results: dict[str, Any] = {}
    for name in sorted(all_rankers):
        model_results[name] = _evaluate_ranker(
            all_rankers[name],
            train,
            train_tracks,
            train_counts,
            queries,
            cutoff,
        )

    return {
        "schema_version": SCHEMA_VERSION,
        "split": split_name,
        "cutoff": cutoff,
        "counts": {
            "input_events": split.input_events,
            "fit_split": (
                "train" if split_name == "validation" else "train+validation"
            ),
            "train_events": len(train),
            "validation_events": len(split.validation),
            "test_events": len(split.test),
            "purged_fit_crossing_events": purged_fit_crossing,
            "purged_fit_overlap_events": purged_fit_overlap,
            "purged_crossing_sessions": split.purged_crossing_sessions,
            "purged_crossing_events": split.purged_crossing_events,
            "purged_training_overlap_events": (
                split.purged_training_overlap_events
            ),
            "purged_validation_overlap_events": (
                split.purged_validation_overlap_events
            ),
            "train_catalog": len(train_tracks),
            "train_sessions": len({item.session for item in train}),
            "validation_sessions": len(
                {item.session for item in split.validation}
            ),
            "test_sessions": len({item.session for item in split.test}),
            "eligible_queries": len(queries),
            "warm_targets": warm_targets,
            "cold_targets": len(queries) - warm_targets,
            "autoplay_off_queries": autoplay_off_queries,
        },
        "models": model_results,
    }


def _load_listens(root: Path) -> list[Listen]:
    import importlib

    ml_data = importlib.import_module("amstats.discovery.ml_data")

    return list(ml_data.load(root))


def load_rankers() -> dict[str, Model]:
    import importlib

    ml_baselines = importlib.import_module("experiments.ml_baselines")
    ml_vectors = importlib.import_module("amstats.discovery.ml_vectors")

    return {
        "Popularity": ml_baselines.Popularity(),
        "Recency": ml_baselines.Recency(),
        "SessionKNN": ml_baselines.SessionKNN(),
        "PPMISVD": ml_vectors.PPMISVD(),
        "EASE": ml_vectors.EASE(),
    }


def run_benchmark(
    listens: Iterable[Listen],
    *,
    split: str = "validation",
    rankers: dict[str, Model] | None = None,
    cutoff: int = CUTOFF,
) -> dict[str, Any]:
    split_result = split_listens(listens)
    return evaluate(
        load_rankers() if rankers is None else rankers,
        split_result,
        split_name=split,
        cutoff=cutoff,
    )


def default_output_path(split: str) -> Path:
    return DEFAULT_OUTPUT_DIR / f"ml_benchmark_{split}.json"


def write_report(report: dict[str, Any], path: Path) -> None:
    private_io.write_json_atomic(
        path,
        report,
        sort_keys=True,
        ensure_ascii=True,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Run deterministic next-track benchmark on local history."
    )
    parser.add_argument("--input", required=True, type=Path)
    parser.add_argument(
        "--test",
        action="store_true",
        help="evaluate explicit final untouched test split instead of validation",
    )
    parser.add_argument("--output", type=Path, default=None)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    split_name = "test" if args.test else "validation"
    output = args.output or default_output_path(split_name)
    from amstats.storage import export_cache
    from amstats.discovery import ml_data

    key = None
    try:
        activity_dir = ml_data.events_module.dashboard.locate_activity_dir(args.input)
        from types import SimpleNamespace

        modules = [sys.modules[__name__], ml_data]
        for fq_name in (
            "experiments.ml_baselines",
            "amstats.discovery.ml_vectors",
            "amstats.discovery.ml_contract",
            "amstats.metrics.sessions",
            "amstats.storage.event_cache",
            "amstats.ingestion.events",
            "amstats.reports.dashboard",
            "amstats.metrics.history",
            "amstats.ingestion.library",
            "amstats.ingestion.segments",
            "amstats.ingestion.music_metadata",
        ):
            module = sys.modules.get(fq_name)
            if module is not None:
                modules.append(module)
            else:
                path = _ANALYSIS_DIR.joinpath(*fq_name.split(".")).with_suffix(".py")
                if path.is_file():
                    modules.append(
                        SimpleNamespace(__name__=fq_name, __file__=str(path))
                    )
        key = export_cache.compute_key(
            "ml_benchmark",
            1,
            inputs=[
                ("play_activity", activity_dir / ml_data.events_module.library.PLAY_ACTIVITY_CSV),
                ("tracks", activity_dir / ml_data.events_module.library.TRACKS_ZIP),
                ("daily_tracks", activity_dir / ml_data.events_module.library.DAILY_TRACKS_CSV),
            ],
            options={
                "input": str(args.input),
                "test": bool(args.test),
                "output": str(output),
            },
            modules=modules,
        )
        cached = export_cache.load_cached(
            "ml_benchmark", 1, key, ["report", "stdout"]
        )
        if cached is not None:
            output.parent.mkdir(parents=True, exist_ok=True)
            export_cache.write_atomic_bytes(output, cached["report"])
            sys.stdout.write(cached["stdout"].decode("utf-8"))
            return 0
    except Exception:
        key = None
    listens = _load_listens(args.input)
    report = run_benchmark(listens, split=split_name)
    write_report(report, output)

    counts = report["counts"]
    lines = [
        f"split={split_name} cutoff={report['cutoff']} "
        f"queries={counts['eligible_queries']} "
        f"warm={counts['warm_targets']} cold={counts['cold_targets']} "
        f"autoplay_off={counts['autoplay_off_queries']}",
        f"train_events={counts['train_events']} "
        f"catalog={counts['train_catalog']} "
        f"purged_crossing_sessions={counts['purged_crossing_sessions']} "
        f"purged_overlaps={counts['purged_training_overlap_events'] + counts['purged_validation_overlap_events']}",
    ]
    for name in sorted(report["models"]):
        metrics = report["models"][name]
        repeat = metrics["repeat_targets"]
        different = metrics["different_targets"]
        warm = metrics["warm"]
        cold = metrics["cold"]
        lines.append(
            f"{name}: recall@10={metrics['recall_at_10']:.6f} "
            f"ndcg@10={metrics['ndcg_at_10']:.6f} "
            f"warm_recall@10={warm['recall_at_10']:.6f} "
            f"warm_ndcg@10={warm['ndcg_at_10']:.6f} "
            f"warm_support={warm['support']} "
            f"cold_recall@10={cold['recall_at_10']:.6f} "
            f"cold_ndcg@10={cold['ndcg_at_10']:.6f} "
            f"cold_support={cold['support']} "
            f"coverage={metrics['catalog_coverage']:.6f} "
            f"novelty={metrics['novelty']:.6f} support={metrics['support']} "
            f"repeat_support={repeat['support']} "
            f"repeat_hits_at_10={repeat['hits_at_10']} "
            f"different_support={different['support']} "
            f"different_recall@10={different['recall_at_10']:.6f} "
            f"different_ndcg@10={different['ndcg_at_10']:.6f}"
        )
    lines.append(f"wrote {output}")
    stdout_text = "\n".join(lines) + "\n"
    sys.stdout.write(stdout_text)
    if key is not None:
        export_cache.store_cached(
            "ml_benchmark",
            1,
            key,
            {
                "report": Path(output).read_bytes(),
                "stdout": stdout_text.encode("utf-8"),
            },
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
