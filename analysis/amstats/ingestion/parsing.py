"""Shared Play Activity parsing helpers."""

from __future__ import annotations

import datetime as dt
import os
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path

from amstats.ingestion import library

CSV_NAME = library.PLAY_ACTIVITY_CSV
MAX_ABS_OFFSET_SECONDS = 14 * 3600


class HistoryError(Exception):
    """Expected, user-facing analysis error without raw row content."""


def find_activity_csv(input_path: str | os.PathLike[str]) -> Path:
    path = Path(input_path)
    if not path.exists():
        raise HistoryError(f"Input path does not exist: {path}")
    if path.is_file():
        return path
    if not path.is_dir():
        raise HistoryError(f"Input path is neither a file nor a directory: {path}")

    matches: list[Path] = []
    for root, dirs, files in os.walk(path):
        dirs.sort()
        for name in sorted(files):
            if name.casefold() == CSV_NAME.casefold():
                matches.append(Path(root) / name)

    if not matches:
        raise HistoryError(
            f"Could not locate '{CSV_NAME}' recursively under {path}"
        )
    if len(matches) > 1:
        raise HistoryError(
            f"Found {len(matches)} copies of '{CSV_NAME}' under {path}; "
            "pass a single CSV file or a narrower directory"
        )
    return matches[0]


def classify_duration_ms(raw: str | None) -> tuple[str, int | None]:
    text = (raw or "").strip()
    if not text:
        return "missing", None
    if text.isascii():
        if text.isdigit():
            value = int(text)
            if value == 0:
                return "zero", value
            return "positive_integer", value
        if len(text) > 1 and text[0] in "+-" and text[1:].isdigit():
            value = int(text)
            if value < 0:
                return "negative", value
            if value == 0:
                return "zero", value
            return "positive_integer", value
    try:
        dec = Decimal(text)
    except (InvalidOperation, ValueError):
        return "non_numeric", None
    if not dec.is_finite():
        return "non_finite", None
    if dec != dec.to_integral_value():
        return "non_integer", None
    try:
        value = int(dec)
    except (OverflowError, ValueError):
        return "non_numeric", None
    if value < 0:
        return "negative", value
    if value == 0:
        return "zero", value
    return "positive_integer", value


def parse_utc_timestamp(raw: str | None) -> tuple[str, datetime | None]:
    text = (raw or "").strip()
    if not text:
        return "missing", None
    try:
        iso_text = text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
        parsed = datetime.fromisoformat(iso_text)
    except (TypeError, ValueError):
        return "invalid", None
    if parsed.tzinfo is None:
        return "invalid", None
    utc_dt = parsed.astimezone(timezone.utc).replace(tzinfo=None)
    return "ok", utc_dt


def classify_offset(raw: str | None) -> tuple[str, int | None]:
    text = (raw or "").strip()
    if not text:
        return "missing", None
    digits = text[1:] if text[0] in "+-" else text
    if not (digits.isascii() and digits.isdigit()):
        return "invalid", None
    seconds = int(text)
    if abs(seconds) > MAX_ABS_OFFSET_SECONDS:
        return "out_of_range", seconds
    return "valid", seconds


