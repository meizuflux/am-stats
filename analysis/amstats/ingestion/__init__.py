"""Apple Music export parsing, event/segment reconstruction, and metadata loaders."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "daily_tracks",
    "events",
    "library",
    "music_metadata",
    "parsing",
    "recording_sources",
    "segments",
    "timestamps",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
