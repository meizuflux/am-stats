
from __future__ import annotations

import random
import unittest

import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from experiments.ml_contract import Listen

np = EASE = PPMISVD = None


def _load_heavy() -> None:
    global np, EASE, PPMISVD
    if EASE is not None:
        return
    import numpy as _np
    from experiments.ml_vectors import EASE as _EASE, PPMISVD as _PPMISVD
    np, EASE, PPMISVD = _np, _EASE, _PPMISVD


class _VectorTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        _load_heavy()


def listen(track: str, session: int) -> Listen:
    return Listen(
        track=track,
        session=session,
        start_ms=session * 1_000_000,
        end_ms=session * 1_000_000 + 180_000,
        duration_ms=180_000,
        autoplay=False,
        shuffle=False,
    )


def flat_sessions(sessions: list[list[str]]) -> list[Listen]:
    return [
        listen(track, session_id)
        for session_id, tracks in enumerate(sessions)
        for track in tracks
    ]


def planted_sessions() -> list[list[str]]:
    rng = random.Random(7)
    noise = [f"n{i}" for i in range(12)]
    sessions: list[list[str]] = []
    for _ in range(24):
        sessions.append(["a", "b"])
    for i in range(6):
        sessions.append(["a", noise[i]])
        sessions.append(["b", noise[(i + 6) % 12]])
    for _ in range(50):
        size = rng.randint(2, 4)
        sessions.append(rng.sample(noise, size))
    return sessions


class RankerContractTests(_VectorTestCase):
    def test_construct_no_args_and_attributes(self) -> None:
        svd = PPMISVD()
        ease = EASE()
        self.assertEqual(svd.recommend([], k=3), [])
        self.assertEqual(ease.recommend([], k=3), [])
        self.assertEqual(svd.lookup("missing"), None)
        self.assertEqual(ease.lookup("missing"), None)
        self.assertGreater(svd.dimensions, 0)
        self.assertEqual(ease.max_tracks, 1500)
        self.assertEqual(EASE(max_tracks=5000).max_tracks, 1500)

    def test_tiny_sessions_binary_and_deterministic_popularity(self) -> None:
        sessions = [["t1", "t2", "t1"], ["t1"], []]
        rows = flat_sessions(sessions)
        for ranker in (PPMISVD(), EASE()):
            ranker.fit(rows)
            self.assertEqual(set(ranker.vocabulary), {"t1", "t2"})
            self.assertEqual(ranker.popularity, {"t1": 2, "t2": 1})
            self.assertEqual(ranker.recommend([], k=2), ["t1", "t2"])
            self.assertEqual(ranker.recommend([], k=10), ["t1", "t2"])
            self.assertEqual(ranker.recommend([], k=0), [])
            recs = ranker.recommend([listen("t2", 99)], k=2)
            self.assertEqual(len(recs), len(set(recs)))
            self.assertTrue(set(recs) <= set(ranker.vocabulary))

    def test_nested_sessions_match_flat_rows(self) -> None:
        sessions = planted_sessions()[:12]
        flat = flat_sessions(sessions)
        for cls in (PPMISVD, EASE):
            a, b = cls(), cls()
            a.fit(flat)
            b.fit(sessions)
            self.assertEqual(a.vocabulary, b.vocabulary)
            self.assertEqual(
                a.recommend([listen("a", 0)], k=5),
                b.recommend(["a"], k=5),
            )

    def test_reset_and_refit_clear_old_state(self) -> None:
        for cls in (PPMISVD, EASE):
            ranker = cls()
            ranker.fit(flat_sessions([["old1", "old2"], ["old1"]]))
            self.assertIsNotNone(ranker.lookup("old1"))
            ranker.reset()
            self.assertEqual(ranker.vocabulary, ())
            self.assertIsNone(ranker.lookup("old1"))
            self.assertEqual(ranker.recommend(["old1"], k=3), [])
            ranker.fit(flat_sessions([["new1", "new2"], ["new2"]]))
            self.assertNotIn("old1", ranker.vocabulary)
            self.assertIsNone(ranker.lookup("old1"))
            self.assertEqual(ranker.recommend([], k=3), ["new2", "new1"])

    def test_cold_and_unknown_prefix_fall_back_to_popularity(self) -> None:
        sessions = [["p", "q"], ["p", "q"], ["p", "r"], ["q"], ["r"]]
        for cls in (PPMISVD, EASE):
            ranker = cls()
            ranker.fit(flat_sessions(sessions))
            expected = ["p", "q", "r"]
            self.assertEqual(ranker.recommend([], k=3), expected)
            self.assertEqual(
                ranker.recommend([listen("unknown", 1)], k=3), expected
            )
            self.assertEqual(
                ranker.recommend([listen("cold1", 1), listen("cold2", 2)], k=3),
                expected,
            )


class PPMISVDTests(_VectorTestCase):
    def test_vectors_lookup_and_seeded_determinism(self) -> None:
        rows = flat_sessions(planted_sessions())
        first, second = PPMISVD(dimensions=8, seed=11), PPMISVD(dimensions=8, seed=11)
        first.fit(rows)
        second.fit(rows)
        self.assertEqual(set(first.vectors), set(first.vocabulary))
        vec = first.lookup("a")
        self.assertIsNotNone(vec)
        assert vec is not None
        self.assertEqual(vec.shape, (8,))
        self.assertTrue(np.isfinite(vec).all())
        # lookup returns a copy, not internal mutable state
        vec[:] = 999.0
        np.testing.assert_allclose(first.lookup("a"), second.lookup("a"))
        for track in first.vocabulary:
            np.testing.assert_allclose(
                first.vectors[track], second.vectors[track], rtol=0, atol=0
            )
        self.assertEqual(
            first.recommend([listen("a", 0)], k=5),
            second.recommend([listen("a", 0)], k=5),
        )

    def test_planted_affinity_recommended(self) -> None:
        ranker = PPMISVD(dimensions=8, seed=0)
        ranker.fit(flat_sessions(planted_sessions()))
        recs = ranker.recommend([listen("a", 0)], k=3)
        self.assertIn("b", recs[:2])
        neighbors = ranker.neighbors("a", k=2)
        self.assertNotIn("a", neighbors)
        self.assertIn("b", neighbors)
        self.assertIn("a", ranker.recommend([listen("b", 0)], k=2))

    def test_unknown_alongside_known_prefix(self) -> None:
        ranker = PPMISVD(dimensions=8, seed=0)
        ranker.fit(flat_sessions(planted_sessions()))
        mixed = ranker.recommend(
            [listen("unknown", 0), listen("a", 0)], k=3
        )
        self.assertIn("b", mixed[:2])

    def test_tiny_zero_signal_falls_back(self) -> None:
        ranker = PPMISVD(dimensions=4)
        ranker.fit([["a"], ["a"]])
        recs = ranker.recommend([listen("a", 0)], k=2)
        self.assertEqual(recs, ["a"])
        np.testing.assert_allclose(ranker.lookup("a"), np.zeros(4))
        ranker.fit([["a", "b"], ["a", "b"]])
        recs = ranker.recommend([listen("a", 0)], k=2)
        self.assertEqual(set(recs), {"a", "b"})


class EASETests(_VectorTestCase):
    def test_planted_affinity_recommended(self) -> None:
        ranker = EASE()
        ranker.fit(flat_sessions(planted_sessions()))
        recs = ranker.recommend([listen("a", 0)], k=3)
        self.assertIn("b", recs[:2])
        self.assertIn("a", ranker.recommend([listen("b", 0)], k=2))
        row = ranker.lookup("a")
        self.assertIsNotNone(row)
        assert row is not None
        self.assertEqual(row.shape, (len(ranker.vocabulary),))
        self.assertEqual(row[ranker.vocabulary.index("a")], 0.0)

    def test_top_track_cap_limits_solve_and_uses_fallback(self) -> None:
        sessions = [[f"t{i}", f"t{i + 1}"] for i in range(8)]
        ranker = EASE(max_tracks=3)
        ranker.fit(flat_sessions(sessions))
        self.assertEqual(len(ranker.vocabulary), 9)
        self.assertEqual(ranker._weights.shape, (3, 3))
        self.assertIsNone(ranker.lookup("t0"))
        self.assertIsNone(ranker.lookup("t8"))
        self.assertIsNotNone(ranker.lookup("t1"))
        recs = ranker.recommend([listen("t8", 0)], k=9)
        self.assertEqual(len(recs), 9)
        self.assertEqual(set(recs), set(ranker.vocabulary))
        self.assertEqual(recs[0], "t1")



class PPMISVDLargeTests(_VectorTestCase):
    def test_sparse_path_and_cap_on_more_tracks(self) -> None:
        tracks = [f"t{i:03d}" for i in range(150)]
        sessions = [
            [tracks[i], tracks[(i + 1) % len(tracks)], tracks[(i + 7) % len(tracks)]]
            for i in range(150)
        ]
        ranker = PPMISVD(dimensions=6, max_tracks=140, seed=3)
        ranker.fit(sessions)
        self.assertEqual(len(ranker.vocabulary), 150)
        self.assertEqual(len(ranker.vectors), 150)
        # t149 is among the 10 least-frequent ties cut by track id ordering
        self.assertIsNone(ranker._index.get("t149"))
        np.testing.assert_allclose(ranker.lookup("t149"), np.zeros(6))
        again = PPMISVD(dimensions=6, max_tracks=140, seed=3)
        again.fit(sessions)
        np.testing.assert_allclose(ranker.lookup("t000"), again.lookup("t000"))
        recs = ranker.recommend([], k=5)
        self.assertEqual(recs, again.recommend([], k=5))
        self.assertEqual(len(recs), 5)


if __name__ == "__main__":
    unittest.main()
