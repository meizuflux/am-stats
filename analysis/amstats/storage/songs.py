"""Read-only v2 song queries. Detail stays local and is never serialized by the audit."""
from pathlib import Path

SUMS = (
    "CAST(sum(plays) AS BIGINT) AS plays, "
    "CAST(sum(skips) AS BIGINT) AS skips, "
    "CAST(sum(reported_ms) AS BIGINT) AS reported_ms, "
    "CAST(sum(activity_ms) AS BIGINT) AS activity_ms"
)


def install(db):
    db.execute(Path(__file__).with_name("views.sql").read_text())


def query(db, sql, args=()):
    cursor = db.execute(sql, args)
    names = [col[0] for col in cursor.description]
    return [dict(zip(names, row, strict=True)) for row in cursor.fetchall()]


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
    days = query(db, f"""SELECT basis,day,{SUMS} {scope}
                           GROUP BY basis,day ORDER BY day""", args)
    releases = query(db, f"""
        SELECT t.track_id,t.album_id,t.title,o.artist,o.album,t.recording_status,
               r.plays,r.skips,r.reported_ms,r.activity_ms
        FROM tracks t JOIN observations o ON t.source_row=o.row_id
        LEFT JOIN v_release_totals r ON t.track_id=r.track_id
        WHERE t.{key}=? ORDER BY t.track_id""", args)
    return {
        "recording_id": recording,
        "totals": query(db, f"SELECT {SUMS} {scope}", args)[0],
        "without_track": query(db, f"SELECT {SUMS} {scope} AND track_id IS NULL", args)[0],
        "releases": releases,
        "local": [d for d in days if d["basis"] == "local"],
        "source": [d for d in days if d["basis"] == "source"],
        "unallocated": query(db, f"""SELECT source_day,day_status,day_reason,
            CAST(sum(plays) AS BIGINT) AS plays,
            CAST(sum(skips) AS BIGINT) AS skips,
            CAST(sum(reported_ms) AS BIGINT) AS reported_ms FROM v_counts
            WHERE {key}=? AND local_day IS NULL GROUP BY ALL ORDER BY source_day,day_reason""", args),
        "items": query(db, f"""SELECT * FROM v_library_membership
            WHERE track_id IN ({members}) ORDER BY item_id""", args),
        "positions": query(db, f"""SELECT p.playlist_id,p.title,i.position,i.track_id
            FROM playlist_items i JOIN playlists p USING(playlist_id)
            WHERE i.track_id IN ({members}) ORDER BY p.playlist_id,i.position""", args),
        "candidates": query(db, f"""WITH members AS ({members})
            SELECT * FROM duplicate_candidates
            WHERE left_track IN (FROM members) OR right_track IN (FROM members)
            ORDER BY left_track,right_track""", args),
    }


def rankings(db, *, first=None, last=None, artist_id=None, measure="activity_ms"):
    """Inclusive range on the native date of each measure. Artist scopes overlap."""
    if measure not in ("activity_ms","reported_ms","plays","skips"):
        raise ValueError("Unknown measure")
    clauses = ["(recording_id IS NOT NULL OR standalone_track_id IS NOT NULL)"]
    values = []
    for bound, operator in ((first,">="),(last,"<=")):
        if bound is not None:
            clauses.append(f"day {operator} ?::DATE")
            values.append(bound)
    if artist_id is not None:
        clauses.append("row_id IN (SELECT row_id FROM v_fact_artists WHERE artist_id=?)")
        values.append(artist_id)
    return query(db, f"""SELECT recording_id,standalone_track_id,{SUMS} FROM v_song_facts
        WHERE {' AND '.join(clauses)} GROUP BY 1,2
        ORDER BY {measure} DESC NULLS LAST, recording_id, standalone_track_id""", values)
