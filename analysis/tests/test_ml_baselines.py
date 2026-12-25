#!/usr/bin/env python3
"""Synthetic tests for analysis/ml_baselines.py (no real export data)."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
if str(_THIS_DIR) not in sys.path:
    sys.path.insert(0, str(_THIS_DIR))

from experiments.ml_baselines import Popularity, Recency, SessionKNN  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402

HOUR_MS = 3_600_000
DAY_MS = 86_400_000


def _listen(track: str, session: int, start_ms: int, *, dur: int = 1000) -> Listen:
    return Listen(
        track=track,
        session=session,
        start_ms=start_ms,
        end_ms=start_ms + dur,
        duration_ms=dur,
        autoplay=False,
        shuffle=False,
    )


def _seq(tracks: list[str], session: int, start_ms: int = 0) -> list[Listen]:
    return [_listen(track, session, start_ms + i * 60_000) for i, track in enumerate(tracks)]


class PopularityTests(unittest.TestCase):
    def test_frequency_and_deterministic_ties(self) -> None:
        train = _seq(["b", "a", "b", "c", "d", "c"], 1) + _seq(["e"], 2)
        ranker = Popularity()
        ranker.fit(train)
        self.assertEqual(ranker.recommend([], k=3), ["b", "c", "a"])
        self.assertEqual(ranker.recommend([], k=10), ["b", "c", "a", "d", "e"])

    def test_cold_empty_and_k_bounds(self) -> None:
        ranker = Popularity()
        self.assertEqual(ranker.recommend([], k=3), [])
        ranker.fit([])
        self.assertEqual(ranker.recommend([], k=3), [])
        ranker.fit(_seq(["a", "b"], 1))
        self.assertEqual(ranker.recommend([], k=0), [])
        self.assertEqual(ranker.recommend([], k=-2), [])
        self.assertEqual(ranker.recommend([], k=1), ["a"])

    def test_fit_resets_state(self) -> None:
        ranker = Popularity()
        ranker.fit(_seq(["old", "old"], 1))
        self.assertEqual(ranker.recommend([], k=1), ["old"])
        ranker.fit(_seq(["new"], 2))
        self.assertEqual(ranker.recommend([], k=5), ["new"])
        ranker.fit([])
        self.assertEqual(ranker.recommend([], k=5), [])


class RecencyTests(unittest.TestCase):
    def test_decays_from_last_training_time(self) -> None:
        last = 10 * DAY_MS
        train = [_listen("old", 1, last - 7 * DAY_MS + i) for i in range(32)]
        train += [
            _listen("mid", 2, last - 3 * DAY_MS),
            _listen("fresh", 3, last),
        ]
        ranker = Recency(half_life_ms=DAY_MS)
        ranker.fit(train)
        # 32 plays seven half-lives old outweigh one mid-age play.
        self.assertEqual(ranker.recommend([], k=3), ["fresh", "old", "mid"])

    def test_reference_is_training_only_and_ties(self) -> None:
        train = [_listen("tie_b", 1, 5 * DAY_MS), _listen("tie_a", 1, 5 * DAY_MS)]
        ranker = Recency()
        ranker.fit(train)
        # Prefix timestamps far in the future must not affect scores.
        prefix = [_listen("x", 9, 99 * DAY_MS)]
        self.assertEqual(ranker.recommend(prefix, k=5), ["tie_a", "tie_b"])

    def test_cold_empty_and_reset(self) -> None:
        ranker = Recency(half_life_ms=HOUR_MS)
        self.assertEqual(ranker.recommend([], k=2), [])
        ranker.fit([])
        self.assertEqual(ranker.recommend([], k=2), [])
        ranker.fit(_seq(["a"], 1))
        self.assertEqual(ranker.recommend([], k=1), ["a"])
        ranker.fit(_seq(["b"], 2))
        self.assertEqual(ranker.recommend([], k=5), ["b"])
        with self.assertRaises(ValueError):
            Recency(half_life_ms=0)


class SessionKNNTests(unittest.TestCase):
    def test_session_similarity_and_next_track(self) -> None:
        train = (
            _seq(["a", "b", "c"], 1)
            + _seq(["a", "b", "d"], 2)
            + _seq(["a", "b", "d"], 3)
            + _seq(["x", "y"], 4)
        )
        ranker = SessionKNN()
        ranker.fit(train)
        prefix = _seq(["a", "b"], 99)
        self.assertEqual(ranker.recommend(prefix, k=2), ["d", "c"])

    def test_bounded_neighbors(self) -> None:
        train = (
            _seq(["a", "target_one"], 1)
            + _seq(["a", "b", "target_two"], 2)
            + _seq(["a", "b", "c", "target_three"], 3)
        )
        ranker = SessionKNN(max_neighbors=1)
        ranker.fit(train)
        # With one neighbor only the closest session contributes.
        self.assertEqual(ranker.recommend(_seq(["a", "b"], 9)[:2], k=1), ["target_two"])
        ranker_many = SessionKNN(max_neighbors=5)
        ranker_many.fit(train)
        self.assertEqual(ranker_many.recommend(_seq(["a", "b"], 9)[:2], k=1), ["target_two"])
        with self.assertRaises(ValueError):
            SessionKNN(max_neighbors=0)

    def test_cold_prefix_and_fallback(self) -> None:
        train = _seq(["a", "b", "c"], 1) + _seq(["a", "d"], 2)
        ranker = SessionKNN()
        self.assertEqual(ranker.recommend(_seq(["a", "b"], 1), k=3), [])
        ranker.fit(train)
        # Unknown prefix track falls back to popularity.
        self.assertEqual(ranker.recommend(_seq(["zzz"], 7), k=2), ["a", "b"])
        self.assertEqual(ranker.recommend([], k=2), ["a", "b"])
        # Similar session ends at match: fall back to popularity for slots.
        result = ranker.recommend(_seq(["b"], 8), k=5)
        self.assertEqual(result[0], "c")
        self.assertEqual(len(result), 4)
        self.assertEqual(len(result), len(set(result)))
        self.assertEqual(set(result), {"a", "b", "c", "d"})

    def test_repeats_ties_and_fit_reset(self) -> None:
        train = (
            _seq(["a", "a", "b", "b"], 1)
            + _seq(["a", "b"], 2)
            + _seq(["c", "c"], 3)
        )
        ranker = SessionKNN()
        ranker.fit(train)
        # Repeated tracks collapse to distinct session membership; no next
        # track follows the final repeat, so popularity fallback applies.
        self.assertEqual(ranker.recommend(_seq(["b"], 4), k=2), ["a", "b"])
        self.assertEqual(ranker.recommend(_seq(["a"], 4), k=0), [])
        ranker.fit(_seq(["new", "next"], 10))
        self.assertEqual(ranker.recommend(_seq(["new"], 11), k=3), ["next", "new"])
        self.assertEqual(ranker.recommend(_seq(["a"], 12), k=2), ["new", "next"])

    def test_duplicate_session_repeats_and_deterministic(self) -> None:
        train = [
            _listen("k", 2, 0),
            _listen("z", 2, 10_000),
            _listen("k", 1, 5_000),
            _listen("a", 1, 5_000),
            _listen("z", 1, 20_000),
        ]
        first = SessionKNN()
        first.fit(train)
        second = SessionKNN()
        second.fit(train)
        self.assertEqual(first.recommend([_listen("k", 9, 0)], k=5),
                         second.recommend([_listen("k", 9, 0)], k=5))
        # Session 1 mixes k/a/z with equal timestamps ordered deterministically.
        result = first.recommend([_listen("k", 9, 0)], k=2)
        self.assertEqual(len(result), 2)
        self.assertEqual(len(set(result)), 2)


if __name__ == "__main__":
    unittest.main()
