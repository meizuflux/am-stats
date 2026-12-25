"""Recording identity resolution, offline reconciliation, and opt-in lookup overlays."""

from __future__ import annotations

import importlib
from types import ModuleType

__all__ = (
    "enrichment",
    "itunes_lookup",
    "reconcile",
    "reconcile_dashboard",
    "recording_identity",
)


def __getattr__(name: str) -> ModuleType:
    if name in __all__:
        return importlib.import_module(f".{name}", __name__)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(__all__))
