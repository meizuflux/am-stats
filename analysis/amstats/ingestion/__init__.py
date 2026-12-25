"""Apple Music export parsing, event/segment reconstruction, and metadata loaders."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "catalog_metadata",
    "events",
    "itunes_metadata",
    "library",
    "music_metadata",
    "recording_sources",
    "segments",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
