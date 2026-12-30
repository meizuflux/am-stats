"""Recording identity resolution helpers."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "recording_identity",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
