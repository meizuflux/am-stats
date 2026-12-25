"""Shared stdlib-only helpers for formatting, dates, quantiles, and folder discovery."""

from __future__ import annotations

import math
import os
import re
from collections.abc import Sequence
from datetime import date, timedelta
from pathlib import Path

_EPOCH_DATE = date(1970, 1, 1)

# Frozen historical export totals (opt-in regression baseline only).
# Arbitrary exports are validated by conservation, not against these values.
EXPECTED_SEGMENTS = 172_949
EXPECTED_RECORDED_MS = 13_280_322_659
_DAY_MS = 86_400_000
_COUNTRY_RE = re.compile(r"^[a-z]{2}$")
PLAY_ACTIVITY_CSV = "Apple Music Play Activity.csv"


def is_valid_country(value: object) -> bool:
    return isinstance(value, str) and bool(_COUNTRY_RE.fullmatch(value.strip().lower()))


def normalize_country(value: str, *, error_cls: type[Exception] = ValueError) -> str:
    cc = (value or "").strip().lower()
    if not is_valid_country(cc):
        raise error_cls("Country must be a 2-letter lowercase ISO code")
    return cc


def date_from_local_ms(local_ms: int) -> date:
    """Convert shifted local-epoch milliseconds to a calendar ``date``."""
    return _EPOCH_DATE + timedelta(days=local_ms // _DAY_MS)


def quantile(
    sorted_values: Sequence[float],
    probability: float,
    *,
    empty: float = float("nan"),
) -> float:
    """Linear-interpolated quantile over a pre-sorted sequence."""
    size = len(sorted_values)
    if size == 0:
        return empty
    if size == 1:
        return float(sorted_values[0])
    position = probability * (size - 1)
    lower = math.floor(position)
    upper = math.ceil(position)
    if lower == upper:
        return float(sorted_values[lower])
    fraction = position - lower
    return float(
        sorted_values[lower] * (1.0 - fraction) + sorted_values[upper] * fraction
    )


def pct_ratio(part: int | float, total: int | float, digits: int = 6) -> float:
    """Return ``100 * part / total`` rounded to ``digits``, or ``0.0`` when ``total`` is zero."""
    if not total:
        return 0.0
    return round((part / total) * 100.0, digits)


def fmt_int(value: int | float | None, *, missing: str = "-") -> str:
    """Format an integer (rounding floats) with thousands separators."""
    if value is None:
        return missing
    return f"{int(round(value)):,}"


def fmt_num(
    value: int | float | None,
    digits: int = 2,
    *,
    missing: str = "-",
    inf: str = "inf",
    non_finite: str | None = None,
) -> str:
    """Format a floating-point number safely with explicit missing/non-finite labels."""
    if value is None:
        return missing
    num = float(value)
    if math.isnan(num):
        return non_finite if non_finite is not None else missing
    if math.isinf(num):
        return non_finite if non_finite is not None else inf
    return f"{num:.{digits}f}"


def fmt_pct(
    value: int | float | None,
    digits: int = 2,
    *,
    scale: float = 100.0,
    missing: str = "n/a",
) -> str:
    """Format a ratio (default ``scale=100.0``) or already-scaled percentage."""
    if value is None or isinstance(value, bool):
        return missing
    num = float(value)
    if not math.isfinite(num):
        return missing
    return f"{scale * num:.{digits}f}%"


def fmt_pct_ratio(
    part: int | float,
    total: int | float,
    *,
    digits: int = 2,
    commas: bool = False,
) -> str:
    """Format ``part / total`` as a percentage string, returning zero when ``total`` is zero."""
    if not total:
        return f"{0.0:.{digits}f}%"
    pct = (part / total) * 100.0
    if commas:
        return f"{pct:,.{digits}f}%"
    return f"{pct:.{digits}f}%"


def locate_activity_dir(
    input_path: str | os.PathLike[str],
    required_files: Sequence[str],
    *,
    error_cls: type[Exception] = FileNotFoundError,
    missing_message: str = "Could not locate an Apple Music Activity folder",
) -> Path:
    """Locate a directory containing all ``required_files`` recursively."""
    root = Path(input_path)
    if not root.exists():
        raise error_cls("Input path does not exist")
    if root.is_file():
        root = root.parent

    def has_required(path: Path) -> bool:
        return all((path / name).is_file() for name in required_files)

    if has_required(root):
        return root

    matches: list[Path] = []
    for current, dirs, _files in os.walk(root):
        dirs.sort()
        candidate = Path(current)
        if has_required(candidate):
            matches.append(candidate)
            dirs[:] = []
    if not matches:
        raise error_cls(missing_message)
    matches.sort(key=str)
    named = [path for path in matches if path.name == "Apple Music Activity"]
    if len(named) == 1:
        return named[0]
    return matches[0]
