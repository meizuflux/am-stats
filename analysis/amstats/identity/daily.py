"""Link Daily Tracks IDs, then allocate whole counters to local days."""

from amstats.identity import daily_credits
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


def _propose_localized_titles(db, utc_end):
    """Link credit_conflict daily IDs when artist, unique typed ID, and repeated UTC end-hour duration agree."""
    if not utc_end:
        return []
    pending = db.execute("""
        SELECT m.raw_track_id, m.candidate, d.artist_key,
               o.artist_key, o.artist, d.artist_key, o.duration_ms, o.explicit_flag
        FROM daily_decided m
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
        return []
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
            updates.append((raw_id, "typed_id_artist_duration", cand))
    return updates


def _propose_fallbacks(db):
    """Return (proposals, shadows) for disputed IDs that a typed or purchased ID plus credit settles."""
    pending = db.execute("""
        SELECT m.raw_track_id, m.rule, m.candidate,
               d.artist_key, d.title_key, d.description,
               o.artist_key, o.title_key, o.duration_ms
        FROM daily_decided m
        JOIN daily_keys d USING(raw_track_id)
        LEFT JOIN st_observations o ON o.row_id=m.candidate
        WHERE m.rule IN ('credit_conflict', 'identifier_conflict')
    """).fetchall()
    if not pending:
        return [], []
    updates = []
    shadows = []
    for raw_id, rule, candidate, da, dt, desc, la, lt, lib_ms in pending:
        if rule == "credit_conflict" and candidate is not None:
            matched = _match_daily_credit(da, dt, desc, la, lt)
            if matched in ("full_description", "masked_title"):
                updates.append((raw_id, f"typed_id_and_{matched}", candidate))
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
        updates.append((raw_id, f"purchased_id_and_{matched}", target_id))
        for shadow_row, _, _, _, _ in others:
            shadows.append((raw_id, shadow_row))
    return updates, shadows


def _propose_supplement_links(db):
    """Link daily_only rows to already-promoted itunes_lookup_us catalog tracks
    when the catalog ID, title (exact or profanity-masked), and artist credit
    (exact or order-insensitive multi-artist set) agree unambiguously."""
    promoted_daily = db.execute("""
        SELECT m.raw_track_id, p.target,
               coalesce(rc.title_key, o.title_key) AS d_title_key,
               p.title_key AS p_title_key,
               coalesce(rc.artist, o.artist) AS d_artist,
               p.artist AS p_artist,
               p.artist_key AS p_artist_key
        FROM daily_decided m
        JOIN st_observations o ON o.row_id=m.anchor
        LEFT JOIN recovered_credits rc USING(anchor)
        JOIN supplement_promoted p ON p.catalog_id=m.raw_track_id
          AND p.origin='itunes_lookup_us'
        WHERE m.rule='daily_only'
          AND coalesce(rc.artist, o.artist) IS NOT NULL
    """).fetchall()
    by_raw = {}
    for raw_id, target, d_tk, p_tk, d_art, p_art, p_ak in promoted_daily:
        by_raw.setdefault(raw_id, []).append((target, d_tk, p_tk, d_art, p_art, p_ak))
    links = []
    for raw_id, cands in by_raw.items():
        targets = {c[0] for c in cands}
        artist_keys = {c[5] for c in cands}
        if len(targets) != 1 or len(artist_keys) != 1:
            continue
        target, d_tk, p_tk, d_art, p_art, p_ak = cands[0]
        if (d_tk == p_tk or masked_title_match(d_tk, p_tk)) and (
            normalize_text(d_art) == p_ak or artists_same_set(d_art, p_art or p_ak)
        ):
            links.append((raw_id, "itunes_lookup_us", target))
    return links


def _build_base(db):
    """Classify every raw ID from aliases alone. Never mutated afterwards."""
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
        CREATE TEMP TABLE daily_base AS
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


def _propose(db, tier, proposals):
    if proposals:
        insert_rows(db, "daily_candidates",
                    ((raw, tier, rule, target) for raw, rule, target in proposals), threshold=1)


def _decide(db):
    """Materialize daily_map: the winning proposal per raw ID, else the base rule.

    Tier order (lowest wins; a rule only proposes for rows that no lower tier
    has decided, which is why daily_decided is queried between tiers):
      1 fallback    typed_id_and_{full_description,masked_title} for credit_conflict,
                    purchased_id_and_* for identifier_conflict
      2 localized   typed_id_artist_duration, only rows still credit_conflict
      3 recover     purchase_* link, or daily_only, for rows still in
                    credit_conflict/identifier_conflict (plus untitled daily_only)
      4 supplement  itunes_lookup_us, only rows that are daily_only after tier 3
      base          daily_base rule (description_conflict, daily_only,
                    identifier_conflict, typed_id_and_credit, credit_conflict)
    """
    db.execute("CREATE TEMP TABLE daily_map AS SELECT * FROM daily_decided")


def _create_decision_tables(db):
    db.execute("""
        CREATE TEMP TABLE daily_candidates(raw_track_id VARCHAR, tier INTEGER, rule VARCHAR,
                                           target_track_id BIGINT);
        -- Base rule overlaid with the best proposal so far; lets a later tier see
        -- what earlier tiers decided without anything being updated in place.
        CREATE TEMP VIEW daily_decided AS
          SELECT b.raw_track_id, b.anchor, coalesce(w.rule, b.rule) AS rule,
                 CASE WHEN w.rule IS NULL THEN b.candidate ELSE w.target_track_id END AS candidate
          FROM daily_base b LEFT JOIN
            (SELECT * FROM daily_candidates
             QUALIFY row_number() OVER (PARTITION BY raw_track_id ORDER BY tier)=1) w
            USING(raw_track_id);
    """)


def daily_links(db, utc_end):
    # Daily IDs have no declared namespace. Require independent exact credits
    # and agreement across all matching typed namespaces, even across days.
    _build_base(db)
    _create_decision_tables(db)
    fallbacks, shadows = _propose_fallbacks(db)
    _propose(db, 1, fallbacks)
    _propose(db, 2, _propose_localized_titles(db, utc_end))
    _propose(db, 3, daily_credits.recover(db, utc_end))
    _propose(db, 4, _propose_supplement_links(db))
    _decide(db)
    db.execute("DROP VIEW daily_decided")
    db.execute("DROP TABLE daily_candidates")
    db.execute("DROP TABLE daily_base")
    _apply(db, shadows)


def _apply(db, shadows):
    _write_daily_only_tracks(db)
    _write_counts_and_identifiers(db)
    _write_evidence(db)
    if shadows:
        db.execute("CREATE TEMP TABLE shadow_conflicts(raw_track_id VARCHAR, shadow_row BIGINT)")
        insert_rows(db, "shadow_conflicts", shadows, threshold=1)
        db.execute("""
            INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
              SELECT DISTINCT d.count_id,'track_id',s.shadow_row,
                     'unpurchased_apple_music_shadow','conflicts',false,'tracks',''
              FROM st_daily_track_counts d JOIN shadow_conflicts s USING(raw_track_id);
        """)


def _write_daily_only_tracks(db):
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
    """)


def _write_counts_and_identifiers(db):
    db.execute("""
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
    """)


def _write_evidence(db):
    db.execute("""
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
