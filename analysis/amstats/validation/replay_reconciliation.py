#!/usr/bin/env python3
"""Aggregate-only Daily Tracks vs Play Activity replay reconciliation.

Descriptive arithmetic over recorded durations only; no causal claims. Play
Activity retained rows are keyed by the UTC calendar date of Event Start
Timestamp (not Event End Timestamp), so this exploratory reconciliation does not
validate the Phase 1 UTC-end clock convention. No identifiers, titles, artists,
albums, devices, raw rows, or private values are emitted. Output is written
atomically with owner-only (0600) permissions.
"""
from __future__ import annotations
import argparse, csv, datetime as dt, sys
from collections import Counter, defaultdict
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Any

from amstats import common  # noqa: E402
from amstats.eligibility import AUDIO_PLAY_END, NON_AUDIO_PLAY_END, OTHER_EVENT, classify_play_activity_row  # noqa: E402
from amstats.ingestion import library, timestamps  # noqa: E402
from amstats.reports import replay  # noqa: E402
from amstats.storage import private_io  # noqa: E402

SCHEMA_VERSION = 1
DEFAULT_INPUT = "temp"
DEFAULT_OUTPUT = "analysis/local/replay-reconciliation.json"
DAILY_CSV, PLAY_CSV = replay.DAILY_TRACKS_CSV, replay.PLAY_ACTIVITY_CSV
DAILY_COLUMNS = ("Media type", "Date Played", "Play Duration Milliseconds", "Track Description")
PLAY_COLUMNS = ("Event Type", "Media Type", "Item Type", "Event Start Timestamp", "UTC Offset In Seconds", "Play Duration Milliseconds")
CATEGORIES = ("noncatalog", "ping", "stream", "other", "catalog")
ITEM_CATEGORIES = {"AGGREGATE_NON_CATALOG_PLAY_TIME": "noncatalog", "TIMED_METADATA_PING": "ping", "STREAM": "stream", "ITUNES_STORE_CONTENT": "catalog"}
DURATION_CATEGORIES = ("blank", "zero", "negative", "non_integer", "non_numeric", "non_finite")
DAILY_DURATION_CATEGORIES = DURATION_CATEGORIES + ("overflow", "invalid")
LOCAL_REASONS = timestamps.LOCAL_TIME_EXCLUSION_REASONS
SCOPE_KEYS = ("playActivityMs", "dailyMs", "noncatalogMs", "pingMs", "streamMs", "otherMs", "catalogMs", "absentDailyMs", "zeroDailyMs", "dailyOnlyNegativeMs", "bothPositiveResidualMs")


class ReplayReconciliationError(Exception):
    """Privacy-safe expected error without raw values or row contents."""


def _daily_duration(raw: Any) -> tuple[int | None, str]:
    if raw is None:
        return None, "blank"
    text = str(raw).strip()
    if not text:
        return None, "blank"
    if text.isascii() and (text.isdigit() or (len(text) > 1 and text[0] == "+" and text[1:].isdigit())):
        try:
            value = replay.parse_nonnegative_int(raw)
        except (ValueError, OverflowError):
            return None, "overflow"
        return (value, "nonnegative_integer") if value is not None else (None, "overflow")
    if text.isascii() and len(text) > 1 and text[0] == "-" and text[1:].isdigit():
        return None, "negative"
    try:
        number = Decimal(text)
    except (InvalidOperation, ValueError):
        return None, "non_numeric"
    if not number.is_finite():
        return None, "non_finite"
    if number < 0:
        return None, "negative"
    if number != number.to_integral_value():
        return None, "non_integer"
    try:
        int(number)
    except (OverflowError, ValueError):
        return None, "overflow"
    value = replay.parse_nonnegative_int(raw)
    return (value, "nonnegative_integer") if value is not None else (None, "invalid")


def _stream_daily(path: Path) -> dict[str, Any]:
    daily_ms: dict[str, int] = defaultdict(int)
    daily_rows: dict[str, int] = defaultdict(int)
    excluded: Counter[str] = Counter()
    categories: Counter[str] = Counter()
    scanned = retained_rows = retained_ms = radio_ms = zero_rows = 0
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            if any(name not in (reader.fieldnames or []) for name in DAILY_COLUMNS):
                raise ReplayReconciliationError("Daily Tracks CSV is missing required columns")
            for row in reader:
                scanned += 1
                if library.clean_display(row.get("Media type")).upper() != "AUDIO":
                    excluded["nonAudio"] += 1
                    continue
                if replay.is_explicit_radio_station(row.get("Track Description")):
                    excluded["radio"] += 1
                    radio_ms += _daily_duration(row.get("Play Duration Milliseconds"))[0] or 0
                    continue
                date_iso = replay.parse_daily_date(row.get("Date Played"))
                if date_iso is None:
                    excluded["invalidDate"] += 1
                    continue
                millis, category = _daily_duration(row.get("Play Duration Milliseconds"))
                categories[category] += 1
                if millis is None:
                    excluded["invalidDuration"] += 1
                    continue
                retained_rows += 1
                retained_ms += millis
                zero_rows += int(millis == 0)
                daily_ms[date_iso] += millis
                daily_rows[date_iso] += 1
    except ReplayReconciliationError:
        raise
    except (OSError, UnicodeError, csv.Error):
        raise ReplayReconciliationError("Daily Tracks CSV could not be read") from None
    return {"dailyMs": daily_ms, "dailyRows": daily_rows, "scanned": scanned, "retainedRows": retained_rows, "retainedMs": retained_ms, "radioMs": radio_ms, "zeroRows": zero_rows, "excluded": excluded, "durationCategories": categories}


def _stream_play(path: Path) -> dict[str, Any]:
    utc_ms: dict[str, int] = defaultdict(int)
    utc_rows: dict[str, int] = defaultdict(int)
    cat_ms: dict[str, dict[str, int]] = {name: defaultdict(int) for name in CATEGORIES}
    local_ms: dict[str, int] = defaultdict(int)
    local_rows: dict[str, int] = defaultdict(int)
    excluded: Counter[str] = Counter()
    categories: Counter[str] = Counter()
    local_reasons: Counter[str] = Counter()
    local_reason_ms: Counter[str] = Counter()
    local_day: dict[str, dict[str, Any]] = defaultdict(lambda: {"shiftedRows": 0, "shiftedMs": 0, "excludedRows": 0, "excludedMs": 0, "reasonRows": Counter(), "reasonMs": Counter()})
    stats = Counter()
    try:
        with open(path, "r", encoding="utf-8-sig", newline="") as handle:
            reader = csv.DictReader(handle)
            if any(name not in (reader.fieldnames or []) for name in PLAY_COLUMNS):
                raise ReplayReconciliationError("Play Activity CSV is missing required columns")
            for row in reader:
                stats["scanned"] += 1
                classification = classify_play_activity_row(row.get("Event Type"), row.get("Media Type"))
                if classification == OTHER_EVENT:
                    excluded["otherEvent"] += 1
                    continue
                if classification == NON_AUDIO_PLAY_END:
                    excluded["nonAudioPlayEnd"] += 1
                    continue
                assert classification == AUDIO_PLAY_END
                stats["audioPlayEnd"] += 1
                millis, category = library.parse_duration_ms(row.get("Play Duration Milliseconds"))
                categories[category] += 1
                if millis is None:
                    excluded["invalidDuration"] += 1
                    continue
                timestamp = row.get("Event Start Timestamp")
                utc_date = timestamps.parse_utc_timestamp_date(timestamp)
                if utc_date is None:
                    text = "" if timestamp is None else str(timestamp).strip()
                    excluded["missingTimestamp" if not text else "invalidTimestamp"] += 1
                    continue
                stats["retainedRows"] += 1
                stats["retainedMs"] += millis
                utc_ms[utc_date] += millis
                utc_rows[utc_date] += 1
                item = library.clean_display(row.get("Item Type"))
                cat_ms[ITEM_CATEGORIES.get(item, "other")][utc_date] += millis
                local_dt, status = timestamps.parse_local_event_start(timestamp, row.get("UTC Offset In Seconds"))
                if local_dt is None:
                    reason = status if status in LOCAL_REASONS else "invalid_offset"
                    local_reasons[reason] += 1
                    local_reason_ms[reason] += millis
                    day = local_day[utc_date]
                    day["excludedRows"] += 1
                    day["excludedMs"] += millis
                    day["reasonRows"][reason] += 1
                    day["reasonMs"][reason] += millis
                    continue
                local_date = local_dt.date().isoformat()
                local_ms[local_date] += millis
                local_rows[local_date] += 1
                if local_date != utc_date:
                    day = local_day[utc_date]
                    day["shiftedRows"] += 1
                    day["shiftedMs"] += millis
    except ReplayReconciliationError:
        raise
    except (OSError, UnicodeError, csv.Error):
        raise ReplayReconciliationError("Play Activity CSV could not be read") from None
    return {"utcMs": utc_ms, "utcRows": utc_rows, "catMs": cat_ms, "localMs": local_ms, "localRows": local_rows, "stats": stats, "excluded": excluded, "durationCategories": categories, "localReasons": local_reasons, "localReasonMs": local_reason_ms, "localDay": local_day}


def _split_range(date_ms: dict[str, int], date_rows: dict[str, int], start: dt.date | None, end: dt.date | None) -> dict[str, int]:
    out = {"totalRows": sum(date_rows.values()), "totalMs": sum(date_ms.values()), "leadingRows": 0, "leadingMs": 0, "trailingRows": 0, "trailingMs": 0, "noCommonRangeRows": 0, "noCommonRangeMs": 0}
    if start is None or end is None:
        out["noCommonRangeRows"], out["noCommonRangeMs"] = out["totalRows"], out["totalMs"]
        out["excludedRows"], out["excludedMs"] = out["totalRows"], out["totalMs"]
        return out
    for date_iso, rows in date_rows.items():
        day, millis = dt.date.fromisoformat(date_iso), date_ms.get(date_iso, 0)
        if day < start:
            out["leadingRows"] += rows
            out["leadingMs"] += millis
        elif day > end:
            out["trailingRows"] += rows
            out["trailingMs"] += millis
    out["excludedRows"] = out["leadingRows"] + out["trailingRows"] + out["noCommonRangeRows"]
    out["excludedMs"] = out["leadingMs"] + out["trailingMs"] + out["noCommonRangeMs"]
    return out


def _scope_payload(scope: dict[str, int]) -> dict[str, Any]:
    delta = scope["playActivityMs"] - scope["dailyMs"]
    catalog = {"absentDailyMs": scope["absentDailyMs"], "zeroDailyMs": scope["zeroDailyMs"], "dailyOnlyNegativeMs": scope["dailyOnlyNegativeMs"], "bothPositiveResidualMs": scope["bothPositiveResidualMs"]}
    catalog["totalMs"] = sum(catalog.values())
    decomposed = scope["noncatalogMs"] + scope["pingMs"] + scope["streamMs"] + scope["otherMs"] + catalog["totalMs"]
    return {"playActivityMs": scope["playActivityMs"], "dailyMs": scope["dailyMs"], "deltaMs": delta, "decomposition": {"noncatalogMs": scope["noncatalogMs"], "pingMs": scope["pingMs"], "streamMs": scope["streamMs"], "otherMs": scope["otherMs"], "catalogMinusDaily": catalog}, "conservation": {"decomposedMs": decomposed, "differenceMs": delta - decomposed, "exact": delta == decomposed}}


def reconcile(input_path: str | Path) -> dict[str, Any]:
    try:
        activity_dir = common.locate_activity_dir(input_path, (DAILY_CSV, PLAY_CSV), error_cls=ReplayReconciliationError, missing_message="Could not locate an Apple Music Activity folder containing Daily Tracks and Play Activity CSVs")
    except ReplayReconciliationError:
        raise
    except OSError:
        raise ReplayReconciliationError("Input path is not readable") from None
    daily, play = _stream_daily(activity_dir / DAILY_CSV), _stream_play(activity_dir / PLAY_CSV)
    daily_dates, play_dates = sorted(daily["dailyRows"]), sorted(play["utcRows"])
    start = end = None
    if daily_dates and play_dates:
        candidate_start = max(dt.date.fromisoformat(daily_dates[0]), dt.date.fromisoformat(play_dates[0]))
        candidate_end = min(dt.date.fromisoformat(daily_dates[-1]), dt.date.fromisoformat(play_dates[-1]))
        if candidate_start <= candidate_end:
            start, end = candidate_start, candidate_end
    overall, yearly, daily_series = {key: 0 for key in SCOPE_KEYS}, {}, []
    if start is not None and end is not None:
        for offset in range((end - start).days + 1):
            date_iso = (start + dt.timedelta(days=offset)).isoformat()
            cats = {name: play["catMs"][name].get(date_iso, 0) for name in CATEGORIES}
            total_pa, daily_ms, catalog_ms = sum(cats.values()), daily["dailyMs"].get(date_iso, 0), cats["catalog"]
            present = date_iso in daily["dailyRows"]
            absent = catalog_ms if catalog_ms > 0 and not present else 0
            zero_daily = catalog_ms if catalog_ms > 0 and present and daily_ms == 0 else 0
            daily_only = -daily_ms if daily_ms > 0 and catalog_ms == 0 else 0
            residual = catalog_ms - daily_ms if daily_ms > 0 and catalog_ms > 0 else 0
            values = {"playActivityMs": total_pa, "dailyMs": daily_ms, "noncatalogMs": cats["noncatalog"], "pingMs": cats["ping"], "streamMs": cats["stream"], "otherMs": cats["other"], "catalogMs": catalog_ms, "absentDailyMs": absent, "zeroDailyMs": zero_daily, "dailyOnlyNegativeMs": daily_only, "bothPositiveResidualMs": residual}
            for key in SCOPE_KEYS:
                overall[key] += values[key]
                yearly.setdefault(date_iso[:4], {name: 0 for name in SCOPE_KEYS})[key] += values[key]
            daily_series.append({"date": date_iso, "playActivityMs": total_pa, "dailyMs": daily_ms, "deltaMs": total_pa - daily_ms, "noncatalogMs": cats["noncatalog"], "pingMs": cats["ping"], "streamMs": cats["stream"], "otherMs": cats["other"], "catalogMinusDaily": {"absentDailyMs": absent, "zeroDailyMs": zero_daily, "dailyOnlyNegativeMs": daily_only, "bothPositiveResidualMs": residual}})
    daily_out = _split_range(daily["dailyMs"], daily["dailyRows"], start, end)
    play_out = _split_range(play["utcMs"], play["utcRows"], start, end)
    local_out = _split_range(play["localMs"], play["localRows"], start, end)
    daily_invalid = {name: daily["durationCategories"].get(name, 0) for name in DAILY_DURATION_CATEGORIES}
    play_invalid = {name: play["durationCategories"].get(name, 0) for name in DURATION_CATEGORIES}
    daily_reasons = {name: daily["excluded"].get(name, 0) for name in ("nonAudio", "radio", "invalidDate", "invalidDuration")}
    local_by_year: dict[str, int] = defaultdict(int)
    shifted_rows = shifted_ms = excluded_rows = excluded_ms = 0
    reason_totals = {reason: {"rows": 0, "ms": 0} for reason in LOCAL_REASONS}
    shifted_by_year: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    excluded_by_year: dict[str, list[int]] = defaultdict(lambda: [0, 0])
    if start is not None and end is not None:
        start_iso, end_iso = start.isoformat(), end.isoformat()
        for date_iso, millis in play["localMs"].items():
            if start_iso <= date_iso <= end_iso:
                local_by_year[date_iso[:4]] += millis
        for date_iso, day in play["localDay"].items():
            if not (start_iso <= date_iso <= end_iso):
                continue
            year = date_iso[:4]
            shifted_rows += day["shiftedRows"]
            shifted_ms += day["shiftedMs"]
            excluded_rows += day["excludedRows"]
            excluded_ms += day["excludedMs"]
            shifted_by_year[year][0] += day["shiftedRows"]
            shifted_by_year[year][1] += day["shiftedMs"]
            excluded_by_year[year][0] += day["excludedRows"]
            excluded_by_year[year][1] += day["excludedMs"]
            for reason in LOCAL_REASONS:
                reason_totals[reason]["rows"] += day["reasonRows"].get(reason, 0)
                reason_totals[reason]["ms"] += day["reasonMs"].get(reason, 0)
    local_reason_payload = reason_totals
    years, local_overall_pa = sorted(yearly), sum(local_by_year.values())
    local_by_year_payload = {}
    for year in years:
        local_pa, utc_pa, daily_ms = local_by_year.get(year, 0), yearly[year]["playActivityMs"], yearly[year]["dailyMs"]
        local_by_year_payload[year] = {"playActivityUtcMs": utc_pa, "playActivityLocalMs": local_pa, "dailyMs": daily_ms, "utcDeltaMs": utc_pa - daily_ms, "localDeltaMs": local_pa - daily_ms, "deltaShiftMs": local_pa - utc_pa, "shiftedDateRows": shifted_by_year[year][0], "shiftedDateMs": shifted_by_year[year][1], "localDateExcludedRows": excluded_by_year[year][0], "localDateExcludedMs": excluded_by_year[year][1]}
    latest_delta = earliest_delta = None
    if daily_dates and play_dates:
        latest_delta = (dt.date.fromisoformat(play_dates[-1]) - dt.date.fromisoformat(daily_dates[-1])).days
        earliest_delta = (dt.date.fromisoformat(play_dates[0]) - dt.date.fromisoformat(daily_dates[0])).days
    stats, invalid_duration_rows = play["stats"], sum(play_invalid.values())
    play_rows_conserved = stats["audioPlayEnd"] == invalid_duration_rows + play["excluded"].get("missingTimestamp", 0) + play["excluded"].get("invalidTimestamp", 0) + stats["retainedRows"] and stats["scanned"] == stats["audioPlayEnd"] + play["excluded"].get("otherEvent", 0) + play["excluded"].get("nonAudioPlayEnd", 0)
    return {
        "schemaVersion": SCHEMA_VERSION,
        "commonRange": ({"startDate": start.isoformat(), "endDate": end.isoformat(), "dayCount": (end - start).days + 1} if start and end else None),
        "dailySeries": daily_series,
        "overall": _scope_payload(overall),
        "yearly": {year: _scope_payload(yearly[year]) for year in years},
        "localDateSensitivity": {
            "definition": "Play Activity re-keyed by local calendar date (UTC start plus recorded UTC offset) over the same common retained range; invalid or out-of-range local dates are excluded from this sensitivity variant.",
            "overall": {"playActivityUtcMs": overall["playActivityMs"], "playActivityLocalMs": local_overall_pa, "dailyMs": overall["dailyMs"], "utcDeltaMs": overall["playActivityMs"] - overall["dailyMs"], "localDeltaMs": local_overall_pa - overall["dailyMs"], "deltaShiftMs": local_overall_pa - overall["playActivityMs"], "shiftedDateRows": shifted_rows, "shiftedDateMs": shifted_ms, "localDateExcludedRows": excluded_rows, "localDateExcludedMs": excluded_ms, "localDateExcludedByReason": local_reason_payload, "outOfRange": local_out},
            "byYear": local_by_year_payload},
        "trailingLag": {
            "dailyTracksRetainedBounds": {"earliestDate": daily_dates[0] if daily_dates else None, "latestDate": daily_dates[-1] if daily_dates else None},
            "playActivityRetainedBounds": {"earliestDate": play_dates[0] if play_dates else None, "latestDate": play_dates[-1] if play_dates else None},
            "latestDateDeltaDays": latest_delta, "earliestDateDeltaDays": earliest_delta, "dailyLagsPlayActivityAtLatestDays": max(latest_delta, 0) if latest_delta is not None else None, "playActivityLagsDailyAtLatestDays": max(-latest_delta, 0) if latest_delta is not None else None,
            "trailingExcluded": {"dailyTracks": {"rows": daily_out["trailingRows"], "ms": daily_out["trailingMs"]}, "playActivity": {"rows": play_out["trailingRows"], "ms": play_out["trailingMs"]}}},
        "exclusions": {
            "dailyTracks": {"rowsScanned": daily["scanned"], "retainedRows": daily["retainedRows"], "retainedMs": daily["retainedMs"], "zeroDurationRetainedRows": daily["zeroRows"], "excludedRows": daily["scanned"] - daily["retainedRows"], "byReason": daily_reasons, "radioExcludedMs": daily["radioMs"], "invalidDurationByCategory": daily_invalid, "outOfRange": daily_out, "inRangeRows": daily["retainedRows"] - daily_out["excludedRows"], "inRangeMs": daily["retainedMs"] - daily_out["excludedMs"], "rowsConserved": daily["retainedRows"] + sum(daily_reasons.values()) == daily["scanned"]},
            "playActivity": {"rowsScanned": stats["scanned"], "audioPlayEndRows": stats["audioPlayEnd"], "otherEventRows": play["excluded"].get("otherEvent", 0), "nonAudioPlayEndRows": play["excluded"].get("nonAudioPlayEnd", 0), "retainedRows": stats["retainedRows"], "retainedMs": stats["retainedMs"], "invalidDurationRows": invalid_duration_rows, "invalidDurationByCategory": play_invalid, "missingTimestampRows": play["excluded"].get("missingTimestamp", 0), "invalidTimestampRows": play["excluded"].get("invalidTimestamp", 0), "outOfRange": play_out, "inRangeRows": stats["retainedRows"] - play_out["excludedRows"], "inRangeMs": stats["retainedMs"] - play_out["excludedMs"], "rowsConserved": play_rows_conserved},
            "localDateSensitivity": {"retainedRows": stats["retainedRows"], "excludedRows": excluded_rows, "excludedMs": excluded_ms, "byReason": local_reason_payload, "outOfRange": local_out}},
        "definitions": {
            "dailyMs": "Retained non-radio AUDIO Daily Tracks rows with valid Date Played and non-negative integer Play Duration Milliseconds, keyed by Date Played local calendar date.",
            "playActivityMs": "Positive integer AUDIO PLAY_END Play Activity rows with a valid timezone-aware Event Start Timestamp, keyed by its UTC start calendar date (not UTC end).",
            "commonRange": "Inclusive intersection of each source's retained date bounds; outside rows are excluded and reported.",
            "decomposition": "Exact signed Play Activity minus Daily milliseconds: noncatalog, ping, stream, other, and catalog minus Daily split into absent Daily, zero Daily, Daily-only negative, and both-positive residual.",
            "localDateSensitivity": "Same comparison keyed by Play Activity local calendar date (UTC start plus recorded UTC offset); descriptive sensitivity only.",
            "trailingLag": "Differences between retained date bounds and trailing out-of-range exclusions."},
        "limitations": ["Descriptive arithmetic over recorded durations only; differences are not causal claims, missing listening, or evidence of intent.", "Daily Tracks provides a local calendar date while Play Activity provides UTC timestamps; recorded offsets can shift dates.", "The main comparison keys Play Activity by UTC start date, not UTC end date; it is not the audited UTC-end clock check.", "Daily Tracks radio exclusion uses Replay's explicit radio-station label rule only.", "Only aggregate counts, milliseconds, and calendar dates are emitted; no identifiers, metadata labels, or rows are present."]}


def format_summary(report: dict[str, Any]) -> str:
    common_range = report["commonRange"]
    span = f"{common_range['startDate']}..{common_range['endDate']} ({common_range['dayCount']} days)" if common_range else "none"
    overall, exclusions = report["overall"], report["exclusions"]
    decomposition, catalog = overall["decomposition"], overall["decomposition"]["catalogMinusDaily"]
    lag, play_ex = report["trailingLag"], exclusions["playActivity"]
    return "\n".join([
        "Replay reconciliation summary (aggregate only)", f"schemaVersion: {report['schemaVersion']}", f"commonRange: {span}",
        f"playActivityMs: {overall['playActivityMs']} dailyMs: {overall['dailyMs']} deltaMs: {overall['deltaMs']}",
        f"decompositionMs: noncatalog={decomposition['noncatalogMs']} ping={decomposition['pingMs']} stream={decomposition['streamMs']} other={decomposition['otherMs']} absentDaily={catalog['absentDailyMs']} zeroDaily={catalog['zeroDailyMs']} dailyOnlyNegative={catalog['dailyOnlyNegativeMs']} bothPositiveResidual={catalog['bothPositiveResidualMs']}",
        f"conservationExact: {overall['conservation']['exact']}",
        f"retainedBounds: daily={lag['dailyTracksRetainedBounds']['earliestDate']}..{lag['dailyTracksRetainedBounds']['latestDate']} playActivity={lag['playActivityRetainedBounds']['earliestDate']}..{lag['playActivityRetainedBounds']['latestDate']} dailyLagsPlayActivityAtLatestDays={lag['dailyLagsPlayActivityAtLatestDays']}",
        f"excludedRows: daily={exclusions['dailyTracks']['excludedRows']} playActivity={play_ex['rowsScanned'] - play_ex['retainedRows']} dailyRadio={exclusions['dailyTracks']['byReason']['radio']} playInvalidDuration={play_ex['invalidDurationRows']} localDate={exclusions['localDateSensitivity']['excludedRows']}"])


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Reconcile Daily Tracks and Play Activity recorded durations (aggregate only).")
    parser.add_argument("--input", default=DEFAULT_INPUT, help="Export root or activity folder")
    parser.add_argument("--output", default=DEFAULT_OUTPUT, help="Private JSON output path")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        report = reconcile(args.input)
        if Path(args.output).is_dir():
            raise ReplayReconciliationError("Output path is a directory")
        private_io.write_json_atomic(args.output, report)
    except ReplayReconciliationError as exc:
        print(f"replay_reconciliation: error: {exc}", file=sys.stderr)
        return 2
    except (OSError, UnicodeError, csv.Error):
        print("replay_reconciliation: error: Could not read or write local files", file=sys.stderr)
        return 2
    except Exception as exc:  # noqa: BLE001 - aggregate error type only
        print(f"replay_reconciliation: error: {type(exc).__name__}", file=sys.stderr)
        return 2
    sys.stdout.write(format_summary(report) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
