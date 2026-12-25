"""Production analytical package for am-stats.

Subpackages are imported lazily so bare ``import amstats`` never pulls in
heavy modules or optional dependencies (``numpy``, ``scipy``).  Research,
benchmark, and prototype scripts live under ``analysis/experiments/`` and
are kept outside this import path."""

from __future__ import annotations

from ._lazy import lazy_dir, lazy_getattr

__all__ = (
    "discovery",
    "identity",
    "ingestion",
    "metrics",
    "reports",
    "storage",
    "validation",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
