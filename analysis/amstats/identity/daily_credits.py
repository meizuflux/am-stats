"""Resolve source credits separately from library placement."""
from collections import defaultdict
import re

from amstats.identity.match import (
    DURATION_TOLERANCE_MS,
    normalize_text,
    purchase_masked_title_match,
    strip_single_trailing_qual,
)
from amstats.storage.duckdb_bulk import insert_rows


def credit_splits(description):
    for match in re.finditer(" - ", description):
        artist, title = description[:match.start()].strip(), description[match.end():].strip()
        if artist and title:
            yield artist, title


def hour_credit(description, hours):
    """Require a single consistent split across every reported UTC end hour."""
    if not hours:
        return None
    choices = set()
    for titles in hours.values():
        hits = set()
        for artist, title in credit_splits(description):
            key = normalize_text(title)
            if key in titles:
                hits.add(("exact_title", artist, title))
            # Preserve the full qualifier. A shorter activity title can suggest
            # a boundary but cannot establish which version was played.
            base = strip_single_trailing_qual(key)
            if base and base in titles:
                hits.add(("qualified_title", artist, title))
        if len(hits) != 1:
            return None
        choices.update(hits)
    return next(iter(choices)) if len(choices) == 1 else None



def _purchase_match(artist, title, purchase, events):
    """Require an independent playback pattern before overriding an alias dispute."""
    tid, credit, name, album, length = purchase
    if not tid or not album or not length or not credit or not name or not events:
        return None
    a, t = normalize_text(artist), normalize_text(title)
    masked = purchase_masked_title_match(name, t)
    if a == credit and t == name:
        rule = "purchase_repeated_credit"
    elif a == credit and masked:
        rule = "purchase_repeated_mask"
    elif t == name and a != credit:
        rule = "purchase_activity_credit"
    else:
        return None
    matches = {}
    albums = set()
    for key, rows in events.items():
        for eid, actual, release, duration, target, performer in rows:
            if actual != t:
                continue
            if (target not in (None, tid) or not duration or not release
                    or abs(duration - length) > DURATION_TOLERANCE_MS
                    or performer not in (None, credit, a)):
                return None
            if rule == "purchase_activity_credit" and target != tid:
                return None
            if masked and release != album:
                return None
            matches[key] = eid
            albums.add(release)
    if (len(albums) == 1 and len({day for day, _ in matches}) >= 2
            and 10 * len(matches) >= 9 * len(events)):
        return rule, tid, matches.values()


def recover(db, utc_end):
    """Propose (raw_track_id, rule, target) for disputed credits; also write
    recovered_credits and support evidence.

    Eligible rows are those still undecided by higher tiers, read from the
    daily_decided view. A purchase with repeated support proposes purchase_*;
    otherwise a disputed row with a history credit proposes daily_only."""
    db.execute("""
        CREATE TEMP TABLE recovered_credits(
            anchor BIGINT PRIMARY KEY, artist VARCHAR, title VARCHAR, title_key VARCHAR,
            original_rule VARCHAR)
    """)
    pending = db.execute("""
        SELECT m.raw_track_id, m.anchor, m.rule, o.artist, o.title, o.description,
               p.track_id, lib.artist_key, lib.title_key, lib.album_key, lib.duration_ms
        FROM daily_decided m JOIN st_observations o ON o.row_id=m.anchor
        LEFT JOIN aliases p ON p.namespace='purchased' AND p.external_id=m.raw_track_id
        LEFT JOIN st_observations lib ON lib.row_id=p.track_id
        WHERE (m.rule IN ('credit_conflict','identifier_conflict')
               OR (m.rule='daily_only' AND o.title IS NULL))
          AND o.description IS NOT NULL
    """).fetchall()
    if not pending:
        return []
    history = {}
    for rid, norm_desc in db.execute("""
        SELECT row_id, norm_desc FROM ev_history_credits
        WHERE origin='track_play_history' AND norm_desc IS NOT NULL
        ORDER BY row_id
    """).fetchall():
        history.setdefault(norm_desc, rid)

    by_id = defaultdict(dict)
    if utc_end:
        # Restrict activity to relevant end hours before materializing evidence.
        missing = set()
        for raw, day, hour, *event in db.execute("""
            WITH needed AS (
                SELECT DISTINCT d.raw_track_id, d.source_day,
                       unnest(CASE WHEN len(d.reported_hours)>0 THEN d.reported_hours
                                   ELSE [NULL] END) AS h
                FROM st_daily_track_counts d JOIN daily_decided m USING(raw_track_id)
                JOIN st_observations o ON o.row_id=m.anchor
                WHERE m.rule IN ('credit_conflict','identifier_conflict')
                   OR (m.rule='daily_only' AND o.title IS NULL)
            )
            SELECT raw_track_id, source_day, h, event_id, o.title_key, o.album_key,
                   o.duration_ms, e.track_id, o.artist_key
            FROM needed LEFT JOIN (st_activity_events e JOIN st_observations o
                  ON e.event_id=o.row_id AND o.title_key IS NOT NULL)
              ON end_utc::DATE=source_day AND hour(end_utc)=h AND end_utc>=start_utc
            ORDER BY event_id
        """).fetchall():
            if hour is None:
                missing.add(raw)
            else:
                bucket = by_id[raw].setdefault((day, hour), [])
                if event[0] is not None:
                    bucket.append(event)
        for raw in missing:
            by_id.pop(raw, None)

    recovered, updates, support = [], [], []
    for raw, anchor, rule, artist, title, description, *purchase in pending:
        hours = by_id[raw]
        history_row = history.get(normalize_text(description))
        credit_rule, evidence = "history_description", []
        if not artist or not title:
            split = hour_credit(description, {k: {e[1] for e in v} for k, v in hours.items()})
            if not split:
                continue
            credit_rule, artist, title = split
            key = normalize_text(title)
            if credit_rule == "qualified_title":
                key = strip_single_trailing_qual(key) or key
            evidence = [e[0] for rows in hours.values() for e in rows if e[1] == key]
        if rule != "daily_only":
            if not history_row:
                continue
            support.append((anchor, "credit", history_row, "history_description", "supports",
                            True, "track_play_history", ""))
            match = _purchase_match(artist, title, purchase, hours)
            if match:
                reason, tid, ids = match
                updates.append((reason, tid, raw))
                support.extend((anchor, "purchase_support", eid, reason, "supports", True,
                                "activity", "") for eid in ids)
                continue
            updates.append(("daily_only", None, raw))
        recovered.append((anchor, artist, title, normalize_text(title), rule))
        support.extend((anchor, "credit", eid, credit_rule, "supports", True, "activity", "")
                       for eid in evidence)
    insert_rows(db, "recovered_credits", recovered)
    insert_rows(db, "st_field_evidence", support)
    return [(raw, rule, target) for rule, target, raw in updates]

