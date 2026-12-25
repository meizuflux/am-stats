"""App handoff snapshots, Replay, insights, library insights, eras, and recovery reports."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "dashboard",
    "eras",
    "insights",
    "library_extended",
    "library_insights",
    "local_recovery",
    "replay",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
