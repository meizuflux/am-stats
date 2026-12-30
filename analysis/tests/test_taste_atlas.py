"""Synthetic tests for the TasteAtlas SOM prototype (no raw data)."""

from __future__ import annotations

import unittest

from experiments.ml_contract import Listen

np = TasteAtlas = filter_listens = PPMISVD = None


def _load_heavy() -> None:
    global np, TasteAtlas, filter_listens, PPMISVD
    if TasteAtlas is not None:
        return
    import numpy as _np
    from experiments.taste_atlas import TasteAtlas as _TasteAtlas, filter_listens as _filter_listens
    from experiments.ml_vectors import PPMISVD as _PPMISVD
    np, TasteAtlas, filter_listens, PPMISVD = _np, _TasteAtlas, _filter_listens, _PPMISVD


class _TasteAtlasTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        _load_heavy()


def listen(track: str, session: int, start_ms: int | None = None) -> Listen:
    start = session * 10_000 if start_ms is None else start_ms
    return Listen(
        track=track,
        session=session,
        start_ms=start,
        end_ms=start + 1_000,
        duration_ms=1_000,
        autoplay=False,
        shuffle=False,
    )


class TasteAtlasValidationTests(_TasteAtlasTestCase):
    def test_rejects_bad_inputs_and_hyperparameters(self) -> None:
        atlas = TasteAtlas()
        with self.assertRaises(TypeError):
            atlas.fit([("a", [1.0, 0.0])])  # type: ignore[arg-type]
        with self.assertRaises(TypeError):
            atlas.fit({1: [1.0, 0.0]})  # type: ignore[dict-item]
        for bad in ([], 1.0, [[1.0, 0.0]], [np.nan, 1.0], [np.inf, 0.0], ["x"]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                atlas.fit({"a": bad})
        with self.assertRaises(ValueError):
            atlas.fit({"a": [1.0, 0.0], "b": [1.0, 0.0, 0.0]})
        with self.assertRaises(ValueError):
            atlas.fit({"a": [0.0, 0.0], "b": [1.0, 0.0, 0.0]})
        for kwargs in ({"grid": 1}, {"epochs": 0}, {"seed": -1},
                       {"learning_rate": (0.0, 0.1)},
                       {"learning_rate": (True, 0.1)}, {"radius": (1.0,)}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                TasteAtlas(**kwargs)

    def test_failed_refit_preserves_previous_fit_state(self) -> None:
        atlas = TasteAtlas(grid=4, epochs=2).fit({"a": [1.0, 0.0]})
        before = atlas.coordinates()
        with self.assertRaises(ValueError):
            atlas.fit({"a": [1.0, 0.0], "bad": [1.0, 0.0, 0.0]})
        self.assertEqual(atlas.coordinates(), before)
        with self.assertRaises(TypeError):
            atlas.fit([("bad", [1.0, 0.0])])  # type: ignore[arg-type]
        self.assertEqual(atlas.coordinates(), before)

    def test_zero_vectors_ignored_and_empty_returns_empty_map(self) -> None:
        atlas = TasteAtlas(grid=4, epochs=2)
        self.assertIs(atlas.fit({}), atlas)
        self.assertEqual(atlas.coordinates(), {})
        atlas.fit({"zero": np.zeros(3), "also": [0.0, 0.0, 0.0]})
        self.assertEqual(atlas.coordinates(), {})
        coords = atlas.fit({"z": [0, 0], "a": [1.0, 0.0], "b": [0.0, 1.0]})
        self.assertEqual(coords, atlas)
        self.assertEqual(set(atlas.coordinates()), {"a", "b"})

    def test_input_order_and_refit_are_stable(self) -> None:
        vectors = {
            "a": [1.0, 0.0, 0.0],
            "b": [0.9, 0.1, 0.0],
            "c": [0.0, 1.0, 0.0],
            "d": [0.0, 0.8, 0.2],
            "zero": [0.0, 0.0, 0.0],
        }
        first = TasteAtlas(grid=5, epochs=4, seed=7).fit(vectors).coordinates()
        reversed_vectors = dict(reversed(list(vectors.items())))
        second = TasteAtlas(grid=5, epochs=4, seed=7).fit(
            reversed_vectors
        ).coordinates()
        self.assertEqual(first, second)
        for coord in first.values():
            self.assertEqual(len(coord), 2)
            self.assertTrue(all(isinstance(v, float) for v in coord))
            self.assertTrue(all(0.0 <= v <= 1.0 for v in coord))
        atlas = TasteAtlas(grid=4, epochs=2)
        atlas.fit({"old": [1.0, 0.0]})
        atlas.fit({"new": [0.0, 1.0]})
        self.assertEqual(set(atlas.coordinates()), {"new"})


class TasteAtlasCollisionTests(_TasteAtlasTestCase):
    def test_identical_vectors_get_stable_bounded_unique_offsets(self) -> None:
        vectors = {f"t{i:02d}": np.array([1.0, 0.0, 0.0]) for i in range(12)}
        atlas = TasteAtlas(grid=4, epochs=2, seed=0)
        self.assertIs(atlas.fit(vectors), atlas)
        coords = atlas.coordinates()
        self.assertEqual(len(coords), 12)
        self.assertEqual(len(set(coords.values())), 12)
        xs = [xy[0] for xy in coords.values()]
        ys = [xy[1] for xy in coords.values()]
        cell_width = 1.0 / (atlas.grid - 1)
        self.assertLessEqual(max(xs) - min(xs), cell_width + 1e-12)
        self.assertLessEqual(max(ys) - min(ys), cell_width + 1e-12)
        for x, y in coords.values():
            self.assertTrue(0.0 <= x <= 1.0 and 0.0 <= y <= 1.0)
        again = TasteAtlas(grid=4, epochs=2, seed=0).fit(
            dict(reversed(list(vectors.items())))
        ).coordinates()
        self.assertEqual(coords, again)


class TasteAtlasTrainedPathTests(_TasteAtlasTestCase):
    def test_trained_ppmisvd_vectors_map_to_unique_normalized_coords(self) -> None:
        sessions = [["a", "b"]] * 20 + [["c", "d"]] * 20 + [["solo"]]
        rows = [listen(track, sid) for sid, tracks in enumerate(sessions)
                for track in tracks]
        svd = PPMISVD(dimensions=8, max_tracks=20, seed=0)
        svd.fit(rows)
        nonzero = {t for t, v in svd.vectors.items() if np.linalg.norm(v) > 0}
        self.assertNotIn("solo", nonzero)
        atlas = TasteAtlas(grid=6, epochs=5, seed=0)
        self.assertIs(atlas.fit(svd.vectors), atlas)
        coords = atlas.coordinates()
        self.assertEqual(set(coords), nonzero)
        self.assertEqual(len(set(coords.values())), len(coords))
        for x, y in coords.values():
            self.assertTrue(np.isfinite(x) and np.isfinite(y))
            self.assertTrue(0.0 <= x <= 1.0 and 0.0 <= y <= 1.0)
        repeated = TasteAtlas(grid=6, epochs=5, seed=0).fit(
            svd.vectors
        ).coordinates()
        self.assertEqual(coords, repeated)

    def test_temporal_filter_excludes_future_and_is_cutoff_invariant(self) -> None:
        past = [listen("a", 0, 0), listen("b", 0, 1_000),
                listen("c", 1, 5_000), listen("a", 1, 5_000)]
        cutoff = 6_000  # all past rows end at or before cutoff
        crossing = listen("d", 2, cutoff - 1)  # ends after cutoff: excluded
        future_a = [listen("e", 3, cutoff + 1_000),
                    listen("f", 4, cutoff + 20_000)]
        future_b = [listen("g", 3, cutoff + 1_000),
                    listen("h", 5, cutoff + 30_000)]
        first = filter_listens(past + [crossing] + future_a, cutoff)
        second = filter_listens(past + [crossing] + future_b, cutoff)
        self.assertEqual(first, second)
        self.assertEqual(len(first), len(past))
        self.assertNotIn(crossing, first)
        self.assertNotIn("e", {row.track for row in first})
        coords = []
        for rows in (past + [crossing] + future_a, past + [crossing] + future_b):
            filtered = filter_listens(rows, cutoff)
            svd = PPMISVD(dimensions=4, max_tracks=20, seed=0)
            svd.fit(filtered)
            atlas = TasteAtlas(grid=4, epochs=2, seed=0).fit(svd.vectors)
            coords.append(atlas.coordinates())
        self.assertEqual(coords[0], coords[1])
        self.assertTrue(coords[0])


if __name__ == "__main__":
    unittest.main()
