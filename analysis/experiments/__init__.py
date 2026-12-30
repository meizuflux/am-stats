"""Experimental, research, benchmark, and audit scripts.

Everything in this directory is intentionally separated from the
production ``amstats`` package import path."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "cooccurrence",
    "event_cache",
    "import_index",
    "ml_baselines",
    "ml_benchmark",
    "ml_contract",
    "ml_data",
    "ml_lifecycle",
    "ml_vectors",
    "replication_audit",
    "sessions",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
