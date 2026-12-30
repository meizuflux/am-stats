"""Parse one Daily Tracks observation without allocating it to local time."""
from __future__ import annotations

import re
from datetime import date
from typing import Any

from amstats.ingestion import library

EXPLICIT_APPLE_RADIO_STATIONS = frozenset(
    {
        "Apple Music 1",
        "Apple Music Hits",
        "Apple Music Country",
        "Apple Music Club",
        "Apple Music Chill",
        "Apple Music Classical",
        "Apple Music Radio",
        "Apple Music TV",
        "Beats 1",
    }
)

REQUIRED_COLUMNS = (
    "Track Identifier",
    "Media type",
    "Date Played",
    "Play Duration Milliseconds",
    "Play Count",
    "Skip Count",
    "Track Description",
)



def parse_nonnegative_int(raw: Any) -> int | None:
    text = "" if raw is None else str(raw).strip()
    if not text or not text.isascii() or not re.match(r"^[0-9]+$", text):
        return None
    try:
        return int(text)
    except (OverflowError, ValueError):
        return None


def parse_day(raw: Any) -> date | None:
    text = "" if raw is None else str(raw).strip()
    if not text.isascii() or not re.match(r"^[0-9]{8}$", text):
        return None
    try:
        return date(int(text[:4]), int(text[4:6]), int(text[6:8]))
    except ValueError:
        return None


def split_description(raw: Any) -> tuple[str, str] | None:
    text = library.clean_display(raw)
    if text.count(" - ") != 1:
        return None
    artist, song = (part.strip() for part in text.split(" - ", 1))
    if not artist or not song:
        return None
    return artist, song


COUNTERS = ("Play Count", "Skip Count", "Play Duration Milliseconds")


def hours(raw):
    if not raw or not raw.strip():
        return None, "missing_hours"
    values = [parse_nonnegative_int(part) for part in raw.split(",")]
    if any(hour is None or hour > 23 for hour in values):
        return None, "malformed_hours"
    return values, "pending"


def parse(row):
    """Return disposition, diagnostics and optional measures independently of labels."""
    if library.clean_display(row.get("Media type")).upper() != "AUDIO":
        return "excluded", "non_audio", None
    if library.clean_display(row.get("Track Description")) in EXPLICIT_APPLE_RADIO_STATIONS:
        return "excluded", "radio", None
    day = parse_day(row.get("Date Played"))
    if day is None:
        return "invalid", "invalid_date", None
    values = {}
    issues = []
    for field, key in zip(COUNTERS, ("plays", "skips", "reported_ms"), strict=True):
        value = parse_nonnegative_int(row.get(field))
        if value is None or value >= 2**63:
            value = None
            issues.append("invalid_" + key if row.get(field) else "missing_" + key)
        values[key] = value
    if all(v is None for v in values.values()):
        return "invalid", ",".join(issues), None
    listed, reason = hours(row.get("Hours"))
    if listed is None:
        issues.append(reason)
    return "included", ",".join(issues) or None, dict(
        values, source_day=day, reported_hours=listed, day_reason=reason,
        day_status="unsupported", match_reason="pending",
    )
