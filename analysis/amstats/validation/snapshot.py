"""Build-time v2 checks only. Never invoked on the production read path."""


def compare_copy(db, table):
    # keys.check proves final PKs unique. Equal cardinality plus full-row set equality also
    # catches duplicate staged keys and substitutions at equal aggregate totals.
    mismatch = db.execute(f"""
        SELECT (SELECT count(*) FROM {table}) <> (SELECT count(*) FROM st_{table})
          OR EXISTS (SELECT * FROM {table} EXCEPT SELECT * FROM st_{table})
    """).fetchone()[0]
    if mismatch:
        raise ValueError(f"Staged copy differs in {table}")


def validate(db):
    required = {
        "tracks": ("source_row", "album_id recording_id"),
        "library_tracks": ("row_id", "track_id"),
        "library_albums": ("row_id", "album_id"),
        "library_artists": ("row_id", "artist_id"),
        "import_tracks": ("row_id", "track_id"),
        "playlist_items": ("row_id", "track_id item_id import_item_id"),
        "favorites": ("row_id", "track_id artist_id album_id playlist_id"),
        "library_transactions": ("row_id", "playlist_id"),
        "transaction_items": ("row_id", "item_id"),
        "activity_events": ("event_id", "track_id direct_recording_id artist_id resolved_artist resolved_genre item_id playlist_id"),
        "daily_track_counts": ("count_id", "track_id direct_recording_id artist_id local_day"),
    }
    for table, (key, fields) in required.items():
        checks = " UNION ALL ".join(
            f"SELECT {key} AS row_id,'{field}' AS field_name FROM {table} WHERE {field} IS NOT NULL"
            for field in fields.split())
        if db.execute(f"""WITH required AS ({checks})
            SELECT 1 FROM required ANTI JOIN (SELECT row_id,field_name FROM field_evidence WHERE selected)
            USING(row_id,field_name) LIMIT 1""").fetchone():
            raise ValueError(f"Missing evidence in {table}")
    if db.execute("""SELECT 1 FROM tracks t
        WHERE t.recording_id IS NOT NULL GROUP BY t.recording_id
        HAVING max(t.duration_ms)-min(t.duration_ms)>1000 OR count(DISTINCT t.title_key)>1
        OR count(t.duration_ms)<>count(*)
        OR count(DISTINCT t.explicit_flag)>1""").fetchone():
        raise ValueError("Incompatible recording members")
    if db.execute("""SELECT 1 FROM tracks t JOIN recordings r USING(recording_id)
        JOIN observations o ON o.row_id=t.source_row
        WHERE r.isrc IS NULL GROUP BY t.recording_id
        HAVING bool_or(t.recording_reason NOT IN ('shared_release_position','exact_credit_duration','aligned_album_editions'))
            OR (bool_or(t.recording_reason='aligned_album_editions')
                AND (count(DISTINCT t.recording_reason)<>1 OR count(DISTINCT o.album_key)<>count(*) OR count(DISTINCT t.duration_ms)<>1))
            OR (count(DISTINCT t.recording_reason)=1 AND min(t.recording_reason)='exact_credit_duration'
                AND (count(DISTINCT o.album_key)<>count(*) OR count(DISTINCT t.duration_ms)<>1))
            OR (count(DISTINCT t.recording_reason)>1
                AND (count(DISTINCT t.duration_ms)<>1
                     OR count(t.explicit_flag) NOT IN (0,count(*))
                     OR bool_or(t.recording_reason NOT IN ('shared_release_position','exact_credit_duration'))))
            OR (count(DISTINCT t.recording_reason)=1 AND min(t.recording_reason)='shared_release_position'
                AND (count(DISTINCT o.album_key)=count(*)
                     OR (count(DISTINCT o.album_key)>1 AND count(DISTINCT t.duration_ms)>1)))""").fetchone():
        raise ValueError("Unverified metadata group")
    from amstats.identity.groups import _same_release_positions, rows
    from amstats.identity.match import artists_same_set
    if db.execute("""WITH rec_albums AS (
            SELECT t.recording_id, o.album_key, count(*) AS cnt,
                   bool_or(t.recording_reason='exact_credit_duration') AS has_exact,
                   bool_or(t.recording_reason='shared_release_position') AS has_shared
            FROM tracks t JOIN recordings r USING(recording_id)
            JOIN observations o ON o.row_id=t.source_row
            WHERE r.isrc IS NULL AND t.recording_reason IN ('shared_release_position','exact_credit_duration')
            GROUP BY t.recording_id, o.album_key
        ), mixed_recs AS (
            SELECT recording_id FROM rec_albums
            GROUP BY recording_id HAVING bool_or(has_exact) AND bool_or(has_shared)
        )
        SELECT 1 FROM rec_albums JOIN mixed_recs USING(recording_id)
        WHERE (has_exact AND (cnt > 1 OR has_shared))
           OR (has_shared AND cnt < 2)""").fetchone():
        raise ValueError("Unverified metadata group")
    positions = {}
    for row in rows(db, """SELECT t.recording_id, t.track_no, t.disc_no, o.album_key, o.album_artist
            FROM tracks t JOIN observations o ON o.row_id=t.source_row
            WHERE t.recording_reason='shared_release_position'"""):
        positions.setdefault((row.recording_id, row.album_key), []).append(row)
    if any(not _same_release_positions(group) for group in positions.values()):
        raise ValueError("Conflicting release positions")
    if db.execute("""SELECT 1 FROM tracks t JOIN recordings r USING(recording_id)
        WHERE r.isrc IS NOT NULL AND (t.recording_reason<>'corroborated_isrc'
          OR NOT EXISTS (SELECT 1 FROM field_evidence e WHERE e.row_id=t.track_id
              AND e.field_name='recording_id' AND e.rule_code='isrc_release_check'
              AND e.selected AND e.origin='imports'))""").fetchone():
        raise ValueError("Uncorroborated recording identifier")
    artist_rows = db.execute("""
        SELECT t.recording_id, ta.credited_as, o.artist_key
        FROM tracks t
        LEFT JOIN observations o ON o.row_id=t.source_row
        LEFT JOIN track_artists ta ON ta.track_id=t.track_id AND ta.credit_no=1
        WHERE t.recording_id IS NOT NULL
    """).fetchall()
    from amstats.ingestion.library import normalize_text
    rec_artists = {}
    for rec_id, credited_as, artist_key in artist_rows:
        raw = credited_as if credited_as is not None else artist_key
        norm = normalize_text(raw)
        if not norm:
            raise ValueError("Incompatible recording members")
        rec_artists.setdefault(rec_id, []).append(raw)
    if any(any(not artists_same_set(vals[0], other) for other in vals[1:])
           for vals in rec_artists.values()):
        raise ValueError("Incompatible recording members")
    if db.execute("""SELECT 1 FROM tracks a JOIN tracks b ON a.recording_id=b.recording_id
        AND a.track_id<b.track_id LEFT JOIN duplicate_candidates c
        ON c.left_track=a.track_id AND c.right_track=b.track_id
        WHERE c.status IS DISTINCT FROM 'confirmed'""").fetchone():
        raise ValueError("Unverified recording group pair")
    if db.execute("""SELECT 1 FROM track_identifiers WHERE track_id IS NOT NULL
        GROUP BY namespace,external_id HAVING count(DISTINCT track_id)>1""").fetchone():
        raise ValueError("Conflicting identifier targets")
    if db.execute("""SELECT 1 FROM playlist_items p
        LEFT JOIN library_tracks l USING(item_id) LEFT JOIN import_tracks i USING(import_item_id)
        WHERE (p.item_id IS NOT NULL OR p.import_item_id IS NOT NULL)
          AND p.track_id IS DISTINCT FROM coalesce(l.track_id, i.track_id)""").fetchone():
        raise ValueError("Inconsistent playlist membership")
    if db.execute("""SELECT 1 FROM field_evidence e
        JOIN source_rows r ON r.row_id=e.evidence_row
        JOIN sources s ON s.source_id=r.source_id
        LEFT JOIN tracks t ON t.track_id=e.row_id
        LEFT JOIN tracks peer ON peer.track_id=e.evidence_row
        WHERE s.source_kind IS DISTINCT FROM e.origin
          OR (e.selected AND e.field_name='recording_id'
              AND (e.row_id=e.evidence_row OR NOT (
                  (e.origin='imports' AND e.rule_code='isrc_release_check')
                  OR (e.origin IN ('tracks','itunes_lookup_us','music_library')
                      AND e.rule_code=t.recording_reason
                      AND t.recording_id IS NOT NULL AND t.recording_id=peer.recording_id
                      AND peer.recording_id IS NOT NULL
                      AND (e.rule_code='shared_release_position'
                        OR (e.rule_code='exact_credit_duration' AND t.duration_ms=peer.duration_ms)
                        OR (e.rule_code='aligned_album_editions'
                            AND t.duration_ms=peer.duration_ms
                            AND t.track_no IS NOT NULL AND t.disc_no IS NOT NULL
                            AND t.track_no=peer.track_no AND t.disc_no=peer.disc_no))))))""").fetchone():
        raise ValueError("Incorrect evidence origin")
    if db.execute("""SELECT 1 FROM field_evidence
        WHERE NOT selected AND direction='supports' LIMIT 1""").fetchone():
        raise ValueError("Unselected supporting evidence")


def summary(db):
    def counts(sql):
        return dict(db.execute(sql).fetchall())

    return {
        "entities": {table: db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
                     for table in ("artists","albums","tracks","recordings","field_evidence")},
        "recording_groups": db.execute("""SELECT count(*) FROM (SELECT recording_id FROM tracks
            WHERE recording_id IS NOT NULL GROUP BY recording_id HAVING count(*)>1)""").fetchone()[0],
        "pairs": counts("SELECT status,count(*) FROM duplicate_candidates GROUP BY status"),
        "pair_reasons": counts("SELECT reason,count(*) FROM duplicate_candidates GROUP BY reason"),
        "activity_ms": counts("SELECT match_reason,sum(duration_ms) FROM activity_events GROUP BY match_reason"),
        "daily_plays": counts("SELECT match_reason,sum(plays) FROM daily_track_counts GROUP BY match_reason"),
        "local_plays": counts("SELECT day_status,sum(plays) FROM daily_track_counts GROUP BY day_status"),
        "playlist_items": counts("SELECT match_reason,count(*) FROM playlist_items GROUP BY match_reason"),
        "favorites_linked": db.execute("""SELECT count(coalesce(track_id,album_id,artist_id,playlist_id))
                                          FROM favorites""").fetchone()[0],
        "library_match_ms": counts("SELECT library_match,sum(duration_ms) FROM activity_events GROUP BY library_match"),
        "local_reasons": counts("SELECT day_reason,sum(plays) FROM daily_track_counts GROUP BY day_reason"),
        "credits": counts("""SELECT 'release',count(album_id) FROM tracks UNION ALL
                           SELECT 'artist',count(artist_id) FROM track_artists"""),
    }
