from dataclasses import dataclass
from typing import Protocol


@dataclass(frozen=True, slots=True)
class Listen:
    track: str
    session: int
    start_ms: int
    end_ms: int
    duration_ms: int
    autoplay: bool | None
    shuffle: bool | None


class Ranker(Protocol):
    def fit(self, train: list[Listen]) -> None: ...

    def recommend(self, prefix: list[Listen], *, k: int) -> list[str]:
        ...
