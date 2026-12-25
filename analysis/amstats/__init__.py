"""Production analytical package for am-stats.

Subpackages are imported lazily so bare ``import amstats`` never pulls in
heavy modules or optional dependencies (``numpy``, ``scipy``).  Research,
benchmark, and prototype scripts live under ``analysis/experiments/`` and
are kept outside this import path."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "discovery",
    "identity",
    "ingestion",
    "metrics",
    "reports",
    "storage",
    "validation",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
