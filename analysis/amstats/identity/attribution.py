"""Resolve only in private staging. Candidate joins never carry a measure."""
import re

from amstats.identity import daily_credits, evidence, supplements
from amstats.identity.evidence import PROFANE_WORDS, _EDGE_PUNCT, masked_title_match
from amstats.identity.groups import _artists_same_set, prepare_catalog, reconcile_recordings
from amstats.identity.recording_identity import DURATION_TOLERANCE_MS, _album_base
from amstats.ingestion.library import normalize_text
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
        if d_ak == lib_ak or _artists_same_set(d_ak, lib_art or lib_ak)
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
          match_reason=i.reason FROM item_refs i WHERE p.item_ref=i.ref;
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
          SELECT row_id,'item_id',item_id,match_reason,'supports',true,'tracks',''
          FROM st_playlist_items WHERE item_id IS NOT NULL UNION ALL
          SELECT row_id,'track_id',coalesce(item_id,track_id),match_reason,'supports',true,'tracks',''
          FROM st_playlist_items WHERE track_id IS NOT NULL UNION ALL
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
                normalize_text(d_art) == p_ak or _artists_same_set(d_art, p_art or p_ak)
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


def _masked_activity_pairs(db):
    albums = {
        row[0] for row in db.execute("""
            SELECT DISTINCT o.album_key FROM st_library_items i JOIN st_observations o USING(row_id)
            WHERE i.item_kind='track' AND o.album_key IS NOT NULL AND o.title_key LIKE '%*%'
            UNION
            SELECT DISTINCT o.album_key FROM st_activity_events a JOIN st_observations o ON o.row_id=a.event_id
            WHERE o.album_key IS NOT NULL AND o.title_key LIKE '%*%'
        """).fetchall()
    }
    if not albums:
        return []
    album_list = sorted(albums)
    lib_titles = {}
    for alb, title in db.execute("""
        SELECT DISTINCT o.album_key, o.title_key FROM st_library_items i JOIN st_observations o USING(row_id)
        WHERE i.item_kind='track' AND o.album_key IN (SELECT unnest(?)) AND o.title_key IS NOT NULL
    """, [album_list]).fetchall():
        lib_titles.setdefault(alb, set()).add(title)
    ev_titles = {}
    for alb, title in db.execute("""
        SELECT DISTINCT o.album_key, o.title_key FROM st_activity_events a JOIN st_observations o ON o.row_id=a.event_id
        WHERE o.album_key IN (SELECT unnest(?)) AND o.title_key IS NOT NULL
    """, [album_list]).fetchall():
        ev_titles.setdefault(alb, set()).add(title)
    pairs = []
    for alb in album_list:
        for ev_t in ev_titles.get(alb, ()):
            for lib_t in lib_titles.get(alb, ()):
                if masked_title_match(ev_t, lib_t):
                    pairs.append((alb, ev_t, lib_t))
    return pairs


def _prepare_library_event_candidates(db, state):
    """Build exact and masked library playback candidates before grouping."""
    db.execute("CREATE TEMP TABLE lib_track_flags(track_id BIGINT, explicit_flag BOOLEAN)")
    flag_rows = [(tid, tr.explicit_flag) for tid, tr in state.tracks.items() if tr.explicit_flag is not None]
    if flag_rows:
        insert_rows(db, "lib_track_flags", flag_rows, threshold=1)
    db.execute("CREATE TEMP TABLE masked_activity_titles(album_key VARCHAR, event_title_key VARCHAR, lib_title_key VARCHAR)")
    pairs = _masked_activity_pairs(db)
    if pairs:
        insert_rows(db, "masked_activity_titles", pairs, threshold=1)
    db.execute("""
        CREATE TEMP TABLE exact_event_candidates AS
          SELECT a.event_id, i.item_id, i.track_id, c.artist_id,
                 l.artist, l.artist_key, l.genre,
                 coalesce(abs(o.duration_ms-l.duration_ms)<=1000,true)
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
          JOIN masked_activity_titles m ON o.album_key=m.album_key AND o.title_key=m.event_title_key
          JOIN st_observations l ON l.album_key=m.album_key AND l.title_key=m.lib_title_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          LEFT JOIN lib_track_flags lf ON lf.track_id=i.track_id
          WHERE NOT EXISTS (SELECT 1 FROM exact_event_candidates e WHERE e.event_id=a.event_id)
            AND (o.artist_key IS NULL OR o.artist_key=l.artist_key)
            AND o.duration_ms IS NOT NULL AND l.duration_ms IS NOT NULL
            AND abs(o.duration_ms-l.duration_ms)<=1000
            AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, lf.explicit_flag) IS NULL
                 OR o.explicit_flag=coalesce(l.explicit_flag, lf.explicit_flag));
    """)


def activity_links(db):
    db.execute("""
        CREATE TEMP TABLE event_candidates AS
          SELECT e.event_id, e.item_id, e.track_id, t.recording_id, e.artist_id,
                 e.artist, e.artist_key, e.genre, e.ok, e.is_masked
          FROM exact_event_candidates e
          JOIN st_tracks t ON t.track_id=e.track_id
          UNION ALL
          SELECT a.event_id, i.item_id, i.track_id, t.recording_id, c.artist_id,
                 l.artist, l.artist_key, l.genre, true AS ok, true AS is_masked
          FROM st_activity_events a JOIN st_observations o ON a.event_id=o.row_id
          JOIN masked_activity_titles m ON o.album_key=m.album_key AND o.title_key=m.event_title_key
          JOIN st_observations l ON l.album_key=m.album_key AND l.title_key=m.lib_title_key
          JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
          JOIN st_tracks t ON t.track_id=i.track_id
          LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1
          WHERE NOT EXISTS (SELECT 1 FROM exact_event_candidates e WHERE e.event_id=a.event_id)
            AND (o.artist_key IS NULL OR o.artist_key=l.artist_key)
            AND o.duration_ms IS NOT NULL AND l.duration_ms IS NOT NULL
            AND abs(o.duration_ms-l.duration_ms)<=1000
            AND (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, t.explicit_flag) IS NULL
                 OR o.explicit_flag=coalesce(l.explicit_flag, t.explicit_flag));
        CREATE TEMP TABLE event_choices AS
          SELECT event_id, CASE WHEN count(*)=1 THEN min(item_id) END AS item_id,
            CASE WHEN count(DISTINCT track_id)=1 THEN min(track_id) END AS track_id,
            CASE WHEN count(DISTINCT track_id)>1 AND count(recording_id)=count(*)
              AND count(DISTINCT recording_id)=1 THEN min(recording_id) END AS recording_id,
            CASE WHEN count(artist_id)=count(*) AND count(DISTINCT artist_id)=1 THEN min(artist_id) END artist_id,
            CASE WHEN count(artist_key)=count(*) AND count(DISTINCT artist_key)=1 THEN min(artist) END artist,
            CASE WHEN count(genre)=count(*) AND count(DISTINCT genre)=1 THEN min(genre) END genre,
            CASE WHEN count(*)=1 THEN 'unique' WHEN count(DISTINCT track_id)=1 THEN 'shared'
              ELSE 'ambiguous' END membership,
            bool_or(is_masked) AS used_masked
          FROM event_candidates WHERE ok GROUP BY event_id;
        UPDATE st_activity_events a SET track_id=c.track_id, direct_recording_id=c.recording_id,
          artist_id=c.artist_id, resolved_artist=c.artist, resolved_genre=c.genre,
          item_id=c.item_id, library_match=c.membership,
          match_reason=CASE WHEN c.track_id IS NOT NULL AND c.used_masked THEN 'release_match_masked'
            WHEN c.track_id IS NOT NULL THEN 'release_match'
            WHEN c.recording_id IS NOT NULL THEN 'recording_only' ELSE 'multiple_placements' END
          FROM event_choices c WHERE a.event_id=c.event_id;
        UPDATE st_activity_events SET match_reason=CASE
          WHEN event_id IN (SELECT event_id FROM event_candidates) THEN 'metadata_conflict'
          WHEN library_match='unavailable' THEN 'no_library' ELSE 'no_release_match' END
          WHERE match_reason='pending';
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT event_id, field_name, item_id, match_reason,
            CASE WHEN selected THEN 'supports' ELSE 'conflicts' END,
            selected, 'tracks', ''
          FROM (
            SELECT e.event_id, f.field_name, e.item_id,
              CASE WHEN NOT e.ok AND NOT e.is_masked AND a.match_reason='release_match_masked'
                   THEN 'metadata_conflict' ELSE a.match_reason END AS match_reason,
              coalesce(e.ok AND CASE f.field_name
                WHEN 'track_id' THEN a.track_id IS NOT NULL
                WHEN 'direct_recording_id' THEN a.direct_recording_id IS NOT NULL
                WHEN 'artist_id' THEN a.artist_id IS NOT NULL
                WHEN 'resolved_artist' THEN a.resolved_artist IS NOT NULL
                WHEN 'resolved_genre' THEN a.resolved_genre IS NOT NULL
                WHEN 'item_id' THEN a.item_id IS NOT NULL
                ELSE a.library_match IN ('unique','shared') END,false) AS selected
            FROM event_candidates e JOIN st_activity_events a USING(event_id)
            CROSS JOIN (VALUES ('track_id'),('direct_recording_id'),('artist_id'),('resolved_artist'),
               ('resolved_genre'),('item_id'),('library_match')) f(field_name)
            WHERE f.field_name IN ('track_id','library_match') OR
              (f.field_name='direct_recording_id' AND a.direct_recording_id IS NOT NULL) OR
              (f.field_name='artist_id' AND a.artist_id IS NOT NULL) OR
              (f.field_name='resolved_artist' AND a.resolved_artist IS NOT NULL) OR
              (f.field_name='resolved_genre' AND a.resolved_genre IS NOT NULL) OR
              (f.field_name='item_id' AND a.item_id IS NOT NULL)
          );
        -- Apply independent supplement matches for events without library candidates
        -- in the same pass, keeping library_match unmatched and item_id NULL.
        UPDATE st_activity_events a SET track_id=s.target,
          artist_id=coalesce(s.artist_ref, sa.artist_ref),
          resolved_artist=c.artist, resolved_genre=c.genre,
          match_reason=coalesce(s.origin,'supplement_credit_only')
        FROM supplement_choices c
        LEFT JOIN supplement_links s ON s.row_id=c.evidence_id
        LEFT JOIN supplement_shared_artists sa ON sa.row_id=c.evidence_id AND s.row_id IS NULL
        WHERE a.event_id=c.event_id;
        INSERT INTO st_field_evidence
          SELECT h.event_id, field_name, h.row_id, a.match_reason,'supports',true,h.origin,''
          FROM supplement_hits h JOIN supplement_choices c USING(event_id)
          JOIN st_activity_events a USING(event_id)
          CROSS JOIN LATERAL (VALUES
            ('resolved_artist',true), ('resolved_genre',h.genre=a.resolved_genre),
            ('artist_id',a.artist_id IS NOT NULL AND a.track_id IS NOT NULL AND h.row_id=c.evidence_id),
            ('track_id',a.track_id IS NOT NULL AND h.row_id=c.evidence_id)
          ) f(field_name,present) WHERE present
          UNION ALL
          SELECT c.event_id,'artist_id',sa.artist_ref,'supplement_credit_only','supports',true,'artists',''
          FROM supplement_choices c
          JOIN supplement_shared_artists sa ON sa.row_id=c.evidence_id
          JOIN st_activity_events a ON a.event_id=c.event_id
          WHERE a.track_id IS NULL AND a.artist_id=sa.artist_ref;
        INSERT INTO event_candidates(event_id,track_id,ok,is_masked)
          SELECT event_id,track_id,true,false
          FROM st_activity_events JOIN supplement_choices USING(event_id)
          WHERE track_id IS NOT NULL;
    """)

def resolve_playlist_and_drift_links(db):
    """Recover uniquely corroborated playlist plays and small exact-album duration drift."""
    db.execute("""
        CREATE TEMP TABLE pl_event_tracks AS
          SELECT DISTINCT pi.playlist_id, pi.track_id, t.source_row, s.source_kind AS origin,
                 t.title_key, al.title_key AS album_key, t.duration_ms, t.explicit_flag,
                 c.artist_id, coalesce(c.credited_as, o.artist) AS artist,
                 o.artist_key, t.genre
          FROM st_playlist_items pi
          JOIN st_tracks t ON t.track_id=pi.track_id
          JOIN st_source_rows sr ON sr.row_id=t.source_row
          JOIN st_sources s ON s.source_id=sr.source_id
          LEFT JOIN st_albums al ON al.album_id=t.album_id
          LEFT JOIN st_observations o ON o.row_id=t.source_row
          LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1
          WHERE pi.track_id IS NOT NULL AND t.title_key IS NOT NULL;

        -- Rule A: unique track currently inside the played playlist.
        CREATE TEMP TABLE pl_event_choices AS
          SELECT a.event_id,
                 min(pt.track_id) AS track_id,
                 min(pt.source_row) AS source_row,
                 min(pt.origin) AS origin,
                 CASE WHEN count(pt.artist_id)=count(*) AND count(DISTINCT pt.artist_id)=1
                      THEN min(pt.artist_id) END AS artist_id,
                 CASE WHEN count(pt.artist)=count(*) AND count(DISTINCT pt.artist_key)=1
                      THEN min(pt.artist) END AS artist,
                 CASE WHEN count(pt.genre)=count(*) AND count(DISTINCT pt.genre)=1
                      THEN min(pt.genre) END AS genre,
                 CASE WHEN min(a.match_reason)='multiple_placements'
                      THEN 'playlist_tie_break' ELSE 'playlist_context_match' END AS rule_code
          FROM st_activity_events a
          JOIN st_observations o ON o.row_id=a.event_id
          JOIN pl_event_tracks pt ON pt.playlist_id=a.playlist_id AND pt.title_key=o.title_key
            AND (o.artist_key IS NULL OR pt.artist_key IS NULL OR o.artist_key=pt.artist_key)
            AND (o.explicit_flag IS NULL OR pt.explicit_flag IS NULL OR o.explicit_flag=pt.explicit_flag)
            AND (
              pt.album_key=o.album_key
              OR (o.duration_ms>0 AND pt.duration_ms>0 AND abs(pt.duration_ms-o.duration_ms)<=1000)
            )
          WHERE a.track_id IS NULL
            AND a.direct_recording_id IS NULL
            AND a.playlist_id IS NOT NULL
            AND a.match_reason IN ('no_release_match','metadata_conflict','multiple_placements','supplement_credit_only')
            AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          GROUP BY a.event_id
          HAVING count(DISTINCT pt.track_id)=1;

        UPDATE st_activity_events a SET
          track_id=c.track_id,
          artist_id=coalesce(a.artist_id, c.artist_id),
          resolved_artist=coalesce(a.resolved_artist, c.artist),
          resolved_genre=coalesce(a.resolved_genre, c.genre),
          match_reason=c.rule_code
        FROM pl_event_choices c
        WHERE a.event_id=c.event_id;

        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT c.event_id, f.field_name, c.source_row, c.rule_code, 'supports', true, c.origin, ''
          FROM pl_event_choices c
          JOIN st_activity_events a USING(event_id)
          CROSS JOIN LATERAL (VALUES
            ('track_id', true),
            ('artist_id', a.artist_id IS NOT NULL AND a.artist_id=c.artist_id),
            ('resolved_artist', a.resolved_artist IS NOT NULL AND a.resolved_artist=c.artist),
            ('resolved_genre', a.resolved_genre IS NOT NULL AND a.resolved_genre=c.genre)
          ) f(field_name, present)
          WHERE present;

        INSERT INTO event_candidates(event_id,track_id,ok,is_masked)
          SELECT event_id,track_id,true,false FROM pl_event_choices;

        -- Rule B: remaining metadata_conflict events with exact title+album,
        -- one unique library track, zero artist/explicitness conflicts, and
        -- 1..5s duration drift (matching supplement-verified Play Activity drift).
        CREATE TEMP TABLE drift_event_choices AS
          WITH cands AS (
            SELECT a.event_id, i.item_id, i.track_id, t.source_row, s.source_kind AS origin,
                   c.artist_id, l.artist, l.artist_key, l.genre,
                   o.duration_ms AS o_dur, l.duration_ms AS l_dur,
                   (o.artist_key IS NULL OR o.artist_key=l.artist_key) AS art_ok,
                   (o.explicit_flag IS NULL OR coalesce(l.explicit_flag, t.explicit_flag) IS NULL
                    OR o.explicit_flag=coalesce(l.explicit_flag, t.explicit_flag)) AS exp_ok
            FROM st_activity_events a
            JOIN st_observations o ON o.row_id=a.event_id
            JOIN st_observations l ON o.title_key=l.title_key AND o.album_key=l.album_key
            JOIN st_library_items i ON l.row_id=i.row_id AND i.item_kind='track'
            JOIN st_tracks t ON t.track_id=i.track_id
            JOIN st_source_rows sr ON sr.row_id=t.source_row
            JOIN st_sources s ON s.source_id=sr.source_id
            LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1
            WHERE a.track_id IS NULL
              AND a.direct_recording_id IS NULL
              AND a.match_reason='metadata_conflict'
              AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          )
          SELECT event_id,
                 min(track_id) AS track_id,
                 min(source_row) AS source_row,
                 min(origin) AS origin,
                 CASE WHEN count(artist_id)=count(*) AND count(DISTINCT artist_id)=1
                      THEN min(artist_id) END AS artist_id,
                 CASE WHEN count(artist_key)=count(*) AND count(DISTINCT artist_key)=1
                      THEN min(artist) END AS artist,
                 CASE WHEN count(genre)=count(*) AND count(DISTINCT genre)=1
                      THEN min(genre) END AS genre
          FROM cands
          GROUP BY event_id
          HAVING count(DISTINCT track_id)=1
             AND bool_and(art_ok AND exp_ok)
             AND bool_and(o_dur>0 AND l_dur>0 AND abs(o_dur-l_dur)<=5000);

        UPDATE st_activity_events a SET
          track_id=c.track_id,
          artist_id=c.artist_id,
          resolved_artist=c.artist,
          resolved_genre=c.genre,
          match_reason='release_match_duration_drift'
        FROM drift_event_choices c
        WHERE a.event_id=c.event_id;

        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT c.event_id, f.field_name, c.source_row, 'release_match_duration_drift', 'supports', true, c.origin, ''
          FROM drift_event_choices c
          JOIN st_activity_events a USING(event_id)
          CROSS JOIN LATERAL (VALUES
            ('track_id', true),
            ('artist_id', a.artist_id IS NOT NULL),
            ('resolved_artist', a.resolved_artist IS NOT NULL),
            ('resolved_genre', a.resolved_genre IS NOT NULL)
          ) f(field_name, present)
          WHERE present;

        INSERT INTO event_candidates(event_id,track_id,ok,is_masked)
          SELECT event_id,track_id,true,false FROM drift_event_choices;
    """)


_TRAILING_QUAL_RE = re.compile(r"(?:\s*[\(\[][^)\]]*[\)\]])+\s*$")
_AUDIO_VERSION_RISK_RE = re.compile(
    r"\b(?:live|remix(?:es)?|edit|acoustic|instrumental|demo|karaoke|unplugged|sped up|slowed|re-recorded|mix)\b",
    re.I,
)


def _strip_trailing_qual(title_key):
    return _TRAILING_QUAL_RE.sub("", title_key or "").strip()


def resolve_tail_links(db):
    """Capture remaining high-precision album-base, exact-album qualifier, and artist_id fills.

    - Rule C (`album_base_match`): exact title, compatible duration <= 1s, same
      non-empty `_album_base`, no alternate-audio album marker, unique track.
    - Rule D (`exact_album_qualifier_match`): exact album, compatible duration
      <= 1s, matching stripped trailing qualifier base title when it is the
      *only* track on that album sharing that base title (vetoing conflicting
      audio-version qualifiers on both sides).
    - Rule E (`supplement_artist_name`): populate `artist_id` on
      `supplement_credit_only` events when `resolved_artist` uniquely matches
      one row in `st_artists`.
    """
    candidates = db.execute("""
        SELECT t.track_id, t.source_row, s.source_kind AS origin,
               t.title_key, coalesce(al.title_key, o.album_key) AS album_key, t.duration_ms,
               t.explicit_flag, c.artist_id,
               coalesce(c.credited_as, o.artist) AS artist,
               o.artist_key, t.genre
        FROM st_tracks t
        JOIN st_source_rows sr ON sr.row_id=t.source_row
        JOIN st_sources s ON s.source_id=sr.source_id
        LEFT JOIN st_albums al ON al.album_id=t.album_id
        LEFT JOIN st_observations o ON o.row_id=t.source_row
        LEFT JOIN st_track_artists c ON c.track_id=t.track_id AND c.credit_no=1
        WHERE t.title_key IS NOT NULL
          AND coalesce(al.title_key, o.album_key) IS NOT NULL
          AND t.duration_ms IS NOT NULL
          AND t.duration_ms > 0
    """).fetchall()
    pending = db.execute("""
        SELECT a.event_id, o.title_key, o.album_key, o.duration_ms,
               o.explicit_flag, o.artist_key
        FROM st_activity_events a
        JOIN st_observations o ON o.row_id=a.event_id
        WHERE a.track_id IS NULL
          AND a.direct_recording_id IS NULL
          AND a.match_reason='no_release_match'
          AND coalesce(a.item_type,'ITUNES_STORE_CONTENT')='ITUNES_STORE_CONTENT'
          AND o.title_key IS NOT NULL
          AND o.album_key IS NOT NULL
          AND o.duration_ms IS NOT NULL
          AND o.duration_ms > 0
    """).fetchall()

    tail_updates = []
    tail_evidence = []
    tail_candidates = []
    if candidates and pending:
        by_title_base = {}
        by_album_base = {}
        album_base_cache = {}

        def album_base(key):
            if key not in album_base_cache:
                album_base_cache[key] = _album_base(key or "")
            return album_base_cache[key]

        for row in candidates:
            tid, source_row, origin, t_key, al_key, dur, exp, aid, art, art_key, genre = row
            ab = album_base(al_key)
            if ab:
                by_title_base.setdefault((t_key, ab), []).append(row)
            bt = _strip_trailing_qual(t_key)
            if bt:
                by_album_base.setdefault((al_key, bt), []).append(row)

        for eid, t_key, al_key, dur, exp, art_key in pending:
            chosen = None
            rule_code = None

            # Rule C: exact title + same _album_base + no version-risk album label
            ab = album_base(al_key)
            if ab and not _AUDIO_VERSION_RISK_RE.search(al_key):
                hits = [
                    r for r in by_title_base.get((t_key, ab), ())
                    if r[4] != al_key
                    and not _AUDIO_VERSION_RISK_RE.search(r[4] or "")
                    and abs(r[5] - dur) <= DURATION_TOLERANCE_MS
                    and (exp is None or r[6] is None or exp == r[6])
                    and (art_key is None or r[9] is None or art_key == r[9])
                ]
                if len({r[0] for r in hits}) == 1:
                    chosen = hits[0]
                    rule_code = "album_base_match"

            # Rule D: exact album + stripped stacked trailing qualifiers + unique compatible duration
            if chosen is None:
                bt = _strip_trailing_qual(t_key)
                all_base = by_album_base.get((al_key, bt), ()) if bt else ()
                if bt and all_base:
                    compat = [
                        r for r in all_base
                        if r[3] != t_key
                        and abs(r[5] - dur) <= DURATION_TOLERANCE_MS
                        and (exp is None or r[6] is None or exp == r[6])
                        and (art_key is None or r[9] is None or art_key == r[9])
                    ]
                    if len({r[0] for r in compat}) == 1:
                        cand = compat[0]
                        ev_q = _TRAILING_QUAL_RE.search(t_key)
                        cd_q = _TRAILING_QUAL_RE.search(cand[3])
                        both_risk_diff = (
                            ev_q is not None
                            and cd_q is not None
                            and bool(_AUDIO_VERSION_RISK_RE.search(ev_q.group(0)))
                            != bool(_AUDIO_VERSION_RISK_RE.search(cd_q.group(0)))
                        )
                        if not both_risk_diff:
                            chosen = cand
                            rule_code = "exact_album_qualifier_match"

            if chosen is None:
                continue
            tid, source_row, origin, _, _, _, _, aid, art, _, genre = chosen
            tail_updates.append((tid, aid, art, genre, rule_code, eid))
            tail_candidates.append((eid, tid, True, False))
            tail_evidence.append((eid, "track_id", source_row, rule_code, "supports", True, origin, ""))
            if aid is not None:
                tail_evidence.append((eid, "artist_id", source_row, rule_code, "supports", True, origin, ""))
            if art is not None:
                tail_evidence.append((eid, "resolved_artist", source_row, rule_code, "supports", True, origin, ""))
            if genre is not None:
                tail_evidence.append((eid, "resolved_genre", source_row, rule_code, "supports", True, origin, ""))

    if tail_updates:
        db.executemany(
            """
            UPDATE st_activity_events SET
              track_id=?, artist_id=?, resolved_artist=?, resolved_genre=?, match_reason=?
            WHERE event_id=?
            """,
            tail_updates,
        )
        db.executemany(
            "INSERT INTO event_candidates(event_id,track_id,ok,is_masked) VALUES (?,?,?,?)",
            tail_candidates,
        )
        insert_rows(db, "st_field_evidence", tail_evidence, threshold=1)

    # Rule E: populate artist_id on supplement_credit_only when resolved_artist
    # uniquely matches one row in st_artists.
    artist_lookup = {}
    ambiguous_artists = set()
    for artist_id, name_key, origin in db.execute("""
        SELECT a.artist_id, a.name_key, s.source_kind
        FROM st_artists a
        JOIN st_source_rows sr ON sr.row_id=a.source_row
        JOIN st_sources s ON s.source_id=sr.source_id
        WHERE a.name_key IS NOT NULL
    """).fetchall():
        if name_key in artist_lookup:
            ambiguous_artists.add(name_key)
        else:
            artist_lookup[name_key] = (artist_id, origin)
    for key in ambiguous_artists:
        artist_lookup.pop(key, None)

    if artist_lookup:
        credit_rows = db.execute("""
            SELECT event_id, resolved_artist FROM st_activity_events
            WHERE match_reason='supplement_credit_only'
              AND artist_id IS NULL
              AND resolved_artist IS NOT NULL
        """).fetchall()
        art_updates = []
        art_evidence = []
        for eid, resolved_artist in credit_rows:
            match = artist_lookup.get(normalize_text(resolved_artist))
            if match is not None:
                aid, origin = match
                art_updates.append((aid, eid))
                art_evidence.append((eid, "artist_id", aid, "supplement_artist_name", "supports", True, origin, ""))
        if art_updates:
            db.executemany(
                "UPDATE st_activity_events SET artist_id=? WHERE event_id=?",
                art_updates,
            )
            insert_rows(db, "st_field_evidence", art_evidence, threshold=1)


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


def _emit(progress, phase, fraction, detail=""):
    if progress is not None:
        progress(phase, float(max(0.0, min(1.0, fraction))), detail)


def resolve(stage, utc_end, progress=None):
    _emit(progress, "resolve:evidence", 0.0)
    evidence.build(stage.db)
    _emit(progress, "resolve:catalog", 0.08)
    state = prepare_catalog(stage)
    _prepare_library_event_candidates(stage.db, state)
    _emit(progress, "resolve:supplements", 0.20)
    supplements.discover_and_promote(stage, state)
    _emit(progress, "resolve:recordings", 0.35)
    reconcile_recordings(stage, state)
    _emit(progress, "resolve:favorites", 0.48)
    favorites(stage.db)
    _emit(progress, "resolve:library", 0.55)
    library_links(stage.db)
    _emit(progress, "resolve:activity", 0.63)
    activity_links(stage.db)
    _emit(progress, "resolve:playlist_drift", 0.74)
    resolve_playlist_and_drift_links(stage.db)
    _emit(progress, "resolve:tail", 0.78)
    resolve_tail_links(stage.db)
    _emit(progress, "resolve:daily", 0.82)
    daily_links(stage.db, utc_end)
    _emit(progress, "resolve:enrich_daily", 0.90)
    supplements.enrich_daily(stage.db)
    _emit(progress, "resolve:allocate", 0.95)
    allocate_days(stage.db, utc_end)
    _emit(progress, "resolve:cleanup", 0.98)
    supplements.cleanup(stage.db)
    for name in ("placements", "aliases", "conflicting_ids", "favorite_labels", "playlist_favorite_labels",
                 "item_refs", "playlist_refs", "daily_keys", "daily_norm_descriptions", "daily_map",
                 "shadow_conflicts", "recovered_credits", "masked_activity_titles", "exact_event_candidates",
                 "lib_matched_events", "lib_track_flags", "event_candidates", "event_choices",
                 "pl_event_tracks", "pl_event_choices", "drift_event_choices", "day_candidates", "day_choices"):
        stage.db.execute(f"DROP TABLE IF EXISTS temp.{name}")
    evidence.drop(stage.db)
    _emit(progress, "resolve:cleanup", 1.0, "ok")
