"""Apple Music export parsing, event/segment reconstruction, and metadata loaders."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "catalog_metadata",
    "events",
    "itunes_metadata",
    "library",
    "music_metadata",
    "recording_sources",
    "segments",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
