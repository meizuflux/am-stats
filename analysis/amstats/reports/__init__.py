"""App handoff snapshots, Replay, insights, library insights, eras, and recovery reports."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "dashboard",
    "eras",
    "insights",
    "library_extended",
    "library_insights",
    "local_recovery",
    "replay",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
