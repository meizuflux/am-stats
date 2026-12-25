"""Shared repository path constants (zero dependencies)."""

from __future__ import annotations

from pathlib import Path

PACKAGE_DIR = Path(__file__).resolve().parent
ANALYSIS_DIR = PACKAGE_DIR.parent
REPO_ROOT = ANALYSIS_DIR.parent
LOCAL_DIR = ANALYSIS_DIR / "local"
DEFAULT_INPUT_DIR = REPO_ROOT / "temp"
