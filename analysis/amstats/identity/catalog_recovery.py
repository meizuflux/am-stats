"""Independently safe release recovery from concordant catalog evidence.

Runs immediately after ``activity.resolve_activity(stage.db)`` and BEFORE
daily linking. Reads staging tables only and writes only to
``st_activity_events`` and ``st_field_evidence``.

Never promotes:
  - localized title mismatches + album/duration alone,
  - audio-version / remix / live / edit mismatches,
  - artist-only or album-only candidates,
  - conflicting saved/iTunes/bridge candidates or existing conflict vetoes,
  - speculative library membership (``item_id`` and ``library_match`` stay untouched),
  - cross-album/missing-album matches as releases or recordings without event IDs.
"""

from __future__ import annotations

import collections
import re
from typing import Any

from amstats.identity.match import (
    DURATION_TOLERANCE_MS,
    EDGE_PUNCT,
    artists_same_set,
    has_audio_variant_risk,
    has_version_album_marker,
    masked_title_match,
)
from amstats.storage.duckdb_bulk import insert_rows

RULE_FEAT_RELEASE = "catalog_feat_release_match"
RULE_MASKED_RELEASE = "catalog_masked_release_match"

_FEAT_ONLY_BRACKET_RE = re.compile(
    r"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring)\b[^\)\]]*[\)\]]",
    re.IGNORECASE,
)
_FEAT_ONLY_TRAILING_RE = re.compile(
    r"\s+(?:feat\.?|ft\.?|featuring)\s+.+$",
    re.IGNORECASE,
)
_EXTRA_VERSION_RISK_RE = re.compile(r"\bextended\b", re.IGNORECASE)


def _has_version_risk(text: str | None) -> bool:
    return (
        has_audio_variant_risk(text)
        or has_version_album_marker(text)
        or bool(_EXTRA_VERSION_RISK_RE.search(text or ""))
    )


def _strip_feat_only(title_key: str | None) -> tuple[str, bool]:
    """Strip explicit feat./ft./featuring qualifiers only."""
    if not title_key:
        return "", False
    cleaned, n_bracket = _FEAT_ONLY_BRACKET_RE.subn("", title_key)
    cleaned, n_trailing = _FEAT_ONLY_TRAILING_RE.subn("", cleaned)
    base = " ".join(cleaned.split()).strip()
    return base, (n_bracket + n_trailing) > 0


def _feat_release_match(left: str | None, right: str | None) -> bool:
    """True when both titles carry feat./ft./featuring and match identically without it."""
    if not left or not right or left == right:
        return False
    left_base, left_has_feat = _strip_feat_only(left)
    right_base, right_has_feat = _strip_feat_only(right)
    if not (left_has_feat and right_has_feat):
        return False
    return bool(left_base) and left_base == right_base


def _structural_masked_title_match(left: str | None, right: str | None) -> bool:
    """True for exact-length interior '*' censoring of alphabetic words."""
    if masked_title_match(left, right):
        return True
    if not left or not right or left == right or len(left) != len(right):
        return False
    if "*" not in left and "*" not in right:
        return False

    def _fits(raw: str, masked: str) -> bool:
        if "*" not in masked:
            return False
        raw_tokens, masked_tokens = raw.split(" "), masked.split(" ")
        if len(raw_tokens) != len(masked_tokens):
            return False
        stars = 0
        for raw_tok, masked_tok in zip(raw_tokens, masked_tokens):
            if len(raw_tok) != len(masked_tok):
                return False
            if "*" not in masked_tok:
                if raw_tok != masked_tok:
                    return False
                continue
            raw_parts, masked_parts = raw_tok.split("/"), masked_tok.split("/")
            if len(raw_parts) != len(masked_parts):
                return False
            for raw_part, masked_part in zip(raw_parts, masked_parts):
                if len(raw_part) != len(masked_part):
                    return False
                if "*" not in masked_part:
                    if raw_part != masked_part:
                        return False
                    continue
                core_raw = raw_part.strip(EDGE_PUNCT)
                core_masked = masked_part.strip(EDGE_PUNCT)
                if (
                    len(core_raw) < 4
                    or not core_raw.isalpha()
                    or len(core_raw) != len(core_masked)
                    or core_masked[0] != core_raw[0]
                    or core_masked[-1] != core_raw[-1]
                    or any(ch != "*" for ch in core_masked[1:-1])
                    or raw_part.replace(core_raw, "") != masked_part.replace(core_masked, "")
                ):
                    return False
                stars += len(core_masked) - 2
        return stars >= 2

    return _fits(left, right) or _fits(right, left)


def _compatible_flag(left: Any, right: Any) -> bool:
    return left is None or right is None or bool(left) == bool(right)


def _compatible_artist(left: str | None, right: str | None) -> bool:
    if not left or not right:
        return False
    return artists_same_set(left, right)


def _release_rule(event_title_key: str, cand_title_key: str) -> str | None:
    """Classify an exact-album title relationship eligible for release recovery."""
    if event_title_key == cand_title_key:
        return None
    if _has_version_risk(event_title_key) != _has_version_risk(cand_title_key):
        return None
    if _feat_release_match(event_title_key, cand_title_key):
        return RULE_FEAT_RELEASE
    if _structural_masked_title_match(event_title_key, cand_title_key):
        return RULE_MASKED_RELEASE
    return None


def resolve(db) -> dict[str, Any]:
    """Recover safe release links for unresolved ``no_release_match`` events.

    Requires exact album match, duration delta <= ``DURATION_TOLERANCE_MS``
    across event/saved/iTunes observations, zero competing rows on the same
    ``(album_key, duration)`` window across saved library, iTunes US cache, and
    Music Library bridge, unambiguous concordant saved + iTunes catalog ID,
    compatible explicit/artist/version metadata, and either dual-sided
    ``feat.``/``ft.``/``featuring`` normalization or structural interior-``*``
    masking.
    """
    pending = db.execute(
        """
        SELECT a.event_id, o.title_key, o.album_key,
               o.artist, o.artist_key, o.duration_ms, o.explicit_flag,
               a.artist_id, a.resolved_artist, a.resolved_genre
        FROM st_activity_events a
        JOIN st_observations o ON o.row_id = a.event_id
        WHERE a.track_id IS NULL
          AND a.direct_recording_id IS NULL
          AND a.match_reason = 'no_release_match'
          AND coalesce(a.item_type, 'ITUNES_STORE_CONTENT') = 'ITUNES_STORE_CONTENT'
          AND o.title_key IS NOT NULL AND trim(o.title_key) <> ''
          AND o.album_key IS NOT NULL AND trim(o.album_key) <> ''
          AND o.duration_ms IS NOT NULL AND o.duration_ms > 0
        ORDER BY a.event_id
        """
    ).fetchall()
    if not pending:
        return {"events": 0, "tracks": 0, "by_rule": {}}

    album_keys = sorted({row[2] for row in pending})

    # Saved library track rows on candidate albums (staging tables only).
    saved_rows = db.execute(
        """
        SELECT li.track_id, li.row_id, t.source_row,
               o.title_key, o.album_key, o.artist, o.artist_key,
               o.duration_ms, coalesce(o.explicit_flag, t.explicit_flag) AS explicit_flag,
               c.artist_id, coalesce(c.credited_as, o.artist) AS display_artist,
               t.genre, al.title_key AS album_table_key
        FROM st_library_items li
        JOIN st_tracks t ON t.track_id = li.track_id
        JOIN st_source_rows sr ON sr.row_id = t.source_row
        JOIN st_sources s ON s.source_id = sr.source_id
        JOIN st_observations o ON o.row_id = li.row_id
        LEFT JOIN st_albums al ON al.album_id = t.album_id
        LEFT JOIN st_track_artists c ON c.track_id = t.track_id AND c.credit_no = 1
        WHERE li.item_kind = 'track'
          AND s.source_kind = 'tracks'
          AND s.availability = 'available'
          AND o.album_key IN (SELECT unnest(?))
          AND o.title_key IS NOT NULL
          AND o.artist_key IS NOT NULL
          AND o.duration_ms IS NOT NULL AND o.duration_ms > 0
        ORDER BY li.track_id, li.row_id
        """,
        [album_keys],
    ).fetchall()
    if not saved_rows:
        return {"events": 0, "tracks": 0, "by_rule": {}}

    saved_by_album: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    saved_row_ids = set()
    saved_track_ids = set()
    for r in saved_rows:
        if r[12] is not None and r[12] != r[4]:
            continue
        rec = {
            "kind": "tracks",
            "track_id": r[0],
            "row_id": r[1],
            "source_row": r[2],
            "title_key": r[3],
            "album_key": r[4],
            "artist": r[5] or r[6],
            "artist_key": r[6],
            "duration_ms": r[7],
            "explicit_flag": r[8],
            "artist_id": r[9],
            "display_artist": r[10],
            "genre": r[11],
        }
        saved_by_album[rec["album_key"]].append(rec)
        saved_row_ids.add(rec["row_id"])
        saved_track_ids.add(rec["track_id"])

    if not saved_row_ids:
        return {"events": 0, "tracks": 0, "by_rule": {}}

    # Collect saved catalog IDs for all library items belonging to candidate tracks.
    saved_ids_by_track: dict[int, set[str]] = collections.defaultdict(set)
    for tid, ext in db.execute(
        """
        SELECT li.track_id, ti.external_id
        FROM st_library_items li
        JOIN st_track_identifiers ti ON ti.row_id = li.row_id
        WHERE li.item_kind = 'track'
          AND li.track_id IN (SELECT unnest(?))
          AND ti.namespace IN ('apple_music', 'purchased')
          AND ti.external_id IS NOT NULL AND trim(ti.external_id) <> ''
        """,
        [sorted(saved_track_ids)],
    ).fetchall():
        saved_ids_by_track[tid].add(ext)

    candidate_cat_ids = sorted({cid for cids in saved_ids_by_track.values() for cid in cids})
    if not candidate_cat_ids:
        return {"events": 0, "tracks": 0, "by_rule": {}}

    # Cross-album check: every saved library item claiming a candidate catalog ID.
    saved_tracks_by_cat_id: dict[str, set[int]] = collections.defaultdict(set)
    for ext, tid in db.execute(
        """
        SELECT ti.external_id, li.track_id
        FROM st_track_identifiers ti
        JOIN st_library_items li ON li.row_id = ti.row_id
        WHERE li.item_kind = 'track'
          AND ti.namespace IN ('apple_music', 'purchased')
          AND ti.external_id IN (SELECT unnest(?))
        """,
        [candidate_cat_ids],
    ).fetchall():
        saved_tracks_by_cat_id[ext].add(tid)

    # All iTunes US rows claiming candidate catalog IDs (global concordance check).
    itunes_by_cat_id: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    for r in db.execute(
        """
        SELECT ti.external_id, o.row_id, o.title_key, o.album_key,
               o.artist, o.artist_key, o.duration_ms, o.explicit_flag
        FROM st_track_identifiers ti
        JOIN st_observations o ON o.row_id = ti.row_id
        JOIN st_source_rows sr ON sr.row_id = o.row_id
        JOIN st_sources s ON s.source_id = sr.source_id
        WHERE ti.namespace = 'itunes_lookup_us'
          AND s.source_kind = 'itunes_lookup_us'
          AND s.availability = 'available'
          AND ti.external_id IN (SELECT unnest(?))
        ORDER BY o.row_id
        """,
        [candidate_cat_ids],
    ).fetchall():
        itunes_by_cat_id[r[0]].append(
            {
                "kind": "itunes_lookup_us",
                "catalog_id": r[0],
                "row_id": r[1],
                "title_key": r[2],
                "album_key": r[3],
                "artist": r[4] or r[5],
                "artist_key": r[5],
                "duration_ms": r[6],
                "explicit_flag": r[7],
            }
        )

    # All supplement rows (iTunes US + Music Library bridge) on candidate albums
    # to veto competing recordings sharing (album_key, duration window).
    supp_by_album: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    for r in db.execute(
        """
        SELECT s.source_kind, o.row_id, o.title_key, o.album_key,
               o.artist, o.artist_key, o.duration_ms, o.explicit_flag,
               ti.external_id
        FROM st_observations o
        JOIN st_source_rows sr ON sr.row_id = o.row_id
        JOIN st_sources s ON s.source_id = sr.source_id
        LEFT JOIN st_track_identifiers ti
          ON ti.row_id = o.row_id AND ti.namespace = s.source_kind
        WHERE s.source_kind IN ('itunes_lookup_us', 'music_library')
          AND s.availability = 'available'
          AND o.album_key IN (SELECT unnest(?))
          AND o.duration_ms IS NOT NULL AND o.duration_ms > 0
        ORDER BY s.source_kind, o.row_id
        """,
        [album_keys],
    ).fetchall():
        supp_by_album[r[3]].append(
            {
                "kind": r[0],
                "row_id": r[1],
                "title_key": r[2],
                "album_key": r[3],
                "artist": r[4] or r[5],
                "artist_key": r[5],
                "duration_ms": r[6],
                "explicit_flag": r[7],
                "catalog_id": r[8],
            }
        )

    def _validated_winner(
        ev_tk: str,
        ev_ak: str,
        ev_artist: str | None,
        ev_artist_key: str | None,
        ev_dur: int,
        ev_exp: Any,
    ) -> tuple[str, dict[str, Any], str, int] | None:
        saved_hits = [
            r
            for r in saved_by_album.get(ev_ak, ())
            if abs(r["duration_ms"] - ev_dur) <= DURATION_TOLERANCE_MS
        ]
        if not saved_hits:
            return None
        track_ids = {r["track_id"] for r in saved_hits}
        if len(track_ids) != 1:
            return None
        winner = saved_hits[0]
        if any(
            r["title_key"] != winner["title_key"]
            or not _compatible_artist(r["artist"], winner["artist"])
            or not _compatible_flag(r["explicit_flag"], winner["explicit_flag"])
            or abs(r["duration_ms"] - winner["duration_ms"]) > DURATION_TOLERANCE_MS
            for r in saved_hits[1:]
        ):
            return None

        rule_code = _release_rule(ev_tk, winner["title_key"])
        if rule_code is None:
            return None

        # Event-level artist and explicitness compatibility.
        ev_art = ev_artist or ev_artist_key
        if ev_art and not _compatible_artist(ev_art, winner["artist"]):
            return None
        if not _compatible_flag(ev_exp, winner["explicit_flag"]):
            return None

        # Unambiguous single saved catalog ID, claimed by no other saved track.
        track_cat_ids = saved_ids_by_track.get(winner["track_id"], set())
        if len(track_cat_ids) != 1:
            return None
        cat_id = next(iter(track_cat_ids))
        if saved_tracks_by_cat_id.get(cat_id, set()) != {winner["track_id"]}:
            return None

        # Concordant iTunes US rows claiming the exact same catalog ID.
        it_rows = itunes_by_cat_id.get(cat_id, ())
        if not it_rows:
            return None
        it_explicits = {r["explicit_flag"] for r in it_rows if r["explicit_flag"] is not None}
        if len(it_explicits) > 1:
            return None
        for ir in it_rows:
            if (
                ir["title_key"] != winner["title_key"]
                or ir["album_key"] != winner["album_key"]
                or not _compatible_artist(ir["artist"], winner["artist"])
                or ir["duration_ms"] is None
                or ir["duration_ms"] <= 0
                or abs(ir["duration_ms"] - winner["duration_ms"]) > DURATION_TOLERANCE_MS
                or abs(ir["duration_ms"] - ev_dur) > DURATION_TOLERANCE_MS
                or not _compatible_flag(ir["explicit_flag"], winner["explicit_flag"])
                or not _compatible_flag(ir["explicit_flag"], ev_exp)
            ):
                return None

        # Every competing supplement row in the (album_key, duration) window must agree.
        for sr in supp_by_album.get(ev_ak, ()):
            if abs(sr["duration_ms"] - ev_dur) > DURATION_TOLERANCE_MS:
                continue
            if sr["kind"] == "itunes_lookup_us" and sr["catalog_id"] != cat_id:
                return None
            if (
                sr["title_key"] != winner["title_key"]
                or not _compatible_artist(sr["artist"], winner["artist"])
                or not _compatible_flag(sr["explicit_flag"], winner["explicit_flag"])
                or not _compatible_flag(sr["explicit_flag"], ev_exp)
                or abs(sr["duration_ms"] - winner["duration_ms"]) > DURATION_TOLERANCE_MS
            ):
                return None

        return rule_code, winner, cat_id, it_rows[0]["row_id"]

    updates = []
    evidence_rows = []
    promoted_tracks = set()
    by_rule: collections.Counter[str] = collections.Counter()

    for (
        event_id,
        ev_tk,
        ev_ak,
        ev_artist,
        ev_artist_key,
        ev_dur,
        ev_exp,
        cur_artist_id,
        cur_resolved_artist,
        cur_resolved_genre,
    ) in pending:
        match = _validated_winner(ev_tk, ev_ak, ev_artist, ev_artist_key, ev_dur, ev_exp)
        if match is None:
            continue
        rule_code, winner, cat_id, it_row_id = match
        new_artist_id = cur_artist_id if cur_artist_id is not None else winner["artist_id"]
        new_artist = cur_resolved_artist if cur_resolved_artist is not None else winner["display_artist"]
        new_genre = cur_resolved_genre if cur_resolved_genre is not None else winner["genre"]

        updates.append((event_id, winner["track_id"], new_artist_id, new_artist, new_genre, rule_code))
        evidence_rows.append(
            (event_id, "track_id", winner["source_row"], rule_code, "supports", True, "tracks", cat_id)
        )
        evidence_rows.append(
            (event_id, "track_id", it_row_id, rule_code, "supports", True, "itunes_lookup_us", cat_id)
        )
        if cur_artist_id is None and new_artist_id is not None:
            evidence_rows.append(
                (event_id, "artist_id", winner["source_row"], rule_code, "supports", True, "tracks", cat_id)
            )
        if cur_resolved_artist is None and new_artist is not None:
            evidence_rows.append(
                (event_id, "resolved_artist", winner["source_row"], rule_code, "supports", True, "tracks", cat_id)
            )
        if cur_resolved_genre is None and new_genre is not None:
            evidence_rows.append(
                (event_id, "resolved_genre", winner["source_row"], rule_code, "supports", True, "tracks", cat_id)
            )
        promoted_tracks.add(winner["track_id"])
        by_rule[rule_code] += 1

    if not updates:
        return {"events": 0, "tracks": 0, "by_rule": {}}

    tmp_table = "temp.catalog_recovery_updates"
    db.execute(f"DROP TABLE IF EXISTS {tmp_table}")
    db.execute(
        f"""
        CREATE TEMP TABLE catalog_recovery_updates (
            event_id BIGINT PRIMARY KEY,
            track_id BIGINT NOT NULL,
            artist_id BIGINT,
            resolved_artist VARCHAR,
            resolved_genre VARCHAR,
            match_reason VARCHAR NOT NULL
        )
        """
    )
    try:
        insert_rows(db, "catalog_recovery_updates", updates, threshold=1)
        db.execute(
            """
            UPDATE st_activity_events a SET
                track_id = u.track_id,
                artist_id = u.artist_id,
                resolved_artist = u.resolved_artist,
                resolved_genre = u.resolved_genre,
                match_reason = u.match_reason
            FROM catalog_recovery_updates u
            WHERE a.event_id = u.event_id
            """
        )
        db.executemany(
            """
            INSERT INTO st_field_evidence
              (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            evidence_rows,
        )
    finally:
        db.execute(f"DROP TABLE IF EXISTS {tmp_table}")

    return {
        "events": len(updates),
        "tracks": len(promoted_tracks),
        "by_rule": dict(by_rule),
    }


__all__ = [
    "RULE_FEAT_RELEASE",
    "RULE_MASKED_RELEASE",
    "resolve",
]
