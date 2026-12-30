"""Unified DuckDB ranked activity resolution pipeline."""

from amstats.identity.match import DRIFT_TOLERANCE_MS, DURATION_TOLERANCE_MS
from amstats.storage.duckdb_bulk import insert_rows

TEMP_TABLES = (
    "act_final",
    "act_unique_artists",
    "act_fallback",
    "act_primary",
    "act_candidates",
    "act_track_pool",
    "event_candidates",
    "lib_matched_events",
    "exact_event_candidates",
    "lib_track_flags",
)


def prepare_library_candidates(db, state):
    """Build exact and masked library playback candidates before grouping."""
    db.execute("CREATE TEMP TABLE lib_track_flags(track_id BIGINT, explicit_flag BOOLEAN)")
    flag_rows = [
        (tid, tr.explicit_flag)
        for tid, tr in state.tracks.items()
        if tr.explicit_flag is not None
    ]
    if flag_rows:
        insert_rows(db, "lib_track_flags", flag_rows, threshold=1)
    db.execute(f"""
        CREATE TEMP TABLE exact_event_candidates AS
          SELECT a.event_id, i.item_id, i.track_id, c.artist_id,
                 l.artist, l.artist_key, l.genre,
                 coalesce(abs(o.duration_ms-l.duration_ms)<={DURATION_TOLERANCE_MS},true)
                   AND (o.artist_key IS NULL OR o.artist_key=l.artist_key)
                   AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, lf.explicit_flag) IS NULL
                        OR o.explicit_flag=coalesce(l.explicit_flag, lf.explicit_flag))
                   AS ok,
                 false AS is_masked
          FROM st_activity_events a JOIN st_observations o ON a.event_id=o.row_id
          JOIN st_observations l ON o.title_key=l.title_key AND o.album_key=l.album_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          LEFT JOIN lib_track_flags lf ON lf.track_id=i.track_id
          LEFT JOIN st_track_artists c ON c.track_id=i.track_id AND c.credit_no=1;
        CREATE TEMP TABLE lib_matched_events AS
          SELECT DISTINCT event_id FROM exact_event_candidates
          UNION
          SELECT DISTINCT a.event_id
          FROM st_activity_events a JOIN st_observations o ON a.event_id=o.row_id
          JOIN ev_masked_title_pairs m ON o.album_key=m.album_key AND o.title_key=m.event_title_key
          JOIN st_observations l ON l.album_key=m.album_key AND l.title_key=m.cand_title_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          LEFT JOIN lib_track_flags lf ON lf.track_id=i.track_id
          WHERE NOT EXISTS (SELECT 1 FROM exact_event_candidates e WHERE e.event_id=a.event_id)
            AND (o.artist_key IS NULL OR o.artist_key=l.artist_key)
            AND o.duration_ms IS NOT NULL AND l.duration_ms IS NOT NULL
            AND abs(o.duration_ms-l.duration_ms)<={DURATION_TOLERANCE_MS}
            AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, lf.explicit_flag) IS NULL
                 OR o.explicit_flag=coalesce(l.explicit_flag, lf.explicit_flag));
    """)


def resolve_activity(db):
    """Resolve all Play Activity events via one ranked candidate pipeline.

    Tier precedence (lower wins):
      10  release_match (exact title + album against saved library items)
      15  release_match_masked (profanity-masked title + exact album)
      20  supplement_choices (non-library supplements / supplement_credit_only)
      30  playlist_tie_break / playlist_context_match (unique played playlist track)
      40  release_match_duration_drift (exact title + album, <= DRIFT_TOLERANCE_MS)
      50  album_base_match (exact title + same album_base, no audio-version risk)
      60  exact_album_qualifier_match (exact album + stripped stacked qualifiers)
      70  supplement_artist_name (unique st_artists name_key fill for credit-only)
    """
    db.execute(f"""
        CREATE TEMP TABLE act_track_pool AS
          SELECT t.track_id, t.source_row, s.source_kind AS origin,
                 t.recording_id,
                 t.title_key,
                 al.title_key AS album_only_key,
                 coalesce(al.title_key, o.album_key) AS album_key,
                 t.duration_ms, t.explicit_flag,
                 c.artist_id,
                 coalesce(c.credited_as, o.artist) AS artist,
                 o.artist_key,
                 t.genre,
                 mk.album_base_key,
                 mk.title_base_key,
                 coalesce(mk.album_audio_risk, false) AS album_audio_risk,
                 mk.qual_audio_risk
          FROM st_tracks t
          JOIN st_source_rows sr ON sr.row_id=t.source_row
          JOIN st_sources s ON s.source_id=sr.source_id
          LEFT JOIN st_albums al ON al.album_id=t.album_id
          LEFT JOIN st_observations o ON o.row_id=t.source_row
          LEFT JOIN ev_obs_match_keys mk ON mk.row_id=t.source_row
          LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1;

        CREATE TEMP TABLE act_candidates AS
          SELECT e.event_id, 10 AS tier_rank, 'release_match' AS rule_code,
                 e.item_id, e.track_id, t.recording_id,
                 e.artist_id, e.artist, e.artist_key, e.genre,
                 e.item_id AS source_row, 'tracks' AS origin,
                 e.ok, false AS is_masked
          FROM exact_event_candidates e
          JOIN st_tracks t ON t.track_id=e.track_id
          UNION ALL
          SELECT a.event_id, 15 AS tier_rank, 'release_match_masked' AS rule_code,
                 i.item_id, i.track_id, t.recording_id,
                 c.artist_id, l.artist, l.artist_key, l.genre,
                 i.item_id AS source_row, 'tracks' AS origin,
                 true AS ok, true AS is_masked
          FROM st_activity_events a JOIN st_observations o ON a.event_id=o.row_id
          JOIN ev_masked_title_pairs m ON o.album_key=m.album_key AND o.title_key=m.event_title_key
          JOIN st_observations l ON l.album_key=m.album_key AND l.title_key=m.cand_title_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          JOIN st_tracks t ON t.track_id=i.track_id
          LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1
          WHERE NOT EXISTS (SELECT 1 FROM exact_event_candidates e WHERE e.event_id=a.event_id)
            AND (o.artist_key IS NULL OR o.artist_key=l.artist_key)
            AND o.duration_ms IS NOT NULL AND l.duration_ms IS NOT NULL
            AND abs(o.duration_ms-l.duration_ms)<={DURATION_TOLERANCE_MS}
            AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, t.explicit_flag) IS NULL
                 OR o.explicit_flag=coalesce(l.explicit_flag, t.explicit_flag));

        CREATE TEMP TABLE act_primary AS
          WITH lib_choices AS (
            SELECT event_id,
                   CASE WHEN count(*)=1 THEN min(item_id) END AS item_id,
                   CASE WHEN count(DISTINCT track_id)=1 THEN min(track_id) END AS track_id,
                   CASE WHEN count(DISTINCT track_id)>1 AND count(recording_id)=count(*)
                     AND count(DISTINCT recording_id)=1 THEN min(recording_id) END AS recording_id,
                   CASE WHEN count(artist_id)=count(*) AND count(DISTINCT artist_id)=1
                     THEN min(artist_id) END AS artist_id,
                   CASE WHEN count(artist_key)=count(*) AND count(DISTINCT artist_key)=1
                     THEN min(artist) END AS artist,
                   CASE WHEN count(genre)=count(*) AND count(DISTINCT genre)=1
                     THEN min(genre) END AS genre,
                   CASE WHEN count(*)=1 THEN 'unique'
                        WHEN count(DISTINCT track_id)=1 THEN 'shared'
                        ELSE 'ambiguous' END AS membership,
                   bool_or(is_masked) AS used_masked
            FROM act_candidates
            WHERE tier_rank IN (10, 15) AND ok
            GROUP BY event_id
          ),
          lib_any AS (
            SELECT DISTINCT event_id FROM act_candidates WHERE tier_rank IN (10, 15)
          )
          SELECT a.event_id,
                 coalesce(lc.track_id, sl.target) AS track_id,
                 lc.recording_id AS direct_recording_id,
                 coalesce(lc.artist_id, sl.artist_ref, sa.artist_ref) AS artist_id,
                 coalesce(lc.artist, sc.artist) AS resolved_artist,
                 coalesce(lc.genre, sc.genre) AS resolved_genre,
                 lc.item_id,
                 coalesce(lc.membership, a.library_match) AS library_match,
                 CASE WHEN lc.track_id IS NOT NULL AND lc.used_masked THEN 'release_match_masked'
                      WHEN lc.track_id IS NOT NULL THEN 'release_match'
                      WHEN lc.recording_id IS NOT NULL THEN 'recording_only'
                      WHEN lc.event_id IS NOT NULL THEN 'multiple_placements'
                      WHEN la.event_id IS NOT NULL THEN 'metadata_conflict'
                      WHEN sc.event_id IS NOT NULL THEN coalesce(sl.origin, 'supplement_credit_only')
                      WHEN a.library_match='unavailable' THEN 'no_library'
                      ELSE 'no_release_match' END AS base_reason,
                 (sc.event_id IS NOT NULL) AS is_supplement,
                 sc.evidence_id AS supp_evidence_id,
                 sc.artist_key AS supp_artist_key
          FROM st_activity_events a
          LEFT JOIN lib_choices lc USING(event_id)
          LEFT JOIN lib_any la USING(event_id)
          LEFT JOIN supplement_choices sc ON sc.event_id=a.event_id AND la.event_id IS NULL
          LEFT JOIN supplement_links sl ON sl.row_id=sc.evidence_id
          LEFT JOIN supplement_shared_artists sa ON sa.row_id=sc.evidence_id AND sl.row_id IS NULL;

        INSERT INTO act_candidates
          -- Tier 30: unique track currently inside the played playlist.
          SELECT a.event_id, 30,
                 CASE WHEN p.base_reason='multiple_placements'
                      THEN 'playlist_tie_break' ELSE 'playlist_context_match' END,
                 NULL::BIGINT, pt.track_id, pt.recording_id,
                 pt.artist_id, pt.artist, pt.artist_key, pt.genre,
                 pt.source_row, pt.origin, true, false
          FROM act_primary p
          JOIN st_activity_events a USING(event_id)
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN (
            SELECT DISTINCT pi.playlist_id, tp.track_id, tp.recording_id, tp.source_row, tp.origin,
                   tp.title_key, tp.album_only_key, tp.duration_ms, tp.explicit_flag,
                   tp.artist_id, tp.artist, tp.artist_key, tp.genre
            FROM st_playlist_items pi
            JOIN act_track_pool tp ON tp.track_id=pi.track_id
            WHERE pi.track_id IS NOT NULL AND tp.title_key IS NOT NULL
          ) pt ON pt.playlist_id=a.playlist_id AND pt.title_key=o.title_key
            AND (o.artist_key IS NULL OR pt.artist_key IS NULL OR o.artist_key=pt.artist_key)
            AND (o.explicit_flag IS NULL OR pt.explicit_flag IS NULL OR o.explicit_flag=pt.explicit_flag)
            AND (
              pt.album_only_key=o.album_key
              OR (o.duration_ms>0 AND pt.duration_ms>0 AND abs(pt.duration_ms-o.duration_ms)<={DURATION_TOLERANCE_MS})
            )
          WHERE p.track_id IS NULL
            AND p.direct_recording_id IS NULL
            AND a.playlist_id IS NOT NULL
            AND p.base_reason IN ('no_release_match','metadata_conflict','multiple_placements','supplement_credit_only')
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          UNION ALL
          -- Tier 40: metadata_conflict with exact title+album, unique library track
          -- (or multiple placements sharing one confirmed recording_id),
          -- zero artist/explicitness conflicts, and duration drift <= DRIFT_TOLERANCE_MS.
          SELECT a.event_id, 40, 'release_match_duration_drift',
                 i.item_id, i.track_id, pt.recording_id,
                 pt.artist_id, l.artist, l.artist_key, l.genre,
                 pt.source_row, pt.origin,
                 coalesce(
                   (o.artist_key IS NULL OR o.artist_key=l.artist_key)
                   AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, pt.explicit_flag) IS NULL
                        OR o.explicit_flag=coalesce(l.explicit_flag, pt.explicit_flag))
                   AND o.duration_ms>0 AND l.duration_ms>0
                   AND abs(o.duration_ms-l.duration_ms)<={DRIFT_TOLERANCE_MS},
                   false
                 ),
                 false
          FROM act_primary p
          JOIN st_activity_events a USING(event_id)
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN st_observations l ON o.title_key=l.title_key AND o.album_key=l.album_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          JOIN act_track_pool pt ON pt.track_id=i.track_id
          WHERE p.track_id IS NULL
            AND p.direct_recording_id IS NULL
            AND p.base_reason='metadata_conflict'
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          UNION ALL
          -- Tier 50: exact title + same album_base + no audio-version risk.
          SELECT a.event_id, 50, 'album_base_match',
                 NULL::BIGINT, pt.track_id, pt.recording_id,
                 pt.artist_id, pt.artist, pt.artist_key, pt.genre,
                 pt.source_row, pt.origin, true, false
          FROM act_primary p
          JOIN st_activity_events a USING(event_id)
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN ev_obs_match_keys om ON om.row_id=a.event_id
          JOIN act_track_pool pt ON pt.title_key=o.title_key
            AND pt.album_base_key=om.album_base_key
            AND pt.album_key<>o.album_key
            AND NOT pt.album_audio_risk
            AND pt.duration_ms IS NOT NULL AND pt.duration_ms>0
            AND abs(pt.duration_ms-o.duration_ms)<={DURATION_TOLERANCE_MS}
            AND (o.explicit_flag IS NULL OR pt.explicit_flag IS NULL OR o.explicit_flag=pt.explicit_flag)
            AND (o.artist_key IS NULL OR pt.artist_key IS NULL OR o.artist_key=pt.artist_key)
          WHERE p.track_id IS NULL
            AND p.direct_recording_id IS NULL
            AND p.base_reason='no_release_match'
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
            AND o.title_key IS NOT NULL
            AND o.album_key IS NOT NULL
            AND o.duration_ms IS NOT NULL AND o.duration_ms>0
            AND om.album_base_key IS NOT NULL AND om.album_base_key<>''
            AND NOT om.album_audio_risk
          UNION ALL
          -- Tier 60: exact album + stripped stacked trailing qualifiers.
          -- Uniqueness is enforced across compatible candidates by act_fallback's
          -- HAVING clause (single track_id or unambiguous shared recording_id).
          -- Keep qual_audio_risk check in `ok` (not JOIN ON) so opposite-risk
          -- candidates still participate in uniqueness before bool_and(c.ok) vetoes.
          SELECT a.event_id, 60, 'exact_album_qualifier_match',
                 NULL::BIGINT, pt.track_id, pt.recording_id,
                 pt.artist_id, pt.artist, pt.artist_key, pt.genre,
                 pt.source_row, pt.origin,
                 coalesce(om.qual_audio_risk=pt.qual_audio_risk, true),
                 false
          FROM act_primary p
          JOIN st_activity_events a USING(event_id)
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN ev_obs_match_keys om ON om.row_id=a.event_id
          JOIN act_track_pool pt ON pt.album_key=o.album_key
            AND pt.title_base_key=om.title_base_key
            AND pt.title_key<>o.title_key
            AND pt.duration_ms IS NOT NULL AND pt.duration_ms>0
            AND abs(pt.duration_ms-o.duration_ms)<={DURATION_TOLERANCE_MS}
            AND (o.explicit_flag IS NULL OR pt.explicit_flag IS NULL OR o.explicit_flag=pt.explicit_flag)
            AND (o.artist_key IS NULL OR pt.artist_key IS NULL OR o.artist_key=pt.artist_key)
          WHERE p.track_id IS NULL
            AND p.direct_recording_id IS NULL
            AND p.base_reason='no_release_match'
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
            AND o.title_key IS NOT NULL
            AND o.album_key IS NOT NULL
            AND o.duration_ms IS NOT NULL AND o.duration_ms>0
            AND om.title_base_key IS NOT NULL AND om.title_base_key<>'';

        CREATE TEMP TABLE act_fallback AS
          SELECT c.event_id, c.tier_rank, c.rule_code,
                 CASE WHEN count(DISTINCT c.track_id)=1 THEN min(c.track_id) END AS track_id,
                 CASE WHEN count(DISTINCT c.track_id)>1
                       AND count(c.recording_id)=count(*)
                       AND count(DISTINCT c.recording_id)=1
                      THEN min(c.recording_id) END AS direct_recording_id,
                 min(c.source_row) AS source_row,
                 arg_min(c.origin, c.source_row) AS origin,
                 CASE WHEN count(c.artist_id)=count(*) AND count(DISTINCT c.artist_id)=1
                      THEN min(c.artist_id) END AS artist_id,
                 CASE WHEN c.tier_rank IN (50, 60) THEN min(c.artist)
                      WHEN count(c.artist)=count(*) AND count(DISTINCT c.artist_key)=1
                      THEN min(c.artist) END AS artist,
                 CASE WHEN count(c.genre)=count(*) AND count(DISTINCT c.genre)=1
                      THEN min(c.genre) END AS genre
          FROM act_candidates c
          WHERE c.tier_rank IN (30, 40, 50, 60)
          GROUP BY c.event_id, c.tier_rank, c.rule_code
          HAVING bool_and(c.ok)
             AND (
               count(DISTINCT c.track_id)=1
               OR (
                 count(DISTINCT c.track_id)>1
                 AND count(c.recording_id)=count(*)
                 AND count(DISTINCT c.recording_id)=1
               )
             )
          QUALIFY row_number() OVER (PARTITION BY c.event_id ORDER BY c.tier_rank)=1;

        CREATE TEMP TABLE act_unique_artists AS
          SELECT a.name_key, min(a.artist_id) AS artist_id, min(s.source_kind) AS origin
          FROM st_artists a
          JOIN st_source_rows sr ON sr.row_id=a.source_row
          JOIN st_sources s ON s.source_id=sr.source_id
          WHERE a.name_key IS NOT NULL
          GROUP BY a.name_key
          HAVING count(*)=1;

        CREATE TEMP TABLE act_final AS
          SELECT p.event_id,
                 p.base_reason,
                 p.is_supplement,
                 p.supp_evidence_id,
                 p.track_id AS primary_track_id,
                 p.artist_id AS primary_artist_id,
                 p.resolved_artist AS primary_resolved_artist,
                 p.resolved_genre AS primary_genre,
                 coalesce(p.track_id, fb.track_id) AS track_id,
                 coalesce(p.direct_recording_id, fb.direct_recording_id) AS direct_recording_id,
                 coalesce(
                   p.artist_id,
                   fb.artist_id,
                   CASE WHEN fb.track_id IS NULL AND fb.direct_recording_id IS NULL
                         AND p.base_reason='supplement_credit_only'
                        THEN ua.artist_id END
                 ) AS artist_id,
                 coalesce(p.resolved_artist, fb.artist) AS resolved_artist,
                 coalesce(p.resolved_genre, fb.genre) AS resolved_genre,
                 p.item_id,
                 p.library_match,
                 coalesce(fb.rule_code, p.base_reason) AS match_reason,
                 fb.tier_rank AS fb_tier_rank,
                 fb.rule_code AS fb_rule_code,
                 fb.track_id AS fb_track_id,
                 fb.direct_recording_id AS fb_direct_recording_id,
                 fb.source_row AS fb_source_row,
                 fb.origin AS fb_origin,
                 fb.artist_id AS fb_artist_id,
                 fb.artist AS fb_artist,
                 fb.genre AS fb_genre,
                 CASE WHEN fb.track_id IS NULL AND fb.direct_recording_id IS NULL
                       AND p.base_reason='supplement_credit_only'
                       AND p.artist_id IS NULL
                      THEN ua.artist_id END AS name_artist_id,
                 CASE WHEN fb.track_id IS NULL AND fb.direct_recording_id IS NULL
                       AND p.base_reason='supplement_credit_only'
                       AND p.artist_id IS NULL
                      THEN ua.origin END AS name_artist_origin
          FROM act_primary p
          LEFT JOIN act_fallback fb USING(event_id)
          LEFT JOIN act_unique_artists ua
            ON fb.track_id IS NULL
           AND fb.direct_recording_id IS NULL
           AND p.base_reason='supplement_credit_only'
           AND p.artist_id IS NULL
           AND p.resolved_artist IS NOT NULL
           AND ua.name_key=p.supp_artist_key;

        UPDATE st_activity_events a SET
          track_id=d.track_id,
          direct_recording_id=d.direct_recording_id,
          artist_id=d.artist_id,
          resolved_artist=d.resolved_artist,
          resolved_genre=d.resolved_genre,
          item_id=d.item_id,
          library_match=d.library_match,
          match_reason=d.match_reason
        FROM act_final d
        WHERE a.event_id=d.event_id;

        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          -- Tiers 10/15 supports + conflicts (pre-fallback primary outcome).
          SELECT c.event_id, f.field_name, c.item_id,
            CASE WHEN NOT c.ok AND NOT c.is_masked AND d.base_reason='release_match_masked'
                 THEN 'metadata_conflict' ELSE d.base_reason END,
            CASE WHEN coalesce(c.ok AND CASE f.field_name
              WHEN 'track_id' THEN d.primary_track_id IS NOT NULL
              WHEN 'direct_recording_id' THEN d.direct_recording_id IS NOT NULL
              WHEN 'artist_id' THEN d.primary_artist_id IS NOT NULL
              WHEN 'resolved_artist' THEN d.primary_resolved_artist IS NOT NULL
              WHEN 'resolved_genre' THEN d.primary_genre IS NOT NULL
              WHEN 'item_id' THEN d.item_id IS NOT NULL
              ELSE d.library_match IN ('unique','shared') END, false)
                 THEN 'supports' ELSE 'conflicts' END,
            coalesce(c.ok AND CASE f.field_name
              WHEN 'track_id' THEN d.primary_track_id IS NOT NULL
              WHEN 'direct_recording_id' THEN d.direct_recording_id IS NOT NULL
              WHEN 'artist_id' THEN d.primary_artist_id IS NOT NULL
              WHEN 'resolved_artist' THEN d.primary_resolved_artist IS NOT NULL
              WHEN 'resolved_genre' THEN d.primary_genre IS NOT NULL
              WHEN 'item_id' THEN d.item_id IS NOT NULL
              ELSE d.library_match IN ('unique','shared') END, false),
            'tracks', ''
          FROM act_candidates c
          JOIN act_final d USING(event_id)
          CROSS JOIN (VALUES ('track_id'),('direct_recording_id'),('artist_id'),('resolved_artist'),
             ('resolved_genre'),('item_id'),('library_match')) f(field_name)
          WHERE c.tier_rank IN (10, 15)
            AND (
              f.field_name IN ('track_id','library_match') OR
              (f.field_name='direct_recording_id' AND d.direct_recording_id IS NOT NULL) OR
              (f.field_name='artist_id' AND d.primary_artist_id IS NOT NULL) OR
              (f.field_name='resolved_artist' AND d.primary_resolved_artist IS NOT NULL) OR
              (f.field_name='resolved_genre' AND d.primary_genre IS NOT NULL) OR
              (f.field_name='item_id' AND d.item_id IS NOT NULL)
            )
          UNION ALL
          -- Tier 20 supplement hits (pre-fallback primary outcome).
          SELECT h.event_id, f.field_name, h.row_id, d.base_reason, 'supports', true, h.origin, ''
          FROM supplement_hits h
          JOIN act_final d USING(event_id)
          CROSS JOIN LATERAL (VALUES
            ('resolved_artist', true),
            ('resolved_genre', h.genre=d.primary_genre),
            ('artist_id', d.primary_artist_id IS NOT NULL AND d.primary_track_id IS NOT NULL AND h.row_id=d.supp_evidence_id),
            ('track_id', d.primary_track_id IS NOT NULL AND h.row_id=d.supp_evidence_id)
          ) f(field_name, present)
          WHERE d.is_supplement AND f.present
          UNION ALL
          -- Tier 20 shared artist credit on supplement_credit_only.
          SELECT d.event_id, 'artist_id', sa.artist_ref, 'supplement_credit_only', 'supports', true, 'artists', ''
          FROM act_final d
          JOIN supplement_shared_artists sa ON sa.row_id=d.supp_evidence_id
          WHERE d.is_supplement AND d.primary_track_id IS NULL AND d.primary_artist_id=sa.artist_ref
          UNION ALL
          -- Tiers 30-60 fallback links.
          SELECT d.event_id, f.field_name, d.fb_source_row, d.fb_rule_code, 'supports', true, d.fb_origin, ''
          FROM act_final d
          CROSS JOIN LATERAL (VALUES
            ('track_id', d.fb_track_id IS NOT NULL),
            ('direct_recording_id', d.fb_direct_recording_id IS NOT NULL),
            ('artist_id', CASE WHEN d.fb_tier_rank=30 THEN d.artist_id IS NOT NULL AND d.artist_id=d.fb_artist_id
                               ELSE d.fb_artist_id IS NOT NULL END),
            ('resolved_artist', CASE WHEN d.fb_tier_rank=30 THEN d.resolved_artist IS NOT NULL AND d.resolved_artist=d.fb_artist
                                     ELSE d.fb_artist IS NOT NULL END),
            ('resolved_genre', CASE WHEN d.fb_tier_rank=30 THEN d.resolved_genre IS NOT NULL AND d.resolved_genre=d.fb_genre
                                    ELSE d.fb_genre IS NOT NULL END)
          ) f(field_name, present)
          WHERE d.fb_rule_code IS NOT NULL AND f.present
          UNION ALL
          -- Tier 70 unique artist_id fill for supplement_credit_only.
          SELECT d.event_id, 'artist_id', d.name_artist_id, 'supplement_artist_name',
                 'supports', true, d.name_artist_origin, ''
          FROM act_final d
          WHERE d.name_artist_id IS NOT NULL;

        CREATE TEMP TABLE event_candidates AS
          SELECT DISTINCT event_id, track_id, ok, is_masked
          FROM (
            SELECT event_id, track_id, ok, is_masked
            FROM act_candidates WHERE tier_rank IN (10, 15)
            UNION ALL
            SELECT event_id, track_id, true AS ok, false AS is_masked
            FROM act_primary WHERE is_supplement AND track_id IS NOT NULL
            UNION ALL
            SELECT c.event_id, c.track_id, true AS ok, false AS is_masked
            FROM act_candidates c
            JOIN act_fallback fb
              ON fb.event_id=c.event_id AND fb.tier_rank=c.tier_rank AND fb.rule_code=c.rule_code
          );
    """)


def cleanup(db):
    for name in TEMP_TABLES:
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")
