"""Cheap deterministic next-track baselines and session KNN.

All rankers implement ``ml_contract.Ranker`` using only observed training
history and the provided session-local prefix. No future listens are read.
Outputs are at most ``k`` distinct training track IDs; replays are allowed.
"""

from __future__ import annotations

import heapq
import math
from collections import Counter, defaultdict

import sys
from pathlib import Path
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.discovery.ml_contract import Listen

_DAY_MS = 86_400_000


def _ranked(scores: dict[str, float], k: int) -> list[str]:
    """Return up to k IDs by descending score then ascending ID."""
    if k <= 0 or not scores:
        return []
    ordered = heapq.nsmallest(k, scores.items(), key=lambda item: (-item[1], item[0]))
    return [track for track, _ in ordered]


class Popularity:
    """Rank training tracks by play frequency."""

    def __init__(self) -> None:
        self._ranking: list[str] = []

    def fit(self, train: list[Listen]) -> None:
        counts = Counter(listen.track for listen in train)
        self._ranking = _ranked(dict(counts), len(counts))

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        return self._ranking[:max(0, k)]


class Recency:
    """Rank training tracks by exponentially time-decayed play weight.

    Decay is measured from the latest training start time, so the result
    depends only on training history, never on prefix timestamps.
    """

    def __init__(self, half_life_ms: int = 7 * _DAY_MS) -> None:
        if half_life_ms <= 0:
            raise ValueError("half_life_ms must be positive")
        self._half_life_ms = half_life_ms
        self._ranking: list[str] = []

    def fit(self, train: list[Listen]) -> None:
        if not train:
            self._ranking = []
            return
        reference_ms = max(listen.start_ms for listen in train)
        scores: dict[str, float] = defaultdict(float)
        for listen in train:
            age_ms = reference_ms - listen.start_ms
            scores[listen.track] += math.exp2(-age_ms / self._half_life_ms)
        self._ranking = _ranked(scores, len(scores))

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        return self._ranking[:max(0, k)]


class SessionKNN:
    """KNN over training sessions with an inverted track index.

    Similarity is Jaccard overlap of distinct prefix tracks and training
    session tracks. The top ``max_neighbors`` sessions contribute their next
    track after the latest occurrence of any prefix track, weighted by
    similarity. Remaining slots fall back to popularity, then any remaining
    training tracks deterministically.
    """

    def __init__(self, max_neighbors: int = 50) -> None:
        if max_neighbors <= 0:
            raise ValueError("max_neighbors must be positive")
        self._max_neighbors = max_neighbors
        self._sessions: list[list[str]] = []
        self._session_sets: list[frozenset[str]] = []
        self._postings: dict[str, list[int]] = {}
        self._popularity = Popularity()
        self._fallback: list[str] = []

    def fit(self, train: list[Listen]) -> None:
        self._sessions = []
        self._session_sets = []
        self._postings = {}
        self._popularity.fit(train)
        self._fallback = self._popularity.recommend([], k=len(train))
        grouped: dict[int, list[tuple[int, int, int, str]]] = defaultdict(list)
        for index, listen in enumerate(train):
            grouped[listen.session].append((listen.start_ms, listen.end_ms, index, listen.track))
        postings: dict[str, list[int]] = defaultdict(list)
        sessions: list[list[str]] = []
        session_sets: list[frozenset[str]] = []
        for session_id in sorted(grouped):
            rows = sorted(grouped[session_id], key=lambda row: row[:3])
            tracks = [row[3] for row in rows]
            session_index = len(sessions)
            sessions.append(tracks)
            track_set = frozenset(tracks)
            session_sets.append(track_set)
            for track in sorted(track_set):
                postings[track].append(session_index)
        self._sessions = sessions
        self._session_sets = session_sets
        self._postings = dict(postings)

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        if k <= 0:
            return []
        prefix_tracks = frozenset(listen.track for listen in prefix)
        selected: list[str] = []
        if prefix_tracks and self._sessions:
            shared: dict[int, int] = {}
            for track in sorted(prefix_tracks):
                for session_index in self._postings.get(track, ()):
                    shared[session_index] = shared.get(session_index, 0) + 1
            scored: list[tuple[float, int]] = []
            for session_index, overlap in shared.items():
                union_size = len(prefix_tracks) + len(self._session_sets[session_index]) - overlap
                scored.append((overlap / union_size, session_index))
            neighbors = heapq.nsmallest(
                self._max_neighbors,
                scored,
                key=lambda item: (-item[0], item[1]),
            )
            candidate_scores: dict[str, float] = defaultdict(float)
            for similarity, session_index in neighbors:
                tracks = self._sessions[session_index]
                last_match = -1
                for position, track in enumerate(tracks):
                    if track in prefix_tracks:
                        last_match = position
                if last_match >= 0 and last_match + 1 < len(tracks):
                    candidate_scores[tracks[last_match + 1]] += similarity
            selected = _ranked(candidate_scores, k)
        if len(selected) < k:
            seen = set(selected)
            for track in self._fallback:
                if track not in seen:
                    selected.append(track)
                    seen.add(track)
                    if len(selected) >= k:
                        break
        return selected
