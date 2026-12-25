#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/ml_benchmark.py (no personal data)."""

from __future__ import annotations

import contextlib
import io
import json
import math
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from experiments import ml_benchmark  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402


def listen(
    track: str,
    session: int,
    start_ms: int,
    *,
    end_ms: int | None = None,
    duration_ms: int = 1,
    autoplay: bool | None = True,
    shuffle: bool | None = False,
) -> Listen:
    if end_ms is None:
        end_ms = start_ms + duration_ms
    return Listen(
        track=track,
        session=session,
        start_ms=start_ms,
        end_ms=end_ms,
        duration_ms=duration_ms,
        autoplay=autoplay,
        shuffle=shuffle,
    )


def base_split(
    train: list[Listen],
    validation: list[Listen],
    test: list[Listen] | None = None,
) -> ml_benchmark.SplitResult:
    test = test or []
    return ml_benchmark.SplitResult(
        train=tuple(train),
        validation=tuple(validation),
        test=tuple(test),
        input_events=len(train) + len(validation) + len(test),
        purged_crossing_sessions=0,
        purged_crossing_events=0,
        purged_training_overlap_events=0,
        purged_validation_overlap_events=0,
    )


class RecordingRanker:
    def __init__(self, recommendations: dict[str, list[str]] | None = None) -> None:
        self.recommendations = recommendations or {}
        self.fit_calls: list[list[Listen]] = []
        self.prefix_calls: list[list[Listen]] = []
        self.k_calls: list[int] = []

    def fit(self, train: list[Listen]) -> None:
        self.fit_calls.append(list(train))

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        self.prefix_calls.append(list(prefix))
        self.k_calls.append(k)
        first = prefix[0].track
        return list(self.recommendations.get(first, []))


class SplitTests(unittest.TestCase):
    def test_quantile_split_purges_crossing_session(self) -> None:
        events: list[Listen] = []
        for session in range(7):
            events.append(listen(f"T{session}a", session, session * 2))
            events.append(listen(f"T{session}b", session, session * 2 + 1))
        # 14 train events; positions 14-16 validation; 17-19 test.
        events.append(listen("CROSS1", 99, 14))
        events.append(listen("V1", 8, 15))
        events.append(listen("V2", 8, 16))
        events.append(listen("T1", 9, 17))
        events.append(listen("T2", 9, 18))
        events.append(listen("CROSS2", 99, 19))

        split = ml_benchmark.split_listens(events)
        self.assertEqual(split.input_events, 20)
        self.assertEqual(split.purged_crossing_sessions, 1)
        self.assertEqual(split.purged_crossing_events, 2)
        self.assertEqual(split.purged_training_overlap_events, 0)
        self.assertEqual(split.purged_validation_overlap_events, 0)
        self.assertEqual(len(split.train), 14)
        self.assertEqual({e.session for e in split.train}, set(range(7)))
        self.assertEqual(len(split.validation), 2)
        self.assertEqual({e.session for e in split.validation}, {8})
        self.assertEqual(len(split.test), 2)
        self.assertEqual({e.session for e in split.test}, {9})
        self.assertNotIn(99, {e.session for e in split.train + split.validation + split.test})

    def test_purges_training_event_overlapping_heldout(self) -> None:
        events = [listen(f"F{i}", 100 + i, i) for i in range(12)]
        events.extend(
            [
                listen("A", 0, 12, end_ms=13),
                listen("B", 0, 13, end_ms=200),
                listen("C", 1, 100, end_ms=101),
                listen("D", 1, 101, end_ms=102),
                listen("G", 1, 102, end_ms=103),
                listen("E", 2, 200, end_ms=201),
                listen("F", 2, 201, end_ms=202),
                listen("H", 2, 202, end_ms=203),
            ]
        )
        split = ml_benchmark.split_listens(events)
        self.assertEqual(split.purged_crossing_sessions, 0)
        self.assertEqual(split.purged_training_overlap_events, 1)
        self.assertEqual([e.track for e in split.train], [f"F{i}" for i in range(12)] + ["A"])
        self.assertEqual([e.track for e in split.validation], ["C", "D", "G"])
        self.assertEqual([e.track for e in split.test], ["E", "F", "H"])

    def test_validation_overlap_with_test_is_purged(self) -> None:
        train = [listen(f"A{i}", 0, i) for i in range(14)]
        events = train + [
            listen("V", 1, 100, end_ms=300),
            listen("V2", 1, 101, end_ms=102),
            listen("V3", 1, 103, end_ms=104),
            listen("T", 2, 200, end_ms=201),
            listen("T2", 2, 201, end_ms=202),
            listen("T3", 2, 202, end_ms=203),
        ]
        split = ml_benchmark.split_listens(events)
        self.assertEqual(split.purged_crossing_sessions, 0)
        self.assertEqual(split.purged_validation_overlap_events, 1)
        self.assertEqual([e.track for e in split.validation], ["V2", "V3"])
        self.assertEqual([e.track for e in split.test], ["T", "T2", "T3"])

    def test_empty_and_tie_order_are_deterministic(self) -> None:
        empty = ml_benchmark.split_listens([])
        self.assertEqual(empty.train, ())
        self.assertEqual(empty.validation, ())
        self.assertEqual(empty.test, ())
        events = [listen("B", 2, 0), listen("A", 1, 0)]
        first = ml_benchmark.split_listens(events)
        second = ml_benchmark.split_listens(list(reversed(events)))
        self.assertEqual(first, second)


class QueryTests(unittest.TestCase):
    def test_one_query_after_first_play_target_second_prefix_only(self) -> None:
        events = [
            listen("P1", 5, 10),
            listen("P2", 5, 20, autoplay=False),
            listen("P3", 5, 30),
            listen("SINGLE", 6, 40),
            listen("Q1", 7, 50),
            listen("Q2", 7, 60),
        ]
        queries = ml_benchmark.build_queries(events)
        self.assertEqual([q.session for q in queries], [5, 7])
        self.assertEqual(queries[0].target.track, "P2")
        self.assertEqual(len(queries[0].prefix), 1)
        self.assertEqual(queries[0].prefix[0].track, "P1")
        self.assertEqual(queries[1].target.track, "Q2")
        self.assertEqual(queries[1].prefix[0].track, "Q1")


class MetricTests(unittest.TestCase):
    def setUp(self) -> None:
        train = [
            listen("A", 0, 0),
            listen("B", 0, 1),
            listen("A", 1, 2),
            listen("C", 1, 3),
            listen("B", 2, 4),
        ]
        validation = [
            listen("P1", 10, 100),
            listen("B", 10, 101, autoplay=True),
            listen("P1", 11, 102),
            listen("Z", 11, 103, autoplay=False),
            listen("P2", 12, 104),
            listen("C", 12, 105, autoplay=True),
            listen("ONLY", 13, 106),
        ]
        self.split = base_split(train, validation)
        self.ranker = RecordingRanker(
            {
                "P1": ["B", "A"],
                "P2": ["A", "B", "C"],
            }
        )
        # Make query 11 return a cold held-out track that must be filtered.
        original = self.ranker.recommend

        def recommend(prefix: list[Listen], *, k: int) -> list[str]:
            result = original(prefix, k=k)
            if prefix[0].session == 11:
                return ["A", "Z", "C"]
            return result

        self.ranker.recommend = recommend  # type: ignore[method-assign]

    def test_recall_ndcg_coverage_novelty_and_breakdowns(self) -> None:
        report = ml_benchmark.evaluate(
            {"Spy": self.ranker}, self.split, split_name="validation"
        )
        self.assertEqual(report["split"], "validation")
        self.assertEqual(report["cutoff"], 10)
        counts = report["counts"]
        self.assertEqual(counts["eligible_queries"], 3)
        self.assertEqual(counts["warm_targets"], 2)
        self.assertEqual(counts["cold_targets"], 1)
        self.assertEqual(counts["autoplay_off_queries"], 1)

        metrics = report["models"]["Spy"]
        self.assertEqual(metrics["cutoff"], 10)
        self.assertEqual(metrics["support"], 3)
        self.assertAlmostEqual(metrics["recall_at_10"], 2 / 3, places=6)
        self.assertAlmostEqual(metrics["ndcg_at_10"], 0.5, places=6)
        self.assertAlmostEqual(metrics["catalog_coverage"], 1.0, places=6)
        self.assertEqual(metrics["breakdowns"]["warm"]["support"], 2)
        self.assertEqual(metrics["warm"], metrics["breakdowns"]["warm"])
        self.assertEqual(metrics["cold"], metrics["breakdowns"]["cold"])
        self.assertAlmostEqual(
            metrics["breakdowns"]["warm"]["recall_at_10"], 1.0, places=6
        )
        self.assertAlmostEqual(
            metrics["breakdowns"]["warm"]["ndcg_at_10"], 0.75, places=6
        )
        self.assertEqual(metrics["breakdowns"]["cold"]["support"], 1)
        self.assertEqual(metrics["breakdowns"]["cold"]["recall_at_10"], 0.0)
        self.assertEqual(metrics["breakdowns"]["autoplay_off"]["support"], 1)
        self.assertEqual(metrics["breakdowns"]["autoplay_off"]["recall_at_10"], 0.0)

        novelty = (
            5 * (-math.log2(2 / 5)) + 2 * (-math.log2(1 / 5))
        ) / 7
        self.assertAlmostEqual(metrics["novelty"], novelty, places=6)

        self.assertEqual(metrics["repeat_targets"]["support"], 0)
        self.assertEqual(metrics["repeat_targets"]["hits_at_10"], 0)
        self.assertEqual(metrics["different_targets"]["support"], 3)
        self.assertEqual(metrics["different_targets"]["cold_targets"], 1)
        self.assertAlmostEqual(
            metrics["different_targets"]["recall_at_10"], 2 / 3, places=6
        )
        self.assertAlmostEqual(
            metrics["different_targets"]["ndcg_at_10"], 0.5, places=6
        )

        # Existing k=10 scoring plus k=11 different-target rescoring.
        self.assertEqual(len(self.ranker.fit_calls), 1)
        self.assertEqual(len(self.ranker.prefix_calls), 6)
        self.assertTrue(all(len(prefix) == 1 for prefix in self.ranker.prefix_calls))
        self.assertEqual(self.ranker.k_calls, [10, 11, 10, 11, 10, 11])
        self.assertEqual(
            {item.track for item in self.ranker.fit_calls[0]}, {"A", "B", "C"}
        )

    def test_repeat_and_different_target_rules_preserve_overall_scores(self) -> None:
        class SplitKRanker:
            def fit(self, train: list[Listen]) -> None:
                self.tracks = {item.track for item in train}

            def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
                top = ["P"] + [f"F{i}" for i in range(1, 10)]
                if k == 11:
                    return top + ["T"]
                return top[:k]

        train = [listen("P", 0, 0), listen("T", 0, 1)]
        train.extend(listen(f"F{i}", 0, i + 2) for i in range(1, 10))
        validation = [
            listen("P", 1, 10), listen("P", 1, 11),  # repeat target
            listen("P", 2, 12), listen("T", 2, 13),  # different, rank 10 after cut
            listen("P", 3, 14), listen("Z", 3, 15),  # different cold target
        ]
        report = ml_benchmark.evaluate(
            {"Split": SplitKRanker()},
            base_split(train, validation),
            split_name="validation",
        )
        self.assertIn("RepeatFirst", report["models"])
        metrics = report["models"]["Split"]
        self.assertEqual(metrics["support"], 3)
        self.assertAlmostEqual(metrics["recall_at_10"], 1 / 3, places=6)
        self.assertAlmostEqual(metrics["ndcg_at_10"], 1 / 3, places=6)
        self.assertEqual(metrics["repeat_targets"]["support"], 1)
        self.assertEqual(metrics["repeat_targets"]["hits_at_10"], 1)
        self.assertEqual(metrics["repeat_targets"]["hit_rate_at_10"], 1.0)
        self.assertEqual(metrics["different_targets"]["support"], 2)
        self.assertEqual(metrics["different_targets"]["cold_targets"], 1)
        self.assertAlmostEqual(
            metrics["different_targets"]["recall_at_10"], 0.5, places=6
        )
        self.assertAlmostEqual(
            metrics["different_targets"]["ndcg_at_10"],
            0.5 / math.log2(11),
            places=6,
        )

        baseline = report["models"]["RepeatFirst"]
        self.assertEqual(baseline["repeat_targets"]["support"], 1)
        self.assertEqual(baseline["repeat_targets"]["hits_at_10"], 1)
        self.assertEqual(baseline["different_targets"]["support"], 2)
        self.assertAlmostEqual(
            baseline["different_targets"]["recall_at_10"], 0.5, places=6
        )
        self.assertAlmostEqual(
            baseline["different_targets"]["ndcg_at_10"],
            0.5 / math.log2(11),
            places=6,
        )

    def test_repeat_first_baseline_is_train_vocab_only(self) -> None:
        baseline = ml_benchmark.RepeatFirst()
        baseline.fit(
            [
                listen("P", 0, 0),
                listen("T", 0, 1),
                listen("P", 1, 2),
            ]
        )
        repeated = baseline.recommend([listen("T", 2, 3)], k=1)
        self.assertEqual(repeated, ["T"])
        unseen_prefix = baseline.recommend([listen("UNSEEN", 3, 4)], k=10)
        self.assertEqual(unseen_prefix, ["P", "T"])

    def test_cold_target_retained_in_denominator_and_non_train_filtered(self) -> None:
        ranker = RecordingRanker({"P1": ["NOT_IN_TRAIN", "A"]})
        report = ml_benchmark.evaluate(
            {"M": ranker}, base_split([listen("A", 0, 0)], [
                listen("P1", 1, 10), listen("Z", 1, 11),
                listen("P1", 2, 12), listen("A", 2, 13),
            ]),
            split_name="validation",
        )
        metrics = report["models"]["M"]
        self.assertEqual(metrics["support"], 2)
        self.assertEqual(metrics["breakdowns"]["cold"]["support"], 1)
        self.assertEqual(metrics["breakdowns"]["warm"]["support"], 1)
        self.assertAlmostEqual(metrics["recall_at_10"], 0.5, places=6)
        self.assertEqual(metrics["recommendation_count"], 2)
        self.assertAlmostEqual(metrics["catalog_coverage"], 1.0, places=6)

    def test_explicit_test_split_is_evaluated(self) -> None:
        train = [listen("A", 0, 0)]
        validation = [listen("P", 1, 10), listen("A", 1, 11)]
        test = [listen("P", 2, 20), listen("A", 2, 21)]
        ranker = RecordingRanker({"P": ["A"]})
        report = ml_benchmark.evaluate(
            {"M": ranker},
            base_split(train, validation, test),
            split_name="test",
        )
        self.assertEqual(report["split"], "test")
        self.assertEqual(report["counts"]["eligible_queries"], 1)
        self.assertEqual(report["models"]["M"]["recall_at_10"], 1.0)
        self.assertEqual(report["counts"]["fit_split"], "train+validation")
        self.assertEqual(report["counts"]["train_events"], 3)
        self.assertEqual(
            [item.track for item in ranker.fit_calls[0]], ["A", "P", "A"]
        )

    def test_test_refit_purges_test_boundary_and_reports_warm_cold(self) -> None:
        train = [
            listen("A", 0, 0, end_ms=1),
            listen("OVERLAP_TRAIN", 0, 90, end_ms=120),
            listen("CROSS", 2, 50, end_ms=51),
        ]
        validation = [
            listen("V", 1, 10, end_ms=11),
            listen("OVERLAP_VAL", 1, 95, end_ms=200),
        ]
        test = [
            listen("P", 2, 100, end_ms=150),
            listen("A", 2, 151),
        ]
        ranker = RecordingRanker({"P": ["A"]})
        report = ml_benchmark.evaluate(
            {"M": ranker},
            base_split(train, validation, test),
            split_name="test",
        )
        counts = report["counts"]
        self.assertEqual(counts["train_events"], 2)
        self.assertEqual(counts["train_catalog"], 2)
        self.assertEqual(counts["purged_fit_overlap_events"], 2)
        self.assertEqual(counts["purged_fit_crossing_events"], 1)
        self.assertEqual(
            [item.track for item in ranker.fit_calls[0]], ["A", "V"]
        )
        metrics = report["models"]["M"]
        self.assertEqual(metrics["warm"]["support"], 1)
        self.assertEqual(metrics["cold"]["support"], 0)
        self.assertEqual(metrics["warm"]["recall_at_10"], 1.0)

        # Validation keeps the original train-only fit protocol.
        val_ranker = RecordingRanker({"P": ["A"]})
        val_report = ml_benchmark.evaluate(
            {"M": val_ranker},
            base_split(train, validation, test),
            split_name="validation",
        )
        self.assertEqual(val_report["counts"]["fit_split"], "train")
        self.assertEqual(
            [item.track for item in val_ranker.fit_calls[0]],
            ["A", "OVERLAP_TRAIN", "CROSS"],
        )
        self.assertEqual(val_report["counts"]["train_events"], 3)
        self.assertEqual(
            val_report["counts"]["purged_fit_overlap_events"], 0
        )


class LazyAndCliTests(unittest.TestCase):
    def test_import_does_not_load_data_or_model_modules(self) -> None:
        # Discovery imports other tests and their dependencies before running us.
        result = subprocess.run(
            [sys.executable, "-c",
             "import sys; from experiments import ml_benchmark; "
             "loaded = sorted(set(sys.modules) & {'amstats.discovery.ml_data','experiments.ml_baselines','amstats.discovery.ml_vectors','ml_data','ml_baselines','ml_vectors'}); "
             "print(loaded)"],
            cwd=_THIS_DIR, check=True, capture_output=True, text=True,
        )
        self.assertEqual(result.stdout.strip(), "[]")

    def test_default_output_under_local(self) -> None:
        path = ml_benchmark.default_output_path("validation")
        self.assertEqual(path.parent.name, "local")
        self.assertEqual(path.parent.parent.name, "analysis")
        self.assertIn("validation", path.name)

    def _synthetic_listens(self) -> list[Listen]:
        events: list[Listen] = []
        for session in range(7):
            events.append(listen(f"TRAIN{session}A", session, session * 2))
            events.append(listen(f"TRAIN{session}B", session, session * 2 + 1))
        events.append(listen("VAL1", 8, 20))
        events.append(listen("VAL2", 8, 21, autoplay=False))
        events.append(listen("TEST1", 9, 30))
        events.append(listen("TEST2", 9, 31))
        return events

    def _fake_modules(self) -> dict[str, types.ModuleType]:
        data = types.ModuleType("ml_data")
        data.load = lambda root: list(self._synthetic_listens())  # type: ignore[attr-defined]

        baselines = types.ModuleType("ml_baselines")

        class SimpleRanker:
            def fit(self, train: list[Listen]) -> None:
                self.tracks = sorted({item.track for item in train})

            def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
                return self.tracks[:k]

        for name in ("Popularity", "Recency", "SessionKNN"):
            setattr(baselines, name, type(name, (SimpleRanker,), {}))

        vectors = types.ModuleType("ml_vectors")
        for name in ("PPMISVD", "EASE"):
            setattr(vectors, name, type(name, (SimpleRanker,), {}))
        return {
            "amstats.discovery.ml_data": data,
            "experiments.ml_baselines": baselines,
            "amstats.discovery.ml_vectors": vectors,
        }

    def test_cli_lazy_registry_validation_and_test_deterministic_aggregate(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            out_val = tmp_path / "val.json"
            out_test = tmp_path / "test.json"
            with mock.patch.dict(sys.modules, self._fake_modules()):
                stdout = io.StringIO()
                with contextlib.redirect_stdout(stdout):
                    code = ml_benchmark.main(
                        ["--input", str(tmp_path / "input"), "--output", str(out_val)]
                    )
                self.assertEqual(code, 0)
                second = tmp_path / "val2.json"
                with contextlib.redirect_stdout(io.StringIO()):
                    ml_benchmark.main(
                        ["--input", str(tmp_path / "input"), "--output", str(second)]
                    )
                test_stdout = io.StringIO()
                with contextlib.redirect_stdout(test_stdout):
                    ml_benchmark.main(
                        [
                            "--input",
                            str(tmp_path / "input"),
                            "--test",
                            "--output",
                            str(out_test),
                        ]
                    )

            payload_val = out_val.read_text(encoding="utf-8")
            self.assertEqual(payload_val, second.read_text(encoding="utf-8"))
            report = json.loads(payload_val)
            test_report = json.loads(out_test.read_text(encoding="utf-8"))
            self.assertEqual(report["split"], "validation")
            self.assertEqual(test_report["split"], "test")
            self.assertEqual(
                sorted(report["models"]),
                [
                    "EASE",
                    "PPMISVD",
                    "Popularity",
                    "Recency",
                    "RepeatFirst",
                    "SessionKNN",
                ],
            )
            self.assertEqual(report["counts"]["eligible_queries"], 1)
            self.assertEqual(test_report["counts"]["eligible_queries"], 1)
            self.assertEqual(report["counts"]["cold_targets"], 1)
            self.assertEqual(test_report["counts"]["cold_targets"], 1)
            for text in (payload_val, stdout.getvalue()):
                self.assertNotIn("TRAIN", text)
                self.assertNotIn("VAL1", text)
            self.assertEqual(
                list(report["models"]), sorted(report["models"])
            )


if __name__ == "__main__":
    unittest.main()
