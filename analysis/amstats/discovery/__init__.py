"""Similar-track discovery (optional ``ml`` extra isolated here) and artwork fallback."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "artwork_fallback",
    "discovery",
    "ml_contract",
    "ml_data",
    "ml_vectors",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
