"""Pilot competing-risk model for the next return of the latest listened track.

Usage::
    model = ReturnRiskModel(seed=0).fit(listens, as_of_ms=cutoff)
    probs = model.predict_proba(listens, as_of_ms=cutoff)
    # {"none": ..., "autoplay": ..., "manual": ..., "unknown": ...}

Outcome is the first later play of the same track within 30 days of the latest
completed listen at or before ``as_of_ms``, split into competing classes
``none``, ``autoplay``, ``manual`` and ``unknown`` (missing provenance is never
folded into manual).  Inputs are ``ml_contract.Listen`` records.  This NumPy-only
pilot follows temp/riskwave/run.py: 13 causal hand features plus a learned track
embedding feed a tanh MLP emitting a 15-bin (2-day) discrete-time hazard for
the four causes, aggregated into cause probabilities.

Listens not completed by ``as_of_ms`` (``end_ms > as_of_ms``) are removed before
any features, vocabulary, scalers, labels or training, so fits/predictions are
cutoff invariant; equal-time ties are ordered deterministically.  Only rows with
``start_ms + 30 days <= as_of_ms`` are training labels.  Sparse fallback: with
fewer than ``min_train`` mature rows or one cause, predict returns Laplace-
smoothed mature-cause prevalence (prior 0.5 per class; uniform when none).
Caveats/failure modes: pilot only, uncalibrated, one UNK embedding, session
dependence and temporal drift ignored.  ``predict_proba`` raises ValueError for
no completed listen at/before cutoff and RuntimeError before ``fit``; no
network/data.
"""

from __future__ import annotations

import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))
from amstats.discovery.ml_contract import Listen  # noqa: E402

_DAY_MS, _HOUR_MS = 86_400_000, 3_600_000
_HORIZON_MS, _BIN_MS, _NB = 30 * _DAY_MS, 2 * _DAY_MS, 15
_CLASSES = ("none", "autoplay", "manual", "unknown")


def _softmax(z: np.ndarray) -> np.ndarray:
    z = z - z.max(axis=-1, keepdims=True)
    e = np.exp(z)
    return e / e.sum(axis=-1, keepdims=True)


def _cause(listen: Listen) -> int:
    a = listen.autoplay
    return 1 if a is True else 2 if a is False else 3


def _completed(listens, cutoff: int) -> list[Listen]:
    """Completed listens in deterministic chronological order."""
    return sorted(
        (x for x in listens if x.end_ms <= cutoff),
        key=lambda x: (x.start_ms, x.end_ms, x.session, x.track, _cause(x),
                       x.duration_ms),
    )


def _causal_features(listens: list[Listen]) -> np.ndarray:
    """Per-listen features from state strictly before that listen only."""
    prior: dict[str, int] = defaultdict(int)
    last: dict[str, int] = {}
    sess: dict[int, int] = defaultdict(int)
    total, rows = 0, []
    for x in listens:
        t = x.start_ms
        pc, lg, sp = prior[x.track], last.get(x.track), sess[x.session]
        gap = min((t - lg) / _DAY_MS, 30.0) if lg is not None else 30.0
        h, d = (t // _HOUR_MS) % 24, (t // _DAY_MS) % 7
        rows.append([
            np.log1p(pc), gap, 100.0 * pc / max(total, 1),
            np.sin(2 * np.pi * h / 24), np.cos(2 * np.pi * h / 24),
            np.sin(2 * np.pi * d / 7), np.cos(2 * np.pi * d / 7),
            np.log1p(sp), float(sp == 0),
            np.log1p(max(x.duration_ms, 0) / 60000.0),
            float(x.autoplay is False), float(x.autoplay is None),
            np.log1p(total),
        ])
        prior[x.track] = pc + 1
        last[x.track] = t
        sess[x.session] = sp + 1
        total += 1
    return np.asarray(rows, dtype=float).reshape(len(rows), 13)


class ReturnRiskModel:
    """Small neural competing-risk classifier with sparse prevalence fallback."""

    def __init__(self, seed: int = 0, *, hidden: int = 16, vocab: int = 64,
                 embedding: int = 8, epochs: int = 30, lr: float = 0.02,
                 batch: int = 128, min_train: int = 16, l2: float = 1e-4) -> None:
        self.seed, self.hidden, self.vocab = int(seed), int(hidden), int(vocab)
        self.embedding, self.epochs, self.lr = int(embedding), int(epochs), float(lr)
        self.batch, self.min_train, self.l2 = int(batch), int(min_train), float(l2)
        self._fitted, self._fallback = False, None
        self._p = None
        self._vocab: dict[str, int] = {}
        self._mu = self._sd = None

    def _forward(self, x: np.ndarray, idx: np.ndarray):
        z = np.concatenate([x, self._p["E"][idx]], axis=1)
        h = np.tanh(z @ self._p["W1"] + self._p["b1"])
        return (h @ self._p["W2"] + self._p["b2"]).reshape(len(x), _NB, 4), z, h

    def fit(self, listens, as_of_ms):
        """Fit on listens at/before ``as_of_ms``; return ``self``."""
        cutoff = int(as_of_ms)
        self._fallback, self._fitted = None, False
        self._p, self._vocab = None, {}
        self._mu = self._sd = None
        visible = _completed(listens, cutoff)
        n = len(visible)
        x_raw = _causal_features(visible)
        times = np.asarray([x.start_ms for x in visible], dtype=np.int64)
        by_track: dict[str, list[tuple[int, int]]] = defaultdict(list)
        for i, x in enumerate(visible):
            by_track[x.track].append((x.start_ms, i))
        cause = np.zeros(n, dtype=np.int64)
        ebin = np.zeros(n, dtype=np.int64)
        for arr in by_track.values():
            for (t, i), (t2, j) in zip(arr, arr[1:]):
                if t2 - t <= _HORIZON_MS:
                    cause[i] = _cause(visible[j])
                    ebin[i] = min(int((t2 - t) // _BIN_MS), _NB - 1)
        mature = np.where(times + _HORIZON_MS <= cutoff)[0] if n else np.zeros(0, np.int64)
        labels = cause[mature]
        if len(mature) < self.min_train or len(set(map(int, labels))) < 2:
            weights = np.bincount(labels, minlength=4).astype(float) + 0.5
            self._fallback, self._fitted = weights / weights.sum(), True
            return self

        self._mu = x_raw[mature].mean(axis=0)
        self._sd = x_raw[mature].std(axis=0) + 1e-8
        counts: dict[str, int] = defaultdict(int)
        for i in mature:
            counts[visible[int(i)].track] += 1
        ordered = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))
        self._vocab = {tr: j for j, (tr, _) in enumerate(ordered[: self.vocab])}
        unk = len(self._vocab)
        idx = np.asarray([self._vocab.get(visible[int(i)].track, unk)
                          for i in mature], dtype=np.int64)
        x_n = (x_raw[mature] - self._mu) / self._sd
        f_dim = x_n.shape[1]
        rng = np.random.default_rng(self.seed)
        self._p = {
            "E": rng.normal(0.0, 0.05, (unk + 1, self.embedding)),
            "W1": rng.normal(0.0, np.sqrt(2.0 / (f_dim + self.embedding + self.hidden)),
                             (f_dim + self.embedding, self.hidden)),
            "b1": np.zeros(self.hidden),
            "W2": rng.normal(0.0, np.sqrt(2.0 / (self.hidden + _NB * 4)),
                             (self.hidden, _NB * 4)),
            "b2": np.zeros(_NB * 4),
        }
        m = {k: np.zeros_like(v) for k, v in self._p.items()}
        v2 = {k: np.zeros_like(v) for k, v in self._p.items()}
        ar, step = np.arange(_NB)[None, :], 0
        for _ in range(self.epochs):
            perm = rng.permutation(len(mature))
            for st in range(0, len(perm), self.batch):
                rows = mature[perm[st:st + self.batch]]
                yb, ib = cause[rows], ebin[rows]
                logits, z, h = self._forward(x_n[rows], idx[rows])
                zmax = logits.max(axis=2, keepdims=True)
                logp = logits - (np.log(np.exp(logits - zmax).sum(axis=2, keepdims=True)) + zmax)
                p = np.exp(logp)
                w = np.zeros_like(p)
                w[:, :, 0] = (yb == 0)[:, None] | (ar < ib[:, None])
                ev = yb > 0
                if ev.any():
                    w[np.where(ev)[0], ib[ev], yb[ev]] = 1.0
                n_b = len(rows)
                dz2 = ((p * w.sum(axis=2, keepdims=True) - w) / n_b).reshape(n_b, _NB * 4)
                grads = {"W2": h.T @ dz2 + self.l2 * self._p["W2"], "b2": dz2.sum(axis=0)}
                dp = (dz2 @ self._p["W2"].T) * (1.0 - h * h)
                grads["W1"] = z.T @ dp + self.l2 * self._p["W1"]
                grads["b1"] = dp.sum(axis=0)
                dz_in = dp @ self._p["W1"].T
                grads["E"] = np.zeros_like(self._p["E"])
                np.add.at(grads["E"], idx[rows], dz_in[:, f_dim:])
                step += 1
                for k in self._p:
                    g = grads[k]
                    m[k] = 0.9 * m[k] + 0.1 * g
                    v2[k] = 0.999 * v2[k] + 0.001 * g * g
                    self._p[k] -= (self.lr * (m[k] / (1.0 - 0.9 ** step)) /
                                   (np.sqrt(v2[k] / (1.0 - 0.999 ** step)) + 1e-8))
        self._fitted = True
        return self

    def _neural_probs(self, x_n: np.ndarray, idx: np.ndarray) -> np.ndarray:
        logits, _, _ = self._forward(x_n, idx)
        p = _softmax(logits)
        cp = np.cumsum(np.log(np.clip(p[:, :, 0], 1e-12, 1.0)), axis=1)
        before = np.concatenate([np.ones((len(idx), 1)), np.exp(cp[:, :-1])], axis=1)
        out = np.stack(
            [np.exp(cp[:, -1])] + [np.sum(before * p[:, :, c], axis=1) for c in (1, 2, 3)],
            axis=1,
        )
        out = np.clip(out, 1e-12, None)
        return out / out.sum(axis=1, keepdims=True)

    def predict_proba(self, listens, as_of_ms) -> dict[str, float]:
        """Return 30-day competing-outcome probabilities for the latest listen."""
        if not self._fitted:
            raise RuntimeError("fit must be called before predict_proba")
        visible = _completed(listens, int(as_of_ms))
        if not visible:
            raise ValueError("no completed listen at or before as_of_ms")
        if self._fallback is not None:
            probs = self._fallback
        else:
            latest = visible[-1]
            x_n = (_causal_features(visible)[-1:] - self._mu) / self._sd
            idx = np.asarray([self._vocab.get(latest.track, len(self._vocab))], dtype=np.int64)
            probs = self._neural_probs(x_n, idx)[0]
        probs = np.clip(np.asarray(probs, dtype=float), 1e-12, None)
        probs = probs / probs.sum()
        return {name: float(probs[j]) for j, name in enumerate(_CLASSES)}
