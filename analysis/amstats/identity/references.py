"""Link favorites, playlists and transactions through typed references.

Each rule: propose candidates, decide the unambiguous ones (GROUP BY ... HAVING),
apply with UPDATE, then record evidence. Statement order matters.
"""

from amstats.identity.match import normalize_text
from amstats.storage.duckdb_bulk import insert_rows


def favorites(db):
    _favorite_labels(db)
    _favorite_tracks(db)
    _favorite_entities(db, "artist", "name_key", "artists")
    _favorite_entities(db, "album", "title_key", "albums")
    _favorite_playlists(db)


def library_links(db):
    _item_refs(db)
    _playlist_items(db)
    _transaction_items(db)
    _playlist_context(db)


def _favorite_labels(db):
    # The item reference is polymorphic. Never use digits alone as a target.
    labels = db.execute("""SELECT f.row_id,o.description FROM st_favorites f
                           JOIN st_observations o USING(row_id)""").fetchall()
    db.execute("CREATE TEMP TABLE favorite_labels(row_id BIGINT, label VARCHAR)")
    insert_rows(db, "favorite_labels", ((rid, normalize_text(value)) for rid,value in labels))


def _favorite_evidence(db, field, rule, origin):
    db.execute(f"""
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT row_id,'{field}',{field},'{rule}','supports',true,'{origin}',''
          FROM st_favorites WHERE {field} IS NOT NULL
    """)


def _favorite_tracks(db):
    # Decide: alias hit plus matching artist-title label (type must be a song).
    db.execute("""
        UPDATE st_favorites f SET track_id=a.track_id
          FROM aliases a JOIN st_observations o ON a.track_id=o.row_id
          JOIN favorite_labels l ON l.label=o.artist_key||' - '||o.title_key
          WHERE f.row_id=l.row_id AND lower(f.favorite_type) IN ('song','track')
            AND a.namespace IN ('apple_music','purchased') AND a.external_id=f.target_ref
    """)
    _favorite_evidence(db, "track_id", "favorite_catalog_credit", "tracks")


def _favorite_entities(db, entity, key, origin):
    # Decide: catalog refs naming exactly one artist or album. Apply: label must match.
    db.execute(f"""
        UPDATE st_favorites f SET {entity}_id=c.target
          FROM (
            SELECT external_id, min(target) AS target, min(label) AS label
            FROM (
              SELECT DISTINCT unnest(coalesce(i.catalog_refs, [])) AS external_id,
                     e.{entity}_id AS target, e.{key} AS label
              FROM st_{origin} e
              JOIN st_library_{origin} i ON i.row_id=e.source_row
              WHERE i.catalog_refs IS NOT NULL
            )
            GROUP BY external_id HAVING count(*)=1
          ) c
          JOIN favorite_labels l ON c.label=l.label
          WHERE f.row_id=l.row_id AND lower(f.favorite_type)='{entity}' AND f.target_ref=c.external_id
    """)
    _favorite_evidence(db, f"{entity}_id", "favorite_reference_label", origin)


def _favorite_playlists(db):
    playlist_titles = db.execute("""
        SELECT DISTINCT p.playlist_id, r.ref, p.title FROM st_playlists p,
          unnest([p.playlist_ref, p.public_ref]) AS r(ref)
        WHERE NOT p.imported AND r.ref IS NOT NULL
    """).fetchall()
    db.execute("CREATE TEMP TABLE playlist_favorite_labels(playlist_id BIGINT, external_id VARCHAR, label VARCHAR)")
    insert_rows(db, "playlist_favorite_labels",
                ((pid, pref, normalize_text(title)) for pid, pref, title in playlist_titles))
    # Decide: one playlist per reference. Apply: label must match too.
    db.execute("""
        UPDATE st_favorites f SET playlist_id=c.target
          FROM (SELECT external_id, min(playlist_id) AS target, min(label) AS label
                FROM playlist_favorite_labels GROUP BY external_id HAVING count(DISTINCT playlist_id)=1) c
          JOIN favorite_labels l ON c.label=l.label
          WHERE f.row_id=l.row_id AND lower(f.favorite_type)='playlist' AND f.target_ref=c.external_id
    """)
    _favorite_evidence(db, "playlist_id", "favorite_reference_label", "playlists")


def _item_refs(db):
    # Propose: library/catalog/purchased refs. Decide: no unresolved row, one track.
    # item_id is kept only when the ref names one item.
    db.execute("""
        CREATE TEMP TABLE item_refs AS
          WITH all_refs AS (
            SELECT library_ref AS ref, 'library_ref' AS reason, item_id, track_id
            FROM st_library_tracks WHERE library_ref IS NOT NULL
            UNION ALL
            SELECT DISTINCT ti.external_id AS ref,
                   CASE ti.namespace WHEN 'apple_music' THEN 'catalog_ref' ELSE 'purchased_ref' END AS reason,
                   li.item_id, li.track_id
            FROM st_track_identifiers ti
            JOIN st_library_tracks li ON li.row_id=ti.row_id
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
          WHERE unresolved_rows=0 AND track_count=1
    """)


def _playlist_items(db):
    db.execute("""
        UPDATE st_playlist_items p SET item_id=i.item_id, track_id=i.track_id,
          match_reason=i.reason FROM item_refs i
          WHERE p.item_ref=i.ref AND p.import_item_id IS NULL
    """)
    db.execute("""
        UPDATE st_playlist_items p SET track_id=i.track_id,
          match_reason=CASE WHEN i.track_id IS NOT NULL THEN 'library_ref'
                            ELSE 'unlinked_import_item' END
          FROM st_import_tracks i
          WHERE p.import_item_id=i.import_item_id
            AND p.match_reason='pending'
    """)
    db.execute("UPDATE st_playlist_items SET match_reason='unknown_or_conflicting_ref' WHERE match_reason='pending'")
    db.execute("""
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT p.row_id,'item_id',p.item_id,p.match_reason,'supports',true,
                 'tracks',''
          FROM st_playlist_items p WHERE p.item_id IS NOT NULL UNION ALL
          SELECT p.row_id,'import_item_id',p.import_item_id,p.match_reason,'supports',true,
                 'imports',''
          FROM st_playlist_items p WHERE p.import_item_id IS NOT NULL UNION ALL
          SELECT p.row_id,'track_id',coalesce(p.item_id,p.import_item_id,p.track_id),p.match_reason,'supports',true,
                 CASE WHEN p.import_item_id IS NOT NULL THEN 'imports' ELSE 'tracks' END,''
          FROM st_playlist_items p
          WHERE p.track_id IS NOT NULL
    """)


def _transaction_items(db):
    # Decide: unambiguous ref and no identifier pointing at another track.
    db.execute("""
        UPDATE st_transaction_items t SET item_id=i.item_id FROM item_refs i
          WHERE t.operation IN ('track','track_ref','append','playlist_item') AND t.item_ref=i.ref
          AND i.item_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM st_track_identifiers x JOIN aliases a USING(namespace,external_id)
             WHERE x.row_id=t.row_id AND a.track_id IS DISTINCT FROM i.track_id)
    """)
    db.execute("""
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT t.row_id,'item_id',t.item_id,coalesce(i.reason,'library_ref'),'supports',true,'tracks',''
          FROM st_transaction_items t LEFT JOIN item_refs i ON t.item_ref=i.ref AND t.item_id=i.item_id
          WHERE t.item_id IS NOT NULL
    """)


def _playlist_context(db):
    # Decide: playlist or public refs naming exactly one native playlist.
    db.execute("""
        CREATE TEMP TABLE playlist_refs AS SELECT ref AS playlist_ref, min(playlist_id) playlist_id
          FROM (SELECT DISTINCT p.playlist_id, r.ref FROM st_playlists p,
                  unnest([p.playlist_ref, p.public_ref]) AS r(ref)
                WHERE NOT p.imported AND r.ref IS NOT NULL)
          GROUP BY ref HAVING count(*)=1
    """)
    db.execute("""
        UPDATE st_library_transactions t SET playlist_id=p.playlist_id FROM playlist_refs p
          WHERE t.playlist_ref=p.playlist_ref
    """)
    db.execute("""
        UPDATE st_activity_events a SET playlist_id=p.playlist_id FROM playlist_refs p
          WHERE a.playlist_ref=p.playlist_ref AND upper(a.context_type) LIKE '%PLAYLIST%'
    """)
    db.execute("""
        INSERT INTO st_field_evidence (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
          SELECT row_id,'playlist_id',playlist_id,'playlist_ref','supports',true,'playlists',''
          FROM st_library_transactions WHERE playlist_id IS NOT NULL UNION ALL
          SELECT event_id,'playlist_id',playlist_id,'playlist_context','supports',true,'playlists',''
          FROM st_activity_events WHERE playlist_id IS NOT NULL
    """)
