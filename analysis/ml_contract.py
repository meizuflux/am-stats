"""Local next-track experiments. Only observed history enters a ranker."""
from dataclasses import dataclass
from typing import Protocol


@dataclass(frozen=True, slots=True)
class Listen:
    track: str  # opaque event track key
    session: int
    start_ms: int  # UTC
    end_ms: int
    duration_ms: int
    autoplay: bool | None
    shuffle: bool | None


class Ranker(Protocol):
    def fit(self, train: list[Listen]) -> None: ...

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        """Return up to k distinct training IDs. Replays allowed. Prefix is session-local."""
        ...
