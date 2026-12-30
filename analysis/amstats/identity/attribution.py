"""Order the identity steps. Resolve only in private staging; candidate joins never carry a measure."""

from amstats.identity import (
    activity, activity_credits, catalog_recovery, daily, evidence, local_music, references, supplements,
)
from amstats.identity.groups import prepare_catalog, reconcile_recordings
from amstats.identity.match import normalize_text
from amstats.storage.duckdb_bulk import insert_rows


def activity_only_songs(db):
    """Preserve named unresolved ITUNES_STORE_CONTENT activity as source-only tracks.

    Runs after daily linking and local-day allocation so source-only rows never
    participate in recording reconciliation, library membership, artwork catalog
    IDs, or daily-to-activity linking.
    """
    pending = db.execute("""
        SELECT a.event_id, a.match_reason, o.title, o.title_key, o.album_key,
               coalesce(a.resolved_artist, o.artist) AS effective_artist,
               a.artist_id, a.resolved_genre, o.duration_ms, o.explicit_flag
        FROM st_activity_events a
        JOIN st_observations o ON o.row_id=a.event_id
        WHERE a.track_id IS NULL
          AND a.direct_recording_id IS NULL
          AND coalesce(a.item_type, 'ITUNES_STORE_CONTENT') = 'ITUNES_STORE_CONTENT'
          AND o.title_key IS NOT NULL
          AND trim(o.title_key) <> ''
        ORDER BY a.event_id
    """).fetchall()
    if not pending:
        return
    artist_norm_cache = {}
    groups = {}
    event_links = []
    for (
        event_id, match_reason, title, title_key, album_key,
        effective_artist, artist_id, resolved_genre, duration_ms, explicit_flag,
    ) in pending:
        if effective_artist:
            art_key = artist_norm_cache.get(effective_artist)
            if art_key is None:
                art_key = normalize_text(effective_artist)
                artist_norm_cache[effective_artist] = art_key
        else:
            art_key = ""
        # Never merge rows on title alone when both album and artist are absent.
        singleton = event_id if (not album_key and not art_key) else None
        key = (
            match_reason,
            title_key,
            album_key or "",
            art_key,
            "" if explicit_flag is None else ("1" if explicit_flag else "0"),
            singleton,
        )
        grp = groups.get(key)
        if grp is None:
            grp = {
                "anchor": event_id,
                "title": title,
                "title_key": title_key,
                "match_reason": match_reason,
                "artists": set(),
                "artist_count": 0,
                "artist_ids": set(),
                "artist_id_count": 0,
                "genres": set(),
                "genre_count": 0,
                "durations": set(),
                "duration_count": 0,
                "explicits": set(),
                "explicit_count": 0,
                "rows": 0,
            }
            groups[key] = grp
        grp["rows"] += 1
        if effective_artist:
            grp["artists"].add(effective_artist)
            grp["artist_count"] += 1
        if artist_id is not None:
            grp["artist_ids"].add(artist_id)
            grp["artist_id_count"] += 1
        if resolved_genre is not None:
            grp["genres"].add(resolved_genre)
            grp["genre_count"] += 1
        if duration_ms is not None:
            grp["durations"].add(duration_ms)
            grp["duration_count"] += 1
        if explicit_flag is not None:
            grp["explicits"].add(explicit_flag)
            grp["explicit_count"] += 1
        event_links.append((event_id, grp["anchor"], match_reason))

    track_rows = []
    artist_rows = []
    for grp in sorted(groups.values(), key=lambda g: g["anchor"]):
        n = grp["rows"]
        genre = next(iter(grp["genres"])) if grp["genre_count"] == n and len(grp["genres"]) == 1 else None
        dur = next(iter(grp["durations"])) if grp["duration_count"] == n and len(grp["durations"]) == 1 else None
        exp = next(iter(grp["explicits"])) if grp["explicit_count"] == n and len(grp["explicits"]) == 1 else None
        track_rows.append((
            grp["anchor"], grp["anchor"], grp["title"], grp["title_key"],
            genre, dur, exp, "unresolved", "activity_only",
        ))
        if grp["artist_count"] == n and grp["artists"]:
            credited_as = min(grp["artists"])
            aid = (
                next(iter(grp["artist_ids"]))
                if grp["artist_id_count"] == n and len(grp["artist_ids"]) == 1
                else None
            )
            artist_rows.append((grp["anchor"], 1, aid, credited_as, "primary"))

    db.execute("CREATE TEMP TABLE activity_only_map(event_id BIGINT, anchor BIGINT, match_reason VARCHAR)")
    insert_rows(db, "activity_only_map", event_links)
    db.executemany(
        """
        INSERT INTO st_tracks
          (track_id, source_row, title, title_key,
           genre, duration_ms, explicit_flag,
           recording_status, recording_reason)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
        track_rows,
    )
    if artist_rows:
        db.executemany(
            """
            INSERT INTO st_track_artists
              (track_id, credit_no, artist_id, credited_as, credit_role)
            VALUES (?, ?, ?, ?, ?)
            """,
            artist_rows,
        )
    db.execute("""
        UPDATE st_activity_events a SET track_id=m.anchor
        FROM activity_only_map m WHERE a.event_id=m.event_id;
        INSERT INTO st_field_evidence
          (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
        SELECT m.event_id, 'track_id', m.anchor, 'activity_only', 'supports', true, 'activity', ''
        FROM activity_only_map m;
    """)


def _emit(progress, phase, fraction, detail=""):
    if progress is not None:
        progress(phase, float(max(0.0, min(1.0, fraction))), detail)


def resolve(stage, utc_end, progress=None):
    _emit(progress, "resolve:evidence", 0.0)
    evidence.build(stage.db)
    _emit(progress, "resolve:catalog", 0.08)
    state = prepare_catalog(stage)
    activity.prepare_library_candidates(stage.db, state)
    _emit(progress, "resolve:supplements", 0.20)
    supplements.discover_and_promote(stage, state)
    _emit(progress, "resolve:recordings", 0.35)
    reconcile_recordings(stage, state)
    _emit(progress, "resolve:favorites", 0.48)
    references.favorites(stage.db)
    _emit(progress, "resolve:library", 0.55)
    references.library_links(stage.db)
    _emit(progress, "resolve:activity", 0.63)
    activity.resolve_activity(stage.db)
    catalog_recovery.resolve(stage.db)
    _emit(progress, "resolve:daily", 0.82)
    daily.daily_links(stage.db, utc_end)
    _emit(progress, "resolve:enrich_daily", 0.90)
    supplements.enrich_daily(stage.db)
    _emit(progress, "resolve:allocate", 0.95)
    daily.allocate_days(stage.db, utc_end)
    _emit(progress, "resolve:local_music", 0.96)
    local_music.resolve(stage.db)
    _emit(progress, "resolve:activity_only", 0.97)
    activity_only_songs(stage.db)
    _emit(progress, "resolve:activity_credits", 0.975)
    activity_credits.recover(stage.db, utc_end)
    _emit(progress, "resolve:cleanup", 0.98)
    supplements.cleanup(stage.db)
    activity.cleanup(stage.db)
    for name in ("placements", "aliases", "conflicting_ids", "favorite_labels", "playlist_favorite_labels",
                 "item_refs", "playlist_refs", "daily_keys", "daily_norm_descriptions", "daily_map",
                 "shadow_conflicts", "recovered_credits", "day_candidates", "day_choices",
                 "activity_only_map"):
        stage.db.execute(f"DROP TABLE IF EXISTS temp.{name}")
    evidence.drop(stage.db)
    _emit(progress, "resolve:cleanup", 1.0, "ok")
