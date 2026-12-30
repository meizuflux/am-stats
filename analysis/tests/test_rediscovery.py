#!/usr/bin/env python3
"""Synthetic tests for experiments/rediscovery.py (no real export data)."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from experiments.ml_contract import Listen  # noqa: E402

# Kept local so importing this test module does not pull in NumPy at collection time.
DAY_MS = 86_400_000
FORGET_MS = 30 * DAY_MS
RediscoveryRanker = None


def _load_heavy() -> None:
    global DAY_MS, FORGET_MS, RediscoveryRanker
    if RediscoveryRanker is not None:
        return
    from experiments.rediscovery import (
        DAY_MS as _DAY_MS,
        FORGET_MS as _FORGET_MS,
        RediscoveryRanker as _RediscoveryRanker,
    )
    DAY_MS, FORGET_MS, RediscoveryRanker = _DAY_MS, _FORGET_MS, _RediscoveryRanker


def _listen(track: str, session: int, start_ms: int) -> Listen:
    return Listen(track=track, session=session, start_ms=start_ms, end_ms=start_ms + 1000,
                  duration_ms=1000, autoplay=False, shuffle=False)


def _history() -> list[Listen]:
    rows = [_listen(f"hot{j}", i, i * 60_000 + j * 1000) for i in range(3) for j in range(8)]
    rows += [_listen(f"cold{j}", 3, 5 * DAY_MS + j * 1000) for j in range(8)]
    return sorted(rows, key=lambda item: (item.start_ms, item.session, item.track))


def _returns() -> list[Listen]:
    return [_listen(f"hot{j}", 4, 40 * DAY_MS + j * 1000) for j in range(8)]


CUTOFF = 40 * DAY_MS + 10_000


class RediscoveryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        _load_heavy()

    def test_fallback_recency_boundary_ties_and_limits(self) -> None:
        ranker = RediscoveryRanker()
        history = _history()
        self.assertEqual(ranker.recommend(history, 41 * DAY_MS, k=3), ["cold7", "cold6", "cold5"])
        self.assertEqual(ranker.recommend(history, 41 * DAY_MS, k=0), [])
        self.assertEqual(ranker.recommend([], 41 * DAY_MS), [])
        tie = [_listen("b", 1, 0), _listen("a", 2, 0)]
        self.assertEqual(ranker.recommend(tie, FORGET_MS), ["a", "b"])
        boundary = [_listen("old", 1, 0), _listen("new", 2, 1)]
        self.assertEqual(ranker.recommend(boundary, FORGET_MS), ["old"])
        self.assertEqual(ranker.recommend(boundary, FORGET_MS + 2), ["new", "old"])

    def test_fit_reset_validation_and_empty(self) -> None:
        train = _history() + _returns()
        ranker = RediscoveryRanker(min_pairs=2, epochs=2)
        self.assertIs(ranker.fit(train, CUTOFF), ranker)
        self.assertIsNotNone(ranker._params)
        self.assertIs(ranker.fit(_history(), CUTOFF), ranker)
        self.assertIsNone(ranker._params)
        self.assertIs(ranker.fit([], 0), ranker)
        self.assertEqual(ranker.recommend(_history(), 41 * DAY_MS, k=2), ["cold7", "cold6"])
        for kwargs in ({"hidden": 0}, {"epochs": 0}, {"negatives": 0}, {"min_pairs": 0}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                RediscoveryRanker(**kwargs)

    def test_trained_path_beats_recency_and_is_deterministic(self) -> None:
        train = _history() + _returns()
        history = _history()
        fallback = RediscoveryRanker().recommend(history, 41 * DAY_MS, k=4)
        self.assertEqual(fallback, ["cold7", "cold6", "cold5", "cold4"])
        self.assertEqual(
            RediscoveryRanker().fit(history, CUTOFF).recommend(history, 41 * DAY_MS, k=4),
            fallback,
        )
        ranker = RediscoveryRanker(seed=0, epochs=250)
        ranker.fit(train, CUTOFF)
        got = ranker.recommend(history, 41 * DAY_MS, k=3)
        self.assertEqual(len(got), 3)
        self.assertTrue(all(track.startswith("hot") for track in got), got)
        default = RediscoveryRanker().fit(train, CUTOFF).recommend(history, 41 * DAY_MS, k=4)
        self.assertTrue(all(track.startswith("hot") for track in default), default)
        again = RediscoveryRanker(seed=0, epochs=250).fit(train, CUTOFF)
        self.assertEqual(got, again.recommend(history, 41 * DAY_MS, k=3))
        self.assertEqual(len(ranker.recommend(history, 41 * DAY_MS, k=100)), 16)

    def test_completed_listens_cutoff_and_maturity_boundaries(self) -> None:
        cutoff = 41 * DAY_MS
        old = _listen("old", 1, 0)
        crossing = _listen("old", 2, cutoff - 500)
        self.assertEqual(RediscoveryRanker().recommend([old, crossing], cutoff), ["old"])
        complete = _listen("old", 3, cutoff - 1000)  # ends exactly at cutoff
        self.assertEqual(RediscoveryRanker().recommend([old, complete], cutoff), [])

        ranker = RediscoveryRanker(min_pairs=1, negatives=1, epochs=1)
        crossing_train = [_listen("a", 1, 0), _listen("b", 1, 1000),
                          _listen("a", 2, CUTOFF - 500)]
        self.assertIsNone(ranker.fit(crossing_train, CUTOFF)._params)
        complete_train = [_listen("a", 1, 0), _listen("b", 1, 1000),
                          _listen("a", 2, CUTOFF - 1000)]
        self.assertIsNotNone(ranker.fit(complete_train, CUTOFF)._params)

        exact = [_listen("a", 1, 0), _listen("b", 1, 0), _listen("a", 2, FORGET_MS)]
        early = [_listen("a", 1, 0), _listen("b", 1, 0), _listen("a", 2, FORGET_MS - 1)]
        self.assertIsNotNone(
            RediscoveryRanker(min_pairs=1, negatives=1, epochs=1)
            .fit(exact, FORGET_MS + 1000)._params
        )
        self.assertIsNone(
            RediscoveryRanker(min_pairs=1, negatives=1, epochs=1)
            .fit(early, FORGET_MS + 1000)._params
        )

    def test_cutoff_invariance_fit_and_recommend(self) -> None:
        base = _history() + _returns()
        future_start = 42 * DAY_MS
        future = [_listen("future", 9, future_start + i) for i in range(100)]
        future += [_listen(f"cold{i}", 10 + i, future_start + 1) for i in range(8)]
        first = RediscoveryRanker(epochs=40).fit(base, CUTOFF)
        second = RediscoveryRanker(epochs=40).fit(base + future, CUTOFF)
        history = _history()
        self.assertEqual(first.recommend(history, 41 * DAY_MS, k=16),
                         second.recommend(history, 41 * DAY_MS, k=16))
        self.assertEqual(first.recommend(history, 41 * DAY_MS, k=16),
                         first.recommend(history + future, 41 * DAY_MS, k=16))
        self.assertEqual(first.recommend(history, CUTOFF, k=16),
                         first.recommend(history + future, CUTOFF, k=16))


if __name__ == "__main__":
    unittest.main()
