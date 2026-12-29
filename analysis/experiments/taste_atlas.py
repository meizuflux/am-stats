"""Seeded SOM layout for PPMISVD track embeddings.

Usage:
    from experiments.taste_atlas import TasteAtlas
    atlas = TasteAtlas(seed=0).fit(ppmisvd.vectors)
    coords = atlas.coordinates()  # {track: (x, y)} in [0, 1]

For temporal work call filter_listens(rows, cutoff_ms) before building any
features so future listens cannot leak. Rows are L2-normalized and trained on
a seeded square SOM (20x20, 15 epochs, lr 0.3->0.02, radius 6->0.8) matching
temp/mapcheck. Zero vectors are ignored; colliding tracks get deterministic
sorted within-cell offsets. SOM layout is approximate and seed-sensitive;
collision offsets are visual only. Invalid inputs/hyperparameters raise;
empty or all-zero input yields {}.
"""
from __future__ import annotations

from collections import defaultdict
from collections.abc import Mapping, Sequence
from math import ceil, sqrt
from typing import Any

import numpy as np


def filter_listens(listens: Sequence[Any], cutoff_ms: int) -> list[Any]:
    """Keep listens completed by ``cutoff_ms``; exclude all future rows."""
    return [item for item in listens if item.end_ms <= cutoff_ms]


def _as_vector(raw: Any, track: str) -> np.ndarray:
    try:
        arr = np.asarray(raw, dtype=np.float64)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"vector for {track!r} must be numeric") from exc
    if arr.ndim != 1 or arr.size == 0:
        raise ValueError(f"vector for {track!r} must be a non-empty 1D array")
    if not np.isfinite(arr).all():
        raise ValueError(f"vector for {track!r} must contain finite values")
    return arr


def _unit(arr: np.ndarray) -> np.ndarray | None:
    scale = float(np.max(np.abs(arr)))
    if scale == 0.0:
        return None
    scaled = arr / scale
    norm = float(np.linalg.norm(scaled))
    if not np.isfinite(norm) or norm == 0.0:
        raise ValueError("vector norm is not finite")
    return scaled / norm


class TasteAtlas:
    """Deterministic self-organizing map coordinates for track vectors."""

    def __init__(
        self,
        *,
        grid: int = 20,
        epochs: int = 15,
        seed: int = 0,
        learning_rate: tuple[float, float] = (0.3, 0.02),
        radius: tuple[float, float] = (6.0, 0.8),
    ):
        if isinstance(grid, bool) or not isinstance(grid, int) or grid < 2:
            raise ValueError("grid must be an integer >= 2")
        if isinstance(epochs, bool) or not isinstance(epochs, int) or epochs < 1:
            raise ValueError("epochs must be an integer >= 1")
        if isinstance(seed, bool) or not isinstance(seed, int) or seed < 0:
            raise ValueError("seed must be an integer >= 0")
        for name, pair in (("learning_rate", learning_rate), ("radius", radius)):
            if (
                not isinstance(pair, (tuple, list))
                or len(pair) != 2
                or not all(isinstance(v, (int, float)) and not isinstance(v, bool)
                           and np.isfinite(v) and v > 0 for v in pair)
            ):
                raise ValueError(f"{name} must be two positive finite numbers")
        self.grid = grid
        self.epochs = epochs
        self.seed = seed
        self.learning_rate = (float(learning_rate[0]), float(learning_rate[1]))
        self.radius = (float(radius[0]), float(radius[1]))
        self._coordinates: dict[str, tuple[float, float]] = {}

    def coordinates(self) -> dict[str, tuple[float, float]]:
        """Return a copy of track -> (x, y) coordinates in [0, 1]."""
        return dict(self._coordinates)

    def fit(self, vectors: Mapping[str, Any]) -> "TasteAtlas":
        """Train a fresh SOM on PPMISVD ``vectors`` and return ``self``."""
        if not isinstance(vectors, Mapping):
            raise TypeError("vectors must be a mapping of track to vector")
        dim: int | None = None
        names: list[str] = []
        units: list[np.ndarray] = []
        for track, raw in vectors.items():
            if not isinstance(track, str):
                raise TypeError("track keys must be strings")
            arr = _as_vector(raw, track)
            if dim is None:
                dim = int(arr.size)
            elif arr.size != dim:
                raise ValueError("all vectors must have the same dimension")
            unit = _unit(arr)
            if unit is not None:
                names.append(track)
                units.append(unit)
        if not names:
            self._coordinates = {}
            return self

        order = sorted(range(len(names)), key=lambda i: names[i])
        ordered_names = [names[i] for i in order]
        x = np.stack([units[i] for i in order]).astype(np.float64, copy=False)
        bmus = self._train(x)

        groups: dict[int, list[str]] = defaultdict(list)
        for track, bmu in zip(ordered_names, bmus):
            groups[int(bmu)].append(track)
        g = self.grid
        out: dict[str, tuple[float, float]] = {}
        for cell, members in groups.items():
            members.sort()
            row, col = divmod(cell, g)
            cx, cy = col / (g - 1), row / (g - 1)
            if len(members) == 1:
                out[members[0]] = (float(cx), float(cy))
                continue
            xlo = max(0.0, (col - 0.5) / (g - 1))
            xhi = min(1.0, (col + 0.5) / (g - 1))
            ylo = max(0.0, (row - 0.5) / (g - 1))
            yhi = min(1.0, (row + 0.5) / (g - 1))
            side = ceil(sqrt(len(members)))
            for rank, track in enumerate(members):
                r, c = divmod(rank, side)
                px = xlo + (c + 0.5) / side * (xhi - xlo)
                py = ylo + (r + 0.5) / side * (yhi - ylo)
                out[track] = (float(px), float(py))
        self._coordinates = out
        return self

    def _train(self, x: np.ndarray) -> np.ndarray:
        n, d = x.shape
        rng = np.random.default_rng(self.seed)
        g = self.grid
        m = g * g
        initial = rng.choice(n, size=m, replace=(n < m))
        weights = x[initial].copy() if n >= m else rng.normal(0, 1, (m, d))
        gy, gx = np.meshgrid(np.arange(g), np.arange(g), indexing="ij")
        cells = np.stack([gy.ravel(), gx.ravel()], axis=1).astype(np.float64)
        cell_d2 = ((cells[:, None, :] - cells[None, :, :]) ** 2).sum(-1)
        lr0, lr1 = self.learning_rate
        r0, r1 = self.radius
        for epoch in range(self.epochs):
            frac = epoch / max(self.epochs - 1, 1)
            lr = lr0 * (lr1 / lr0) ** frac
            radius = r0 * (r1 / r0) ** frac
            neighborhood = np.exp(-cell_d2 / (2.0 * radius * radius + 1e-12))
            for i in rng.permutation(n):
                diff = weights - x[i]
                bmu = int(np.argmin((diff * diff).sum(axis=1)))
                weights -= (lr * neighborhood[bmu])[:, None] * diff
        return np.array(
            [int(np.argmin(((weights - sample) ** 2).sum(axis=1))) for sample in x],
            dtype=np.int64,
        )
