"""Independent non-library evidence. No supplement supplies listening or membership."""
from types import SimpleNamespace

from amstats.identity.match import DURATION_TOLERANCE_MS, artists_same_set, masked_title_match
from amstats.identity.policy import (
    agrees_if_observed,
    agrees_or_unknown,
    duration_within,
    same_audio_variant,
)
from amstats.storage.duckdb_bulk import insert_rows


def discover_and_promote(stage, state, lib_events_table="lib_matched_events"):
    """Select unique non-library supplement placements BEFORE recording reconciliation.

    Candidate selection uses only Play Activity rows without any library candidate
    and never reads Daily Tracks. Saved library membership (library_tracks) is never
    modified; promoted rows enter state.tracks with their true source origin.
    """
    db = stage.db
    if db.execute("SELECT 1 FROM ev_supplements LIMIT 1").fetchone() is None:
        db.execute("""
            CREATE TEMP TABLE supplement_hits(
                event_id BIGINT, row_id BIGINT, origin VARCHAR,
                artist VARCHAR, artist_key VARCHAR, genre VARCHAR, catalog_id VARCHAR
            );
            CREATE TEMP TABLE supplement_choices(
                event_id BIGINT, artist VARCHAR, artist_key VARCHAR,
                genre VARCHAR, evidence_id BIGINT
            );
            CREATE TEMP TABLE supplement_shared_artists(
                row_id BIGINT, artist_ref BIGINT
            );
            CREATE TEMP TABLE supplement_promoted AS
              SELECT *, NULL::BIGINT AS target, NULL::BIGINT AS artist_ref, NULL::BIGINT AS album_ref
              FROM ev_supplements WHERE false;
            CREATE TEMP TABLE supplement_links(
                row_id BIGINT, target BIGINT, artist_ref BIGINT, origin VARCHAR
            );
        """)
        return
    db.execute(f"""
        CREATE TEMP TABLE supplement_hits AS
        SELECT a.event_id, s.row_id, s.origin, s.artist, s.artist_key, s.genre, s.catalog_id
        FROM st_activity_events a
        JOIN st_observations o ON o.row_id=a.event_id
        JOIN ev_supplements s ON s.title_key=o.title_key AND s.album_key=o.album_key
          AND {duration_within('s.duration_ms', 'o.duration_ms')}
        WHERE a.event_id NOT IN (SELECT event_id FROM {lib_events_table})
          AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          AND {agrees_or_unknown('o.explicit_flag', 's.explicit_flag')}
          AND {agrees_if_observed('o.artist_key', 's.artist_key')};
        INSERT INTO supplement_hits
        SELECT a.event_id, s.row_id, s.origin, s.artist, s.artist_key, s.genre, s.catalog_id
        FROM st_activity_events a
        JOIN st_observations o ON o.row_id=a.event_id
        JOIN ev_masked_title_pairs m ON o.album_key=m.album_key AND o.title_key=m.event_title_key
        JOIN ev_supplements s ON s.album_key=m.album_key AND s.title_key=m.cand_title_key
          AND {duration_within('s.duration_ms', 'o.duration_ms')}
        WHERE a.event_id NOT IN (SELECT event_id FROM {lib_events_table})
          AND NOT EXISTS (SELECT 1 FROM supplement_hits h WHERE h.event_id=a.event_id)
          AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          AND {agrees_or_unknown('o.explicit_flag', 's.explicit_flag')}
          AND {agrees_if_observed('o.artist_key', 's.artist_key')};
        -- Exact album + stripped stacked trailing qualifiers against supplements.
        -- Enforce audio-variant risk compatibility (including never introducing a
        -- risky qualifier such as live/remix/mix onto an unqualified event) and
        -- uniqueness across ALL compatible candidates before inserting so vetoed
        -- remixes never leak supplement_credit_only.
        INSERT INTO supplement_hits
        WITH qual_cands AS (
          SELECT a.event_id, s.row_id, s.origin, s.title_key, s.artist, s.artist_key, s.genre, s.catalog_id,
                 {same_audio_variant('om.qual_audio_risk', 'sk.qual_audio_risk')} AS risk_ok
          FROM st_activity_events a
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN ev_obs_match_keys om ON om.row_id=a.event_id
          JOIN ev_supplements s ON s.album_key=o.album_key
            AND s.title_key<>o.title_key
            AND {duration_within('s.duration_ms', 'o.duration_ms')}
          JOIN ev_obs_match_keys sk ON sk.row_id=s.row_id
            AND sk.title_base_key=om.title_base_key
          WHERE a.event_id NOT IN (SELECT event_id FROM {lib_events_table})
            AND NOT EXISTS (SELECT 1 FROM supplement_hits h WHERE h.event_id=a.event_id)
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
            AND o.title_key IS NOT NULL AND o.album_key IS NOT NULL
            AND om.title_base_key IS NOT NULL AND om.title_base_key<>''
            AND {agrees_or_unknown('o.explicit_flag', 's.explicit_flag')}
            AND {agrees_if_observed('o.artist_key', 's.artist_key')}
        ), qual_ok AS (
          SELECT event_id
          FROM qual_cands
          GROUP BY event_id
          HAVING bool_and(risk_ok)
             AND count(DISTINCT artist_key)=1
             AND count(DISTINCT title_key)=1
        )
        SELECT q.event_id, q.row_id, q.origin, q.artist, q.artist_key, q.genre, q.catalog_id
        FROM qual_cands q JOIN qual_ok USING(event_id);
        -- Exact title + same album_base without audio-variant risk on either album.
        INSERT INTO supplement_hits
        WITH base_cands AS (
          SELECT a.event_id, s.row_id, s.origin, s.artist, s.artist_key, s.genre, s.catalog_id
          FROM st_activity_events a
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN ev_obs_match_keys om ON om.row_id=a.event_id
          JOIN ev_supplements s ON s.title_key=o.title_key
            AND s.album_key<>o.album_key
            AND {duration_within('s.duration_ms', 'o.duration_ms')}
          JOIN ev_obs_match_keys sk ON sk.row_id=s.row_id
            AND sk.album_base_key=om.album_base_key
            AND NOT sk.album_audio_risk
          WHERE a.event_id NOT IN (SELECT event_id FROM {lib_events_table})
            AND NOT EXISTS (SELECT 1 FROM supplement_hits h WHERE h.event_id=a.event_id)
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
            AND o.title_key IS NOT NULL AND o.album_key IS NOT NULL
            AND om.album_base_key IS NOT NULL AND om.album_base_key<>''
            AND NOT om.album_audio_risk
            AND {agrees_or_unknown('o.explicit_flag', 's.explicit_flag')}
            AND {agrees_if_observed('o.artist_key', 's.artist_key')}
        ), base_ok AS (
          SELECT event_id FROM base_cands
          GROUP BY event_id
          HAVING count(DISTINCT artist_key)=1
        )
        SELECT b.event_id, b.row_id, b.origin, b.artist, b.artist_key, b.genre, b.catalog_id
        FROM base_cands b JOIN base_ok USING(event_id);
        CREATE TEMP TABLE supplement_choices AS
        SELECT h.event_id, min(h.artist) AS artist, min(h.artist_key) AS artist_key,
               CASE WHEN count(DISTINCT h.genre)=1 THEN min(h.genre) END AS genre,
               CASE WHEN count(h.catalog_id)=1 THEN min(h.row_id) FILTER (WHERE h.catalog_id IS NOT NULL)
                    WHEN count(*)=1 THEN min(h.row_id)
                    WHEN count(DISTINCT h.catalog_id) FILTER (WHERE h.origin='itunes_lookup_us' AND h.catalog_id IS NOT NULL)>1
                         AND bool_and(h.origin='music_library' OR (h.origin='itunes_lookup_us' AND h.catalog_id IS NOT NULL))
                         AND count(DISTINCT s.title_key)=1
                         AND count(DISTINCT s.artist_key)=1
                         AND count(DISTINCT s.album_key)=1
                         AND count(DISTINCT s.genre) FILTER (WHERE s.genre IS NOT NULL)<=1
                         AND count(s.explicit_flag) IN (0, count(*))
                         AND count(DISTINCT s.explicit_flag) FILTER (WHERE s.explicit_flag IS NOT NULL)<=1
                         AND count(s.duration_ms)=count(*)
                         AND max(s.duration_ms)-min(s.duration_ms)<={DURATION_TOLERANCE_MS}
                         AND count(DISTINCT s.disc_no) FILTER (WHERE s.disc_no IS NOT NULL)<=1
                         AND count(DISTINCT s.track_no) FILTER (WHERE s.track_no IS NOT NULL)<=1
                         AND count(DISTINCT s.release_date) FILTER (WHERE s.release_date IS NOT NULL)<=1
                         AND count(DISTINCT s.isrc) FILTER (WHERE s.isrc IS NOT NULL)<=1
                    THEN min(h.row_id) FILTER (WHERE h.origin='itunes_lookup_us' AND h.catalog_id IS NOT NULL) END AS evidence_id
        FROM supplement_hits h
        JOIN ev_supplements s ON s.row_id=h.row_id
        GROUP BY h.event_id HAVING count(DISTINCT h.artist_key)=1;

        -- Catalog album labels can change. Require every saved copy claiming
        -- this ID to agree before reusing its track, without assigning an item.
        -- When a single saved track matches completely (including album_key) and
        -- every competing saved copy claiming that ID has a blank album_key with
        -- compatible artist/duration/explicitness, prefer the complete match.
        CREATE TEMP TABLE supplement_saved_exact AS
        SELECT s.row_id, min(l.track_id) AS target, min(c.artist_id) AS artist_ref
        FROM ev_supplements s
        JOIN st_track_identifiers i ON i.external_id=s.catalog_id
          AND i.namespace IN ('apple_music','purchased')
        JOIN st_library_tracks l ON l.row_id=i.row_id
        JOIN st_observations o ON o.row_id=l.row_id
        LEFT JOIN st_observations ct ON ct.row_id=l.track_id
        LEFT JOIN st_track_artists c ON c.track_id=l.track_id AND c.credit_no=1
        WHERE s.row_id IN (SELECT evidence_id FROM supplement_choices)
        GROUP BY s.row_id HAVING count(DISTINCT l.track_id)=1
          AND bool_and(coalesce(i.track_id=l.track_id AND o.title_key=s.title_key
              AND o.artist_key=s.artist_key AND abs(o.duration_ms-s.duration_ms)<={DURATION_TOLERANCE_MS}
              AND {agrees_or_unknown('ct.explicit_flag', 's.explicit_flag')},false));

        CREATE TEMP TABLE supplement_saved_preferred AS
        WITH claims AS (
            SELECT s.row_id, l.track_id, c.artist_id,
                   o.album_key,
                   coalesce(
                       o.title_key=s.title_key AND o.artist_key=s.artist_key
                       AND o.album_key IS NOT NULL
                       AND abs(o.duration_ms-s.duration_ms)<={DURATION_TOLERANCE_MS}
                       AND {agrees_or_unknown('ct.explicit_flag', 's.explicit_flag')},
                       false
                   ) AS is_complete_match,
                   coalesce(
                       o.album_key IS NULL
                       AND {agrees_if_observed('o.artist_key', 's.artist_key')}
                       AND o.duration_ms IS NOT NULL AND abs(o.duration_ms-s.duration_ms)<={DURATION_TOLERANCE_MS}
                       AND {agrees_or_unknown('ct.explicit_flag', 's.explicit_flag')},
                       false
                   ) AS is_blank_shadow
            FROM ev_supplements s
            JOIN st_track_identifiers i ON i.external_id=s.catalog_id
              AND i.namespace IN ('apple_music','purchased')
            JOIN st_library_tracks l ON l.row_id=i.row_id
            JOIN st_observations o ON o.row_id=l.row_id
            LEFT JOIN st_observations ct ON ct.row_id=l.track_id
            LEFT JOIN st_track_artists c ON c.track_id=l.track_id AND c.credit_no=1
            WHERE s.row_id IN (SELECT evidence_id FROM supplement_choices)
              AND s.row_id NOT IN (SELECT row_id FROM supplement_saved_exact)
        ), winners AS (
            SELECT row_id, min(track_id) AS target
            FROM claims
            WHERE album_key IS NOT NULL
            GROUP BY row_id
            HAVING count(DISTINCT track_id)=1
               AND bool_and(is_complete_match)
        )
        SELECT c.row_id, w.target, min(c.artist_id) AS artist_ref
        FROM claims c JOIN winners w USING(row_id)
        GROUP BY c.row_id, w.target
        HAVING bool_and(CASE WHEN c.track_id=w.target THEN c.is_complete_match ELSE c.is_blank_shadow END)
           AND bool_or(c.track_id<>w.target);

        CREATE TEMP TABLE supplement_saved AS
        SELECT row_id, target, artist_ref FROM supplement_saved_exact
        UNION ALL
        SELECT row_id, target, artist_ref FROM supplement_saved_preferred;

        -- When conflicting saved copies block track reuse, still recover artist_id
        -- if every saved copy agrees on one unique artist matching the supplement.
        CREATE TEMP TABLE supplement_shared_artists AS
        SELECT s.row_id, min(c.artist_id) AS artist_ref
        FROM ev_supplements s
        JOIN st_track_identifiers i ON i.external_id=s.catalog_id
          AND i.namespace IN ('apple_music','purchased')
        JOIN st_library_tracks l ON l.row_id=i.row_id
        JOIN st_observations o ON o.row_id=l.row_id
        LEFT JOIN st_track_artists c ON c.track_id=l.track_id AND c.credit_no=1
        WHERE s.row_id IN (SELECT evidence_id FROM supplement_choices)
          AND s.row_id NOT IN (SELECT row_id FROM supplement_saved)
        GROUP BY s.row_id
        HAVING count(DISTINCT c.artist_id)=1
           AND count(c.artist_id)=count(*)
           AND bool_and(coalesce(o.artist_key=s.artist_key,false));

        CREATE TEMP TABLE supplement_promoted AS
        WITH eligible AS (
            SELECT s.*
            FROM ev_supplements s
            WHERE s.row_id IN (SELECT evidence_id FROM supplement_choices)
              AND NOT EXISTS (
                  SELECT 1 FROM st_track_identifiers i
                  WHERE i.namespace IN ('apple_music','purchased') AND i.external_id=s.catalog_id
              )
        ), existing AS (
            SELECT name_key, min(artist_id) AS artist_id, count(*) AS n
            FROM st_artists GROUP BY name_key
        )
        SELECT e.*, e.row_id AS target,
               CASE WHEN n IS NULL THEN min(e.row_id) OVER (PARTITION BY e.artist_key)
                    WHEN n=1 THEN artist_id END AS artist_ref,
               CASE WHEN e.album_key IS NOT NULL THEN
                   min(e.row_id) OVER (PARTITION BY e.artist_key, e.album_key) END AS album_ref
        FROM eligible e LEFT JOIN existing ON name_key=e.artist_key;

        INSERT INTO st_artists(artist_id,source_row,name,name_key)
          SELECT row_id,row_id,artist,artist_key FROM supplement_promoted WHERE artist_ref=row_id;
        INSERT INTO st_albums(album_id,source_row,title,title_key,release_date)
          SELECT row_id,row_id,album,album_key,release_date FROM supplement_promoted WHERE album_ref=row_id;
        INSERT INTO st_track_artists
          SELECT target,1,artist_ref,artist,'primary' FROM supplement_promoted;

        INSERT INTO st_field_evidence
          SELECT target, field_name, row_id, 'supplement_metadata','supports',true,origin,''
          FROM supplement_promoted CROSS JOIN LATERAL (VALUES
            ('album_id',album_ref IS NOT NULL), ('genre',genre IS NOT NULL),
            ('duration_ms',duration_ms IS NOT NULL), ('explicit_flag',explicit_flag IS NOT NULL),
            ('disc_no',disc_no IS NOT NULL), ('track_no',track_no IS NOT NULL),
            ('isrc',isrc IS NOT NULL), ('artist_id',artist_ref IS NOT NULL)
          ) f(field_name,present) WHERE present
          UNION ALL
          SELECT album_ref, 'release_date', row_id, 'supplement_metadata','supports',true,origin,''
          FROM supplement_promoted
          WHERE album_ref=row_id AND release_date IS NOT NULL;

        CREATE TEMP TABLE supplement_links AS
          SELECT row_id,target,artist_ref,origin FROM supplement_promoted UNION ALL
          SELECT row_id,target,artist_ref,'catalog_saved_track' FROM supplement_saved;

        UPDATE st_track_identifiers i SET track_id=s.target, match_status='source_only',
            reason='catalog_credit' FROM supplement_links s
          WHERE i.row_id=s.row_id AND i.namespace='itunes_lookup_us';
    """)

    promoted = db.execute("""
        SELECT row_id, origin, title, title_key, artist, artist_key,
               album, album_key, genre, duration_ms, isrc,
               explicit_flag, disc_no, track_no, release_date,
               artist_ref, album_ref
        FROM supplement_promoted
        ORDER BY row_id
    """).fetchall()
    cols = (
        "row_id", "origin", "title", "title_key", "artist", "artist_key",
        "album", "album_key", "genre", "duration_ms", "isrc",
        "explicit_flag", "disc_no", "track_no", "release_date",
        "artist_id", "album_id",
    )
    for values in promoted:
        data = dict(zip(cols, values))
        data["album_artist"] = None
        data["version_label"] = None
        row = SimpleNamespace(**data)
        tid = row.row_id
        state.tracks[tid] = row
        state.placements[tid] = [row]
        state.origins[tid] = row.origin


def enrich_daily(db):
    """Enrich remaining daily_only tracks from ev_supplements without creating library items."""
    if db.execute("SELECT 1 FROM ev_supplements LIMIT 1").fetchone() is None:
        return
    candidates = db.execute("""
        WITH daily AS (
            SELECT DISTINCT raw_track_id, track_id FROM st_daily_track_counts
            WHERE match_reason='daily_only'
        )
        SELECT s.row_id, d.track_id, t.title_key, s.title_key,
               coalesce(o.artist, c.credited_as), s.artist,
               coalesce(o.artist_key, lower(trim(c.credited_as))), s.artist_key
        FROM ev_supplements s
        JOIN daily d ON d.raw_track_id=s.catalog_id
        JOIN st_tracks t ON t.track_id=d.track_id
        LEFT JOIN st_track_artists c ON c.track_id=d.track_id AND c.credit_no=1
        LEFT JOIN st_observations o ON o.row_id=t.source_row
        WHERE s.origin='itunes_lookup_us'
          AND NOT EXISTS (
              SELECT 1 FROM st_track_identifiers i
              WHERE i.namespace IN ('apple_music','purchased') AND i.external_id=s.catalog_id
          )
          AND NOT EXISTS (
              SELECT 1 FROM supplement_promoted p WHERE p.row_id=s.row_id
          )
    """).fetchall()
    matched_pairs = [
        (s_rid, daily_id)
        for s_rid, daily_id, t_tk, s_tk, d_art, s_art, d_ak, s_ak in candidates
        if (t_tk == s_tk or masked_title_match(t_tk, s_tk))
        and (d_ak == s_ak or artists_same_set(d_art or d_ak, s_art or s_ak))
    ]
    db.execute("CREATE TEMP TABLE supplement_daily_matches(row_id BIGINT, daily_id BIGINT)")
    if matched_pairs:
        insert_rows(db, "supplement_daily_matches", matched_pairs, threshold=1)
    db.execute("""
        CREATE TEMP TABLE supplement_daily_targets AS
        WITH eligible AS (
            SELECT s.*, m.daily_id
            FROM supplement_daily_matches m
            JOIN ev_supplements s ON s.row_id=m.row_id
        ), existing AS (
            SELECT name_key, min(artist_id) AS artist_id, count(*) AS n
            FROM st_artists GROUP BY name_key
        )
        SELECT e.*, e.daily_id AS target,
               CASE WHEN n IS NULL THEN min(e.row_id) OVER (PARTITION BY e.artist_key)
                    WHEN n=1 THEN artist_id END AS artist_ref,
               CASE WHEN e.album_key IS NOT NULL THEN
                   min(e.row_id) OVER (PARTITION BY e.artist_key, e.album_key) END AS album_ref
        FROM eligible e LEFT JOIN existing ON name_key=e.artist_key;

        INSERT INTO st_artists(artist_id,source_row,name,name_key)
          SELECT row_id,row_id,artist,artist_key FROM supplement_daily_targets WHERE artist_ref=row_id;
        INSERT INTO st_albums(album_id,source_row,title,title_key,release_date)
          SELECT row_id,row_id,album,album_key,release_date FROM supplement_daily_targets WHERE album_ref=row_id;
        UPDATE st_tracks t SET album_id=s.album_ref, genre=s.genre, duration_ms=s.duration_ms,
            explicit_flag=coalesce(t.explicit_flag,s.explicit_flag),
            disc_no=coalesce(t.disc_no,s.disc_no),
            track_no=coalesce(t.track_no,s.track_no)
          FROM supplement_daily_targets s WHERE t.track_id=s.target;
        UPDATE st_track_artists c SET artist_id=s.artist_ref FROM supplement_daily_targets s
          WHERE c.track_id=s.daily_id AND c.credit_no=1;
        UPDATE st_daily_track_counts d SET artist_id=s.artist_ref FROM supplement_daily_targets s
          WHERE d.track_id=s.daily_id;
        UPDATE st_track_identifiers i SET track_id=s.target, match_status='source_only',
            reason='catalog_credit' FROM supplement_daily_targets s
          WHERE i.row_id=s.row_id AND i.namespace='itunes_lookup_us';

        INSERT INTO st_field_evidence
          SELECT target, field_name, row_id, 'supplement_metadata','supports',true,origin,''
          FROM supplement_daily_targets CROSS JOIN LATERAL (VALUES
            ('album_id',album_ref IS NOT NULL), ('genre',genre IS NOT NULL),
            ('duration_ms',duration_ms IS NOT NULL), ('explicit_flag',explicit_flag IS NOT NULL),
            ('disc_no',disc_no IS NOT NULL), ('track_no',track_no IS NOT NULL),
            ('isrc',isrc IS NOT NULL), ('artist_id',artist_ref IS NOT NULL)
          ) f(field_name,present) WHERE present
          UNION ALL
          SELECT album_ref, 'release_date', row_id, 'supplement_metadata','supports',true,origin,''
          FROM supplement_daily_targets
          WHERE album_ref=row_id AND release_date IS NOT NULL
          UNION ALL
          SELECT d.count_id,'artist_id',s.row_id,'catalog_credit','supports',true,s.origin,''
          FROM st_daily_track_counts d JOIN supplement_daily_targets s ON d.track_id=s.daily_id
          WHERE s.artist_ref IS NOT NULL;
    """)


def cleanup(db):
    for name in (
        "supplement_daily_targets",
        "supplement_daily_matches",
        "supplement_links",
        "supplement_promoted",
        "supplement_shared_artists",
        "supplement_saved",
        "supplement_saved_preferred",
        "supplement_saved_exact",
        "supplement_choices",
        "supplement_hits",
    ):
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")
