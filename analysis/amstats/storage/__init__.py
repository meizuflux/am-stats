"""Private atomic IO, offline caches, and synthetic demo generation."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "demo",
    "event_cache",
    "export_cache",
    "private_io",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
