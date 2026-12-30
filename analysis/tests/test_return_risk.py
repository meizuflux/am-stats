#!/usr/bin/env python3
"""Synthetic tests for analysis/experiments/return_risk.py (no real data)."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

_HERE = Path(__file__).resolve().parent
for _p in (_HERE, _HERE / "experiments"):
    if str(_p) not in sys.path:
        sys.path.insert(0, str(_p))

from experiments.ml_contract import Listen  # noqa: E402

ReturnRiskModel = None


def _load_heavy() -> None:
    global ReturnRiskModel
    if ReturnRiskModel is not None:
        return
    from experiments.return_risk import ReturnRiskModel as _ReturnRiskModel
    ReturnRiskModel = _ReturnRiskModel

DAY = 86_400_000
BASE = 10 * DAY


def _listen(track: str, session: int, t: int, autoplay: bool | None) -> Listen:
    return Listen(track=track, session=session, start_ms=t, end_ms=t + 60_000,
                  duration_ms=60_000, autoplay=autoplay, shuffle=False)


def _trained_fixture() -> list[Listen]:
    rows = []
    for i in range(48):
        track = ("t0", "t1", "t2")[i % 3]
        rows.append(_listen(track, i, BASE + i * DAY, track != "t2"))
    return rows


class ReturnRiskTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        _load_heavy()

    def test_trained_path_deterministic_and_valid(self) -> None:
        data = _trained_fixture()
        cutoff = data[-1].start_ms + 31 * DAY
        model = ReturnRiskModel(seed=0)
        self.assertIs(model.fit(data, cutoff), model)
        probs = model.predict_proba(data, cutoff)
        self.assertEqual(list(probs), ["none", "autoplay", "manual", "unknown"])
        self.assertTrue(all(0.0 <= v <= 1.0 for v in probs.values()))
        self.assertAlmostEqual(sum(probs.values()), 1.0, places=9)
        self.assertGreater(max(probs.values()) - min(probs.values()), 0.05)
        again = ReturnRiskModel(seed=0).fit(data, cutoff).predict_proba(data, cutoff)
        self.assertEqual(probs, again)

    def test_sparse_fallback_separates_unknown_from_manual(self) -> None:
        train = [
            _listen("a", 1, BASE, True), _listen("a", 2, BASE + DAY, None),
            _listen("b", 3, BASE, True), _listen("b", 4, BASE + DAY, False),
        ]
        cutoff = BASE + 32 * DAY  # all four rows mature; second plays return none
        probs = ReturnRiskModel().fit(train, cutoff).predict_proba(train, cutoff)
        self.assertAlmostEqual(probs["none"], 0.4166666667, places=6)
        self.assertAlmostEqual(probs["autoplay"], 0.0833333333, places=6)
        self.assertAlmostEqual(probs["manual"], 0.25)
        self.assertAlmostEqual(probs["unknown"], 0.25)

    def test_empty_and_immature_fallback_uniform(self) -> None:
        listen = _listen("x", 1, BASE, True)
        cutoff = BASE + 60_000
        model = ReturnRiskModel().fit([], cutoff)
        probs = model.predict_proba([listen], cutoff)
        self.assertTrue(all(abs(v - 0.25) < 1e-9 for v in probs.values()))
        immature = ReturnRiskModel()
        immature.fit([listen], BASE + 10 * DAY)
        self.assertEqual(immature.predict_proba([listen], BASE + 10 * DAY), probs)

    def test_horizon_boundary_and_maturity(self) -> None:
        train = [_listen("a", 1, BASE, True), _listen("a", 2, BASE + 40 * DAY, True)]
        cutoff = BASE + 41 * DAY  # first listen mature, second not
        probs = ReturnRiskModel().fit(train, cutoff).predict_proba(train, cutoff)
        self.assertAlmostEqual(probs["none"], 0.5)  # 40d > 30d horizon -> none
        exact = ReturnRiskModel().fit([train[0]], BASE + 20 * DAY)
        self.assertAlmostEqual(exact.predict_proba([train[0]], BASE + 20 * DAY)["none"], 0.25)
        exact.fit([train[0]], BASE + 30 * DAY)  # exactly +30d is mature
        self.assertAlmostEqual(exact.predict_proba([train[0]], BASE + 30 * DAY)["none"], 0.5)

    def test_cutoff_invariance_and_no_future_leakage(self) -> None:
        data = _trained_fixture()
        cutoff = data[-1].start_ms + 31 * DAY
        future = [_listen("zzz", 999, cutoff + 5 * DAY, False),
                  _listen("t0", 998, cutoff + 6 * DAY, None)]
        base_probs = ReturnRiskModel(seed=0).fit(data, cutoff).predict_proba(data, cutoff)
        truncated = [x for x in data if x.start_ms <= cutoff]
        probs_trunc = (ReturnRiskModel(seed=0).fit(truncated, cutoff)
                       .predict_proba(truncated, cutoff))
        self.assertEqual(base_probs, probs_trunc)
        probs_future = (ReturnRiskModel(seed=0).fit(data + future, cutoff)
                        .predict_proba(data + future, cutoff))
        self.assertEqual(base_probs, probs_future)
        early_cut = data[20].start_ms
        with_future = ReturnRiskModel(seed=0).fit(data[:21] + future, early_cut)
        without = ReturnRiskModel(seed=0).fit(data[:21], early_cut)
        self.assertEqual(with_future.predict_proba(data[:21] + future, early_cut),
                         without.predict_proba(data[:21], early_cut))

    def test_cutoff_selection_and_errors(self) -> None:
        model = ReturnRiskModel()
        with self.assertRaises(RuntimeError):
            model.predict_proba([], BASE)
        cutoff = BASE + 60_000
        model.fit([_listen("a", 1, BASE, True)], cutoff)
        with self.assertRaises(ValueError):
            model.predict_proba([_listen("a", 1, BASE + 1, True)], cutoff)
        self.assertEqual(sum(model.predict_proba(
            [_listen("a", 1, BASE, True)], cutoff).values()), 1.0)

    def test_incomplete_listen_excluded_and_input_order_stable(self) -> None:
        done = _listen("a", 1, BASE, True)
        cutoff = BASE + 30 * DAY
        crossing = _listen("b", 2, cutoff - 1, False)  # ends after cutoff
        with_crossing = ReturnRiskModel().fit([done, crossing], cutoff)
        baseline = ReturnRiskModel().fit([done], cutoff)
        self.assertEqual(with_crossing.predict_proba([done, crossing], cutoff),
                         baseline.predict_proba([done], cutoff))
        rows = []
        for i in range(24):
            autoplay = None if i % 4 == 0 else (i % 2 == 0)
            rows.append(_listen(("t0", "t1", "t2")[i % 3], i,
                                BASE + (i // 2) * DAY, autoplay))
        cutoff = rows[-1].start_ms + 31 * DAY
        forward = ReturnRiskModel(seed=0).fit(rows, cutoff)
        backward = ReturnRiskModel(seed=0).fit(list(reversed(rows)), cutoff)
        self.assertEqual(forward.predict_proba(rows, cutoff),
                         backward.predict_proba(list(reversed(rows)), cutoff))

    def test_refit_clears_previous_trained_state(self) -> None:
        data = _trained_fixture()
        cutoff = data[-1].start_ms + 31 * DAY
        base_probs = ReturnRiskModel(seed=0).fit(data, cutoff).predict_proba(data, cutoff)
        model = ReturnRiskModel(seed=0).fit(data, cutoff)
        model.fit([], cutoff)
        self.assertTrue(all(abs(v - 0.25) < 1e-9
                            for v in model.predict_proba(data, cutoff).values()))
        model.fit(data, cutoff)
        self.assertEqual(model.predict_proba(data, cutoff), base_probs)


if __name__ == "__main__":
    unittest.main()
