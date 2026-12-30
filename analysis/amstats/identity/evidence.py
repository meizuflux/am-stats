"""Unified read-only evidence index built from staging before resolution.

Every table here aggregates independent source observations (library supplements,
offline US iTunes catalog, Music library bridge, play history, album containers).
Nothing in this module mutates facts, links membership, or reads Daily-recovered
credits back into Play Activity matching.
"""

from amstats.identity.match import (
    EDGE_PUNCT as _EDGE_PUNCT,
    PROFANE_WORDS,
    album_base,
    artist_set_key,
    has_audio_variant_risk,
    masked_title_match,
    normalize_text,
    strip_trailing_qual,
    trailing_qual,
)
from amstats.storage.duckdb_bulk import insert_rows

TABLES = (
    "ev_supplements",
    "ev_itunes_by_id",
    "ev_history_credits",
    "ev_album_containers",
    "ev_obs_match_keys",
    "ev_masked_title_pairs",
)


def build(db):
    """Materialize normalized evidence views over staging tables."""
    drop(db)
    db.execute("""
        CREATE TEMP TABLE ev_supplements AS
        SELECT o.row_id, s.source_kind AS origin, i.external_id AS catalog_id,
               r.reason AS file_provenance,
               o.title, o.title_key, o.artist, o.artist_key,
               o.album, o.album_key, o.genre, o.duration_ms, o.isrc,
               o.explicit_flag, o.disc_no, o.track_no, o.release_date
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        LEFT JOIN st_track_identifiers i
          ON i.row_id=o.row_id AND i.namespace=s.source_kind
        WHERE s.source_kind IN ('itunes_lookup_us', 'music_library')
          AND s.availability='available'
          AND o.artist_key IS NOT NULL
          AND o.title_key IS NOT NULL;

        CREATE TEMP TABLE ev_itunes_by_id AS
        SELECT catalog_id,
               min(row_id) AS evidence_row,
               CASE WHEN count(DISTINCT title_key)=1 THEN min(title_key) END AS title_key,
               CASE WHEN count(DISTINCT artist_key)=1 THEN min(artist_key) END AS artist_key,
               CASE WHEN count(DISTINCT album_key) FILTER (WHERE album_key IS NOT NULL)=1
                    THEN min(album_key) END AS album_key,
               CASE WHEN count(DISTINCT explicit_flag) FILTER (WHERE explicit_flag IS NOT NULL)=1
                    THEN bool_or(explicit_flag) END AS explicit_flag,
               count(DISTINCT explicit_flag) FILTER (WHERE explicit_flag IS NOT NULL) > 1 AS explicit_conflict,
               CASE WHEN count(DISTINCT disc_no) FILTER (WHERE disc_no IS NOT NULL)=1
                    THEN min(disc_no) END AS disc_no,
               CASE WHEN count(DISTINCT track_no) FILTER (WHERE track_no IS NOT NULL)=1
                    THEN min(track_no) END AS track_no,
               CASE WHEN count(DISTINCT release_date) FILTER (WHERE release_date IS NOT NULL)=1
                    THEN min(release_date) END AS release_date,
               CASE WHEN count(DISTINCT genre) FILTER (WHERE genre IS NOT NULL)=1
                    THEN min(genre) END AS genre,
               CASE WHEN count(DISTINCT duration_ms) FILTER (WHERE duration_ms IS NOT NULL)=1
                    THEN min(duration_ms) END AS duration_ms
        FROM ev_supplements
        WHERE origin='itunes_lookup_us' AND catalog_id IS NOT NULL
        GROUP BY catalog_id;

        CREATE TEMP TABLE ev_album_containers AS
        SELECT o.row_id, o.artist_key, o.album_key
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        WHERE s.source_kind='container_details_album'
          AND s.availability='available'
          AND r.disposition='included'
          AND o.artist_key IS NOT NULL
          AND o.album_key IS NOT NULL;
    """)

    history_rows = db.execute("""
        SELECT o.row_id, s.source_kind, o.description, o.duration_ms
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        WHERE s.source_kind IN ('track_play_history', 'recently_played_tracks')
          AND s.availability='available'
          AND o.description IS NOT NULL
        ORDER BY CASE s.source_kind WHEN 'track_play_history' THEN 0 ELSE 1 END, o.row_id
    """).fetchall()
    db.execute("""
        CREATE TEMP TABLE ev_history_credits(
            row_id BIGINT, origin VARCHAR, norm_desc VARCHAR, duration_ms BIGINT
        )
    """)
    if history_rows:
        insert_rows(
            db,
            "ev_history_credits",
            (
                (rid, origin, normalize_text(desc), dur)
                for rid, origin, desc, dur in history_rows
            ),
        )

    _build_obs_match_keys(db)
    _build_masked_title_pairs(db)


def _build_obs_match_keys(db):
    db.execute("""
        CREATE TEMP TABLE ev_obs_match_keys(
            row_id BIGINT PRIMARY KEY,
            artist_set_key VARCHAR,
            album_base_key VARCHAR,
            title_base_key VARCHAR,
            album_audio_risk BOOLEAN NOT NULL,
            qual_audio_risk BOOLEAN
        )
    """)
    obs_rows = db.execute("""
        WITH needed AS (
            SELECT event_id AS row_id FROM st_activity_events
            UNION
            SELECT row_id FROM st_library_items WHERE item_kind='track'
            UNION
            SELECT row_id FROM ev_supplements
        )
        SELECT o.row_id, o.artist, o.artist_key, o.album_key, o.title_key
        FROM needed n
        JOIN st_observations o ON o.row_id=n.row_id
    """).fetchall()
    if not obs_rows:
        return
    artist_cache = {}
    album_cache = {}
    title_cache = {}
    out = []
    for row_id, artist, artist_key, album_key, title_key in obs_rows:
        raw_artist = artist or artist_key
        if raw_artist:
            a_key = artist_cache.get(raw_artist)
            if a_key is None and raw_artist not in artist_cache:
                a_key = artist_set_key(raw_artist)
                artist_cache[raw_artist] = a_key
        else:
            a_key = None
        if album_key:
            alb_entry = album_cache.get(album_key)
            if alb_entry is None:
                alb_entry = (album_base(album_key) or None, bool(has_audio_variant_risk(album_key)))
                album_cache[album_key] = alb_entry
            ab_key, alb_risk = alb_entry
        else:
            ab_key, alb_risk = None, False
        if title_key:
            t_entry = title_cache.get(title_key)
            if t_entry is None:
                q = trailing_qual(title_key)
                t_entry = (
                    strip_trailing_qual(title_key) or None,
                    bool(has_audio_variant_risk(q)) if q is not None else None,
                )
                title_cache[title_key] = t_entry
            tb_key, q_risk = t_entry
        else:
            tb_key, q_risk = None, None
        out.append((row_id, a_key, ab_key, tb_key, alb_risk, q_risk))
    insert_rows(db, "ev_obs_match_keys", out)


def _build_masked_title_pairs(db):
    db.execute("""
        CREATE TEMP TABLE ev_masked_title_pairs(
            album_key VARCHAR NOT NULL,
            event_title_key VARCHAR NOT NULL,
            cand_title_key VARCHAR NOT NULL,
            PRIMARY KEY (album_key, event_title_key, cand_title_key)
        )
    """)
    albums = [
        row[0]
        for row in db.execute("""
            SELECT DISTINCT album_key
            FROM (
                SELECT o.album_key, o.title_key
                FROM st_activity_events a JOIN st_observations o ON o.row_id=a.event_id
                UNION ALL
                SELECT o.album_key, o.title_key
                FROM st_library_items i JOIN st_observations o USING(row_id)
                WHERE i.item_kind='track'
                UNION ALL
                SELECT s.album_key, s.title_key
                FROM ev_supplements s
            )
            WHERE album_key IS NOT NULL AND title_key LIKE '%*%'
            ORDER BY album_key
        """).fetchall()
    ]
    if not albums:
        return
    ev_titles = {}
    for alb, title in db.execute("""
        SELECT DISTINCT o.album_key, o.title_key
        FROM st_activity_events a JOIN st_observations o ON o.row_id=a.event_id
        WHERE o.album_key IN (SELECT unnest(?)) AND o.title_key IS NOT NULL
    """, [albums]).fetchall():
        ev_titles.setdefault(alb, set()).add(title)
    cand_titles = {}
    for alb, title in db.execute("""
        SELECT DISTINCT o.album_key, o.title_key
        FROM st_library_items i JOIN st_observations o USING(row_id)
        WHERE i.item_kind='track'
          AND o.album_key IN (SELECT unnest(?))
          AND o.title_key IS NOT NULL
        UNION
        SELECT DISTINCT s.album_key, s.title_key
        FROM ev_supplements s
        WHERE s.album_key IN (SELECT unnest(?))
          AND s.title_key IS NOT NULL
    """, [albums, albums]).fetchall():
        cand_titles.setdefault(alb, set()).add(title)
    pairs = []
    for alb in albums:
        cands = cand_titles.get(alb, ())
        if not cands:
            continue
        for ev_t in ev_titles.get(alb, ()):
            for cand_t in cands:
                if masked_title_match(ev_t, cand_t):
                    pairs.append((alb, ev_t, cand_t))
    if pairs:
        insert_rows(db, "ev_masked_title_pairs", pairs, threshold=1)


def drop(db):
    for name in TABLES:
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")
