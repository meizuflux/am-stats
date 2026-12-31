"""Read-only v2 song queries. Detail stays local and is never serialized by the audit."""
import datetime as dt
from pathlib import Path

SUMS = (
    "CAST(sum(plays) AS BIGINT) AS plays, "
    "CAST(sum(skips) AS BIGINT) AS skips, "
    "CAST(sum(reported_ms) AS BIGINT) AS reported_ms, "
    "CAST(sum(activity_ms) AS BIGINT) AS activity_ms"
)
SOURCE_MEASURES = ("plays", "skips", "reported_ms")
LOCAL_MEASURES = ("activity_ms", "plays", "skips", "reported_ms")
ALL_MEASURES = ("activity_ms", "reported_ms", "plays", "skips")


def install(db):
    db.execute(Path(__file__).with_name("views.sql").read_text())


def query(db, sql, args=()):
    cursor = db.execute(sql, args)
    names = [col[0] for col in cursor.description]
    return [dict(zip(names, row, strict=True)) for row in cursor.fetchall()]


def _parse_date(value):
    if value is None:
        return None
    if isinstance(value, dt.datetime):
        return value.date()
    if isinstance(value, dt.date):
        return value
    return dt.date.fromisoformat(str(value))


def _resolve_window(db, first, last):
    first_day, last_day = _parse_date(first), _parse_date(last)
    if first_day is not None and last_day is not None and first_day > last_day:
        raise ValueError("first must not be after last")
    if first_day is None and last_day is None:
        return None, None
    lo, hi = db.execute("SELECT min(day), max(day) FROM v_day_measures").fetchone()
    resolved_first = first_day if first_day is not None else min(lo, last_day) if lo is not None else last_day
    resolved_last = last_day if last_day is not None else max(hi, first_day) if hi is not None else first_day
    return resolved_first, resolved_last


def _summarize_reason(reasons, *, complete, total_days, required_sources_available):
    if complete:
        return reasons[0] if len(reasons) == 1 else "certified_complete"
    if total_days == 0:
        return "no_observations" if required_sources_available else "incomplete_required_sources"
    if len(reasons) == 1:
        return reasons[0]
    for priority in (
        "unallocated_unbounded",
        "incomplete_required_sources",
        "observed_subtotal_with_unallocated",
        "unallocated_local_day",
        "invalid_coverage_evidence",
        "unverified_gap",
    ):
        if priority == "incomplete_required_sources" and required_sources_available:
            continue
        if priority in reasons:
            return priority
    return "mixed_coverage"


def _window_coverage_multi(db, scopes, first=None, last=None):
    bases = list(scopes)
    lo, hi = _resolve_window(db, first, last)
    placeholders = ", ".join("?" for _ in bases)
    if lo is None:
        source_sql = f"SELECT * FROM v_day_measures WHERE basis IN ({placeholders})"
        source_args = list(bases)
    else:
        source_sql = f"SELECT * FROM day_measures(?::DATE, ?::DATE) WHERE basis IN ({placeholders})"
        source_args = [lo, hi, *bases]
    rows = query(db, f"""
        SELECT dm.basis,
               dm.measure,
               count(*) AS total_days,
               count(dm.amount) AS observed_days,
               count(*) FILTER (WHERE dm.state = 'complete') AS complete_days,
               count(*) FILTER (WHERE dm.state = 'partial') AS partial_days,
               count(*) FILTER (WHERE dm.state = 'unknown') AS unknown_days,
               count(*) FILTER (WHERE dm.reason = 'unverified_gap') AS gap_days,
               count(*) FILTER (WHERE dm.reason = 'outside_observed_range') AS outside_range_days,
               count(*) FILTER (WHERE dm.reason = 'no_observations') AS no_observation_days,
               count(*) FILTER (WHERE dm.reason IN (
                 'unallocated_local_day', 'unallocated_unbounded', 'observed_subtotal_with_unallocated'
               )) AS unallocated_days,
               list_sort(list_distinct(list(dm.reason))) AS reasons
        FROM ({source_sql}) dm
        GROUP BY dm.basis, dm.measure
    """, source_args)
    by_key = {(r["basis"], r["measure"]): r for r in rows}
    src_rows = query(db, f"""
        SELECT basis, measure, required_sources_available
        FROM v_measure_sources WHERE basis IN ({placeholders})
    """, bases)
    src_ok = {(r["basis"], r["measure"]): bool(r["required_sources_available"]) for r in src_rows}
    out = {}
    for basis, measures in scopes.items():
        result = {}
        for measure in measures:
            req_ok = src_ok.get((basis, measure), False)
            stat = by_key.get((basis, measure))
            if stat is None:
                total_days = observed_days = complete_days = partial_days = unknown_days = 0
                gap_days = outside_range_days = no_observation_days = unallocated_days = 0
                reasons = []
            else:
                total_days = stat["total_days"]
                observed_days = stat["observed_days"]
                complete_days = stat["complete_days"]
                partial_days = stat["partial_days"]
                unknown_days = stat["unknown_days"]
                gap_days = stat["gap_days"]
                outside_range_days = stat["outside_range_days"]
                no_observation_days = stat["no_observation_days"]
                unallocated_days = stat["unallocated_days"]
                reasons = stat["reasons"] or []
            complete = total_days > 0 and complete_days == total_days
            if complete:
                state = "complete"
            elif partial_days > 0 or complete_days > 0:
                state = "partial"
            else:
                state = "unknown"
            reason = _summarize_reason(
                reasons, complete=complete, total_days=total_days, required_sources_available=req_ok
            )
            result[measure] = {
                "basis": basis,
                "state": state,
                "reason": reason,
                "reasons": reasons,
                "total_days": total_days,
                "observed_days": observed_days,
                "complete_days": complete_days,
                "partial_days": partial_days,
                "unknown_days": unknown_days,
                "gap_days": gap_days,
                "outside_range_days": outside_range_days,
                "no_observation_days": no_observation_days,
                "unallocated_days": unallocated_days,
                "required_sources_available": req_ok,
                "complete": complete,
            }
        out[basis] = result
    return out


def _window_coverage(db, basis, measures, first=None, last=None):
    return _window_coverage_multi(db, {basis: measures}, first, last)[basis]


def _unallocated_summary(db, first=None, last=None):
    lo, hi = _resolve_window(db, first, last)
    if lo is None:
        row = query(db, """
            SELECT count(*) AS row_count,
                   CAST(sum(plays) AS BIGINT) AS plays,
                   CAST(sum(skips) AS BIGINT) AS skips,
                   CAST(sum(reported_ms) AS BIGINT) AS reported_ms
            FROM v_unallocated
        """)[0]
        row["scope"] = "all_unallocated"
        return row
    row = query(db, """
        WITH back_span AS (
          SELECT CAST(least(greatest(1, coalesce((
            SELECT max(coalesce(
              least(greatest(0, datediff('day', local_start::DATE, local_end::DATE)), 14),
              least(greatest(0, CAST(duration_ms // 86400000 AS BIGINT) + 1), 14)
            ))
            FROM activity_events
            WHERE duration_ms <= 86400000
              AND (local_end IS NULL OR local_end >= local_start)
          ), 0)), 14) + 1 AS INTEGER) AS back_days
        )
        SELECT count(*) AS row_count,
               CAST(sum(d.plays) AS BIGINT) AS plays,
               CAST(sum(d.skips) AS BIGINT) AS skips,
               CAST(sum(d.reported_ms) AS BIGINT) AS reported_ms
        FROM v_unallocated d CROSS JOIN back_span b
        WHERE d.day_status = 'unsupported'
           OR (d.day_status IN ('ambiguous', 'unmatched')
               AND d.source_day - b.back_days <= ?::DATE
               AND d.source_day + 1 >= ?::DATE)
           OR (d.day_status = 'ambiguous' AND EXISTS (
                 SELECT 1 FROM field_evidence e
                 JOIN activity_events a ON a.event_id = e.evidence_row
                 WHERE e.row_id = d.count_id AND e.field_name = 'local_day'
                   AND a.local_start::DATE BETWEEN ?::DATE AND ?::DATE
               ))
    """, [hi, lo, lo, hi])[0]
    row["scope"] = "window_potentially_affected"
    return row


def detail(db, track_id):
    """Follow only accepted recording membership. All lists are independent grains."""
    anchor = db.execute("SELECT recording_id FROM tracks WHERE track_id=?", [track_id]).fetchone()
    if anchor is None:
        raise KeyError("Unknown release track")
    recording = anchor[0]
    key = "track_id" if recording is None else "recording_id"
    args = [track_id if recording is None else recording]
    members = f"SELECT track_id FROM tracks WHERE {key}=?"
    scope = f"FROM v_song_facts WHERE {key}=?"

    coverage = _window_coverage_multi(
        db, {"source": SOURCE_MEASURES, "local": LOCAL_MEASURES}
    )
    totals = query(db, f"SELECT {SUMS} {scope}", args)[0]
    totals.update({
        "plays_state": coverage["source"]["plays"]["state"],
        "skips_state": coverage["source"]["skips"]["state"],
        "reported_ms_state": coverage["source"]["reported_ms"]["state"],
        "activity_ms_state": coverage["local"]["activity_ms"]["state"],
    })
    source_days = query(db, f"""
        WITH daily AS (
          SELECT day,
                 CAST(sum(plays) AS BIGINT) AS plays,
                 CAST(sum(skips) AS BIGINT) AS skips,
                 CAST(sum(reported_ms) AS BIGINT) AS reported_ms
          FROM v_song_facts WHERE basis='source' AND {key}=?
          GROUP BY day
        ),
        dm AS (
          SELECT day,
                 max(state) FILTER (WHERE measure='plays') AS plays_state,
                 max(reason) FILTER (WHERE measure='plays') AS plays_reason,
                 max(state) FILTER (WHERE measure='skips') AS skips_state,
                 max(reason) FILTER (WHERE measure='skips') AS skips_reason,
                 max(state) FILTER (WHERE measure='reported_ms') AS reported_ms_state,
                 max(reason) FILTER (WHERE measure='reported_ms') AS reported_ms_reason
          FROM v_day_measures
          WHERE basis='source'
          GROUP BY day
        )
        SELECT d.day, 'source' AS basis,
               d.plays, dm.plays_state, dm.plays_reason,
               d.skips, dm.skips_state, dm.skips_reason,
               d.reported_ms, dm.reported_ms_state, dm.reported_ms_reason
        FROM daily d
        LEFT JOIN dm ON dm.day=d.day
        ORDER BY d.day
    """, args)
    local_days = query(db, f"""
        WITH daily AS (
          SELECT day,
                 CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
                 CAST(sum(plays) AS BIGINT) AS allocated_plays,
                 CAST(sum(skips) AS BIGINT) AS allocated_skips,
                 CAST(sum(reported_ms) AS BIGINT) AS allocated_reported_ms
          FROM v_local_song_facts WHERE {key}=?
          GROUP BY day
        ),
        dm AS (
          SELECT day,
                 max(state) FILTER (WHERE measure='activity_ms') AS activity_ms_state,
                 max(reason) FILTER (WHERE measure='activity_ms') AS activity_ms_reason,
                 max(state) FILTER (WHERE measure='plays') AS plays_state,
                 max(reason) FILTER (WHERE measure='plays') AS plays_reason,
                 max(state) FILTER (WHERE measure='skips') AS skips_state,
                 max(reason) FILTER (WHERE measure='skips') AS skips_reason,
                 max(state) FILTER (WHERE measure='reported_ms') AS reported_ms_state,
                 max(reason) FILTER (WHERE measure='reported_ms') AS reported_ms_reason
          FROM v_day_measures
          WHERE basis='local'
          GROUP BY day
        )
        SELECT d.day, 'local' AS basis,
               d.activity_ms, dm.activity_ms_state, dm.activity_ms_reason,
               d.allocated_plays, dm.plays_state, dm.plays_reason,
               d.allocated_skips, dm.skips_state, dm.skips_reason,
               d.allocated_reported_ms, dm.reported_ms_state, dm.reported_ms_reason
        FROM daily d
        LEFT JOIN dm ON dm.day=d.day
        ORDER BY d.day
    """, args)
    releases = query(db, f"""
        SELECT t.track_id,t.album_id,t.title,o.artist,o.album,t.recording_status,
               r.plays,r.skips,r.reported_ms,r.activity_ms
        FROM tracks t JOIN observations o ON t.source_row=o.row_id
        LEFT JOIN v_release_totals r ON t.track_id=r.track_id
        WHERE t.{key}=? ORDER BY t.track_id""", args)
    non_additive = bool(db.execute(f"""
        SELECT coalesce(bool_or(non_additive_across_artists), false)
        FROM v_artist_credit_multiplicity WHERE {key}=?
    """, args).fetchone()[0])
    return {
        "recording_id": recording,
        "totals": totals,
        "without_track": query(db, f"SELECT {SUMS} {scope} AND track_id IS NULL", args)[0],
        "coverage": coverage,
        "non_additive_across_artists": non_additive,
        "releases": releases,
        "local": local_days,
        "source": source_days,
        "unallocated": query(db, f"""SELECT source_day,day_status,day_reason,
            CAST(sum(plays) AS BIGINT) AS plays,
            CAST(sum(skips) AS BIGINT) AS skips,
            CAST(sum(reported_ms) AS BIGINT) AS reported_ms FROM v_counts
            WHERE {key}=? AND local_day IS NULL GROUP BY ALL ORDER BY source_day,day_reason""", args),
        "items": query(db, f"""SELECT * FROM v_library_membership
            WHERE track_id IN ({members}) ORDER BY item_id""", args),
        "positions": query(db, f"""SELECT p.playlist_id,p.title,i.position,i.track_id
            FROM playlist_items i JOIN playlists p USING(playlist_id)
            WHERE i.track_id IN ({members}) AND NOT p.imported
            ORDER BY p.playlist_id,i.position""", args),
        "candidates": query(db, f"""WITH members AS ({members})
            SELECT * FROM duplicate_candidates
            WHERE left_track IN (FROM members) OR right_track IN (FROM members)
            ORDER BY left_track,right_track""", args),
    }


def rankings(db, *, first=None, last=None, artist_id=None, measure="activity_ms", basis=None):
    """Rank songs with an explicit date basis and propagated coverage state.

    Date filtering requires basis='source' or basis='local'. Unbounded all-history
    queries (basis=None, first=None, last=None) report each measure on its native basis.
    Artist scopes overlap; check non_additive_across_artists before summing across artists.
    """
    if measure not in ALL_MEASURES:
        raise ValueError("Unknown measure")
    if basis not in (None, "source", "local"):
        raise ValueError("Unknown basis; expected 'source', 'local', or None")
    first_day, last_day = _parse_date(first), _parse_date(last)
    if (first_day is not None or last_day is not None) and basis is None:
        raise ValueError("Date filtering requires an explicit basis ('source' or 'local')")
    if first_day is not None and last_day is not None and first_day > last_day:
        raise ValueError("first must not be after last")
    if basis == "source" and measure == "activity_ms":
        raise ValueError("measure 'activity_ms' is only defined for basis='local'")

    if basis == "source":
        coverage = _window_coverage(db, "source", SOURCE_MEASURES, first_day, last_day)
        table = "v_song_facts"
        clauses = ["f.basis='source'", "(f.recording_id IS NOT NULL OR f.standalone_track_id IS NOT NULL)"]
        unallocated = None
    elif basis == "local":
        coverage = _window_coverage(db, "local", LOCAL_MEASURES, first_day, last_day)
        table = "v_local_song_facts"
        clauses = ["(f.recording_id IS NOT NULL OR f.standalone_track_id IS NOT NULL)"]
        unallocated = _unallocated_summary(db, first_day, last_day)
    else:
        both = _window_coverage_multi(
            db, {"source": SOURCE_MEASURES, "local": ("activity_ms",)}
        )
        coverage = {**both["source"], **both["local"]}
        table = "v_song_facts"
        clauses = ["(f.recording_id IS NOT NULL OR f.standalone_track_id IS NOT NULL)"]
        unallocated = _unallocated_summary(db)

    values = []
    for bound, operator in ((first_day, ">="), (last_day, "<=")):
        if bound is not None:
            clauses.append(f"f.day {operator} ?::DATE")
            values.append(bound)
    if artist_id is not None:
        clauses.append("f.row_id IN (SELECT row_id FROM v_fact_artists WHERE artist_id=?)")
        values.append(artist_id)

    sums = (
        "CAST(sum(f.plays) AS BIGINT) AS plays, "
        "CAST(sum(f.skips) AS BIGINT) AS skips, "
        "CAST(sum(f.reported_ms) AS BIGINT) AS reported_ms, "
        "CAST(sum(f.activity_ms) AS BIGINT) AS activity_ms"
    )
    rows = query(db, f"""
        SELECT f.recording_id, f.standalone_track_id, {sums},
               coalesce(bool_or(coalesce(m.non_additive_across_artists, false)), false)
                 AS non_additive_across_artists
        FROM {table} f
        LEFT JOIN v_artist_credit_multiplicity m ON m.row_id = f.row_id
        WHERE {' AND '.join(clauses)}
        GROUP BY f.recording_id, f.standalone_track_id
        ORDER BY {measure} DESC NULLS LAST, f.recording_id, f.standalone_track_id
    """, values)
    for row in rows:
        row["plays_state"] = coverage["plays"]["state"]
        row["skips_state"] = coverage["skips"]["state"]
        row["reported_ms_state"] = coverage["reported_ms"]["state"]
        row["activity_ms_state"] = coverage["activity_ms"]["state"] if "activity_ms" in coverage else None
    return {
        "basis": basis or "native",
        "measure": measure,
        "first": first_day,
        "last": last_day,
        "coverage": coverage,
        "unallocated": unallocated,
        "rows": rows,
    }
