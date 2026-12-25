"""Quantitative listening metrics, sessions, behavior, temporal, and topography exports."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "cooccurrence",
    "diurnal",
    "history",
    "inference",
    "listening_cycles",
    "sessions",
    "song_behavior",
    "song_explorer",
    "statistics_export",
    "topography",
    "weekly_profile",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
