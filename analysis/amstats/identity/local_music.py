"""Exact full-media-duration attribution for unlinked anonymous local music plays.

Reads only staging tables and writes only event attribution fields plus
field_evidence. Never creates plays, daily matches, library membership,
recordings, stream links, or edits to raw observations.
"""

MATCH_REASON = "local_duration_inferred"

_CATALOG_NAMESPACES_SQL = (
    "('apple_music', 'purchased', 'tag_matched', 'service_matched', 'itunes_lookup_us')"
)

_TEMP_TABLES = (
    "lm_targets",
    "lm_lib_all",
    "lm_duration_groups",
    "lm_unique_candidates",
    "lm_bridge_conflicts",
    "lm_matched",
    "lm_evidence",
)


def _drop_temp_tables(db):
    for name in _TEMP_TABLES:
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")


def resolve(db):
    """Attribute unlinked AGGREGATE_NON_CATALOG_PLAY_TIME events in staging.

    An event matches only when its positive observations.duration_ms (full
    media length, never listened activity_events.duration_ms) equals exactly
    one exported library_items track with no catalog, purchase, or
    playlist-only evidence, zero competing same-length library tracks of any
    kind, zero conflicting music_library bridge observations (including
    cloud_only uploads), and agreement on title/artist/explicitness whenever
    present on the event.
    """
    _drop_temp_tables(db)
    try:
        db.execute(f"""
            CREATE TEMP TABLE lm_targets AS
            SELECT a.event_id,
                   o.duration_ms,
                   o.title,
                   o.title_key,
                   o.artist,
                   o.artist_key,
                   o.explicit_flag
            FROM st_activity_events a
            JOIN st_observations o ON o.row_id = a.event_id
            WHERE a.item_type = 'AGGREGATE_NON_CATALOG_PLAY_TIME'
              AND a.track_id IS NULL
              AND a.direct_recording_id IS NULL
              AND a.item_id IS NULL
              AND a.library_match IN ('unmatched', 'unavailable')
              AND o.duration_ms IS NOT NULL
              AND o.duration_ms > 0;
        """)
        if db.execute("SELECT 1 FROM lm_targets LIMIT 1").fetchone() is None:
            return

        db.execute(f"""
            CREATE TEMP TABLE lm_lib_all AS
            SELECT li.row_id,
                   li.track_id,
                   o.duration_ms,
                   o.title_key,
                   o.artist_key,
                   ta.artist_id,
                   coalesce(o.artist, ta.credited_as) AS resolved_artist,
                   coalesce(o.genre, t.genre) AS resolved_genre,
                   coalesce(o.explicit_flag, t.explicit_flag) AS explicit_flag,
                   (
                       li.track_id IS NOT NULL
                       AND t.track_id IS NOT NULL
                       AND s.source_kind = 'tracks'
                       AND s.availability = 'available'
                       AND sr.disposition = 'included'
                       AND li.playlist_only IS NOT TRUE
                       AND li.purchased IS NOT TRUE
                       AND li.catalog_ref IS NULL
                       AND (li.catalog_refs IS NULL OR len(li.catalog_refs) = 0)
                       AND coalesce(li.matched_id_count, 0) = 0
                       AND NOT EXISTS (
                           SELECT 1 FROM st_track_identifiers x
                           WHERE x.row_id = li.row_id
                             AND x.namespace IN {_CATALOG_NAMESPACES_SQL}
                       )
                       AND NOT EXISTS (
                           SELECT 1 FROM st_track_identifiers x
                           WHERE x.track_id = li.track_id
                             AND x.namespace IN {_CATALOG_NAMESPACES_SQL}
                       )
                   ) AS is_eligible
            FROM st_library_items li
            JOIN st_observations o ON o.row_id = li.row_id
            JOIN st_source_rows sr ON sr.row_id = li.row_id
            JOIN st_sources s ON s.source_id = sr.source_id
            LEFT JOIN st_tracks t ON t.track_id = li.track_id
            LEFT JOIN st_track_artists ta ON ta.track_id = li.track_id AND ta.credit_no = 1
            WHERE li.item_kind = 'track'
              AND o.duration_ms IS NOT NULL
              AND o.duration_ms > 0
              AND o.duration_ms IN (SELECT DISTINCT duration_ms FROM lm_targets);

            CREATE TEMP TABLE lm_duration_groups AS
            SELECT duration_ms,
                   count(*) AS lib_count,
                   count(*) FILTER (WHERE is_eligible) AS eligible_count
            FROM lm_lib_all
            GROUP BY duration_ms;

            CREATE TEMP TABLE lm_unique_candidates AS
            SELECT l.row_id,
                   l.track_id,
                   l.duration_ms,
                   l.title_key,
                   l.artist_key,
                   l.artist_id,
                   l.resolved_artist,
                   l.resolved_genre,
                   l.explicit_flag
            FROM lm_lib_all l
            JOIN lm_duration_groups g USING (duration_ms)
            WHERE g.lib_count = 1
              AND g.eligible_count = 1
              AND l.is_eligible;

            CREATE TEMP TABLE lm_bridge_conflicts AS
            SELECT DISTINCT c.duration_ms,
                   c.row_id AS candidate_row_id,
                   bo.row_id AS bridge_row_id
            FROM lm_unique_candidates c
            JOIN st_observations bo ON bo.duration_ms = c.duration_ms
            JOIN st_source_rows bsr ON bsr.row_id = bo.row_id
            JOIN st_sources bs ON bs.source_id = bsr.source_id
            WHERE bs.source_kind = 'music_library'
              AND bs.availability = 'available'
              AND bsr.disposition = 'included'
              AND (
                  bo.title_key IS DISTINCT FROM c.title_key
                  OR bo.artist_key IS DISTINCT FROM c.artist_key
              );

            CREATE TEMP TABLE lm_matched AS
            SELECT t.event_id,
                   c.row_id AS evidence_row,
                   c.track_id,
                   c.artist_id,
                   c.resolved_artist,
                   c.resolved_genre
            FROM lm_targets t
            JOIN lm_unique_candidates c USING (duration_ms)
            WHERE NOT EXISTS (
                      SELECT 1 FROM lm_bridge_conflicts bc
                      WHERE bc.duration_ms = t.duration_ms
                  )
              AND (t.title IS NULL OR (t.title_key IS NOT NULL AND c.title_key = t.title_key))
              AND (t.artist IS NULL OR (t.artist_key IS NOT NULL AND c.artist_key = t.artist_key))
              AND (
                  t.explicit_flag IS NULL
                  OR c.explicit_flag IS NULL
                  OR t.explicit_flag = c.explicit_flag
              );

            UPDATE st_activity_events a
            SET track_id = m.track_id,
                artist_id = m.artist_id,
                resolved_artist = m.resolved_artist,
                resolved_genre = m.resolved_genre,
                match_reason = '{MATCH_REASON}'
            FROM lm_matched m
            WHERE a.event_id = m.event_id;

            CREATE TEMP TABLE lm_evidence AS
            SELECT DISTINCT
                   row_id,
                   field_name,
                   evidence_row,
                   '{MATCH_REASON}' AS rule_code,
                   direction,
                   selected,
                   origin,
                   '' AS external_id
            FROM (
                -- Selected supporting evidence for matched events.
                SELECT m.event_id AS row_id,
                       f.field_name,
                       m.evidence_row,
                       'supports' AS direction,
                       true AS selected,
                       'tracks' AS origin
                FROM lm_matched m
                CROSS JOIN LATERAL (VALUES
                    ('track_id', true),
                    ('artist_id', m.artist_id IS NOT NULL),
                    ('resolved_artist', m.resolved_artist IS NOT NULL),
                    ('resolved_genre', m.resolved_genre IS NOT NULL)
                ) f(field_name, present)
                WHERE f.present

                UNION ALL

                -- Unselected conflicts: multi-track same-length library collisions
                -- involving at least one eligible noncatalog track.
                SELECT t.event_id AS row_id,
                       'track_id' AS field_name,
                       l.row_id AS evidence_row,
                       'conflicts' AS direction,
                       false AS selected,
                       'tracks' AS origin
                FROM lm_targets t
                JOIN lm_duration_groups g USING (duration_ms)
                JOIN lm_lib_all l USING (duration_ms)
                WHERE g.lib_count > 1
                  AND g.eligible_count > 0

                UNION ALL

                -- Unselected conflicts: unique noncatalog candidate vetoed by bridge.
                SELECT t.event_id AS row_id,
                       'track_id' AS field_name,
                       bc.candidate_row_id AS evidence_row,
                       'conflicts' AS direction,
                       false AS selected,
                       'tracks' AS origin
                FROM lm_targets t
                JOIN lm_bridge_conflicts bc USING (duration_ms)

                UNION ALL

                SELECT t.event_id AS row_id,
                       'track_id' AS field_name,
                       bc.bridge_row_id AS evidence_row,
                       'conflicts' AS direction,
                       false AS selected,
                       'music_library' AS origin
                FROM lm_targets t
                JOIN lm_bridge_conflicts bc USING (duration_ms)

                UNION ALL

                -- Unselected conflicts: event metadata disagrees with unique candidate.
                SELECT t.event_id AS row_id,
                       'track_id' AS field_name,
                       c.row_id AS evidence_row,
                       'conflicts' AS direction,
                       false AS selected,
                       'tracks' AS origin
                FROM lm_targets t
                JOIN lm_unique_candidates c USING (duration_ms)
                WHERE NOT EXISTS (
                          SELECT 1 FROM lm_bridge_conflicts bc
                          WHERE bc.duration_ms = t.duration_ms
                      )
                  AND NOT EXISTS (
                          SELECT 1 FROM lm_matched m
                          WHERE m.event_id = t.event_id
                      )
            );

            INSERT INTO st_field_evidence (
                row_id, field_name, evidence_row, rule_code,
                direction, selected, origin, external_id
            )
            SELECT e.row_id, e.field_name, e.evidence_row, e.rule_code,
                   e.direction, e.selected, e.origin, e.external_id
            FROM lm_evidence e
            WHERE NOT EXISTS (
                SELECT 1 FROM st_field_evidence existing
                WHERE existing.row_id = e.row_id
                  AND existing.field_name = e.field_name
                  AND existing.evidence_row = e.evidence_row
                  AND existing.rule_code = e.rule_code
                  AND existing.direction = e.direction
                  AND existing.external_id = e.external_id
            );
        """)
    finally:
        _drop_temp_tables(db)


__all__ = ["MATCH_REASON", "resolve"]
