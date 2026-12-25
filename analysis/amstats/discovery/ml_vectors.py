"""Deterministic sparse track embeddings and EASE next-track rankers.

Both models consume binary session-track presence derived from training
``Listen`` rows (sessions are grouped by ``Listen.session``; nested per-session
sequences are also accepted for synthetic tests). Ordering ties break by
training track key. Working matrices are capped so no full-vocabulary dense
item-item matrix is ever built.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from typing import Iterable, Sequence

import numpy as np
from scipy import sparse
from scipy.sparse.linalg import eigsh


def _sessions(train: Iterable[object]) -> list[list[str]]:
    """Normalize flat Listen rows or nested session sequences to track lists."""
    rows = list(train)
    if not rows:
        return []
    if isinstance(rows[0], (list, tuple)):
        sessions: list[list[str]] = []
        for group in rows:
            tracks = []
            for item in group:
                track = item if isinstance(item, str) else getattr(item, "track", None)
                if track is not None:
                    tracks.append(str(track))
            sessions.append(tracks)
        return sessions
    grouped: dict[object, list[str]] = defaultdict(list)
    for item in rows:
        if isinstance(item, str):
            grouped[0].append(item)
            continue
        track = getattr(item, "track", None)
        if track is None:
            continue
        grouped[getattr(item, "session", 0)].append(str(track))
    return list(grouped.values())


class _Base:
    def __init__(self, *, max_tracks: int):
        if max_tracks < 1:
            raise ValueError("max_tracks must be positive")
        self.max_tracks = int(max_tracks)
        self.vocabulary: tuple[str, ...] = ()
        self.popularity: dict[str, int] = {}
        self._ranked_popularity: list[str] = []
        self._index: dict[str, int] = {}
        self._selected: list[str] = []

    def reset(self) -> None:
        self.vocabulary = ()
        self.popularity = {}
        self._ranked_popularity = []
        self._index = {}
        self._selected = []

    def fit(self, train: Sequence[object]) -> None:
        raise NotImplementedError

    def _build(
        self, train: Sequence[object]
    ) -> tuple[list[str], sparse.csr_matrix, list[str]]:
        sessions = _sessions(train)
        counts: Counter[str] = Counter()
        for tracks in sessions:
            counts.update(set(tracks))
        vocabulary = sorted(counts)
        self.popularity = {t: int(counts[t]) for t in vocabulary}
        self._ranked_popularity = sorted(
            vocabulary, key=lambda t: (-self.popularity[t], t)
        )
        selected = self._ranked_popularity[: self.max_tracks]
        index = {t: i for i, t in enumerate(selected)}
        rows: list[int] = []
        cols: list[int] = []
        for r, tracks in enumerate(sessions):
            for c in {index[t] for t in tracks if t in index}:
                rows.append(r)
                cols.append(c)
        data = np.ones(len(rows), dtype=np.float64)
        matrix = sparse.csr_matrix(
            (data, (rows, cols)),
            shape=(len(sessions), len(selected)),
            dtype=np.float64,
        )
        matrix.sum_duplicates()
        matrix.data[:] = 1.0
        return vocabulary, matrix, selected

    def _fill_fallback(self, chosen: list[str], k: int) -> list[str]:
        if len(chosen) >= k:
            return chosen[:k]
        result = list(chosen)
        used = set(result)
        for track in self._ranked_popularity:
            if len(result) >= k:
                break
            if track not in used:
                result.append(track)
                used.add(track)
        return result[:k]


class PPMISVD(_Base):
    """Positive-PMI item embeddings via seeded truncated SVD."""

    def __init__(
        self,
        *,
        dimensions: int = 32,
        max_tracks: int = 2000,
        seed: int = 0,
    ):
        if dimensions < 1:
            raise ValueError("dimensions must be positive")
        super().__init__(max_tracks=max_tracks)
        self.dimensions = int(dimensions)
        self.seed = int(seed)
        self.vectors: dict[str, np.ndarray] = {}
        self._matrix: np.ndarray | None = None
        self._norms: np.ndarray | None = None

    def reset(self) -> None:
        super().reset()
        self.vectors = {}
        self._matrix = None
        self._norms = None

    def fit(self, train: Sequence[object]) -> None:
        self.reset()
        vocabulary, x, selected = self._build(train)
        self.vocabulary = tuple(vocabulary)
        self._selected = selected
        self._index = {t: i for i, t in enumerate(selected)}
        self.vectors = {
            t: np.zeros(self.dimensions, dtype=np.float64) for t in vocabulary
        }
        m = len(selected)
        zero_emb = np.zeros((m, self.dimensions), dtype=np.float64)
        if m < 2 or x.shape[0] == 0 or x.nnz == 0:
            self._matrix = zero_emb
            self._norms = np.zeros(m, dtype=np.float64)
            return

        cooc = (x.T @ x).tocsr().astype(np.float64)
        cooc.setdiag(0.0)
        cooc.eliminate_zeros()
        if cooc.nnz == 0:
            self._matrix = zero_emb
            self._norms = np.zeros(m, dtype=np.float64)
            return

        coo = cooc.tocoo()
        rows, cols, values = coo.row, coo.col, coo.data
        row_counts = np.asarray(cooc.sum(axis=1)).ravel()
        col_counts = np.asarray(cooc.sum(axis=0)).ravel()
        total = float(values.sum())
        pmi = np.log(
            values * total / (row_counts[rows] * col_counts[cols])
        )
        pmi = np.maximum(pmi, 0.0)
        keep = pmi > 1e-12
        ppmi = sparse.csr_matrix(
            (pmi[keep], (rows[keep], cols[keep])), shape=(m, m), dtype=np.float64
        )
        ppmi.eliminate_zeros()

        k = min(self.dimensions, m - 1)
        emb = np.zeros((m, self.dimensions), dtype=np.float64)
        if ppmi.nnz:
            if m <= 128:
                dense = ppmi.toarray()
                eigvals, eigvecs = np.linalg.eigh(dense)
                order = np.argsort(eigvals)[::-1][:k]
                values = np.maximum(eigvals[order], 0.0)
                emb[:, :k] = eigvecs[:, order] * np.sqrt(values)
            else:
                rng = np.random.default_rng(self.seed)
                v0 = rng.standard_normal(m)
                kk = min(k, m - 2)
                eigvals, eigvecs = eigsh(ppmi, k=kk, which="LA", v0=v0)
                order = np.argsort(eigvals)[::-1]
                values = np.maximum(eigvals[order], 0.0)
                emb[:, :kk] = eigvecs[:, order] * np.sqrt(values)

        # Canonical column signs keep exposed vectors deterministic.
        for j in range(emb.shape[1]):
            col = emb[:, j]
            if col.size:
                idx = int(np.argmax(np.abs(col)))
                if col[idx] < 0:
                    emb[:, j] = -col
        emb = np.round(emb, 12)
        self._matrix = emb
        self._norms = np.linalg.norm(emb, axis=1)
        for track, i in self._index.items():
            self.vectors[track] = emb[i].copy()

    def lookup(self, track: str) -> np.ndarray | None:
        vector = self.vectors.get(track)
        return None if vector is None else vector.copy()

    def _cosine_scores(self, query: np.ndarray) -> list[tuple[int, float]]:
        assert self._matrix is not None and self._norms is not None
        qnorm = float(np.linalg.norm(query))
        if qnorm <= 0:
            return []
        dots = self._matrix @ query
        denom = self._norms * qnorm
        scored: list[tuple[int, float]] = []
        for i in range(len(self._selected)):
            if self._norms[i] <= 0:
                continue
            score = float(dots[i] / denom[i])
            if score > 1e-12:
                scored.append((i, score))
        scored.sort(
            key=lambda item: (
                -item[1],
                -self.popularity[self._selected[item[0]]],
                self._selected[item[0]],
            )
        )
        return scored

    def neighbors(self, track: str, *, k: int = 10) -> list[str]:
        """Cosine neighborhood of a training track, excluding itself."""
        if k <= 0 or not self.vocabulary:
            return []
        index = self._index.get(track)
        if index is None or self._norms is None or self._norms[index] <= 0:
            return []
        assert self._matrix is not None
        scored = self._cosine_scores(self._matrix[index])
        result = [
            self._selected[i]
            for i, _ in scored
            if self._selected[i] != track
        ]
        return result[:k]

    def recommend(self, prefix: list[object], *, k: int) -> list[str]:
        if k <= 0 or not self.vocabulary:
            return []
        if self._matrix is None or self._norms is None:
            return self._fill_fallback([], k)
        query = np.zeros(self.dimensions, dtype=np.float64)
        known = False
        for item in prefix:
            track = item if isinstance(item, str) else getattr(item, "track", None)
            if track is None:
                continue
            index = self._index.get(str(track))
            if index is not None and self._norms[index] > 0:
                query += self._matrix[index]
                known = True
        if not known:
            return self._fill_fallback([], k)
        scored = self._cosine_scores(query)
        chosen = [self._selected[i] for i, _ in scored[:k]]
        return self._fill_fallback(chosen, k)


class EASE(_Base):
    """Closed-form EASE item-item ranker with a capped dense solve."""

    MAX_DENSE = 1500

    def __init__(self, *, regularization: float = 20.0, max_tracks: int = 1500):
        if regularization <= 0:
            raise ValueError("regularization must be positive")
        super().__init__(max_tracks=min(int(max_tracks), self.MAX_DENSE))
        self.regularization = float(regularization)
        self._weights: np.ndarray | None = None
        self._rows: dict[str, np.ndarray] = {}
        self._selected_positions: np.ndarray | None = None

    def reset(self) -> None:
        super().reset()
        self._weights = None
        self._rows = {}
        self._selected_positions = None

    def fit(self, train: Sequence[object]) -> None:
        self.reset()
        vocabulary, x, selected = self._build(train)
        self.vocabulary = tuple(vocabulary)
        self._selected = selected
        self._index = {t: i for i, t in enumerate(selected)}
        vocab_positions = {t: i for i, t in enumerate(self.vocabulary)}
        self._selected_positions = np.array(
            [vocab_positions[t] for t in selected], dtype=np.int64
        )
        m = len(selected)
        if m == 0 or x.shape[0] == 0:
            self._weights = np.zeros((m, m), dtype=np.float64)
            self._rows = {t: self._weights[i].copy() for t, i in self._index.items()}
            return
        gram = (x.T @ x).toarray().astype(np.float64)
        gram.flat[:: m + 1] += self.regularization
        inverse = np.linalg.inv(gram)
        diag = np.diag(inverse).copy()
        diag[diag == 0] = 1.0
        weights = -inverse / diag
        np.fill_diagonal(weights, 0.0)
        weights = np.round(weights, 12)
        self._weights = weights
        self._rows = {t: weights[i].copy() for t, i in self._index.items()}

    def lookup(self, track: str) -> np.ndarray | None:
        """Item-item weight row aligned with ``vocabulary``; None if unfitted."""
        if track not in self._rows or self._selected_positions is None:
            return None
        row = np.zeros(len(self.vocabulary), dtype=np.float64)
        row[self._selected_positions] = self._rows[track]
        return row

    def recommend(self, prefix: list[object], *, k: int) -> list[str]:
        if k <= 0 or not self.vocabulary:
            return []
        if self._weights is None:
            return self._fill_fallback([], k)
        active: list[int] = []
        for item in prefix:
            track = item if isinstance(item, str) else getattr(item, "track", None)
            if track is None:
                continue
            index = self._index.get(str(track))
            if index is not None:
                active.append(index)
        chosen: list[str] = []
        if active:
            scores = self._weights[active].sum(axis=0)
            positives = [
                i
                for i in range(len(self._selected))
                if np.isfinite(scores[i]) and scores[i] > 1e-12
            ]
            positives.sort(
                key=lambda i: (
                    -float(scores[i]),
                    -self.popularity[self._selected[i]],
                    self._selected[i],
                )
            )
            chosen = [self._selected[i] for i in positives[:k]]
        return self._fill_fallback(chosen, k)
