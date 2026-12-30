"""Unified read-only evidence index built from staging before resolution.

Every table here aggregates independent source observations (library supplements,
offline US iTunes catalog, Music library bridge, play history, album containers).
Nothing in this module mutates facts, links membership, or reads Daily-recovered
credits back into Play Activity matching.
"""

from amstats.ingestion.library import normalize_text
from amstats.storage.duckdb_bulk import insert_rows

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
