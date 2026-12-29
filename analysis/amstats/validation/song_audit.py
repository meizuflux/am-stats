"""Private phase 4 audit. Persist only aggregate measures and fixed category names."""
import argparse
import json
import tempfile
import traceback
from contextlib import closing
from pathlib import Path
from time import perf_counter
from uuid import uuid4

import duckdb

from amstats.storage import facts, private_io, songs

DEFAULT_REPORT = Path(__file__).resolve().parents[2] / "local" / "song-audit.json"
MEASURES = ("plays","skips","reported_ms","activity_ms")


def total(values):
    present = [x for x in values if x is not None]
    return sum(present) if present else None


def verify_song(db, tid):
    detail = songs.detail(db,tid)
    recording = detail["recording_id"]
    ids = [x["track_id"] for x in detail["releases"]]
    # Independently re-sum the original facts, including recording-only rows exactly once.
    where = " WHERE list_contains(?,track_id) OR direct_recording_id=?"
    raw = db.execute("SELECT sum(plays),sum(skips),sum(reported_ms) FROM daily_track_counts"+where,
                     [ids,recording]).fetchone()
    raw += db.execute("SELECT sum(duration_ms) FROM activity_events"+where,[ids,recording]).fetchone()
    for key,expected in zip(MEASURES,raw,strict=True):
        if f"{key}_state" not in detail["totals"]:
            raise ValueError("Missing coverage state in song totals")
        by_release = total(x[key] for x in detail["releases"]+[detail["without_track"]])
        if key == "activity_ms":
            by_day = total(x["activity_ms"] for x in detail["local"])
        else:
            by_day = total(x[key] for x in detail["source"])
            by_local = total(x["allocated_" + key] for x in detail["local"])
            pending = total(x[key] for x in detail["unallocated"])
            if total([by_local, pending]) != expected:
                raise ValueError("Song local allocation changed totals")
        if not expected == detail["totals"][key] == by_release == by_day:
            raise ValueError("Song measures changed")
    positions = db.execute("SELECT count(*) FROM playlist_items WHERE list_contains(?,track_id)",[ids]).fetchone()[0]
    if len(detail["positions"]) != positions:
        raise ValueError("Playlist positions changed")
    return detail


def audit(db, report):
    result = {}
    timings = result["elapsed_ms"] = {}

    def timed(name, action):
        start = perf_counter()
        value = action()
        timings[name] = round((perf_counter()-start)*1000,2)
        return value

    samples = timed("review",lambda:db.execute("""
        WITH examples AS (
          SELECT left_track,right_track,c.status,
            CASE WHEN status='confirmed' THEN 'confirmed'
                 WHEN status='rejected' THEN 'conflict'
                 WHEN status='ambiguous' THEN 'labels_only'
                 WHEN reason LIKE '%:deluxe' THEN 'deluxe'
                 WHEN reason LIKE '%:single' THEN 'single'
                 WHEN reason LIKE '%:anniversary' THEN 'anniversary'
                 ELSE 'other_probable' END AS category,
            least(coalesce(a.plays,0),coalesce(b.plays,0)) AS both_plays,
            least(coalesce(a.activity_ms,0),coalesce(b.activity_ms,0)) AS both_time
          FROM duplicate_candidates c
          LEFT JOIN v_release_totals a ON a.track_id=left_track
          LEFT JOIN v_release_totals b ON b.track_id=right_track)
        SELECT category,status,left_track,right_track FROM examples
        QUALIFY row_number() OVER (PARTITION BY category ORDER BY both_plays DESC,
            both_time DESC,left_track,right_track)=1 ORDER BY category""").fetchall())
    result["examples"] = {}
    for category,status,left,right in samples:
        a,b = timed(category,lambda:[verify_song(db,k) for k in (left,right)])
        linked = any(x["track_id"]==right for x in a["releases"])
        if linked != (status=="confirmed") or (linked and a["totals"]!=b["totals"]):
            raise ValueError("Candidate changed membership")
        result["examples"][category] = dict(status=status, songs=[
            dict(**d["totals"],positions=len(d["positions"]),releases=len(d["releases"]),
                 unallocated_plays=total(x["plays"] for x in d["unallocated"]))
            for d in ([a] if linked else [a,b])])
    ranked = timed("rankings",lambda:songs.rankings(db))
    ranked_rows = ranked["rows"]
    ranked_source = songs.rankings(db, basis="source", measure="plays")
    ranked_local = songs.rankings(db, basis="local", measure="plays")
    residual = songs.query(db,"SELECT "+songs.SUMS+" FROM v_unattributed")[0]
    result["unattributed"] = residual
    for key in MEASURES:
        basis = "local" if key=="activity_ms" else "source"
        calendar = db.execute("SELECT sum(amount) FROM v_day_measures WHERE basis=? AND measure=?",
                              [basis,key]).fetchone()[0]
        monthly = "v_song_activity_months" if key=="activity_ms" else "v_song_months"
        assigned = db.execute(f"SELECT sum({key}) FROM {monthly}").fetchone()[0]
        if (assigned != total(x[key] for x in ranked_rows)
                or total([assigned,residual[key]]) != report[key] or calendar != report[key]):
            raise ValueError("Inconsistent song, month or calendar totals")
        if key!="activity_ms":
            if total(x[key] for x in ranked_source["rows"]) != assigned:
                raise ValueError("Source ranking basis diverged")
            allocated = db.execute("SELECT sum(amount) FROM v_day_measures WHERE basis='local' AND measure=?",
                                   [key]).fetchone()[0]
            pending = db.execute(f"SELECT sum({key}) FROM v_unallocated").fetchone()[0]
            local_unattr = db.execute(
                f"SELECT sum({key}) FROM v_local_song_facts WHERE track_id IS NULL AND recording_id IS NULL"
            ).fetchone()[0]
            local_assigned = total(x[key] for x in ranked_local["rows"])
            if total([allocated,pending])!=report[key] or total([local_assigned,local_unattr,pending])!=report[key]:
                raise ValueError("Local allocation changed totals")
    end = db.execute("SELECT max(day) FROM v_song_facts").fetchone()[0]
    if end:
        timed("date_filter_local", lambda:songs.rankings(db,basis="local",first=end,last=end))
        timed("date_filter_source", lambda:songs.rankings(db,basis="source",measure="plays",first=end,last=end))
    artist = db.execute("SELECT min(artist_id) FROM artists").fetchone()[0]
    if artist is not None:
        timed("artist_filter",lambda:songs.rankings(db,artist_id=artist))
    result["coverage"] = dict(db.execute("SELECT reason,count(*) FROM coverage GROUP BY reason").fetchall())
    result["coverage_state"] = {k: v["state"] for k, v in ranked["coverage"].items()}
    result["saved_items_played"] = db.execute("""SELECT count(*) FROM v_library_membership
        WHERE membership='saved' AND activity_ms IS NOT NULL""").fetchone()[0]
    result["saved_tracks_with_shared_activity"] = db.execute("""SELECT count(*)
        FROM v_library_track_activity
        WHERE saved_item_count > 0 AND shared_activity_ms IS NOT NULL""").fetchone()[0]
    result["shared_library_activity_ms"] = db.execute("""SELECT CAST(sum(shared_activity_ms) AS BIGINT)
        FROM v_library_track_activity""").fetchone()[0]
    # Aggregate-only parity checks and latency timings across v2 report-family views.
    bounds = timed("coverage_bounds", lambda: db.execute(
        "SELECT daily_through_day, daily_available, activity_available FROM v_coverage_bounds"
    ).fetchone())
    through = db.execute("SELECT daily_through_day FROM v_songs_through").fetchone()[0]
    if bounds[0] != through:
        raise ValueError("Inconsistent songs through bound")
    home_ms = timed("home_daily_activity", lambda: db.execute(
        "SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_home_daily_activity"
    ).fetchone()[0])
    hourly_ms = timed("home_hourly", lambda: db.execute(
        "SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_home_hourly"
    ).fetchone()[0])
    timed("home_top_playlists", lambda: db.execute("SELECT count(*) FROM v_home_top_playlists").fetchone())
    home_src_plays = timed("home_daily_counts", lambda: db.execute(
        "SELECT CAST(sum(plays) AS BIGINT) FROM v_home_daily_counts"
    ).fetchone()[0])
    home_alloc_plays = timed("home_daily_allocated", lambda: db.execute(
        "SELECT CAST(sum(plays) AS BIGINT) FROM v_home_daily_allocated"
    ).fetchone()[0])
    unattr_home = timed("home_unattributed_summary", lambda: db.execute(
        "SELECT basis, CAST(sum(plays) AS BIGINT), CAST(sum(activity_ms) AS BIGINT) "
        "FROM v_home_unattributed_summary GROUP BY basis"
    ).fetchall())
    detail_ms = timed("day_detail_events", lambda: db.execute(
        "SELECT CAST(sum(duration_ms) AS BIGINT) FROM v_day_detail_events"
    ).fetchone()[0])
    day_cov_unalloc = timed("day_play_coverage", lambda: db.execute(
        "SELECT CAST(sum(unallocated_plays) AS BIGINT) FROM v_day_play_coverage WHERE basis='source'"
    ).fetchone()[0])
    catalog_totals = timed("songs_catalog", lambda: db.execute(
        "SELECT CAST(sum(plays) AS BIGINT), CAST(sum(activity_ms) AS BIGINT) FROM v_songs_catalog"
    ).fetchone())
    timed("artwork_catalog_ids", lambda: db.execute("SELECT count(*) FROM v_artwork_catalog_ids").fetchone())
    lib_summary = timed("library_summary", lambda: db.execute(
        "SELECT saved_items_played, shared_activity_ms FROM v_library_summary"
    ).fetchone())
    timed("song_artist_facts", lambda: db.execute("SELECT count(*) FROM v_song_artist_facts").fetchone())
    genre_totals = timed("fact_genres", lambda: db.execute(
        "SELECT basis, CAST(sum(plays) AS BIGINT), CAST(sum(activity_ms) AS BIGINT) "
        "FROM v_fact_genres GROUP BY basis"
    ).fetchall())
    unattr_map = {b: (p, m) for b, p, m in unattr_home}
    genre_map = {b: (p, m) for b, p, m in genre_totals}
    pending_plays = db.execute("SELECT CAST(sum(plays) AS BIGINT) FROM v_unallocated").fetchone()[0]
    if (home_ms != report["activity_ms"] or hourly_ms != report["activity_ms"]
            or detail_ms != report["activity_ms"]
            or genre_map.get("local", (None, None))[1] != report["activity_ms"]
            or home_src_plays != report["plays"]
            or total([home_alloc_plays, pending_plays]) != report["plays"]
            or day_cov_unalloc != pending_plays
            or genre_map.get("source", (None, None))[0] != report["plays"]
            or total([catalog_totals[0], unattr_map.get("source", (None, None))[0]]) != report["plays"]
            or total([catalog_totals[1], unattr_map.get("local", (None, None))[1]]) != report["activity_ms"]
            or lib_summary[0] != result["saved_items_played"]
            or lib_summary[1] != result["shared_library_activity_ms"]):
        raise ValueError("Report view parity check failed")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input",type=Path,default=Path("temp"))
    parser.add_argument("--music-library",type=Path)
    parser.add_argument("--utc-end",action="store_true")
    parser.add_argument("--compare",action="store_true")
    args = parser.parse_args()
    private_io.ensure_private_parent(DEFAULT_REPORT)
    root = DEFAULT_REPORT.parent
    inputs = {"itunes_lookup_us":root/"itunes-lookup/cache.json"}
    if args.music_library:
        inputs["music_library"] = args.music_library.resolve()
    with tempfile.TemporaryDirectory(dir=root) as folder:
        path = str(Path(folder)/"songs.duckdb")
        with closing(duckdb.connect(path)) as db:
            report = facts.build(db,args.input,uuid4(),resolve=True,utc_end=args.utc_end,supplements=inputs)
            songs.install(db)
            db.execute("CHECKPOINT")
        with closing(duckdb.connect(path,read_only=True)) as db:
            report["songs"] = audit(db,report)
        if args.compare:
            baseline = json.loads((root/"identity-audit.json").read_text())
            facts.compare(report,baseline)
            published = baseline["published"]
            report["published_plays"] = {
                k: published[k]["plays"]
                for k in ("home", "detail", "unallocated", "songs", "unattributed")
            }
            report["published_detail_contributions"] = published["detail_contributions"]
        private_io.write_json_atomic(DEFAULT_REPORT,report)
    print("Song audit passed.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        # Do not expose DuckDB literals or private paths.
        raise SystemExit(f"Song audit failed ({type(exc).__name__}, line {traceback.extract_tb(exc.__traceback__)[-1].lineno})") from None
