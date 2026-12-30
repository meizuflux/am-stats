"""High-confidence artist-only recovery for unresolved activity_only tracks.

Runs strictly AFTER activity_only_songs using staged DuckDB tables only.
Never upgrades releases/recordings, alters raw observations, modifies library
membership, changes listening measures/day allocation, infers plays, or reads
circular activity-derived Daily credits.
"""

from __future__ import annotations

from collections import Counter, defaultdict

from amstats.identity.match import (
    DRIFT_TOLERANCE_MS,
    DURATION_TOLERANCE_MS,
    artists_same_set,
    has_audio_variant_risk,
    normalize_text,
)
from amstats.storage.duckdb_bulk import insert_rows

CATALOG_SOURCES = ("itunes_lookup_us", "music_library", "tracks")
STRONG_META_TD_SOURCES = (
    "itunes_lookup_us",
    "recently_played_tracks",
    "music_library",
    "tracks",
    "imports",
    "transactions",
)
INDEPENDENT_SINGLE_TD_SOURCES = frozenset({"itunes_lookup_us", "recently_played_tracks"})
NON_ACTIVITY_OBS_SOURCES = STRONG_META_TD_SOURCES + ("track_play_history",)
SOURCE_PRIORITY = {sk: idx for idx, sk in enumerate(("daily", "track_play_history") + STRONG_META_TD_SOURCES)}


def _consensus_artist(credits, *, prefer_order=None):
    """Return representative artist if all credits are exact or same-set equal.

    Subset credits (e.g. 'Solo' vs 'Solo & Guest') are NOT merged.
    """
    vals = [(src, art) for src, art in credits if art and normalize_text(art)]
    if not vals:
        return None
    first = vals[0][1]
    for _, other in vals[1:]:
        if not artists_same_set(first, other):
            return None
    counts = Counter(art for _, art in vals)
    best_rank = {}
    for src, art in vals:
        rank = (prefer_order or SOURCE_PRIORITY).get(src, 99)
        if art not in best_rank or rank < best_rank[art]:
            best_rank[art] = rank
    return min(
        counts,
        key=lambda art: (best_rank[art], -counts[art], normalize_text(art), art),
    )


def _load_targets(db):
    """Load coherent missing-artist activity_only tracks and their events."""
    tracks = {}
    for tid, title_key, dur_ms in db.execute("""
        SELECT t.track_id, t.title_key, t.duration_ms
        FROM st_tracks t
        WHERE t.recording_reason = 'activity_only'
          AND t.title_key IS NOT NULL
          AND trim(t.title_key) <> ''
          AND NOT EXISTS (
              SELECT 1 FROM st_track_artists ta WHERE ta.track_id = t.track_id
          )
        ORDER BY t.track_id
    """).fetchall():
        tracks[tid] = {
            "track_id": tid,
            "title_key": title_key,
            "track_dur": dur_ms,
            "events": [],
        }
    if not tracks:
        return {}

    for (
        tid, eid, start_utc, end_utc, title_key, album_key,
        media_dur, exp_flag, res_artist, artist_id, obs_artist,
    ) in db.execute("""
        SELECT a.track_id, a.event_id, a.start_utc, a.end_utc,
               o.title_key, o.album_key, o.duration_ms, o.explicit_flag,
               a.resolved_artist, a.artist_id, o.artist
        FROM st_activity_events a
        JOIN st_tracks t ON t.track_id = a.track_id
        JOIN st_observations o ON o.row_id = a.event_id
        WHERE t.recording_reason = 'activity_only'
          AND NOT EXISTS (
              SELECT 1 FROM st_track_artists ta WHERE ta.track_id = t.track_id
          )
        ORDER BY a.track_id, a.event_id
    """).fetchall():
        entry = tracks.get(tid)
        if entry is not None:
            entry["events"].append({
                "event_id": eid,
                "start_utc": start_utc,
                "end_utc": end_utc,
                "title_key": title_key,
                "album_key": album_key,
                "media_dur": media_dur,
                "explicit_flag": exp_flag,
                "resolved_artist": res_artist,
                "artist_id": artist_id,
                "obs_artist": obs_artist,
            })

    coherent = {}
    for tid, t in tracks.items():
        events = t["events"]
        if not events:
            continue
        # Preserve any previously linked or observed artist.
        if any(
            e["resolved_artist"] is not None
            or e["artist_id"] is not None
            or (e["obs_artist"] is not None and normalize_text(e["obs_artist"]))
            for e in events
        ):
            continue
        tk = t["title_key"]
        if any(e["title_key"] != tk for e in events):
            continue
        album_keys = {e["album_key"] for e in events}
        if len(events) > 1 and (len(album_keys) != 1 or next(iter(album_keys)) is None):
            continue
        exp_flags = {e["explicit_flag"] for e in events}
        if len(exp_flags) != 1:
            continue
        pos_durs = [e["media_dur"] for e in events if e["media_dur"] is not None and e["media_dur"] > 0]
        # Do not propagate across incoherent groups containing duration outliers.
        if len(events) > 1 and len(pos_durs) >= 2 and (max(pos_durs) - min(pos_durs)) > DRIFT_TOLERANCE_MS:
            continue
        t["album_key"] = next(iter(album_keys))
        t["explicit_flag"] = next(iter(exp_flags))
        t["ev_durs"] = pos_durs
        coherent[tid] = t
    return coherent


def _load_daily_index(db):
    """Index raw non-activity Daily rows by (source_day, hour, title_key)."""
    by_dh = defaultdict(list)
    # Exclude any Daily row whose credit was derived from Play Activity.
    for count_id, day, hours, raw_id, title_key, artist, linked_tid in db.execute("""
        SELECT d.count_id, d.source_day, d.reported_hours, d.raw_track_id,
               o.title_key, o.artist, d.track_id
        FROM st_daily_track_counts d
        JOIN st_source_rows sr ON sr.row_id = d.count_id
        JOIN st_sources s ON s.source_id = sr.source_id
        JOIN st_observations o ON o.row_id = d.count_id
        LEFT JOIN st_tracks lt ON lt.track_id = d.track_id
        WHERE s.source_kind = 'daily'
          AND s.availability = 'available'
          AND sr.disposition = 'included'
          AND o.title_key IS NOT NULL
          AND o.artist IS NOT NULL
          AND o.artist_key IS NOT NULL
          AND len(coalesce(d.reported_hours, [])) > 0
          AND coalesce(d.match_reason, '') <> 'purchase_activity_credit'
          AND (lt.recording_reason IS NULL OR lt.recording_reason <> 'activity_only')
          AND NOT EXISTS (
              SELECT 1 FROM st_field_evidence fe
              WHERE (fe.row_id = d.count_id OR (d.track_id IS NOT NULL AND fe.row_id = d.track_id))
                AND (
                    (fe.field_name = 'credit' AND fe.origin = 'activity')
                    OR fe.rule_code = 'purchase_activity_credit'
                )
          )
    """).fetchall():
        entry = (count_id, day, raw_id, artist, linked_tid)
        for h in hours:
            by_dh[(day, int(h), title_key)].append(entry)
    return by_dh


def _load_linked_track_meta(db):
    """Load non-activity track metadata for Daily version-conflict checks."""
    meta = {}
    for tid, album_key, dur_ms, exp_flag, source_kind in db.execute("""
        SELECT t.track_id, o.album_key, coalesce(t.duration_ms, o.duration_ms),
               coalesce(t.explicit_flag, o.explicit_flag), s.source_kind
        FROM st_tracks t
        JOIN st_source_rows sr ON sr.row_id = t.source_row
        JOIN st_sources s ON s.source_id = sr.source_id
        LEFT JOIN st_observations o ON o.row_id = t.source_row
        WHERE s.source_kind <> 'activity'
          AND coalesce(t.recording_reason, '') <> 'activity_only'
          AND NOT EXISTS (
              SELECT 1 FROM st_field_evidence fe
              WHERE fe.row_id = t.track_id
                AND fe.field_name = 'credit'
                AND fe.origin = 'activity'
          )
    """).fetchall():
        meta[tid] = (album_key, dur_ms, exp_flag, source_kind)
    return meta


def _load_raw_id_aliases(db):
    """Map apple_music/purchased external IDs to non-activity library rows."""
    aliases = defaultdict(list)
    for ext_id, row_id, source_kind, artist in db.execute("""
        SELECT ti.external_id, ti.row_id, s.source_kind, o.artist
        FROM st_track_identifiers ti
        JOIN st_source_rows sr ON sr.row_id = ti.row_id
        JOIN st_sources s ON s.source_id = sr.source_id
        JOIN st_observations o ON o.row_id = ti.row_id
        WHERE ti.namespace IN ('apple_music', 'purchased')
          AND ti.track_id IS NOT NULL
          AND s.source_kind NOT IN ('activity', 'daily')
          AND s.availability = 'available'
          AND sr.disposition = 'included'
          AND o.artist IS NOT NULL
          AND o.artist_key IS NOT NULL
    """).fetchall():
        aliases[ext_id].append((row_id, source_kind, artist))
    return aliases


def _load_obs_index(db, title_keys):
    """Index available non-activity observation rows by source_kind -> title_key."""
    idx = defaultdict(lambda: defaultdict(list))
    if not title_keys:
        return idx
    for sk, row_id, tk, ak, artist, dur_ms, exp_flag in db.execute("""
        SELECT s.source_kind, o.row_id, o.title_key, o.album_key,
               o.artist, o.duration_ms, o.explicit_flag
        FROM st_observations o
        JOIN st_source_rows sr ON sr.row_id = o.row_id
        JOIN st_sources s ON s.source_id = sr.source_id
        WHERE s.source_kind IN (SELECT unnest(?))
          AND s.availability = 'available'
          AND sr.disposition = 'included'
          AND o.title_key IN (SELECT unnest(?))
          AND o.artist IS NOT NULL
          AND o.artist_key IS NOT NULL
    """, [list(NON_ACTIVITY_OBS_SOURCES), list(title_keys)]).fetchall():
        idx[sk][tk].append((row_id, ak, artist, dur_ms, exp_flag))
    return idx


def _load_unique_artists(db):
    """Map normalized name_key -> (artist_id, source_row, origin) only when unique."""
    out = {}
    for name_key, artist_id, source_row, origin in db.execute("""
        SELECT a.name_key, min(a.artist_id), min(a.source_row), min(s.source_kind)
        FROM st_artists a
        JOIN st_source_rows sr ON sr.row_id = a.source_row
        JOIN st_sources s ON s.source_id = sr.source_id
        WHERE a.name_key IS NOT NULL
        GROUP BY a.name_key
        HAVING count(*) = 1
    """).fetchall():
        out[name_key] = (artist_id, source_row, origin)
    return out


def _duration_outlier_for_ta(cands, ev_durs):
    """Guard exact title+album artist-only matches against duration outliers.

    No unbounded duration fallback: require positive durations within
    DRIFT_TOLERANCE_MS (5s) and either iTunes catalog or >=2 catalog sources.
    """
    sources = {c[0] for c in cands}
    has_strong_src = ("itunes_lookup_us" in sources) or len(sources) >= 2
    if not has_strong_src:
        return True
    cand_durs = [c[3] for c in cands if c[3] is not None and c[3] > 0]
    if not ev_durs or not cand_durs:
        return True
    return any(abs(cd - ed) > DRIFT_TOLERANCE_MS for cd in cand_durs for ed in ev_durs)


def _match_track(t, *, utc_end, daily_by_dh, linked_meta, raw_aliases, obs_idx):
    """Return (decision, conflicts) for one coherent missing-artist track.

    decision: dict(artist, rule_code, evidence=[(row_id, origin), ...]) or None.
    conflicts: list[(row_id, origin, rule_code)] recorded as unselected conflict evidence.
    """
    tk = t["title_key"]
    ak = t["album_key"]
    exp = t["explicit_flag"]
    ev_durs = t["ev_durs"]

    # 1. Daily exact normalized title + UTC end day/hour in reported_hours.
    daily_hits = []
    direct_event_ids = set()
    if utc_end:
        seen_cid = set()
        for e in t["events"]:
            end_utc = e["end_utc"]
            start_utc = e["start_utc"]
            if end_utc is None or (start_utc is not None and end_utc < start_utc):
                continue
            matched_event = False
            for entry in daily_by_dh.get((end_utc.date(), end_utc.hour, tk), ()):
                matched_event = True
                cid = entry[0]
                if cid not in seen_cid:
                    seen_cid.add(cid)
                    daily_hits.append(entry)
            if matched_event:
                direct_event_ids.add(e["event_id"])
    daily_art = _consensus_artist([("daily", x[3]) for x in daily_hits]) if daily_hits else None
    daily_amb = bool(daily_hits) and daily_art is None

    # 2. Metadata title + media duration (<= DURATION_TOLERANCE_MS).
    td_res = {}
    td_amb = {}
    for sk in STRONG_META_TD_SOURCES:
        cands = []
        for row_id, cak, cart, cdur, cexp in obs_idx[sk].get(tk, ()):
            if cdur is None or cdur <= 0 or not ev_durs:
                continue
            if not any(abs(cdur - ed) <= DURATION_TOLERANCE_MS for ed in ev_durs):
                continue
            if exp is not None and cexp is not None and exp != cexp:
                continue
            if cak != ak and has_audio_variant_risk(ak) != has_audio_variant_risk(cak):
                continue
            cands.append((sk, row_id, cart, cdur, cak))
        if not cands:
            continue
        art = _consensus_artist([(c[0], c[2]) for c in cands])
        if art is not None:
            td_res[sk] = (art, cands)
        else:
            td_amb[sk] = cands

    # 3. Play History exact normalized title (never standalone; requires td corroboration).
    ph_raw = obs_idx["track_play_history"].get(tk, ())
    ph_cands = [
        ("track_play_history", row_id, cart, cdur, cak)
        for row_id, cak, cart, cdur, cexp in ph_raw
        if exp is None or cexp is None or exp == cexp
    ]
    ph_art = _consensus_artist([(c[0], c[2]) for c in ph_cands]) if ph_cands else None
    ph_amb = bool(ph_cands) and ph_art is None

    # 4. Catalog exact normalized title + exact non-empty album_key (artist-only).
    ta_cands = []
    if ak:
        for sk in CATALOG_SOURCES:
            for row_id, cak, cart, cdur, cexp in obs_idx[sk].get(tk, ()):
                if cak != ak:
                    continue
                if exp is not None and cexp is not None and exp != cexp:
                    continue
                ta_cands.append((sk, row_id, cart, cdur, cak))
    ta_art = _consensus_artist([(c[0], c[2]) for c in ta_cands]) if ta_cands else None
    ta_amb = bool(ta_cands) and ta_art is None

    def _strong_conflicts(artist, *, exclude=()):
        """Collect strong conflicting/ambiguous rows against artist.

        Note: ambiguous title-only Play History is NOT treated as a conflict
        against timestamp-aligned Daily or duration-matched metadata evidence.
        """
        out = []
        if "daily" not in exclude and daily_hits:
            if daily_amb or not artists_same_set(artist, daily_art):
                for cid, *_ in daily_hits:
                    out.append((cid, "daily"))
        if "track_play_history" not in exclude and ph_art is not None:
            if not artists_same_set(artist, ph_art):
                for _, row_id, *_ in ph_cands:
                    out.append((row_id, "track_play_history"))
        for sk in STRONG_META_TD_SOURCES:
            if sk in exclude:
                continue
            if sk in td_amb:
                for _, row_id, *_ in td_amb[sk]:
                    out.append((row_id, sk))
            elif sk in td_res and not artists_same_set(artist, td_res[sk][0]):
                for _, row_id, *_ in td_res[sk][1]:
                    out.append((row_id, sk))
        return out

    conflicts = []

    # Priority 1: Daily UTC end day/hour + exact normalized title.
    if daily_hits:
        if daily_amb:
            conflicts.extend((cid, "daily", "daily_artist_conflict") for cid, *_ in daily_hits)
            return None, conflicts
        sc = _strong_conflicts(daily_art, exclude=("daily",))
        if sc:
            conflicts.extend((cid, "daily", "daily_strong_conflict") for cid, *_ in daily_hits)
            conflicts.extend((rid, org, "daily_strong_conflict") for rid, org in sc)
            return None, conflicts
        # Version-conflict check against non-activity linked Daily track metadata.
        version_conflict = False
        for _, _, _, _, ltid in daily_hits:
            if ltid is None:
                continue
            lm = linked_meta.get(ltid)
            if lm is None:
                continue
            lak, ldur, lexp, _ = lm
            if lak and ak and lak != ak:
                version_conflict = True
            if ldur and ldur > 0 and ev_durs and any(abs(ldur - ed) > DURATION_TOLERANCE_MS for ed in ev_durs):
                version_conflict = True
            if lexp is not None and exp is not None and lexp != exp:
                version_conflict = True
        corrob_rows = []
        matched_days = {x[1] for x in daily_hits}
        if ph_art is not None and artists_same_set(daily_art, ph_art):
            corrob_rows.extend((c[1], c[0]) for c in ph_cands)
        for sk in STRONG_META_TD_SOURCES:
            if sk in td_res and artists_same_set(daily_art, td_res[sk][0]):
                corrob_rows.extend((c[1], c[0]) for c in td_res[sk][1])
        raw_alias_rows = []
        raw_alias_conflicts = []
        for _, _, raw_id, _, _ in daily_hits:
            if not raw_id:
                continue
            for rid, org, art in raw_aliases.get(raw_id, ()):
                if artists_same_set(daily_art, art):
                    raw_alias_rows.append((rid, org))
                else:
                    raw_alias_conflicts.append((rid, org))
        if raw_alias_conflicts:
            conflicts.extend((cid, "daily", "daily_raw_alias_conflict") for cid, *_ in daily_hits)
            conflicts.extend((rid, org, "daily_raw_alias_conflict") for rid, org in raw_alias_conflicts)
            return None, conflicts
        corrob_rows.extend(raw_alias_rows)
        has_corrob = len(matched_days) >= 2 or bool(corrob_rows)
        if version_conflict and not has_corrob:
            conflicts.extend((cid, "daily", "daily_version_conflict") for cid, *_ in daily_hits)
            return None, conflicts
        # Guard propagation from a single uncorroborated timestamp across different durations.
        has_unmatched_events = len(direct_event_ids) < len(t["events"])
        if has_unmatched_events and not has_corrob:
            if len(ev_durs) >= 2 and (max(ev_durs) - min(ev_durs)) > DURATION_TOLERANCE_MS:
                conflicts.extend((cid, "daily", "daily_uncorroborated_spread") for cid, *_ in daily_hits)
                return None, conflicts
        ev_rows = [(cid, "daily") for cid, *_ in daily_hits] + corrob_rows
        return {
            "artist": daily_art,
            "rule_code": "daily_time_title_hour",
            "evidence": ev_rows,
        }, []

    # Priority 2: Corroborated unique Play History + metadata title+media duration.
    if ph_art is not None and not ph_amb:
        compat_td = [
            sk for sk in STRONG_META_TD_SOURCES
            if sk in td_res and artists_same_set(ph_art, td_res[sk][0])
        ]
        if compat_td:
            sc = _strong_conflicts(ph_art, exclude=("track_play_history",))
            if sc:
                conflicts.extend((c[1], c[0], "play_history_strong_conflict") for c in ph_cands)
                conflicts.extend((rid, org, "play_history_strong_conflict") for rid, org in sc)
                return None, conflicts
            all_credits = [(c[0], c[2]) for c in ph_cands]
            ev_rows = [(c[1], c[0]) for c in ph_cands]
            for sk in compat_td:
                all_credits.extend((c[0], c[2]) for c in td_res[sk][1])
                ev_rows.extend((c[1], c[0]) for c in td_res[sk][1])
            merged = _consensus_artist(all_credits)
            if merged is not None:
                return {
                    "artist": merged,
                    "rule_code": "play_history_title_duration",
                    "evidence": ev_rows,
                }, []

    # Priority 3: Metadata title+media duration consensus (independent source or >=2 sources).
    if td_amb:
        for sk, cands in td_amb.items():
            conflicts.extend((c[1], c[0], "meta_td_conflict") for c in cands)
        return None, conflicts
    if td_res:
        all_td = [c for _, (_, cands) in td_res.items() for c in cands]
        merged = _consensus_artist([(c[0], c[2]) for c in all_td])
        if merged is None:
            conflicts.extend((c[1], c[0], "meta_td_conflict") for c in all_td)
            return None, conflicts
        sc = _strong_conflicts(merged, exclude=tuple(td_res.keys()))
        if sc:
            conflicts.extend((c[1], c[0], "meta_td_strong_conflict") for c in all_td)
            conflicts.extend((rid, org, "meta_td_strong_conflict") for rid, org in sc)
            return None, conflicts
        has_independent = any(sk in INDEPENDENT_SINGLE_TD_SOURCES for sk in td_res)
        if has_independent or len(td_res) >= 2:
            return {
                "artist": merged,
                "rule_code": "meta_title_duration",
                "evidence": [(c[1], c[0]) for c in all_td],
            }, []

    # Priority 4: Safe catalog artist-only exact title + exact album (duration-outlier guarded).
    if ta_amb:
        conflicts.extend((c[1], c[0], "catalog_ta_conflict") for c in ta_cands)
        return None, conflicts
    if ta_art is not None:
        sc = _strong_conflicts(ta_art)
        if sc:
            conflicts.extend((c[1], c[0], "catalog_ta_strong_conflict") for c in ta_cands)
            conflicts.extend((rid, org, "catalog_ta_strong_conflict") for rid, org in sc)
            return None, conflicts
        if _duration_outlier_for_ta(ta_cands, ev_durs):
            conflicts.extend((c[1], c[0], "catalog_ta_duration_outlier") for c in ta_cands)
            return None, conflicts
        return {
            "artist": ta_art,
            "rule_code": "catalog_title_album",
            "evidence": [(c[1], c[0]) for c in ta_cands],
        }, []

    return None, conflicts


def recover(db, utc_end=True):
    """Attach high-confidence artist-only credits to unresolved activity_only tracks."""
    targets = _load_targets(db)
    if not targets:
        return
    title_keys = {t["title_key"] for t in targets.values()}
    daily_by_dh = _load_daily_index(db) if utc_end else {}
    linked_meta = _load_linked_track_meta(db) if utc_end else {}
    raw_aliases = _load_raw_id_aliases(db) if utc_end else {}
    obs_idx = _load_obs_index(db, title_keys)
    unique_artists = _load_unique_artists(db)

    track_artist_rows = []
    event_updates = []
    evidence_seen = set()
    evidence_rows = []

    def add_evidence(row_id, field_name, ev_row, rule_code, direction, selected, origin):
        key = (row_id, field_name, ev_row, rule_code, direction, "")
        if key not in evidence_seen:
            evidence_seen.add(key)
            evidence_rows.append((row_id, field_name, ev_row, rule_code, direction, selected, origin, ""))

    for tid, t in sorted(targets.items()):
        decision, conflicts = _match_track(
            t,
            utc_end=bool(utc_end),
            daily_by_dh=daily_by_dh,
            linked_meta=linked_meta,
            raw_aliases=raw_aliases,
            obs_idx=obs_idx,
        )
        if decision is None:
            for e in t["events"]:
                eid = e["event_id"]
                for rid, origin, rule_code in conflicts:
                    add_evidence(eid, "resolved_artist", rid, rule_code, "conflicts", False, origin)
            continue

        credited_as = decision["artist"]
        rule_code = decision["rule_code"]
        ev_list = decision["evidence"]
        ua = unique_artists.get(normalize_text(credited_as))
        artist_id, artist_src_row, artist_origin = ua if ua is not None else (None, None, None)

        track_artist_rows.append((tid, 1, artist_id, credited_as, "primary"))
        for rid, origin in ev_list:
            add_evidence(tid, "credit", rid, rule_code, "supports", True, origin)
        if artist_id is not None:
            add_evidence(tid, "artist_id", artist_src_row, "activity_artist_name", "supports", True, artist_origin)

        for e in t["events"]:
            eid = e["event_id"]
            event_updates.append((eid, artist_id, credited_as))
            for rid, origin in ev_list:
                add_evidence(eid, "resolved_artist", rid, rule_code, "supports", True, origin)
            if artist_id is not None:
                add_evidence(eid, "artist_id", artist_src_row, "activity_artist_name", "supports", True, artist_origin)

    if track_artist_rows:
        db.executemany(
            """
            INSERT INTO st_track_artists
              (track_id, credit_no, artist_id, credited_as, credit_role)
            VALUES (?, ?, ?, ?, ?)
            """,
            track_artist_rows,
        )
    if event_updates:
        db.execute(
            "CREATE TEMP TABLE activity_credit_updates(event_id BIGINT PRIMARY KEY, artist_id BIGINT, resolved_artist VARCHAR)"
        )
        try:
            insert_rows(db, "activity_credit_updates", event_updates, threshold=1)
            db.execute("""
                UPDATE st_activity_events a
                SET artist_id = u.artist_id,
                    resolved_artist = u.resolved_artist
                FROM activity_credit_updates u
                WHERE a.event_id = u.event_id
                  AND a.resolved_artist IS NULL
                  AND a.artist_id IS NULL
            """)
        finally:
            db.execute("DROP TABLE IF EXISTS temp.activity_credit_updates")
    if evidence_rows:
        insert_rows(db, "st_field_evidence", evidence_rows, threshold=1)
