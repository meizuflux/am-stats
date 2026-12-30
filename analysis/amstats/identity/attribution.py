"""Resolve only in private staging. Candidate joins never carry a measure."""

from amstats.identity import activity, daily_credits, evidence, local_music, supplements
from amstats.identity.groups import prepare_catalog, reconcile_recordings
from amstats.identity.match import DURATION_TOLERANCE_MS, artists_same_set, masked_title_match, normalize_text
from amstats.storage.duckdb_bulk import insert_rows


def _match_daily_credit(d_artist, d_title, d_desc, lib_artist, lib_title):
    if not lib_artist or not lib_title:
        return None
    if d_artist == lib_artist and d_title == lib_title:
        return "credit"
    if (d_artist is None or d_title is None) and d_desc:
        if normalize_text(d_desc) == f"{lib_artist} - {lib_title}":
            return "full_description"
    if d_artist == lib_artist and masked_title_match(d_title, lib_title):
        return "masked_title"
    return None


def _resolve_localized_daily_titles(db, utc_end):
    """Link credit_conflict daily IDs when artist, unique typed ID, and repeated UTC end-hour duration agree."""
    if not utc_end:
        return
    pending = db.execute("""
        SELECT m.raw_track_id, m.candidate, d.artist_key,
               o.artist_key, o.artist, d.artist_key, o.duration_ms, o.explicit_flag
        FROM daily_map m
        JOIN daily_keys d USING(raw_track_id)
        JOIN st_observations o ON o.row_id=m.candidate
        WHERE m.rule='credit_conflict'
          AND m.candidate IS NOT NULL
          AND d.artist_key IS NOT NULL
          AND o.artist_key IS NOT NULL
          AND o.duration_ms IS NOT NULL
          AND o.duration_ms > 0
          AND EXISTS (
              SELECT 1 FROM aliases a
              WHERE a.external_id=m.raw_track_id
                AND a.track_id=m.candidate
                AND a.namespace IN ('apple_music','purchased')
          )
    """).fetchall()
    matching = [
        (raw_id, cand, lib_dur, lib_exp, lib_ak, d_ak)
        for raw_id, cand, d_ak, lib_ak, lib_art, _, lib_dur, lib_exp in pending
        if d_ak == lib_ak or artists_same_set(d_ak, lib_art or lib_ak)
    ]
    if not matching:
        return
    meta = {raw_id: (cand, lib_dur, lib_exp, lib_ak, d_ak) for raw_id, cand, lib_dur, lib_exp, lib_ak, d_ak in matching}
    raw_ids = sorted(meta)
    hours_by_id = {}
    for raw_id, day, hour, eid, ev_dur, ev_exp, ev_ak in db.execute("""
        WITH needed AS (
            SELECT DISTINCT d.raw_track_id, d.source_day, unnest(d.reported_hours) AS h
            FROM st_daily_track_counts d
            WHERE d.raw_track_id IN (SELECT unnest(?))
              AND len(d.reported_hours) > 0
        )
        SELECT n.raw_track_id, n.source_day, n.h, a.event_id,
               o.duration_ms, o.explicit_flag, o.artist_key
        FROM needed n
        LEFT JOIN (st_activity_events a JOIN st_observations o ON o.row_id=a.event_id)
          ON a.end_utc IS NOT NULL AND a.end_utc >= a.start_utc
         AND a.end_utc::DATE=n.source_day AND hour(a.end_utc)=n.h
    """, [raw_ids]).fetchall():
        hours_by_id.setdefault(raw_id, {}).setdefault((day, hour), []).append(
            (eid, ev_dur, ev_exp, ev_ak)
        )
    updates = []
    for raw_id, (cand, lib_dur, lib_exp, lib_ak, d_ak) in meta.items():
        buckets = hours_by_id.get(raw_id)
        if not buckets:
            continue
        matched_days = set()
        matched_slots = 0
        for (day, _hour), events in buckets.items():
            ok = False
            for eid, ev_dur, ev_exp, ev_ak in events:
                if (eid is not None and ev_dur is not None and ev_dur > 0
                        and abs(ev_dur - lib_dur) <= DURATION_TOLERANCE_MS
                        and (lib_exp is None or ev_exp is None or lib_exp == ev_exp)
                        and (ev_ak is None or ev_ak in (lib_ak, d_ak))):
                    ok = True
                    break
            if ok:
                matched_slots += 1
                matched_days.add(day)
        if len(matched_days) >= 2 and 10 * matched_slots >= 9 * len(buckets):
            updates.append(("typed_id_artist_duration", cand, raw_id))
    if updates:
        db.executemany(
            "UPDATE daily_map SET rule=?, candidate=? WHERE raw_track_id=?",
            updates,
        )


def _resolve_daily_fallbacks(db):
    pending = db.execute("""
        SELECT m.raw_track_id, m.rule, m.candidate,
               d.artist_key, d.title_key, d.description,
               o.artist_key, o.title_key, o.duration_ms
        FROM daily_map m
        JOIN daily_keys d USING(raw_track_id)
        LEFT JOIN st_observations o ON o.row_id=m.candidate
        WHERE m.rule IN ('credit_conflict', 'identifier_conflict')
    """).fetchall()
    if not pending:
        return []
    updates = []
    shadows = []
    for raw_id, rule, candidate, da, dt, desc, la, lt, lib_ms in pending:
        if rule == "credit_conflict" and candidate is not None:
            matched = _match_daily_credit(da, dt, desc, la, lt)
            if matched in ("full_description", "masked_title"):
                updates.append((f"typed_id_and_{matched}", candidate, raw_id))
            continue
        if rule != "identifier_conflict":
            continue
        # Only bypass a conflicting apple_music alias when purchased uniquely
        # identifies one canonical track and every other row sharing that ID is
        # an unpurchased copy within duration tolerance.
        purchased = db.execute("""
            SELECT a.track_id, o.artist_key, o.title_key, o.duration_ms
            FROM aliases a JOIN st_observations o ON o.row_id=a.track_id
            WHERE a.namespace='purchased' AND a.external_id=? AND a.track_id IS NOT NULL
        """, [raw_id]).fetchall()
        if len(purchased) != 1:
            continue
        target_id, pa, pt, p_ms = purchased[0]
        if p_ms is None:
            continue
        others = db.execute("""
            SELECT DISTINCT i.row_id, o.duration_ms, o.artist_key, o.title_key,
                   EXISTS (SELECT 1 FROM st_track_identifiers p
                           WHERE p.row_id=i.row_id AND p.namespace='purchased') AS has_purchased
            FROM st_track_identifiers i
            JOIN st_library_items l ON l.row_id=i.row_id AND l.item_kind='track'
            JOIN placements pl ON pl.row_id=i.row_id
            JOIN st_observations o ON o.row_id=i.row_id
            WHERE i.namespace IN ('apple_music','purchased') AND i.external_id=?
              AND pl.track_id IS DISTINCT FROM ?
        """, [raw_id, target_id]).fetchall()
        if not others or any(
            has_purch
            or other_ms is None
            or abs(other_ms - p_ms) > DURATION_TOLERANCE_MS
            or (other_a is not None and other_a != pa)
            or (other_t is not None and other_t != pt)
            for _, other_ms, other_a, other_t, has_purch in others
        ):
            continue
        matched = _match_daily_credit(da, dt, desc, pa, pt)
        if matched is None:
            continue
        updates.append((f"purchased_id_and_{matched}", target_id, raw_id))
        for shadow_row, _, _, _, _ in others:
            shadows.append((raw_id, shadow_row))
    if updates:
        db.executemany(
            "UPDATE daily_map SET rule=?, candidate=? WHERE raw_track_id=?",
            updates,
        )
    return shadows


def favorites(db):
    # The item reference is polymorphic. Never use digits alone as a target.
    labels = db.execute("""SELECT f.row_id,o.description FROM st_favorites f
                           JOIN st_observations o USING(row_id)""").fetchall()
    db.execute("CREATE TEMP TABLE favorite_labels(row_id BIGINT, label VARCHAR)")
    insert_rows(db, "favorite_labels", ((rid, normalize_text(value)) for rid,value in labels))
    db.execute("""
        UPDATE st_favorites f SET track_id=a.track_id
          FROM aliases a JOIN st_observations o ON a.track_id=o.row_id
          JOIN favorite_labels l ON l.label=o.artist_key||' - '||o.title_key
          WHERE f.row_id=l.row_id AND lower(f.favorite_type) IN ('song','track')
            AND a.namespace IN ('apple_music','purchased') AND a.external_id=f.target_ref;
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT row_id,'track_id',track_id,'favorite_catalog_credit','supports',true,'tracks',''
          FROM st_favorites WHERE track_id IS NOT NULL;
    """)
    for entity, key, origin in (("artist","name_key","artists"), ("album","title_key","albums")):
        db.execute(f"""
            UPDATE st_favorites f SET {entity}_id=c.target
              FROM (
                SELECT external_id, min(target) AS target, min(label) AS label
                FROM (
                  SELECT DISTINCT unnest(coalesce(i.catalog_refs, [])) AS external_id,
                         e.{entity}_id AS target, e.{key} AS label
                  FROM st_{origin} e
                  JOIN st_library_items i ON i.row_id=e.source_row
                  WHERE i.catalog_refs IS NOT NULL
                )
                GROUP BY external_id HAVING count(*)=1
              ) c
              JOIN favorite_labels l ON c.label=l.label
              WHERE f.row_id=l.row_id AND lower(f.favorite_type)='{entity}' AND f.target_ref=c.external_id;
            INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
              SELECT row_id,'{entity}_id',{entity}_id,'favorite_reference_label','supports',true,'{origin}',''
              FROM st_favorites WHERE {entity}_id IS NOT NULL;
        """)
    playlist_titles = db.execute("""
        SELECT playlist_id, playlist_ref, title FROM st_playlists
        WHERE NOT imported AND playlist_ref IS NOT NULL
    """).fetchall()
    db.execute("CREATE TEMP TABLE playlist_favorite_labels(playlist_id BIGINT, external_id VARCHAR, label VARCHAR)")
    insert_rows(db, "playlist_favorite_labels",
                ((pid, pref, normalize_text(title)) for pid, pref, title in playlist_titles))
    db.execute("""
        UPDATE st_favorites f SET playlist_id=c.target
          FROM (SELECT external_id, min(playlist_id) AS target, min(label) AS label
                FROM playlist_favorite_labels GROUP BY external_id HAVING count(*)=1) c
          JOIN favorite_labels l ON c.label=l.label
          WHERE f.row_id=l.row_id AND lower(f.favorite_type)='playlist' AND f.target_ref=c.external_id;
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT row_id,'playlist_id',playlist_id,'favorite_reference_label','supports',true,'playlists',''
          FROM st_favorites WHERE playlist_id IS NOT NULL;
    """)


def library_links(db):
    db.execute("""
        CREATE TEMP TABLE item_refs AS
          WITH all_refs AS (
            SELECT library_ref AS ref, 'library_ref' AS reason, item_id, track_id
            FROM st_library_items WHERE item_kind='track' AND library_ref IS NOT NULL
            UNION ALL
            SELECT DISTINCT ti.external_id AS ref,
                   CASE ti.namespace WHEN 'apple_music' THEN 'catalog_ref' ELSE 'purchased_ref' END AS reason,
                   li.item_id, li.track_id
            FROM st_track_identifiers ti
            JOIN st_library_items li ON li.row_id=ti.row_id AND li.item_kind='track'
            WHERE ti.namespace IN ('apple_music','purchased')
          ),
          per_ref AS (
            SELECT ref,
                   count(*) FILTER (WHERE track_id IS NULL) AS unresolved_rows,
                   count(DISTINCT track_id) AS track_count,
                   min(track_id) AS track_id,
                   count(DISTINCT item_id) AS item_count,
                   min(item_id) AS item_id,
                   min(reason) FILTER (WHERE reason='library_ref') AS lib_reason,
                   min(reason) FILTER (WHERE reason='catalog_ref') AS cat_reason,
                   min(reason) FILTER (WHERE reason='purchased_ref') AS pur_reason
            FROM all_refs GROUP BY ref
          )
          SELECT ref,
                 CASE WHEN item_count=1 THEN item_id END AS item_id,
                 track_id,
                 coalesce(lib_reason, cat_reason, pur_reason) AS reason
          FROM per_ref
          WHERE unresolved_rows=0 AND track_count=1;
        UPDATE st_playlist_items p SET item_id=i.item_id, track_id=i.track_id,
          match_reason=i.reason FROM item_refs i
          WHERE p.item_ref=i.ref AND p.item_id IS NULL;
        UPDATE st_playlist_items p SET track_id=i.track_id,
          match_reason=CASE WHEN i.track_id IS NOT NULL THEN 'library_ref'
                            ELSE 'unlinked_import_item' END
          FROM st_library_items i
          WHERE p.item_id=i.item_id AND i.item_kind='import_track'
            AND p.match_reason='pending';
        UPDATE st_playlist_items SET match_reason='unknown_or_conflicting_ref' WHERE match_reason='pending';
        UPDATE st_transaction_items t SET item_id=i.item_id FROM item_refs i
          WHERE t.operation IN ('track','track_ref','append','playlist_item') AND t.item_ref=i.ref
          AND i.item_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM st_track_identifiers x JOIN aliases a USING(namespace,external_id)
             WHERE x.row_id=t.row_id AND a.track_id IS DISTINCT FROM i.track_id);
        CREATE TEMP TABLE playlist_refs AS SELECT playlist_ref, min(playlist_id) playlist_id
          FROM st_playlists WHERE NOT imported AND playlist_ref IS NOT NULL
          GROUP BY playlist_ref HAVING count(*)=1;
        UPDATE st_library_transactions t SET playlist_id=p.playlist_id FROM playlist_refs p
          WHERE t.playlist_ref=p.playlist_ref;
        UPDATE st_activity_events a SET playlist_id=p.playlist_id FROM playlist_refs p
          WHERE a.playlist_ref=p.playlist_ref AND upper(a.context_type) LIKE '%PLAYLIST%';
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT p.row_id,'item_id',p.item_id,p.match_reason,'supports',true,
                 CASE WHEN i.item_kind='import_track' THEN 'imports' ELSE 'tracks' END,''
          FROM st_playlist_items p LEFT JOIN st_library_items i ON i.item_id=p.item_id
          WHERE p.item_id IS NOT NULL UNION ALL
          SELECT p.row_id,'track_id',coalesce(p.item_id,p.track_id),p.match_reason,'supports',true,
                 CASE WHEN i.item_kind='import_track' THEN 'imports' ELSE 'tracks' END,''
          FROM st_playlist_items p LEFT JOIN st_library_items i ON i.item_id=p.item_id
          WHERE p.track_id IS NOT NULL UNION ALL
          SELECT t.row_id,'item_id',t.item_id,coalesce(i.reason,'library_ref'),'supports',true,'tracks',''
          FROM st_transaction_items t LEFT JOIN item_refs i ON t.item_ref=i.ref AND t.item_id=i.item_id
          WHERE t.item_id IS NOT NULL UNION ALL
          SELECT row_id,'playlist_id',playlist_id,'playlist_ref','supports',true,'playlists',''
          FROM st_library_transactions WHERE playlist_id IS NOT NULL UNION ALL
          SELECT event_id,'playlist_id',playlist_id,'playlist_context','supports',true,'playlists',''
          FROM st_activity_events WHERE playlist_id IS NOT NULL;
    """)


def daily_links(db, utc_end):
    # Daily IDs have no declared namespace. Require independent exact credits
    # and agreement across all matching typed namespaces, even across days.
    daily_descs = db.execute("""
        SELECT d.count_id, o.description FROM st_daily_track_counts d
        JOIN st_observations o ON o.row_id=d.count_id
        WHERE d.raw_track_id IS NOT NULL
    """).fetchall()
    db.execute("CREATE TEMP TABLE daily_norm_descriptions(count_id BIGINT, norm_desc VARCHAR)")
    insert_rows(db, "daily_norm_descriptions",
                ((cid, normalize_text(desc) or None) for cid, desc in daily_descs))
    db.execute("""
        CREATE TEMP TABLE daily_keys AS
          SELECT d.raw_track_id,
                 coalesce(min(d.count_id) FILTER (WHERE o.description IS NOT NULL), min(d.count_id)) anchor,
                 min(o.title_key) title_key,
                 min(o.artist_key) artist_key,
                 min(o.description) description,
                 count(DISTINCT n.norm_desc)>1 AS conflict
          FROM st_daily_track_counts d JOIN st_observations o ON o.row_id=d.count_id
          JOIN daily_norm_descriptions n ON n.count_id=d.count_id
          WHERE d.raw_track_id IS NOT NULL GROUP BY d.raw_track_id;
        CREATE TEMP TABLE daily_map AS
          SELECT d.raw_track_id, d.anchor,
            CASE WHEN d.conflict THEN 'description_conflict'
                 WHEN count(a.external_id)=0 THEN 'daily_only'
                 WHEN count(a.track_id)<>count(a.external_id) OR count(DISTINCT a.track_id)<>1
                   THEN 'identifier_conflict'
                 WHEN d.artist_key=min(o.artist_key) AND d.title_key=min(o.title_key)
                   THEN 'typed_id_and_credit'
                 ELSE 'credit_conflict' END AS rule,
            min(a.track_id) candidate
          FROM daily_keys d LEFT JOIN aliases a ON d.raw_track_id=a.external_id
             AND a.namespace IN ('apple_music','purchased')
          LEFT JOIN st_observations o ON o.row_id=a.track_id
          GROUP BY d.raw_track_id,d.anchor,d.conflict,d.artist_key,d.title_key;
    """)
    shadows = _resolve_daily_fallbacks(db)
    _resolve_localized_daily_titles(db, utc_end)
    daily_credits.recover(db, utc_end)
    # Link daily_only rows to already-promoted itunes_lookup_us catalog tracks
    # when the catalog ID, title (exact or profanity-masked), and artist credit
    # (exact or order-insensitive multi-artist set) agree unambiguously.
    promoted_daily = db.execute("""
        SELECT m.raw_track_id, p.target,
               coalesce(rc.title_key, o.title_key) AS d_title_key,
               p.title_key AS p_title_key,
               coalesce(rc.artist, o.artist) AS d_artist,
               p.artist AS p_artist,
               p.artist_key AS p_artist_key
        FROM daily_map m
        JOIN st_observations o ON o.row_id=m.anchor
        LEFT JOIN recovered_credits rc USING(anchor)
        JOIN supplement_promoted p ON p.catalog_id=m.raw_track_id
          AND p.origin='itunes_lookup_us'
        WHERE m.rule='daily_only'
          AND coalesce(rc.artist, o.artist) IS NOT NULL
    """).fetchall()
    if promoted_daily:
        by_raw = {}
        for raw_id, target, d_tk, p_tk, d_art, p_art, p_ak in promoted_daily:
            by_raw.setdefault(raw_id, []).append((target, d_tk, p_tk, d_art, p_art, p_ak))
        link_updates = []
        for raw_id, cands in by_raw.items():
            targets = {c[0] for c in cands}
            artist_keys = {c[5] for c in cands}
            if len(targets) != 1 or len(artist_keys) != 1:
                continue
            target, d_tk, p_tk, d_art, p_art, p_ak = cands[0]
            if (d_tk == p_tk or masked_title_match(d_tk, p_tk)) and (
                normalize_text(d_art) == p_ak or artists_same_set(d_art, p_art or p_ak)
            ):
                link_updates.append(("itunes_lookup_us", target, raw_id))
        if link_updates:
            db.executemany(
                "UPDATE daily_map SET rule=?, candidate=? WHERE raw_track_id=?",
                link_updates,
            )
    db.execute("""
        INSERT INTO st_tracks(track_id,source_row,title,title_key,recording_status,recording_reason)
          SELECT m.anchor,m.anchor,coalesce(rc.title,o.title),coalesce(rc.title_key,o.title_key),
                 'unresolved','daily_only'
          FROM daily_map m JOIN st_observations o ON o.row_id=m.anchor
          LEFT JOIN recovered_credits rc USING(anchor) WHERE rule='daily_only';
        INSERT INTO st_track_artists
          SELECT m.anchor,1,NULL,coalesce(rc.artist,o.artist),'primary'
          FROM daily_map m JOIN st_observations o ON o.row_id=m.anchor
          LEFT JOIN recovered_credits rc USING(anchor)
          WHERE rule='daily_only' AND coalesce(rc.artist,o.artist) IS NOT NULL;
        INSERT INTO st_duplicate_candidates
          SELECT DISTINCT least(a.track_id,b.track_id),greatest(a.track_id,b.track_id),
                 'ambiguous','daily_label_only',NULL
          FROM st_tracks a JOIN st_observations x ON x.row_id=a.source_row
          JOIN st_observations y ON y.artist_key=x.artist_key AND y.title_key=x.title_key
          JOIN st_tracks b ON b.source_row=y.row_id
          WHERE a.recording_reason='daily_only' AND a.track_id<>b.track_id;
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT anchor,'credit',anchor,'original_description','supports',true,'daily',''
          FROM daily_map m JOIN st_observations o ON o.row_id=m.anchor
          WHERE rule='daily_only' AND o.artist IS NOT NULL;
        UPDATE st_daily_track_counts d SET match_reason=m.rule,
          track_id=CASE WHEN m.rule='daily_only' THEN m.anchor
                        WHEN m.rule IN ('description_conflict','identifier_conflict','credit_conflict') THEN NULL
                        ELSE m.candidate END
          FROM daily_map m WHERE m.raw_track_id=d.raw_track_id;
        UPDATE st_daily_track_counts SET match_reason='missing_identifier' WHERE raw_track_id IS NULL;
        UPDATE st_daily_track_counts d SET artist_id=t.artist_id FROM st_track_artists t
          WHERE d.track_id=t.track_id AND t.credit_no=1;
        UPDATE st_track_identifiers i SET track_id=d.track_id, reason=d.match_reason,
          match_status=CASE WHEN d.track_id IS NULL THEN 'ambiguous'
                            WHEN d.match_reason IN ('daily_only','itunes_lookup_us') THEN 'source_only'
                            ELSE 'confirmed' END
          FROM st_daily_track_counts d WHERE d.count_id=i.row_id;
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT d.count_id,'track_id',d.track_id,d.match_reason,'supports',true,s.source_kind,''
          FROM st_daily_track_counts d
          JOIN st_source_rows sr ON sr.row_id=d.track_id
          JOIN st_sources s ON s.source_id=sr.source_id
          WHERE d.track_id IS NOT NULL UNION ALL
          SELECT d.count_id,'artist_id',d.track_id,'track_credit','supports',true,s.source_kind,''
          FROM st_daily_track_counts d
          JOIN st_source_rows sr ON sr.row_id=d.track_id
          JOIN st_sources s ON s.source_id=sr.source_id
          WHERE d.artist_id IS NOT NULL UNION ALL
          SELECT DISTINCT d.count_id,'track_id',i.row_id,coalesce(rc.original_rule,d.match_reason),
                 'conflicts',false,'tracks',''
          FROM st_daily_track_counts d JOIN st_track_identifiers i ON i.external_id=d.raw_track_id
          JOIN st_library_items l ON i.row_id=l.row_id
          LEFT JOIN recovered_credits rc ON rc.anchor=d.track_id
          WHERE (d.track_id IS NULL OR rc.original_rule IN ('credit_conflict','identifier_conflict')
                 OR (d.match_reason LIKE 'purchase_repeated_%' AND l.track_id<>d.track_id))
            AND i.namespace IN ('apple_music','purchased');
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT i.row_id,'identifier.'||i.namespace,coalesce(i.track_id,i.row_id),i.reason,
             CASE WHEN i.track_id IS NOT NULL THEN 'supports'
                  WHEN i.match_status='ambiguous' THEN 'conflicts'
                  ELSE 'missing' END,
             i.track_id IS NOT NULL,s.source_kind,i.external_id
          FROM st_track_identifiers i
          JOIN st_source_rows ir ON ir.row_id=i.row_id
          JOIN st_sources isrc ON isrc.source_id=ir.source_id
          JOIN st_source_rows r ON r.row_id=coalesce(i.track_id,i.row_id)
          JOIN st_sources s ON s.source_id=r.source_id
          WHERE isrc.date_rule <> 'evidence_only';
    """)
    if shadows:
        db.execute("CREATE TEMP TABLE shadow_conflicts(raw_track_id VARCHAR, shadow_row BIGINT)")
        insert_rows(db, "shadow_conflicts", shadows, threshold=1)
        db.execute("""
            INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
              SELECT DISTINCT d.count_id,'track_id',s.shadow_row,
                     'unpurchased_apple_music_shadow','conflicts',false,'tracks',''
              FROM st_daily_track_counts d JOIN shadow_conflicts s USING(raw_track_id);
        """)


def allocate_days(db, utc_end):
    if not utc_end:
        db.execute("""UPDATE st_daily_track_counts SET day_reason='unverified_clock'
                      WHERE day_reason='pending'""")
        return
    db.execute("""
        UPDATE st_sources SET date_rule='utc_end_to_local_start' WHERE source_kind='daily';
        CREATE TEMP TABLE day_candidates AS
          WITH hours AS (SELECT DISTINCT count_id,track_id,source_day,unnest(reported_hours) AS h
                         FROM st_daily_track_counts WHERE track_id IS NOT NULL)
          SELECT DISTINCT d.count_id,d.h,a.event_id,a.local_start::DATE AS local_day,
            a.track_id IS NOT NULL AS resolved
          FROM hours d JOIN event_candidates e ON d.track_id=e.track_id AND e.ok
          JOIN st_activity_events a ON e.event_id=a.event_id
            AND a.end_utc IS NOT NULL AND a.end_utc >= a.start_utc
            AND d.source_day=a.end_utc::DATE AND d.h=hour(a.end_utc);
        CREATE TEMP TABLE day_choices AS
          SELECT c.count_id,min(c.local_day) destination,
            CASE WHEN count(DISTINCT h)<>max(len(list_distinct(d.reported_hours))) THEN 'unmatched'
                 WHEN count(DISTINCT c.local_day)>1 THEN 'ambiguous'
                 WHEN count(DISTINCT h) FILTER (WHERE resolved)<>count(DISTINCT h) THEN 'unmatched'
                 ELSE 'unique' END AS decision
          FROM day_candidates c JOIN st_daily_track_counts d USING(count_id) GROUP BY c.count_id;
        UPDATE st_daily_track_counts d SET day_status=c.decision,
          local_day=CASE WHEN c.decision='unique' THEN c.destination END,
          day_reason=CASE c.decision WHEN 'unique' THEN 'all_utc_end_hours'
            WHEN 'ambiguous' THEN 'multiple_local_starts' ELSE 'incomplete_hours' END
          FROM day_choices c WHERE d.count_id=c.count_id;
        UPDATE st_daily_track_counts SET day_status='unmatched',
          day_reason=CASE WHEN track_id IS NULL THEN 'no_identity' ELSE 'no_matching_end' END
          WHERE day_reason='pending';
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT count_id,'local_day',event_id,'utc_end_hour',
            CASE WHEN decision='unique' AND resolved THEN 'supports'
                 WHEN decision='ambiguous' THEN 'conflicts'
                 ELSE 'missing' END,
            decision='unique' AND resolved,'activity',''
          FROM day_candidates JOIN day_choices USING(count_id);
    """)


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
    favorites(stage.db)
    _emit(progress, "resolve:library", 0.55)
    library_links(stage.db)
    _emit(progress, "resolve:activity", 0.63)
    activity.resolve_activity(stage.db)
    _emit(progress, "resolve:daily", 0.82)
    daily_links(stage.db, utc_end)
    _emit(progress, "resolve:enrich_daily", 0.90)
    supplements.enrich_daily(stage.db)
    _emit(progress, "resolve:allocate", 0.95)
    allocate_days(stage.db, utc_end)
    _emit(progress, "resolve:local_music", 0.96)
    local_music.resolve(stage.db)
    _emit(progress, "resolve:activity_only", 0.97)
    activity_only_songs(stage.db)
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
