"""Shared lazy submodule loading for ``amstats`` packages."""

from __future__ import annotations

import importlib
from collections.abc import Iterable, Mapping
from types import ModuleType


def lazy_getattr(
    package: str, names: Iterable[str], name: str
) -> ModuleType:
    if name in names:
        return importlib.import_module(f".{name}", package)
    raise AttributeError(f"module {package!r} has no attribute {name!r}")


def lazy_dir(namespace: Mapping[str, object], names: Iterable[str]) -> list[str]:
    return sorted(set(namespace) | set(names))
