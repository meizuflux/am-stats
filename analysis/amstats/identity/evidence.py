"""Unified read-only evidence index built from staging before resolution.

Every table here aggregates independent source observations (library supplements,
offline US iTunes catalog, Music library bridge, play history, album containers).
Nothing in this module mutates facts, links membership, or reads Daily-recovered
credits back into Play Activity matching.
"""

from amstats.ingestion.library import normalize_text
from amstats.storage.duckdb_bulk import insert_rows

PROFANE_WORDS = frozenset({
    "fuck", "fucks", "fucked", "fucker", "fuckers", "fuckin", "fucking",
    "motherfuck", "motherfucker", "motherfuckers", "motherfuckin", "motherfucking",
    "shit", "shits", "shitty", "bullshit",
    "bitch", "bitches", "bitchin", "bitching",
    "asshole", "assholes", "bastard", "bastards",
    "cunt", "cunts", "dick", "dicks", "cock", "cocks", "pussy", "pussies",
    "nigga", "niggas", "nigger", "niggers", "fag", "fags", "faggot", "faggots",
    "whore", "whores", "slut", "sluts", "piss", "pissed", "damn", "damned",
    "dickhead", "dipshit", "dumbass", "jackass", "shithead",
})
_EDGE_PUNCT = "()[]{}.,!?;:\"'`’"


def masked_title_match(left, right):
    """True when one normalized title masks interior letters of a known profanity with '*'."""
    if not left or not right or left == right or len(left) != len(right):
        return False
    if "*" not in left and "*" not in right:
        return False

    def fits(raw, masked):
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
            raw_parts = raw_tok.split("/")
            masked_parts = masked_tok.split("/")
            if len(raw_parts) != len(masked_parts):
                return False
            for raw_part, masked_part in zip(raw_parts, masked_parts):
                if len(raw_part) != len(masked_part):
                    return False
                if "*" not in masked_part:
                    if raw_part != masked_part:
                        return False
                    continue
                core_raw = raw_part.strip(_EDGE_PUNCT)
                core_masked = masked_part.strip(_EDGE_PUNCT)
                if (len(core_raw) < 4
                        or core_raw not in PROFANE_WORDS
                        or len(core_raw) != len(core_masked)
                        or core_masked[0] != core_raw[0]
                        or core_masked[-1] != core_raw[-1]
                        or any(ch != "*" for ch in core_masked[1:-1])):
                    return False
                # Surrounding punctuation must still match identically.
                if raw_part.replace(core_raw, "") != masked_part.replace(core_masked, ""):
                    return False
                stars += len(core_masked) - 2
        return stars >= 2

    return fits(left, right) or fits(right, left)

TABLES = (
    "ev_supplements",
    "ev_itunes_by_id",
    "ev_history_credits",
    "ev_album_containers",
)


def build(db):
    """Materialize normalized evidence views over staging tables."""
    drop(db)
    db.execute("""
        CREATE TEMP TABLE ev_supplements AS
        SELECT o.row_id, s.source_kind AS origin, i.external_id AS catalog_id,
               r.reason AS file_provenance,
               o.title, o.title_key, o.artist, o.artist_key,
               o.album, o.album_key, o.genre, o.duration_ms, o.isrc,
               o.explicit_flag, o.disc_no, o.track_no, o.release_date
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        LEFT JOIN st_track_identifiers i
          ON i.row_id=o.row_id AND i.namespace=s.source_kind
        WHERE s.source_kind IN ('itunes_lookup_us', 'music_library')
          AND s.availability='available'
          AND o.artist_key IS NOT NULL
          AND o.title_key IS NOT NULL;

        CREATE TEMP TABLE ev_itunes_by_id AS
        SELECT catalog_id,
               min(row_id) AS evidence_row,
               CASE WHEN count(DISTINCT title_key)=1 THEN min(title_key) END AS title_key,
               CASE WHEN count(DISTINCT artist_key)=1 THEN min(artist_key) END AS artist_key,
               CASE WHEN count(DISTINCT album_key) FILTER (WHERE album_key IS NOT NULL)=1
                    THEN min(album_key) END AS album_key,
               CASE WHEN count(DISTINCT explicit_flag) FILTER (WHERE explicit_flag IS NOT NULL)=1
                    THEN bool_or(explicit_flag) END AS explicit_flag,
               count(DISTINCT explicit_flag) FILTER (WHERE explicit_flag IS NOT NULL) > 1 AS explicit_conflict,
               CASE WHEN count(DISTINCT disc_no) FILTER (WHERE disc_no IS NOT NULL)=1
                    THEN min(disc_no) END AS disc_no,
               CASE WHEN count(DISTINCT track_no) FILTER (WHERE track_no IS NOT NULL)=1
                    THEN min(track_no) END AS track_no,
               CASE WHEN count(DISTINCT release_date) FILTER (WHERE release_date IS NOT NULL)=1
                    THEN min(release_date) END AS release_date,
               CASE WHEN count(DISTINCT genre) FILTER (WHERE genre IS NOT NULL)=1
                    THEN min(genre) END AS genre,
               CASE WHEN count(DISTINCT duration_ms) FILTER (WHERE duration_ms IS NOT NULL)=1
                    THEN min(duration_ms) END AS duration_ms
        FROM ev_supplements
        WHERE origin='itunes_lookup_us' AND catalog_id IS NOT NULL
        GROUP BY catalog_id;

        CREATE TEMP TABLE ev_album_containers AS
        SELECT o.row_id, o.artist_key, o.album_key
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        WHERE s.source_kind='container_details_album'
          AND s.availability='available'
          AND r.disposition='included'
          AND o.artist_key IS NOT NULL
          AND o.album_key IS NOT NULL;
    """)

    history_rows = db.execute("""
        SELECT o.row_id, s.source_kind, o.description, o.duration_ms
        FROM st_observations o
        JOIN st_source_rows r USING(row_id)
        JOIN st_sources s USING(source_id)
        WHERE s.source_kind IN ('track_play_history', 'recently_played_tracks')
          AND s.availability='available'
          AND o.description IS NOT NULL
        ORDER BY CASE s.source_kind WHEN 'track_play_history' THEN 0 ELSE 1 END, o.row_id
    """).fetchall()
    db.execute("""
        CREATE TEMP TABLE ev_history_credits(
            row_id BIGINT, origin VARCHAR, norm_desc VARCHAR, duration_ms BIGINT
        )
    """)
    if history_rows:
        insert_rows(
            db,
            "ev_history_credits",
            (
                (rid, origin, normalize_text(desc), dur)
                for rid, origin, desc, dur in history_rows
            ),
        )


def drop(db):
    for name in TABLES:
        db.execute(f"DROP TABLE IF EXISTS temp.{name}")
