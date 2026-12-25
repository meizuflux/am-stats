"""Privacy regression checks, recording validation, and methodology/forensic audits."""

from __future__ import annotations

from .._lazy import lazy_dir, lazy_getattr

__all__ = (
    "era_check",
    "noncatalog_audit",
    "privacy_check",
    "recording_validation",
)


def __getattr__(name: str):
    return lazy_getattr(__name__, __all__, name)


def __dir__() -> list[str]:
    return lazy_dir(globals(), __all__)
