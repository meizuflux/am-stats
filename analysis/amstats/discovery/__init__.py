"""Optional ML helpers and local artwork extraction."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "ml_contract",
    "ml_data",
    "ml_vectors",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
