"""Quantitative listening metrics, sessions, behavior, temporal, and topography exports."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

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


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
