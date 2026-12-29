"""Temporal rediscovery ranking prototype (NumPy only, synthetic-test friendly).

``RediscoveryRanker`` follows the forgotten-song pilot:

* Only listens completed by the snapshot (``end_ms <= as_of_ms``) are used;
  filtering happens before any count, recency, candidate, or training feature
  is computed.
* A track is *dormant* when it was heard at least 30 days before the snapshot
  (``as_of_ms - last_start_ms >= 30 days``).
* Training snapshots are chronological historical sessions. A session is used
  only when it contains a *forgotten return*: a track heard before the session
  at least 30 days earlier and played again in the session. Positives are those
  returns; negatives are sampled (up to ``negatives`` per positive, with
  replacement when the pool is small) from the full dormant candidate pool
  excluding tracks played in the session. Features come strictly from sessions
  before the snapshot, so the session itself never leaks into its covariates.
* Features match the pilot: ``[log1p(count), log1p(gap_days),
  count/total_listens, min(gap_days, 365)/365]``.
* If fewer than ``min_pairs`` training pairs exist (sparse history), no MLP is
  kept and recommendation uses a deterministic recency fallback: most recently
  forgotten dormant track first, ties by ascending opaque track string.

Usage::

    ranker = RediscoveryRanker(seed=0)
    ranker.fit(past_listens, as_of_ms=cutoff)
    recs = ranker.recommend(past_listens_at_snapshot, as_of_ms=cutoff, k=10)

Candidates at recommendation time are all dormant tracks observed in the
filtered history, not a sampled subset. Results are at most ``k`` distinct
opaque track strings.

Caveats and failure modes: observational single-user history only; dormant
means time since last observed play, not preference; scores are uncalibrated
BPR logits and ties are broken by track ID; the prototype ignores session
prefix, duration, autoplay/shuffle, artist and metadata; sparse data falls back
to recency; training cost grows with return sessions and sampled pairs; seeds
and epochs can change rankings; no external data or future listens are used.
"""

from __future__ import annotations

import numpy as np

from amstats.discovery.ml_contract import Listen

DAY_MS = 86_400_000
FORGET_MS = 30 * DAY_MS


def _features(t: float, ids: np.ndarray, count: np.ndarray, last: np.ndarray, total: int) -> np.ndarray:
    c = count[ids].astype(float)
    gap = np.maximum((t - last[ids]) / DAY_MS, 0.0)
    return np.stack(
        (
            np.log1p(c),
            np.log1p(gap),
            c / max(float(total), 1.0),
            np.minimum(gap, 365.0) / 365.0,
        ),
        axis=1,
    )


def _sigmoid(z: np.ndarray) -> np.ndarray:
    return 1.0 / (1.0 + np.exp(-np.clip(z, -30.0, 30.0)))


class RediscoveryRanker:
    """Pairwise-BPR rediscovery ranker with deterministic recency fallback."""

    def __init__(
        self,
        seed: int = 0,
        *,
        hidden: int = 24,
        epochs: int = 8,
        lr: float = 3e-3,
        negatives: int = 4,
        min_pairs: int = 32,
    ) -> None:
        if hidden <= 0 or epochs <= 0 or lr <= 0 or negatives <= 0 or min_pairs <= 0:
            raise ValueError("hidden, epochs, lr, negatives and min_pairs must be positive")
        self._seed = int(seed)
        self._hidden = int(hidden)
        self._epochs = int(epochs)
        self._lr = float(lr)
        self._negatives = int(negatives)
        self._min_pairs = int(min_pairs)
        self._params: dict[str, np.ndarray] | None = None
        self._mu: np.ndarray | None = None
        self._sd: np.ndarray | None = None

    def fit(self, listens: list[Listen], as_of_ms: int) -> RediscoveryRanker:
        """Train on causal historical snapshots at or before ``as_of_ms``."""
        self._params = None
        self._mu = None
        self._sd = None
        rows = sorted(
            (
                (int(item.start_ms), int(item.session), str(item.track))
                for item in listens
                if int(item.end_ms) <= as_of_ms
            ),
            key=lambda row: row,
        )
        if not rows:
            return self
        tracks = sorted({row[2] for row in rows})
        index = {track: i for i, track in enumerate(tracks)}
        count = np.zeros(len(tracks), dtype=np.int64)
        last = np.full(len(tracks), -np.inf, dtype=float)
        total = 0
        sessions: dict[int, list[tuple[int, str]]] = {}
        for start, session, track in rows:
            sessions.setdefault(session, []).append((start, track))
        ordered = sorted(sessions.items(), key=lambda item: (min(s for s, _ in item[1]), item[0]))
        rng = np.random.default_rng(self._seed)
        pos_features: list[np.ndarray] = []
        neg_features: list[np.ndarray] = []
        for _session, entries in ordered:
            entries = sorted(entries)
            t = float(entries[0][0])
            played = sorted({track for _, track in entries})
            played_ids = [index[track] for track in played]
            eligible = np.flatnonzero((count > 0) & ((t - last) >= FORGET_MS))
            pos_ids = [
                index[track]
                for track in played
                if count[index[track]] > 0 and (t - last[index[track]]) >= FORGET_MS
            ]
            neg_pool = eligible[~np.isin(eligible, played_ids)]
            if pos_ids and len(neg_pool) > 0:
                p = _features(t, np.array(pos_ids, dtype=np.intp), count, last, total)
                chosen = rng.choice(
                    neg_pool,
                    size=(len(pos_ids), self._negatives),
                    replace=len(neg_pool) < len(pos_ids) * self._negatives,
                )
                n = _features(t, chosen.ravel(), count, last, total).reshape(
                    len(pos_ids), self._negatives, 4
                )
                pos_features.append(np.repeat(p, self._negatives, axis=0))
                neg_features.append(n.reshape(-1, 4))
            for start, track in entries:
                tid = index[track]
                count[tid] += 1
                last[tid] = max(last[tid], float(start))
                total += 1
        if not pos_features:
            return self
        p_arr = np.vstack(pos_features)
        n_arr = np.vstack(neg_features)
        if len(p_arr) < self._min_pairs:
            return self
        combined = np.vstack((p_arr, n_arr))
        mu = combined.mean(axis=0)
        sd = combined.std(axis=0) + 1e-6
        pz = (p_arr - mu) / sd
        nz = (n_arr - mu) / sd
        hsize = self._hidden
        params = {
            "W1": rng.normal(0.0, np.sqrt(2.0 / (4 + hsize)), (4, hsize)),
            "b1": np.zeros(hsize),
            "W2": rng.normal(0.0, np.sqrt(2.0 / (hsize + 1)), (hsize, 1)),
            "b2": np.zeros(1),
        }
        m = {k: np.zeros_like(v) for k, v in params.items()}
        v = {k: np.zeros_like(val) for k, val in params.items()}
        step = 0
        batch = 512
        for _ in range(self._epochs):
            perm = rng.permutation(len(pz))
            for start in range(0, len(perm), batch):
                idx = perm[start : start + batch]
                xp, xn = pz[idx], nz[idx]
                hp = np.tanh(xp @ params["W1"] + params["b1"])
                hn = np.tanh(xn @ params["W1"] + params["b1"])
                sp = (hp @ params["W2"] + params["b2"]).ravel()
                sn = (hn @ params["W2"] + params["b2"]).ravel()
                coef = (-_sigmoid(-(sp - sn)) / len(idx))[:, None]
                dhp = (coef @ params["W2"].T) * (1.0 - hp**2)
                dhn = ((-coef) @ params["W2"].T) * (1.0 - hn**2)
                grads = {
                    "W1": xp.T @ dhp + xn.T @ dhn,
                    "b1": dhp.sum(0) + dhn.sum(0),
                    "W2": hp.T @ coef - hn.T @ coef,
                    "b2": coef.sum(0) - coef.sum(0),
                }
                step += 1
                for key in params:
                    g = grads[key]
                    m[key] = 0.9 * m[key] + 0.1 * g
                    v[key] = 0.999 * v[key] + 0.001 * g * g
                    mh = m[key] / (1.0 - 0.9**step)
                    vh = v[key] / (1.0 - 0.999**step)
                    params[key] -= self._lr * mh / (np.sqrt(vh) + 1e-8)
        self._params, self._mu, self._sd = params, mu, sd
        return self

    def recommend(self, listens: list[Listen], as_of_ms: int, k: int = 10) -> list[str]:
        """Rank up to ``k`` dormant tracks using only listens completed by ``as_of_ms``."""
        if k <= 0:
            return []
        cutoff = int(as_of_ms)
        counts: dict[str, int] = {}
        last: dict[str, int] = {}
        total = 0
        for item in listens:
            if int(item.end_ms) > cutoff:
                continue
            start = int(item.start_ms)
            track = str(item.track)
            counts[track] = counts.get(track, 0) + 1
            last[track] = max(last.get(track, start), start)
            total += 1
        candidates = sorted(
            track for track, c in counts.items() if c > 0 and cutoff - last[track] >= FORGET_MS
        )
        if not candidates:
            return []
        if self._params is None or self._mu is None or self._sd is None:
            candidates.sort(key=lambda track: (-last[track], track))
            return candidates[:k]
        c = np.array([counts[track] for track in candidates], dtype=float)
        gap = np.maximum((cutoff - np.array([last[track] for track in candidates])) / DAY_MS, 0.0)
        x = np.stack(
            (np.log1p(c), np.log1p(gap), c / max(float(total), 1.0), np.minimum(gap, 365.0) / 365.0),
            axis=1,
        )
        z = (x - self._mu) / self._sd
        h = np.tanh(z @ self._params["W1"] + self._params["b1"])
        scores = (h @ self._params["W2"] + self._params["b2"]).ravel()
        order = sorted(range(len(candidates)), key=lambda i: (-float(scores[i]), candidates[i]))
        return [candidates[i] for i in order[:k]]
