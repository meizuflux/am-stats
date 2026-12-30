"""Exact full-media-duration attribution for unlinked anonymous local music plays.

Reads only staging tables and writes only event attribution fields, separate
inferred song anchors when distinct eligible tracks share one song without a
confirmed recording, and field_evidence. Never creates plays, daily matches,
library membership, recordings, releases, stream links, or edits to raw
observations.
"""

from collections import Counter, defaultdict

from amstats.identity.match import artists_same_set, normalize_text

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
    "lm_dup_resolved",
    "lm_dup_bridge_conflicts",
    "lm_dup_evidence",
    "lm_evidence",
)


def _drop_temp_tables(db):
    for name in _TEMP_TABLES:
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")


def _most_common_text(values):
    cleaned = [v for v in values if v is not None and v != ""]
    if not cleaned:
        return None
    counts = Counter(cleaned)
    return min(counts, key=lambda v: (-counts[v], v))


def _check_metadata_and_bridge(candidates, bridge_rows, rejected_pairs):
    """Validate title/artist/version/explicitness consensus, rejections, and bridge rows.

    Returns ``(meta, conflicting_bridge_row_ids)``.
    ``meta`` is ``None`` when the group must abstain.
    """
    n = len(candidates)
    if n < 2:
        return None, ()

    # Every candidate must be titled and share one normalized title_key.
    title_keys = {c["title_key"] for c in candidates}
    if None in title_keys or "" in title_keys or len(title_keys) != 1:
        return None, ()
    consensus_title_key = next(iter(title_keys)).strip()
    if not consensus_title_key:
        return None, ()
    consensus_title = _most_common_text(c["title"] for c in candidates)
    if consensus_title is None:
        return None, ()

    # Compatible artist: 0 or 1 compatible artist credit (sparse NULLs allowed
    # for compatibility checks, but consensus artist/artist_id stay NULL unless
    # every candidate carries the same credit — never borrow from one copy).
    artist_candidates = [
        c["resolved_artist"] or c["artist_key"]
        for c in candidates
        if (c["resolved_artist"] and normalize_text(c["resolved_artist"]))
        or (c["artist_key"] and c["artist_key"].strip())
    ]
    if artist_candidates:
        first_artist = artist_candidates[0]
        if any(not artists_same_set(first_artist, other) for other in artist_candidates[1:]):
            return None, ()
        distinct_artist_ids = {c["artist_id"] for c in candidates if c["artist_id"] is not None}
        if len(distinct_artist_ids) > 1:
            return None, ()
        known_artist = _most_common_text(c["resolved_artist"] for c in candidates)
        known_artist_key = _most_common_text(c["artist_key"] for c in candidates)
        if known_artist_key is None and known_artist is not None:
            known_artist_key = normalize_text(known_artist) or None
        all_have_artist = len(artist_candidates) == n
        all_have_artist_id = (
            len(distinct_artist_ids) == 1
            and all(c["artist_id"] is not None for c in candidates)
        )
        if all_have_artist and known_artist is not None:
            consensus_artist = known_artist
            consensus_artist_key = known_artist_key
            artist_ev_rows = [c["row_id"] for c in candidates]
        else:
            consensus_artist = None
            consensus_artist_key = None
            artist_ev_rows = []
        if all_have_artist_id:
            consensus_artist_id = next(iter(distinct_artist_ids))
            artist_id_ev_rows = [c["row_id"] for c in candidates]
        else:
            consensus_artist_id = None
            artist_id_ev_rows = []
    else:
        known_artist = None
        known_artist_key = None
        consensus_artist_id = None
        consensus_artist = None
        consensus_artist_key = None
        artist_id_ev_rows = []
        artist_ev_rows = []

    # Compatible version: NULL/empty and non-empty labels do not mix.
    norm_versions = {
        normalize_text(c["version_label"]) if c["version_label"] else ""
        for c in candidates
    }
    if len(norm_versions) > 1:
        return None, ()
    norm_version = next(iter(norm_versions))
    consensus_version = (
        _most_common_text(c["version_label"] for c in candidates) if norm_version else None
    )

    # Compatible explicitness: True and False must never mix; anchor only keeps
    # explicit_flag when every candidate carries the same non-NULL value.
    non_null_explicits = {c["explicit_flag"] for c in candidates if c["explicit_flag"] is not None}
    if len(non_null_explicits) > 1:
        return None, ()
    known_explicit = next(iter(non_null_explicits), None)
    consensus_explicit = (
        known_explicit
        if known_explicit is not None and all(c["explicit_flag"] is not None for c in candidates)
        else None
    )

    # Explicit rejected duplicate_candidates pair within the group vetoes matching.
    tids = sorted({c["track_id"] for c in candidates})
    for i, left in enumerate(tids):
        for right in tids[i + 1:]:
            if (left, right) in rejected_pairs:
                return None, ()

    # Consensus genre only when every candidate supplies the same non-NULL value.
    non_null_genres = {
        c["resolved_genre"] for c in candidates
        if c["resolved_genre"] is not None and c["resolved_genre"] != ""
    }
    consensus_genre = (
        next(iter(non_null_genres))
        if len(non_null_genres) == 1
        and all(c["resolved_genre"] is not None and c["resolved_genre"] != "" for c in candidates)
        else None
    )
    genre_ev_rows = [c["row_id"] for c in candidates] if consensus_genre is not None else []

    # Check music_library bridge observations at this exact duration against known metadata.
    conflicting_bridge = []
    for b in bridge_rows:
        title_bad = not b["title_key"] or b["title_key"] != consensus_title_key
        b_artist_raw = b["artist"] or b["artist_key"]
        if known_artist_key is None:
            artist_bad = bool(b["artist_key"])
        else:
            artist_bad = not b["artist_key"] or not artists_same_set(
                b_artist_raw, known_artist or known_artist_key
            )
        b_norm_ver = normalize_text(b["version_label"]) if b["version_label"] else ""
        ver_bad = b["version_label"] is not None and b_norm_ver != norm_version
        exp_bad = (
            b["explicit_flag"] is not None
            and known_explicit is not None
            and b["explicit_flag"] != known_explicit
        )
        if title_bad or artist_bad or ver_bad or exp_bad:
            conflicting_bridge.append(b["row_id"])
    if conflicting_bridge:
        return None, tuple(conflicting_bridge)

    return {
        "tids": tids,
        "title": consensus_title,
        "title_key": consensus_title_key,
        "artist_id": consensus_artist_id,
        "artist": consensus_artist,
        "artist_key": consensus_artist_key,
        "known_artist": known_artist,
        "known_artist_key": known_artist_key,
        "genre": consensus_genre,
        "version_label": consensus_version,
        "norm_version": norm_version,
        "explicit_flag": consensus_explicit,
        "known_explicit": known_explicit,
        "candidate_row_ids": [c["row_id"] for c in candidates],
        "artist_id_ev_rows": artist_id_ev_rows,
        "artist_ev_rows": artist_ev_rows,
        "genre_ev_rows": genre_ev_rows,
        "tx_ev_rows": (),
        "min_event_exclusive": None,
        "min_event_inclusive": None,
        "max_event_exclusive": None,
    }, ()


def _resolve_duplicate_group(candidates, bridge_rows, rejected_pairs):
    """Classify one all-eligible duplicate-duration candidate group.

    Returns ``(plan, conflicting_bridge_row_ids)``.
    ``plan`` is ``None`` when the group must abstain.
    """
    meta, conflicting_bridge = _check_metadata_and_bridge(
        candidates, bridge_rows, rejected_pairs
    )
    if meta is None:
        return None, conflicting_bridge

    n = len(candidates)
    tids = meta["tids"]
    # Outcome selection: direct_recording_id vs single shared track_id vs inferred anchor.
    rec_ids = {c["recording_id"] for c in candidates if c["recording_id"] is not None}
    rec_count = sum(1 for c in candidates if c["recording_id"] is not None)
    if (
        rec_count == n
        and len(rec_ids) == 1
        and all(c["recording_status"] == "confirmed" for c in candidates)
    ):
        mode = "direct_recording"
        target_recording_id = next(iter(rec_ids))
        target_track_id = None
    elif rec_count == 0:
        if len(tids) == 1:
            mode = "single_track"
            target_recording_id = None
            target_track_id = tids[0]
        else:
            mode = "inferred_anchor"
            target_recording_id = None
            target_track_id = None
    else:
        # Mixed confirmed + unconfirmed or competing confirmed recordings.
        return None, ()

    return {
        **meta,
        "mode": mode,
        "recording_id": target_recording_id,
        "track_id": target_track_id,
    }, ()


_OTHER_CATALOG_NAMESPACES = frozenset({"purchased", "service_matched", "itunes_lookup_us"})


def _resolve_catalog_tag_replacement(
    db, candidates, bridge_rows, rejected_pairs, ids_by_row, tx_by_item
):
    """Narrow exception for a deleted apple_music track replaced by tag_matched.

    Requires:
    - zero competing tracks outside the replacement group at this exact duration,
    - exact full media length on both observation and track for every candidate,
    - one shared confirmed recording_id across all candidates,
    - agreement on a single typed Apple ID between old apple_music and new tag_matched,
    - compatible title/artist/version/explicitness, no rejected pair, no bridge conflict,
    - confirmed deleteItems before replacement added_at (and replacement not deleted first),
    - zero overlapping named playback of the same song during the replacement window.
    """
    if len(candidates) < 2:
        return None, ()

    # Every candidate must be an included available library track with exact media duration.
    for c in candidates:
        if (
            c["track_id"] is None
            or c["source_kind"] != "tracks"
            or c["availability"] != "available"
            or c["disposition"] != "included"
            or c["playlist_only"] is True
            or c["track_duration_ms"] != c["duration_ms"]
        ):
            return None, ()

    # All candidates must share one confirmed recording_id.
    rec_ids = {c["recording_id"] for c in candidates if c["recording_id"] is not None}
    if (
        len(rec_ids) != 1
        or any(c["recording_id"] is None or c["recording_status"] != "confirmed" for c in candidates)
    ):
        return None, ()
    rec_id = next(iter(rec_ids))

    # Partition strictly into deleted old apple_music track(s) and 1 tag_matched replacement.
    old_catalog = []
    replacements = []
    shared_ids = set()
    for c in candidates:
        rids = ids_by_row.get(c["row_id"], ())
        tag_ids = {ext for ns, ext in rids if ns == "tag_matched"}
        apple_ids = {ext for ns, ext in rids if ns == "apple_music"}
        other_cat_ids = {ext for ns, ext in rids if ns in _OTHER_CATALOG_NAMESPACES}
        if (
            len(tag_ids) == 1
            and not apple_ids
            and not other_cat_ids
            and c["purchased"] is not True
            and c["catalog_ref"] is None
            and not c["catalog_refs"]
            and (c["matched_id_count"] or 0) == 0
        ):
            replacements.append(c)
            shared_ids.update(tag_ids)
        elif len(apple_ids) == 1 and not tag_ids:
            apple_id = next(iter(apple_ids))
            if any(ext != apple_id for ext in other_cat_ids):
                return None, ()
            old_catalog.append(c)
            shared_ids.add(apple_id)
        else:
            return None, ()

    if len(old_catalog) < 1 or len(replacements) != 1 or len(shared_ids) != 1:
        return None, ()
    repl = replacements[0]
    if repl["added_at"] is None:
        return None, ()

    # Verify replacement lifecycle from library_transactions.
    old_del_times = []
    tx_ev_rows = []
    for old in old_catalog:
        txs = tx_by_item.get(old["item_id"], ())
        dels = [(ts, tx_row) for tx_type, ts, tx_row in txs if tx_type == "deleteItems" and ts is not None]
        if not dels:
            return None, ()
        latest_del_ts, latest_del_row = max(dels, key=lambda x: (x[0], x[1]))
        re_adds = [ts for tx_type, ts, _ in txs if tx_type == "addItems" and ts is not None and ts > latest_del_ts]
        if re_adds:
            return None, ()
        old_del_times.append(latest_del_ts)
        tx_ev_rows.append(latest_del_row)

    max_old_deleted = max(old_del_times)
    repl_txs = tx_by_item.get(repl["item_id"], ())
    repl_adds = [(ts, tx_row) for tx_type, ts, tx_row in repl_txs if tx_type == "addItems" and ts is not None]
    if max_old_deleted > repl["added_at"]:
        return None, ()
    repl_start = max([repl["added_at"], *(ts for ts, _ in repl_adds)])
    if repl_adds:
        tx_ev_rows.append(max(repl_adds, key=lambda x: (x[0], x[1]))[1])
    repl_dels = [
        ts for tx_type, ts, _ in repl_txs
        if tx_type == "deleteItems" and ts is not None and ts >= repl_start
    ]
    repl_end = min(repl_dels) if repl_dels else None

    # Validate metadata consensus, rejections, and bridge conflicts.
    meta, conflicting_bridge = _check_metadata_and_bridge(
        candidates, bridge_rows, rejected_pairs
    )
    if meta is None:
        return None, conflicting_bridge

    # Reject overlapping named playback of the same song during replacement window.
    dur = candidates[0]["duration_ms"]
    if repl_end is None:
        overlap = db.execute("""
            SELECT 1
            FROM st_activity_events ne
            JOIN st_observations no ON no.row_id = ne.event_id
            LEFT JOIN st_tracks nt ON nt.track_id = ne.track_id
            WHERE ne.item_type IS DISTINCT FROM 'AGGREGATE_NON_CATALOG_PLAY_TIME'
              AND ne.start_utc >= ?
              AND (
                  ne.direct_recording_id = ?
                  OR nt.recording_id = ?
                  OR (no.duration_ms = ? AND no.title_key = ?)
              )
            LIMIT 1
        """, [max_old_deleted, rec_id, rec_id, dur, meta["title_key"]]).fetchone()
    else:
        overlap = db.execute("""
            SELECT 1
            FROM st_activity_events ne
            JOIN st_observations no ON no.row_id = ne.event_id
            LEFT JOIN st_tracks nt ON nt.track_id = ne.track_id
            WHERE ne.item_type IS DISTINCT FROM 'AGGREGATE_NON_CATALOG_PLAY_TIME'
              AND ne.start_utc >= ?
              AND ne.start_utc < ?
              AND (
                  ne.direct_recording_id = ?
                  OR nt.recording_id = ?
                  OR (no.duration_ms = ? AND no.title_key = ?)
              )
            LIMIT 1
        """, [max_old_deleted, repl_end, rec_id, rec_id, dur, meta["title_key"]]).fetchone()
    if overlap is not None:
        return None, ()

    return {
        **meta,
        "mode": "direct_recording",
        "recording_id": rec_id,
        "track_id": None,
        "tx_ev_rows": tuple(sorted(set(tx_ev_rows))),
        "min_event_exclusive": max_old_deleted,
        "min_event_inclusive": repl_start,
        "max_event_exclusive": repl_end,
    }, ()


def _resolve_duplicates(db):
    elig_dup_durs = [
        row[0]
        for row in db.execute("""
            SELECT duration_ms
            FROM lm_duration_groups
            WHERE lib_count > 1
              AND eligible_count = lib_count
            ORDER BY duration_ms
        """).fetchall()
    ]
    repl_dup_durs = [
        row[0]
        for row in db.execute("""
            SELECT g.duration_ms
            FROM lm_duration_groups g
            WHERE g.lib_count > 1
              AND g.eligible_count < g.lib_count
              AND EXISTS (
                  SELECT 1
                  FROM lm_lib_all l
                  JOIN st_track_identifiers ti ON ti.row_id = l.row_id
                  WHERE l.duration_ms = g.duration_ms
                    AND ti.namespace = 'tag_matched'
              )
            ORDER BY g.duration_ms
        """).fetchall()
    ]
    all_dup_durs = sorted(set(elig_dup_durs) | set(repl_dup_durs))
    if not all_dup_durs:
        return
    elig_dup_set = set(elig_dup_durs)

    cand_cur = db.execute("""
        SELECT l.duration_ms, l.row_id, l.track_id, l.title, l.title_key,
               l.artist, l.artist_key, l.artist_id, l.resolved_artist,
               l.resolved_genre, l.explicit_flag, l.version_label,
               l.recording_id, l.recording_status, l.is_eligible,
               l.track_duration_ms, l.item_id, l.library_ref, l.added_at,
               l.playlist_only, l.purchased, l.catalog_ref, l.catalog_refs,
               l.matched_id_count, l.disposition, l.source_kind, l.availability
        FROM lm_lib_all l
        WHERE l.duration_ms IN (SELECT unnest(?::BIGINT[]))
        ORDER BY l.duration_ms, l.row_id
    """, [all_dup_durs])
    cand_cols = [c[0] for c in cand_cur.description]
    candidates_by_dur = defaultdict(list)
    all_tids = set()
    repl_row_ids = []
    repl_item_ids = []
    for raw in cand_cur.fetchall():
        item = dict(zip(cand_cols, raw))
        candidates_by_dur[item["duration_ms"]].append(item)
        if item["track_id"] is not None:
            all_tids.add(item["track_id"])
        if item["duration_ms"] not in elig_dup_set:
            repl_row_ids.append(item["row_id"])
            repl_item_ids.append(item["item_id"])

    ids_by_row = defaultdict(list)
    tx_by_item = defaultdict(list)
    if repl_row_ids:
        for row_id, ns, ext_id in db.execute("""
            SELECT row_id, namespace, external_id
            FROM st_track_identifiers
            WHERE row_id IN (SELECT unnest(?::BIGINT[]))
              AND namespace IN ('apple_music', 'purchased', 'tag_matched', 'service_matched', 'itunes_lookup_us')
        """, [repl_row_ids]).fetchall():
            ids_by_row[row_id].append((ns, ext_id))
        for item_id, tx_type, occurred_at, tx_row_id in db.execute("""
            SELECT c.item_id, lt.transaction_type, lt.occurred_at, lt.row_id
            FROM lm_lib_all c
            JOIN st_transaction_items ti
              ON ti.item_id = c.item_id
              OR (c.library_ref IS NOT NULL AND ti.item_ref = c.library_ref)
            JOIN st_library_transactions lt ON lt.row_id = ti.transaction_id
            JOIN st_source_rows sr ON sr.row_id = lt.row_id
            JOIN st_sources s ON s.source_id = sr.source_id
            WHERE c.item_id IN (SELECT unnest(?::BIGINT[]))
              AND s.source_kind = 'transactions'
              AND s.availability = 'available'
              AND sr.disposition = 'included'
              AND lt.transaction_type IN ('deleteItems', 'addItems')
        """, [repl_item_ids]).fetchall():
            tx_by_item[item_id].append((tx_type, occurred_at, tx_row_id))

    bridge_cur = db.execute("""
        SELECT bo.duration_ms, bo.row_id, bo.title_key, bo.artist,
               bo.artist_key, bo.version_label, bo.explicit_flag
        FROM st_observations bo
        JOIN st_source_rows bsr ON bsr.row_id = bo.row_id
        JOIN st_sources bs ON bs.source_id = bsr.source_id
        WHERE bs.source_kind = 'music_library'
          AND bs.availability = 'available'
          AND bsr.disposition = 'included'
          AND bo.duration_ms IN (SELECT unnest(?::BIGINT[]))
        ORDER BY bo.duration_ms, bo.row_id
    """, [all_dup_durs])
    bridge_cols = [c[0] for c in bridge_cur.description]
    bridge_by_dur = defaultdict(list)
    for raw in bridge_cur.fetchall():
        item = dict(zip(bridge_cols, raw))
        bridge_by_dur[item["duration_ms"]].append(item)

    rejected_pairs = set()
    if all_tids:
        tid_list = sorted(all_tids)
        for left, right in db.execute("""
            SELECT left_track, right_track
            FROM st_duplicate_candidates
            WHERE status = 'rejected'
              AND left_track IN (SELECT unnest(?::BIGINT[]))
              AND right_track IN (SELECT unnest(?::BIGINT[]))
        """, [tid_list, tid_list]).fetchall():
            rejected_pairs.add((left, right))

    target_cur = db.execute("""
        SELECT t.event_id, t.duration_ms, t.start_utc, t.title, t.title_key,
               t.artist, t.artist_key, t.explicit_flag, t.version_label
        FROM lm_targets t
        WHERE t.duration_ms IN (SELECT unnest(?::BIGINT[]))
        ORDER BY t.duration_ms, t.event_id
    """, [all_dup_durs])
    target_cols = [c[0] for c in target_cur.description]
    targets_by_dur = defaultdict(list)
    for raw in target_cur.fetchall():
        item = dict(zip(target_cols, raw))
        targets_by_dur[item["duration_ms"]].append(item)

    resolved_durs = []
    bridge_conflict_rows = []
    dup_evidence_rows = []
    anchor_track_rows = []
    anchor_artist_rows = []
    event_updates = []

    for dur in all_dup_durs:
        cands = candidates_by_dur[dur]
        is_all_eligible = dur in elig_dup_set
        if is_all_eligible:
            plan, conflicting_bridge = _resolve_duplicate_group(
                cands,
                bridge_by_dur[dur],
                rejected_pairs,
            )
        else:
            plan, conflicting_bridge = _resolve_catalog_tag_replacement(
                db,
                cands,
                bridge_by_dur[dur],
                rejected_pairs,
                ids_by_row,
                tx_by_item,
            )
        if conflicting_bridge:
            for bid in conflicting_bridge:
                bridge_conflict_rows.append((dur, bid))
            if not any(c["is_eligible"] for c in cands):
                for ev in targets_by_dur[dur]:
                    for c in cands:
                        dup_evidence_rows.append((
                            ev["event_id"], "track_id", c["row_id"],
                            MATCH_REASON, "conflicts", False, "tracks", "",
                        ))
            continue
        if plan is None:
            continue

        resolved_durs.append((dur,))
        matched_events = []
        for ev in targets_by_dur[dur]:
            title_ok = ev["title"] is None or (
                ev["title_key"] is not None and ev["title_key"] == plan["title_key"]
            )
            artist_ok = ev["artist"] is None or (
                ev["artist_key"] is not None
                and plan["known_artist_key"] is not None
                and artists_same_set(ev["artist"], plan["known_artist"] or plan["known_artist_key"])
            )
            exp_ok = (
                ev["explicit_flag"] is None
                or plan["known_explicit"] is None
                or ev["explicit_flag"] == plan["known_explicit"]
            )
            ev_norm_ver = normalize_text(ev["version_label"]) if ev["version_label"] else ""
            ver_ok = ev["version_label"] is None or (
                bool(plan["norm_version"]) and ev_norm_ver == plan["norm_version"]
            )
            lifecycle_ok = (
                (plan["min_event_exclusive"] is None or ev["start_utc"] > plan["min_event_exclusive"])
                and (plan["min_event_inclusive"] is None or ev["start_utc"] >= plan["min_event_inclusive"])
                and (plan["max_event_exclusive"] is None or ev["start_utc"] < plan["max_event_exclusive"])
            )
            if title_ok and artist_ok and exp_ok and ver_ok and lifecycle_ok:
                matched_events.append(ev["event_id"])
            else:
                for cand_row_id in plan["candidate_row_ids"]:
                    dup_evidence_rows.append((
                        ev["event_id"], "track_id", cand_row_id,
                        MATCH_REASON, "conflicts", False, "tracks", "",
                    ))

        if not matched_events:
            continue

        if plan["mode"] == "direct_recording":
            target_track_id = None
            target_recording_id = plan["recording_id"]
            link_field = "direct_recording_id"
        elif plan["mode"] == "single_track":
            target_track_id = plan["track_id"]
            target_recording_id = None
            link_field = "track_id"
        else:
            anchor = min(matched_events)
            exists = db.execute(
                "SELECT 1 FROM st_tracks WHERE track_id = ? LIMIT 1", [anchor]
            ).fetchone()
            if exists is not None:
                raise ValueError(f"Inferred song anchor collides with existing track_id {anchor}")
            anchor_track_rows.append((
                anchor, anchor, None, None,
                plan["title"], plan["title_key"], plan["version_label"], plan["genre"],
                None, None, dur, plan["explicit_flag"],
                "unresolved", MATCH_REASON,
            ))
            if plan["artist"] is not None or plan["artist_id"] is not None:
                anchor_artist_rows.append((anchor, 1, plan["artist_id"], plan["artist"], "primary"))
            target_track_id = anchor
            target_recording_id = None
            link_field = "track_id"

        for event_id in matched_events:
            event_updates.append((
                target_track_id, target_recording_id,
                plan["artist_id"], plan["artist"], plan["genre"],
                MATCH_REASON, event_id,
            ))
            for cand_row_id in plan["candidate_row_ids"]:
                dup_evidence_rows.append((
                    event_id, link_field, cand_row_id,
                    MATCH_REASON, "supports", True, "tracks", "",
                ))
            for tx_row_id in plan["tx_ev_rows"]:
                dup_evidence_rows.append((
                    event_id, link_field, tx_row_id,
                    MATCH_REASON, "supports", True, "transactions", "",
                ))
            for cand_row_id in plan["artist_id_ev_rows"]:
                dup_evidence_rows.append((
                    event_id, "artist_id", cand_row_id,
                    MATCH_REASON, "supports", True, "tracks", "",
                ))
            for cand_row_id in plan["artist_ev_rows"]:
                dup_evidence_rows.append((
                    event_id, "resolved_artist", cand_row_id,
                    MATCH_REASON, "supports", True, "tracks", "",
                ))
            for cand_row_id in plan["genre_ev_rows"]:
                dup_evidence_rows.append((
                    event_id, "resolved_genre", cand_row_id,
                    MATCH_REASON, "supports", True, "tracks", "",
                ))

    if resolved_durs:
        db.executemany("INSERT INTO lm_dup_resolved VALUES (?)", resolved_durs)
    if bridge_conflict_rows:
        db.executemany("INSERT INTO lm_dup_bridge_conflicts VALUES (?, ?)", bridge_conflict_rows)
    if anchor_track_rows:
        db.executemany("""
            INSERT INTO st_tracks (
                track_id, source_row, album_id, recording_id,
                title, title_key, version_label, genre,
                disc_no, track_no, duration_ms, explicit_flag,
                recording_status, recording_reason
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, anchor_track_rows)
    if anchor_artist_rows:
        db.executemany("""
            INSERT INTO st_track_artists (
                track_id, credit_no, artist_id, credited_as, credit_role
            ) VALUES (?, ?, ?, ?, ?)
        """, anchor_artist_rows)
    if event_updates:
        db.executemany("""
            UPDATE st_activity_events
            SET track_id = ?,
                direct_recording_id = ?,
                artist_id = ?,
                resolved_artist = ?,
                resolved_genre = ?,
                match_reason = ?
            WHERE event_id = ?
        """, event_updates)
    if dup_evidence_rows:
        db.executemany("""
            INSERT INTO lm_dup_evidence VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """, dup_evidence_rows)


def resolve(db):
    """Attribute unlinked AGGREGATE_NON_CATALOG_PLAY_TIME events in staging.

    Singletons match only when positive observations.duration_ms (full media
    length, never listened activity_events.duration_ms) equals exactly one
    exported library_items track with no catalog, purchase, or playlist-only
    evidence, zero competing same-length library tracks of any kind, zero
    conflicting music_library bridge observations (including cloud_only
    uploads), and agreement on title/artist/explicitness whenever present on
    the event.

    Duplicate-duration groups match only when every same-length library track
    is eligible, all are titled with the same normalized title, artist/version/
    explicitness are compatible, no candidate pair is explicitly rejected, no
    music_library bridge row conflicts with group consensus, and event metadata
    agrees. Groups sharing one confirmed recording link via
    direct_recording_id only; distinct unconfirmed tracks link to a single
    separate inferred song anchor with consensus metadata.
    """
    _drop_temp_tables(db)
    try:
        db.execute(f"""
            CREATE TEMP TABLE lm_targets AS
            SELECT a.event_id,
                   a.start_utc,
                   o.duration_ms,
                   o.title,
                   o.title_key,
                   o.artist,
                   o.artist_key,
                   o.explicit_flag,
                   o.version_label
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
                   o.title,
                   o.title_key,
                   o.artist,
                   o.artist_key,
                   ta.artist_id,
                   coalesce(o.artist, ta.credited_as) AS resolved_artist,
                   coalesce(o.genre, t.genre) AS resolved_genre,
                   coalesce(o.explicit_flag, t.explicit_flag) AS explicit_flag,
                   coalesce(o.version_label, t.version_label) AS version_label,
                   t.recording_id,
                   t.recording_status,
                   t.duration_ms AS track_duration_ms,
                   li.item_id,
                   li.library_ref,
                   li.added_at,
                   li.playlist_only,
                   li.purchased,
                   li.catalog_ref,
                   li.catalog_refs,
                   li.matched_id_count,
                   sr.disposition,
                   s.source_kind,
                   s.availability,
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

            CREATE TEMP TABLE lm_dup_resolved(duration_ms BIGINT);
            CREATE TEMP TABLE lm_dup_bridge_conflicts(duration_ms BIGINT, bridge_row_id BIGINT);
            CREATE TEMP TABLE lm_dup_evidence(
                row_id BIGINT,
                field_name VARCHAR,
                evidence_row BIGINT,
                rule_code VARCHAR,
                direction VARCHAR,
                selected BOOLEAN,
                origin VARCHAR,
                external_id VARCHAR
            );
        """)

        _resolve_duplicates(db)

        db.execute(f"""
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
                -- Selected supporting evidence for matched singleton events.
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

                -- Duplicate-group selected supports and event-mismatch conflicts.
                SELECT de.row_id,
                       de.field_name,
                       de.evidence_row,
                       de.direction,
                       de.selected,
                       de.origin
                FROM lm_dup_evidence de

                UNION ALL

                -- Unselected conflicts: unresolved multi-track same-length library
                -- collisions involving at least one eligible noncatalog track.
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
                  AND NOT EXISTS (
                      SELECT 1 FROM lm_dup_resolved dr
                      WHERE dr.duration_ms = t.duration_ms
                  )

                UNION ALL

                -- Unselected conflicts: duplicate-duration group vetoed by bridge.
                SELECT t.event_id AS row_id,
                       'track_id' AS field_name,
                       dbc.bridge_row_id AS evidence_row,
                       'conflicts' AS direction,
                       false AS selected,
                       'music_library' AS origin
                FROM lm_targets t
                JOIN lm_dup_bridge_conflicts dbc USING (duration_ms)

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
