"""Shared Play Activity timestamp and UTC-offset parsing helpers.

Used by the ingestion, reporting and validation modules so independent checks
do not depend on ``reports.dashboard``. Timestamps must include a UTC designator
or explicit offset; offsets must be integral seconds within +/-14 hours. Local
civil timestamps are computed from the recorded offset only; no DST or
timezone database inference is performed.
"""

from __future__ import annotations

import datetime as dt
import re
from decimal import Decimal, InvalidOperation
from functools import lru_cache
from typing import Any

from amstats.ingestion import library

MAX_ABS_OFFSET_SECONDS = 14 * 3600

_ZERO_TIMEDELTA = dt.timedelta(0)
_UTC = dt.timezone.utc


@lru_cache(maxsize=16384)
def _parse_iso_datetime_utc(normalized_timestamp: str) -> dt.datetime | None:
    try:
        parsed = dt.datetime.fromisoformat(normalized_timestamp)
    except (TypeError, ValueError):
        return None
    if parsed.tzinfo is None:
        return None
    if parsed.utcoffset() == _ZERO_TIMEDELTA:
        return parsed.replace(tzinfo=None)
    return parsed.astimezone(_UTC).replace(tzinfo=None)


@lru_cache(maxsize=1024)
def _offset_timedelta(offset: int) -> dt.timedelta:
    return dt.timedelta(seconds=offset)


def parse_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> tuple[dt.datetime | None, dt.datetime | None, str]:
    """Parse a UTC event timestamp and offset into (local, utc, status)."""
    timestamp_text = "" if timestamp_raw is None else str(timestamp_raw).strip()
    if not timestamp_text:
        return None, None, "missing_timestamp"

    offset_text = "" if offset_raw is None else str(offset_raw).strip()
    if not offset_text:
        return None, None, "missing_offset"
    offset = library.parse_utc_offset_seconds(offset_text)
    if offset is None:
        return None, None, "invalid_offset"
    if abs(offset) > MAX_ABS_OFFSET_SECONDS:
        return None, None, "out_of_range_offset"

    if (
        len(timestamp_text) >= 20
        and timestamp_text.endswith(("Z", "z"))
        and timestamp_text[10] in ("T", "t", " ")
    ):
        try:
            fast_utc = dt.datetime.fromisoformat(timestamp_text[:-1])
        except ValueError:
            fast_utc = None
        if fast_utc is not None and fast_utc.tzinfo is None:
            return fast_utc + _offset_timedelta(offset), fast_utc, "ok"
    normalized_timestamp = (
        timestamp_text[:-1] + "+00:00"
        if timestamp_text.endswith(("Z", "z"))
        else timestamp_text
    )
    utc_dt = _parse_iso_datetime_utc(normalized_timestamp)
    if utc_dt is None:
        return None, None, "invalid_timestamp"

    local_dt = utc_dt + _offset_timedelta(offset)
    return local_dt, utc_dt, "ok"


def parse_local_event_start(
    timestamp_raw: str | None, offset_raw: str | None
) -> tuple[dt.datetime | None, str]:
    """Convert Event Start Timestamp (UTC) with recorded offset to local time.

    Returns (naive_local_datetime_or_None, status). Status is "ok" or an
    exclusion reason string such as "missing_timestamp" or "invalid_offset".
    """
    local_dt, _utc_dt, status = parse_event_start(timestamp_raw, offset_raw)
    return local_dt, status


def parse_datetime(value: Any) -> dt.datetime | None:
    """Parse common Apple export date formats into a UTC-aware datetime."""
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float, Decimal)):
        return _from_epoch(value)
    text = str(value).strip()
    if not text:
        return None
    if re.fullmatch(r"-?\d+(?:\.\d+)?", text):
        if re.fullmatch(r"\d{8}", text):
            try:
                parsed_date = dt.datetime.strptime(text, "%Y%m%d")
                return parsed_date.replace(tzinfo=dt.timezone.utc)
            except ValueError:
                pass
        return _from_epoch(text)
    candidate = text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text
    parsed = _parse_iso(candidate)
    if parsed is not None:
        return parsed
    fallback_formats = (
        "%Y-%m-%d %H:%M:%S %z",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%dT%H:%M:%S %z",
        "%Y/%m/%d %H:%M:%S",
        "%Y/%m/%d",
        "%m/%d/%Y %H:%M:%S",
        "%m/%d/%Y",
        "%Y-%m-%d",
    )
    for fmt in fallback_formats:
        try:
            parsed_date = dt.datetime.strptime(text, fmt)
        except ValueError:
            continue
        return _as_utc(parsed_date)
    return None


def _parse_iso(text: str) -> dt.datetime | None:
    try:
        parsed = dt.datetime.fromisoformat(text)
    except (TypeError, ValueError):
        return None
    return _as_utc(parsed)


def _as_utc(parsed: dt.datetime) -> dt.datetime:
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _from_epoch(value: Any) -> dt.datetime | None:
    try:
        number = Decimal(str(value).strip())
    except (InvalidOperation, ValueError):
        return None
    if not number.is_finite():
        return None
    magnitude = abs(number)
    if magnitude >= Decimal("1e17"):
        seconds = number / Decimal("1e9")
    elif magnitude >= Decimal("1e14"):
        seconds = number / Decimal("1e6")
    elif magnitude >= Decimal("1e11"):
        seconds = number / Decimal("1e3")
    else:
        seconds = number
    try:
        return dt.datetime.fromtimestamp(float(seconds), tz=dt.timezone.utc)
    except (OverflowError, OSError, ValueError):
        return None


def iso_utc(parsed: dt.datetime | None) -> str | None:
    if parsed is None:
        return None
    return parsed.astimezone(dt.timezone.utc).isoformat().replace("+00:00", "Z")


def date_utc(parsed: dt.datetime | None) -> str | None:
    if parsed is None:
        return None
    return parsed.astimezone(dt.timezone.utc).date().isoformat()
