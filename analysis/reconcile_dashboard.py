#!/usr/bin/env python3
"""Opt-in reconciled dashboard handoff built from reconcile.py's overlay.

Produces a valid schemaVersion 1 dashboard document (``endDate`` plus grouped
``date``/``artist``/``genre``/``milliseconds`` rows) using only confirmed or
probable resolver fills for fields missing from the observed row. Known
observed artist/genre values are never overwritten, ambiguous/unresolved rows
remain unchanged, and grouping/sorting matches ``dashboard.py`` exactly.

The aggregate provenance summary is written to a sidecar report (or printed)
and never contains names, titles, or identifiers.
"""

from __future__ import annotations

from collections import Counter
from typing import Any

_SCHEMA_VERSION = 1
APPLY_STATUSES = ("confirmed", "probable")
DEFAULT_OUTPUT = "analysis/local/reconciliation/dashboard.json"
DEFAULT_REPORT = "analysis/local/reconciliation/dashboard-report.json"


def default_row_sort_key(
    item: tuple[tuple[str, str | None, str | None], int],
) -> tuple[str, bool, str, bool, str]:
    """Sort grouped rows exactly like dashboard.py (date, artist, genre, nulls last)."""
    (date_iso, artist, genre), _ms = item
    return (
        date_iso,
        artist is None,
        artist or "",
        genre is None,
        genre or "",
    )


def build_dashboard_payload(
    reconciler: Any,
    dashboard_report: dict[str, Any],
) -> dict[str, Any]:
    """Build the reconciled schemaVersion 1 dashboard document."""
    end_date = dashboard_report.get("endDate")
    if not isinstance(end_date, str) or not end_date:
        raise ValueError("Dashboard report has no endDate")
    grouped = reconciler.grouped
    if not grouped:
        raise ValueError("No grouped rows available for reconciled dashboard")
    rows = []
    for (date_iso, artist, genre), ms in sorted(
        grouped.items(), key=default_row_sort_key
    ):
        if isinstance(ms, bool) or not isinstance(ms, int) or ms <= 0:
            raise ValueError("Reconciled dashboard row has invalid milliseconds")
        rows.append(
            {
                "date": date_iso,
                "artist": artist,
                "genre": genre,
                "milliseconds": ms,
            }
        )
    return {
        "schemaVersion": _SCHEMA_VERSION,
        "endDate": end_date,
        "rows": rows,
    }


def _date_totals(rows: list[dict[str, Any]]) -> dict[str, int]:
    totals: Counter[str] = Counter()
    for row in rows:
        totals[str(row["date"])] += int(row["milliseconds"])
    return dict(sorted(totals.items()))


def _observed_date_totals(reconciler: Any) -> dict[str, int]:
    return {
        date_iso: int(stats.get("total_ms", 0))
        for date_iso, stats in sorted(reconciler.date_stats.items())
    }


def _unassigned(rows: list[dict[str, Any]], field: str) -> dict[str, int]:
    selected = [row for row in rows if row.get(field) is None]
    return {
        "rows": len(selected),
        "ms": sum(int(row["milliseconds"]) for row in selected),
    }


def _unassigned_events(reconciler: Any, field: str) -> dict[str, int]:
    total = Counter()
    for stats in reconciler.date_stats.values():
        total.update(stats)
    prefix = "unknownArtist" if field == "artist" else "unknownGenre"
    return {
        "events": int(total.get(prefix + "_events", 0)),
        "ms": int(total.get(prefix + "_ms", 0)),
    }


def build_provenance_summary(
    payload: dict[str, Any],
    reconciler: Any,
    dashboard_report: dict[str, Any],
    document: dict[str, Any],
) -> dict[str, Any]:
    """Build an aggregate-only conservation and provenance summary."""
    rows = payload["rows"]
    before_ms = int(dashboard_report.get("includedMs", 0))
    after_ms = sum(int(row["milliseconds"]) for row in rows)
    before_events = int(dashboard_report.get("includedRows", 0))
    per_date_before = _observed_date_totals(reconciler)
    per_date_after = _date_totals(rows)

    fills = {"events": 0, "ms": 0, "artist": {"events": 0, "ms": 0}, "genre": {"events": 0, "ms": 0}}
    by_status: dict[str, dict[str, int]] = {
        status: {"events": 0, "ms": 0}
        for status in ("confirmed", "probable", "ambiguous", "unresolved")
    }
    rows_changed = 0
    unassigned_breakdown: dict[str, dict[str, int]] = {
        key: {"events": 0, "ms": 0}
        for key in (
            "nonCatalogAggregate",
            "radioStream",
            "unidentifiedTracks",
            "ambiguous",
            "other",
        )
    }
    for entry in reconciler.rows.values():
        observed = entry["observed"]
        inferred = entry["inferred"]
        duration_ms = int(observed["duration_ms"])
        status = inferred["status"]
        if status in by_status:
            by_status[status]["events"] += 1
            by_status[status]["ms"] += duration_ms
        if inferred.get("effectiveArtist") is None:
            item_type = observed.get("item_type")
            if item_type == "AGGREGATE_NON_CATALOG_PLAY_TIME":
                bucket = unassigned_breakdown["nonCatalogAggregate"]
            elif item_type == "STREAM":
                bucket = unassigned_breakdown["radioStream"]
            elif status == "ambiguous":
                bucket = unassigned_breakdown["ambiguous"]
            elif item_type == "ITUNES_STORE_CONTENT":
                bucket = unassigned_breakdown["unidentifiedTracks"]
            else:
                bucket = unassigned_breakdown["other"]
            bucket["events"] += 1
            bucket["ms"] += duration_ms
        filled_artist = inferred.get("filledArtist") is not None
        filled_genre = inferred.get("filledGenre") is not None
        if not filled_artist and not filled_genre:
            continue
        rows_changed += 1
        fills["events"] += 1
        fills["ms"] += duration_ms
        if filled_artist:
            fills["artist"]["events"] += 1
            fills["artist"]["ms"] += duration_ms
        if filled_genre:
            fills["genre"]["events"] += 1
            fills["genre"]["ms"] += duration_ms

    all_time_inferred = document["inferred"]["allTime"]
    summary = {
        "schemaVersion": _SCHEMA_VERSION,
        "mode": "reconciled-dashboard",
        "endDate": payload["endDate"],
        "conservation": {
            "totalEventsMatches": before_events
            == int(dashboard_report.get("includedRows", -1)),
            "totalMsMatches": before_ms == after_ms,
            "perDateTotalsMatch": per_date_before == per_date_after,
            "rowsBefore": int(dashboard_report.get("groupedRows", 0)),
            "rowsAfter": len(rows),
            "datesBefore": len(per_date_before),
            "datesAfter": len(per_date_after),
        },
        "totals": {
            "before": {"events": before_events, "ms": before_ms},
            "after": {"events": before_events, "ms": after_ms},
        },
        "unassignedArtist": {
            "before": _unassigned_events(reconciler, "artist"),
            "after": _unassigned(rows, "artist"),
        },
        "unassignedArtistBreakdown": unassigned_breakdown,
        "unassignedGenre": {
            "before": _unassigned_events(reconciler, "genre"),
            "after": _unassigned(rows, "genre"),
        },
        "rowsChanged": rows_changed,
        "fills": fills,
        "applyStatuses": list(APPLY_STATUSES),
        "byStatusForQueriedRows": by_status,
        "overlay": {
            "totalQueries": document["inferred"]["totalQueries"],
            "inferredArtist": all_time_inferred["inferredArtist"],
            "inferredArtistBasis": all_time_inferred["inferredArtist"]["byBasis"],
            "ambiguousReasons": all_time_inferred["ambiguousReasons"],
            "unresolvedReasons": all_time_inferred["unresolvedReasons"],
            "filledArtist": all_time_inferred["filledArtist"],
            "filledGenre": all_time_inferred["filledGenre"],
            "filledAny": all_time_inferred["filledAny"],
            "remainingUnknownArtist": all_time_inferred["remainingUnknownArtist"],
            "remainingUnknownGenre": all_time_inferred["remainingUnknownGenre"],
            "remainingMissingMetadata": all_time_inferred["remainingMissingMetadata"],
        },
        "provenance": document["provenance"],
    }
    summary["conservation"]["preserved"] = (
        summary["conservation"]["totalEventsMatches"]
        and summary["conservation"]["totalMsMatches"]
        and summary["conservation"]["perDateTotalsMatch"]
    )
    return summary


def validate_dashboard_payload(payload: dict[str, Any]) -> None:
    """Validate the shared schemaVersion 1 dashboard handoff contract."""
    if set(payload) != {"schemaVersion", "endDate", "rows"}:
        raise ValueError("Dashboard payload keys do not match schema")
    if payload["schemaVersion"] != 1 or isinstance(payload["schemaVersion"], bool):
        raise ValueError("Dashboard payload schemaVersion must be 1")
    end_date = payload["endDate"]
    if not isinstance(end_date, str) or len(end_date) != 10:
        raise ValueError("Dashboard payload endDate is invalid")
    rows = payload["rows"]
    if not isinstance(rows, list) or not rows:
        raise ValueError("Dashboard payload rows must be a non-empty list")
    for row in rows:
        if not isinstance(row, dict) or set(row) != {
            "date",
            "artist",
            "genre",
            "milliseconds",
        }:
            raise ValueError("Dashboard row keys do not match schema")
        if not isinstance(row["date"], str) or not row["date"]:
            raise ValueError("Dashboard row date is invalid")
        for field in ("artist", "genre"):
            value = row[field]
            if value is not None and (not isinstance(value, str) or not value):
                raise ValueError("Dashboard row attribution is invalid")
        ms = row["milliseconds"]
        if isinstance(ms, bool) or not isinstance(ms, int) or ms <= 0:
            raise ValueError("Dashboard row milliseconds is invalid")


__all__ = [
    "APPLY_STATUSES",
    "DEFAULT_OUTPUT",
    "DEFAULT_REPORT",
    "build_dashboard_payload",
    "build_provenance_summary",
    "default_row_sort_key",
    "validate_dashboard_payload",
]
