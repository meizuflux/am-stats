"""Parse one Daily Tracks observation without allocating it to local time."""
from amstats.ingestion import library
from amstats.metrics import statistics_export as stats

COUNTERS = ("Play Count", "Skip Count", "Play Duration Milliseconds")


def hours(raw):
    if not raw or not raw.strip():
        return None, "missing_hours"
    values = [stats.parse_nonnegative_int(part) for part in raw.split(",")]
    if any(hour is None or hour > 23 for hour in values):
        return None, "malformed_hours"
    return values, "pending"


def parse(row):
    """Return disposition, diagnostics and optional measures independently of labels."""
    if library.clean_display(row.get("Media type")).upper() != "AUDIO":
        return "excluded", "non_audio", None
    if library.clean_display(row.get("Track Description")) in stats.EXPLICIT_APPLE_RADIO_STATIONS:
        return "excluded", "radio", None
    day = stats.parse_day(row.get("Date Played"))
    if day is None:
        return "invalid", "invalid_date", None
    values = {}
    issues = []
    for field, key in zip(COUNTERS, ("plays", "skips", "reported_ms"), strict=True):
        value = stats.parse_nonnegative_int(row.get(field))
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
