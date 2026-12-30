"""Focused synthetic tests for catalog_recovery.resolve(db)."""

from __future__ import annotations

from pathlib import Path
import unittest

import duckdb

from amstats.identity import catalog_recovery
from amstats.ingestion.library import normalize_text
from amstats.storage import facts


def _make_staging_db() -> duckdb.DuckDBPyConnection:
    db = duckdb.connect(":memory:")
    schema_path = Path(facts.__file__).with_name("schema.sql")
    db.execute(schema_path.read_text())
    tables = (
        "sources",
        "source_rows",
        "observations",
        "artists",
        "albums",
        "recordings",
        "tracks",
        "track_artists",
        "album_artists",
        "track_identifiers",
        "library_items",
        "playlists",
        "playlist_items",
        "favorites",
        "library_transactions",
        "transaction_items",
        "activity_events",
        "daily_track_counts",
        "field_evidence",
        "duplicate_candidates",
    )
    for table in tables:
        db.execute(f"CREATE TEMP TABLE st_{table} AS SELECT * FROM {table} LIMIT 0")
    # Standard available sources.
    db.executemany(
        "INSERT INTO st_sources (source_id, source_kind, availability) VALUES (?, ?, 'available')",
        [
            (1, "tracks"),
            (2, "itunes_lookup_us"),
            (3, "music_library"),
            (4, "activity"),
        ],
    )
    return db


class _Builder:
    def __init__(self, db: duckdb.DuckDBPyConnection):
        self.db = db
        self.next_row = 1
        self.next_item = 1
        self.next_artist = 100
        self.next_album = 200
        self.artist_ids: dict[str, int] = {}
        self.album_ids: dict[str, int] = {}

    def _sr(self, source_id: int) -> int:
        rid = self.next_row
        self.next_row += 1
        self.db.execute(
            "INSERT INTO st_source_rows (row_id, source_id, ordinal, subrow, disposition) "
            "VALUES (?, ?, ?, 0, 'included')",
            [rid, source_id, rid],
        )
        return rid

    def _obs(
        self,
        rid: int,
        title: str,
        album: str | None,
        artist: str | None,
        duration_ms: int | None,
        explicit_flag: bool | None = None,
    ) -> None:
        self.db.execute(
            "INSERT INTO st_observations "
            "(row_id, title, title_key, album, album_key, artist, artist_key, duration_ms, explicit_flag) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
                rid,
                title,
                normalize_text(title) or None,
                album,
                normalize_text(album) or None if album else None,
                artist,
                normalize_text(artist) or None if artist else None,
                duration_ms,
                explicit_flag,
            ],
        )

    def add_saved_track(
        self,
        title: str,
        album: str,
        artist: str,
        duration_ms: int,
        *,
        cat_ids: tuple[str, ...] = ("1001",),
        namespaces: tuple[str, ...] = ("apple_music", "purchased"),
        explicit_flag: bool | None = None,
        genre: str | None = "Electronic",
        track_id: int | None = None,
        album_table_title: str | None = None,
    ) -> tuple[int, int]:
        rid = self._sr(1)
        tid = rid if track_id is None else track_id
        self._obs(rid, title, album, artist, duration_ms, explicit_flag)

        art_key = normalize_text(artist)
        if art_key not in self.artist_ids:
            aid = self.next_artist
            self.next_artist += 1
            self.artist_ids[art_key] = aid
            self.db.execute(
                "INSERT INTO st_artists (artist_id, source_row, name, name_key) VALUES (?, ?, ?, ?)",
                [aid, rid, artist, art_key],
            )
        artist_id = self.artist_ids[art_key]

        alb_title = album_table_title if album_table_title is not None else album
        alb_key = normalize_text(alb_title)
        if alb_key not in self.album_ids:
            alid = self.next_album
            self.next_album += 1
            self.album_ids[alb_key] = alid
            self.db.execute(
                "INSERT INTO st_albums (album_id, source_row, title, title_key) VALUES (?, ?, ?, ?)",
                [alid, rid, alb_title, alb_key],
            )
        album_id = self.album_ids[alb_key]

        if track_id is None:
            self.db.execute(
                "INSERT INTO st_tracks "
                "(track_id, source_row, album_id, title, title_key, genre, duration_ms, explicit_flag, "
                " recording_status, recording_reason) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'unresolved', 'insufficient_evidence')",
                [tid, rid, album_id, title, normalize_text(title), genre, duration_ms, explicit_flag],
            )
            self.db.execute(
                "INSERT INTO st_track_artists (track_id, credit_no, artist_id, credited_as, credit_role) "
                "VALUES (?, 1, ?, ?, 'primary')",
                [tid, artist_id, artist],
            )

        item_id = self.next_item
        self.next_item += 1
        self.db.execute(
            "INSERT INTO st_library_items (item_id, row_id, item_kind, track_id, album_id, artist_id) "
            "VALUES (?, ?, 'track', ?, ?, ?)",
            [item_id, rid, tid, album_id, artist_id],
        )
        for cid in cat_ids:
            for ns in namespaces:
                self.db.execute(
                    "INSERT INTO st_track_identifiers (row_id, namespace, external_id, match_status, reason) "
                    "VALUES (?, ?, ?, 'unresolved', 'pending')",
                    [rid, ns, cid],
                )
        return tid, rid

    def add_itunes(
        self,
        title: str,
        album: str,
        artist: str,
        duration_ms: int,
        cat_id: str = "1001",
        *,
        explicit_flag: bool | None = None,
    ) -> int:
        rid = self._sr(2)
        self._obs(rid, title, album, artist, duration_ms, explicit_flag)
        self.db.execute(
            "INSERT INTO st_track_identifiers (row_id, namespace, external_id, match_status, reason) "
            "VALUES (?, 'itunes_lookup_us', ?, 'unresolved', 'pending')",
            [rid, cat_id],
        )
        return rid

    def add_bridge(
        self,
        title: str,
        album: str,
        artist: str,
        duration_ms: int,
        *,
        explicit_flag: bool | None = None,
    ) -> int:
        rid = self._sr(3)
        self._obs(rid, title, album, artist, duration_ms, explicit_flag)
        return rid

    def add_event(
        self,
        title: str,
        album: str | None,
        duration_ms: int,
        *,
        artist: str | None = None,
        explicit_flag: bool | None = None,
        match_reason: str = "no_release_match",
        track_id: int | None = None,
        direct_recording_id: int | None = None,
        item_type: str = "ITUNES_STORE_CONTENT",
        library_match: str = "unmatched",
        listen_ms: int = 12345,
        artist_id: int | None = None,
        resolved_artist: str | None = None,
        resolved_genre: str | None = None,
    ) -> int:
        rid = self._sr(4)
        self._obs(rid, title, album, artist, duration_ms, explicit_flag)
        self.db.execute(
            "INSERT INTO st_activity_events "
            "(event_id, duration_ms, item_type, track_id, direct_recording_id, artist_id, "
            " resolved_artist, resolved_genre, library_match, match_reason) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
                rid,
                listen_ms,
                item_type,
                track_id,
                direct_recording_id,
                artist_id,
                resolved_artist,
                resolved_genre,
                library_match,
                match_reason,
            ],
        )
        return rid


class CatalogRecoveryTests(unittest.TestCase):
    def setUp(self) -> None:
        self.db = _make_staging_db()
        self.b = _Builder(self.db)

    def tearDown(self) -> None:
        self.db.close()

    def _event_state(self, event_id: int):
        return self.db.execute(
            "SELECT track_id, direct_recording_id, artist_id, resolved_artist, resolved_genre, "
            "       item_id, library_match, match_reason "
            "FROM st_activity_events WHERE event_id = ?",
            [event_id],
        ).fetchone()

    def _assert_evidence_valid(self, event_id: int) -> None:
        bad = self.db.execute(
            """
            SELECT e.* FROM st_field_evidence e
            JOIN st_source_rows sr ON sr.row_id = e.evidence_row
            JOIN st_sources s ON s.source_id = sr.source_id
            WHERE e.row_id = ? AND s.source_kind IS DISTINCT FROM e.origin
            """,
            [event_id],
        ).fetchall()
        self.assertEqual(bad, [])
        missing = self.db.execute(
            """
            WITH req AS (
                SELECT event_id AS row_id, 'track_id' AS field_name FROM st_activity_events
                  WHERE event_id = ? AND track_id IS NOT NULL
                UNION ALL
                SELECT event_id, 'artist_id' FROM st_activity_events
                  WHERE event_id = ? AND artist_id IS NOT NULL
                UNION ALL
                SELECT event_id, 'resolved_artist' FROM st_activity_events
                  WHERE event_id = ? AND resolved_artist IS NOT NULL
                UNION ALL
                SELECT event_id, 'resolved_genre' FROM st_activity_events
                  WHERE event_id = ? AND resolved_genre IS NOT NULL
            )
            SELECT * FROM req ANTI JOIN (
                SELECT row_id, field_name FROM st_field_evidence WHERE selected
            ) USING(row_id, field_name)
            """,
            [event_id, event_id, event_id, event_id],
        ).fetchall()
        self.assertEqual(missing, [])

    def test_feat_release_recovery_positive_and_idempotent(self):
        tid, saved_rid = self.b.add_saved_track(
            "Pulse Signal Feat. Guest Alpha", "Album One", "Artist A", 200_000, cat_ids=("9001",)
        )
        it_rid = self.b.add_itunes(
            "Pulse Signal Feat. Guest Alpha", "Album One", "Artist A", 200_000, cat_id="9001"
        )
        ev = self.b.add_event("Pulse Signal feat. ゲスト", "Album One", 200_060)

        res = catalog_recovery.resolve(self.db)
        self.assertEqual(res, {"events": 1, "tracks": 1, "by_rule": {"catalog_feat_release_match": 1}})

        state = self._event_state(ev)
        self.assertEqual(state[0], tid)
        self.assertIsNone(state[1])  # direct_recording_id untouched
        self.assertIsNotNone(state[2])  # artist_id populated
        self.assertEqual(state[3], "Artist A")
        self.assertEqual(state[4], "Electronic")
        self.assertIsNone(state[5])  # item_id NOT claimed
        self.assertEqual(state[6], "unmatched")  # library_match NOT claimed
        self.assertEqual(state[7], "catalog_feat_release_match")

        ev_rows = self.db.execute(
            "SELECT field_name, evidence_row, origin, external_id, rule_code, direction, selected "
            "FROM st_field_evidence WHERE row_id = ? ORDER BY field_name, origin",
            [ev],
        ).fetchall()
        self.assertIn(("track_id", saved_rid, "tracks", "9001", "catalog_feat_release_match", "supports", True), ev_rows)
        self.assertIn(("track_id", it_rid, "itunes_lookup_us", "9001", "catalog_feat_release_match", "supports", True), ev_rows)
        self._assert_evidence_valid(ev)

        # Idempotent on repeat run, no temp tables leaked.
        self.assertEqual(catalog_recovery.resolve(self.db), {"events": 0, "tracks": 0, "by_rule": {}})
        self.assertEqual(
            self.db.execute(
                "SELECT table_name FROM information_schema.tables "
                "WHERE table_schema='temp' AND table_name LIKE 'catalog_%'"
            ).fetchall(),
            [],
        )

    def test_masked_release_recovery_positive(self):
        tid, _ = self.b.add_saved_track(
            "Loud W****d", "Album Two", "Artist B", 180_000, cat_ids=("9002",), genre="Hip-Hop"
        )
        self.b.add_itunes("Loud W****d", "Album Two", "Artist B", 180_000, cat_id="9002")
        self.b.add_bridge("Loud W****d", "Album Two", "Artist B", 180_000)
        ev = self.b.add_event("Loud Worrdd", "Album Two", 180_050)

        res = catalog_recovery.resolve(self.db)
        self.assertEqual(res, {"events": 1, "tracks": 1, "by_rule": {"catalog_masked_release_match": 1}})
        self.assertEqual(self._event_state(ev)[0], tid)
        self.assertEqual(self._event_state(ev)[7], "catalog_masked_release_match")
        self._assert_evidence_valid(ev)

    def test_rejects_localized_title_mismatch_on_album_duration_alone(self):
        self.b.add_saved_track("Romanized Title", "Album Three", "Artist C", 219_667, cat_ids=("9003",))
        self.b.add_itunes("Romanized Title", "Album Three", "Artist C", 219_667, cat_id="9003")
        ev = self.b.add_event("邦題 - Romanized Title", "Album Three", 219_730)

        res = catalog_recovery.resolve(self.db)
        self.assertEqual(res["events"], 0)
        self.assertIsNone(self._event_state(ev)[0])
        self.assertEqual(self._event_state(ev)[7], "no_release_match")

    def test_rejects_version_risk_qualifier_mismatch(self):
        self.b.add_saved_track(
            "Echoes (feat. Guest) [Remix]", "Album Four", "Artist D", 227_067, cat_ids=("9004",), explicit_flag=True
        )
        self.b.add_itunes(
            "Echoes (feat. Guest) [Remix]", "Album Four", "Artist D", 227_067, cat_id="9004", explicit_flag=True
        )
        ev = self.b.add_event("Echoes (feat. Guest)", "Album Four", 227_066)

        res = catalog_recovery.resolve(self.db)
        self.assertEqual(res["events"], 0)
        self.assertIsNone(self._event_state(ev)[0])

    def test_rejects_trailing_version_hidden_after_feat(self):
        self.b.add_saved_track(
            "Echoes feat. Guest (Extended)", "Album Four B", "Artist D", 227_000, cat_ids=("9005",)
        )
        self.b.add_itunes(
            "Echoes feat. Guest (Extended)", "Album Four B", "Artist D", 227_000, cat_id="9005"
        )
        ev = self.b.add_event("Echoes feat. Guest", "Album Four B", 227_000)
        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        self.assertIsNone(self._event_state(ev)[0])

    def test_rejects_one_sided_feat_and_with_word(self):
        self.b.add_saved_track("Track X (feat. Guest)", "Album Five", "Artist E", 190_000, cat_ids=("9006",))
        self.b.add_itunes("Track X (feat. Guest)", "Album Five", "Artist E", 190_000, cat_id="9006")
        ev1 = self.b.add_event("Track X", "Album Five", 190_000)

        self.b.add_saved_track("Dance", "Album Six", "Artist F", 195_000, cat_ids=("9007",))
        self.b.add_itunes("Dance", "Album Six", "Artist F", 195_000, cat_id="9007")
        ev2 = self.b.add_event("Dance with Me", "Album Six", 195_000)

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        self.assertIsNone(self._event_state(ev1)[0])
        self.assertIsNone(self._event_state(ev2)[0])

    def test_rejects_missing_or_discordant_catalog_ids(self):
        # Saved only (no iTunes row).
        self.b.add_saved_track("Solo Feat. One", "Alb S1", "Artist S", 150_000, cat_ids=("9101",))
        ev1 = self.b.add_event("Solo feat. 二", "Alb S1", 150_000)

        # Saved ID != iTunes ID.
        self.b.add_saved_track("Dual Feat. One", "Alb S2", "Artist S", 155_000, cat_ids=("9102",))
        self.b.add_itunes("Dual Feat. One", "Alb S2", "Artist S", 155_000, cat_id="9199")
        ev2 = self.b.add_event("Dual feat. 二", "Alb S2", 155_000)

        # Multiple saved IDs on the same track.
        self.b.add_saved_track("Multi Feat. One", "Alb S3", "Artist S", 160_000, cat_ids=("9103", "9104"))
        self.b.add_itunes("Multi Feat. One", "Alb S3", "Artist S", 160_000, cat_id="9103")
        ev3 = self.b.add_event("Multi feat. 二", "Alb S3", 160_000)

        # Cross-album saved track claiming the same catalog ID.
        self.b.add_saved_track("Cross Feat. One", "Alb S4", "Artist S", 165_000, cat_ids=("9105",))
        self.b.add_saved_track("Cross Feat. One", "Alb S4 Other", "Artist S", 165_000, cat_ids=("9105",))
        self.b.add_itunes("Cross Feat. One", "Alb S4", "Artist S", 165_000, cat_id="9105")
        ev4 = self.b.add_event("Cross feat. 二", "Alb S4", 165_000)

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        for ev in (ev1, ev2, ev3, ev4):
            self.assertIsNone(self._event_state(ev)[0])

    def test_rejects_competing_album_duration_row_in_any_source(self):
        # Competing bridge row with different artist at same album+duration.
        self.b.add_saved_track("Clash Feat. A", "Alb C1", "Artist One", 200_000, cat_ids=("9201",))
        self.b.add_itunes("Clash Feat. A", "Alb C1", "Artist One", 200_000, cat_id="9201")
        self.b.add_bridge("Clash Feat. A", "Alb C1", "Artist Two", 200_200)
        ev1 = self.b.add_event("Clash feat. B", "Alb C1", 200_050)

        # Competing iTunes row with different catalog ID at same album+duration.
        self.b.add_saved_track("Other Feat. A", "Alb C2", "Artist One", 210_000, cat_ids=("9202",))
        self.b.add_itunes("Other Feat. A", "Alb C2", "Artist One", 210_000, cat_id="9202")
        self.b.add_itunes("Unrelated Song", "Alb C2", "Artist One", 210_500, cat_id="9203")
        ev2 = self.b.add_event("Other feat. B", "Alb C2", 210_100)

        # Two conflicting iTunes rows claiming the same catalog ID.
        self.b.add_saved_track("Split Feat. A", "Alb C3", "Artist One", 220_000, cat_ids=("9204",))
        self.b.add_itunes("Split Feat. A", "Alb C3", "Artist One", 220_000, cat_id="9204", explicit_flag=True)
        self.b.add_itunes("Split Feat. A", "Alb C3", "Artist One", 220_000, cat_id="9204", explicit_flag=False)
        ev3 = self.b.add_event("Split feat. B", "Alb C3", 220_000)

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        for ev in (ev1, ev2, ev3):
            self.assertIsNone(self._event_state(ev)[0])

    def test_rejects_duration_over_tolerance_and_cross_or_missing_album(self):
        self.b.add_saved_track("Drift Feat. A", "Alb D1", "Artist D", 200_000, cat_ids=("9301",))
        self.b.add_itunes("Drift Feat. A", "Alb D1", "Artist D", 200_000, cat_id="9301")
        ev1 = self.b.add_event("Drift feat. B", "Alb D1", 201_001)
        ev2 = self.b.add_event("Drift feat. B", "Alb D1 Single", 200_000)
        ev3 = self.b.add_event("Drift feat. B", None, 200_000)

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        for ev in (ev1, ev2, ev3):
            self.assertIsNone(self._event_state(ev)[0])

    def test_preserves_existing_conflict_vetoes_and_links(self):
        self.b.add_saved_track("Veto Feat. A", "Alb V1", "Artist V", 180_000, cat_ids=("9401",))
        self.b.add_itunes("Veto Feat. A", "Alb V1", "Artist V", 180_000, cat_id="9401")
        ev_mc = self.b.add_event("Veto feat. B", "Alb V1", 180_000, match_reason="metadata_conflict")
        ev_mp = self.b.add_event("Veto feat. B", "Alb V1", 180_000, match_reason="multiple_placements")
        ev_linked = self.b.add_event("Veto feat. B", "Alb V1", 180_000, track_id=777, match_reason="release_match")

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        self.assertEqual(self._event_state(ev_mc)[7], "metadata_conflict")
        self.assertIsNone(self._event_state(ev_mc)[0])
        self.assertEqual(self._event_state(ev_mp)[7], "multiple_placements")
        self.assertIsNone(self._event_state(ev_mp)[0])
        self.assertEqual(self._event_state(ev_linked)[0], 777)

    def test_rejects_explicit_and_artist_conflicts(self):
        self.b.add_saved_track("Flagged Feat. A", "Alb F1", "Artist X", 180_000, cat_ids=("9501",), explicit_flag=True)
        self.b.add_itunes("Flagged Feat. A", "Alb F1", "Artist X", 180_000, cat_id="9501", explicit_flag=True)
        ev_exp = self.b.add_event("Flagged feat. B", "Alb F1", 180_000, explicit_flag=False)
        ev_art = self.b.add_event("Flagged feat. B", "Alb F1", 180_000, artist="Different Artist")

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        self.assertIsNone(self._event_state(ev_exp)[0])
        self.assertIsNone(self._event_state(ev_art)[0])

    def test_rejects_non_alpha_or_partial_masking(self):
        self.b.add_saved_track("Track 2**1", "Alb M1", "Artist M", 180_000, cat_ids=("9601",))
        self.b.add_itunes("Track 2**1", "Alb M1", "Artist M", 180_000, cat_id="9601")
        ev1 = self.b.add_event("Track 2001", "Alb M1", 180_000)

        self.b.add_saved_track("Loud W*rr*d", "Alb M2", "Artist M", 180_000, cat_ids=("9602",))
        self.b.add_itunes("Loud W*rr*d", "Alb M2", "Artist M", 180_000, cat_id="9602")
        ev2 = self.b.add_event("Loud Worrdd", "Alb M2", 180_000)

        self.assertEqual(catalog_recovery.resolve(self.db)["events"], 0)
        self.assertIsNone(self._event_state(ev1)[0])
        self.assertIsNone(self._event_state(ev2)[0])


if __name__ == "__main__":
    unittest.main()
