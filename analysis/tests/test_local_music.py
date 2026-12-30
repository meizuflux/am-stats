import json
import unittest
from unittest import mock

from amstats.identity import local_music
from amstats.ingestion import library
from amstats.storage import facts
from tests import test_facts as fixtures


class LocalMusicFixture(fixtures.FactFixture):
    def _event(self, *, ts, play_ms, media_ms, item_type="AGGREGATE_NON_CATALOG_PLAY_TIME",
               song="", artist="", album=""):
        return {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Item Type": item_type,
            "Event Start Timestamp": ts,
            "Event End Timestamp": ts,
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": str(play_ms),
            "Media Duration In Milliseconds": "" if media_ms is None else str(media_ms),
            "Song Name": song,
            "Artist Name": artist,
            "Album Name": album,
        }

    def _track(self, *, tid, title, artist="ArtistA", album="Local Album",
               genre="Local Files", duration_ms=145815, playlist_only=False,
               purchased=False, apple_id=None, purchased_id=None,
               tag_matched_id=None, catalog_refs=None):
        row = {
            "Track Identifier": tid,
            "Title": title,
            "Track Duration": duration_ms,
            "Playlist Only Track": playlist_only,
            "Is Purchased": purchased,
        }
        if artist is not None:
            row["Artist"] = artist
        if album is not None:
            row["Album"] = album
        if genre is not None:
            row["Genre"] = genre
        if apple_id is not None:
            row["Apple Music Track Identifier"] = apple_id
        if purchased_id is not None:
            row["Purchased Track Identifier"] = purchased_id
        if tag_matched_id is not None:
            row["Tag Matched Track Identifier"] = tag_matched_id
        if catalog_refs is not None:
            row["Catalog Identifiers - Track"] = catalog_refs
        return row

    def _write_bridge(self, tracks):
        path = self.root / "music-library.json"
        path.write_text(json.dumps({"schemaVersion": 1, "tracks": tracks}), encoding="utf-8")
        return path

    def _run_staged_local_music(self, *, music_library=None, utc_end=True,
                                pre_stage_hook=None, resolve_twice=False):
        """Exercise the production facts.build -> attribution.resolve -> local_music.resolve path."""
        supplements = {"music_library": music_library} if music_library is not None else None
        if pre_stage_hook is None and not resolve_twice:
            return facts.build(
                self.db, self.root, "test", resolve=True, utc_end=utc_end, supplements=supplements
            )
        real_resolve = local_music.resolve

        def wrapped(db):
            if pre_stage_hook is not None:
                pre_stage_hook(db)
            real_resolve(db)
            if resolve_twice:
                real_resolve(db)

        with mock.patch.object(local_music, "resolve", side_effect=wrapped):
            return facts.build(
                self.db, self.root, "test", resolve=True, utc_end=utc_end, supplements=supplements
            )


class LocalMusicTests(LocalMusicFixture):
    def test_matches_unique_noncatalog_saved_track_and_preserves_invariants(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Playboi Carti"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(
                tid="lib1",
                title="Cancùn",
                artist="Playboi Carti",
                album="NEON! [Lionel Scott]",
                genre="Local Files",
                duration_ms=145815,
            ),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.DAILY_TRACKS_CSV, [{
            "Media type": "AUDIO",
            "Date Played": "20260102",
            "Hours": "0",
            "Track Description": "Playboi Carti - Cancùn",
            "Track Identifier": "999999",
            "Play Count": "1",
            "Skip Count": "0",
        }])
        events = [
            # Exact match, partial listen duration
            self._event(ts="2026-01-01T10:00:00Z", play_ms=60000, media_ms=145815),
            # Exact match, full listen duration
            self._event(ts="2026-01-01T11:00:00Z", play_ms=145815, media_ms=145815),
            # Listened duration matches, media duration differs -> MUST NOT match
            self._event(ts="2026-01-01T12:00:00Z", play_ms=145815, media_ms=200000),
            # +1 ms off -> MUST NOT match (no tolerance)
            self._event(ts="2026-01-01T13:00:00Z", play_ms=10000, media_ms=145816),
            # -1 ms off -> MUST NOT match (no tolerance)
            self._event(ts="2026-01-01T14:00:00Z", play_ms=10000, media_ms=145814),
            # Zero / missing media duration -> MUST NOT match
            self._event(ts="2026-01-01T15:00:00Z", play_ms=10000, media_ms=0),
            self._event(ts="2026-01-01T16:00:00Z", play_ms=10000, media_ms=None),
            # Non-AGGREGATE item types -> MUST NOT match
            self._event(ts="2026-01-01T17:00:00Z", play_ms=10000, media_ms=145815, item_type="STREAM"),
            self._event(ts="2026-01-01T18:00:00Z", play_ms=10000, media_ms=145815, item_type="ITUNES_STORE_CONTENT"),
        ]
        self.csv(library.PLAY_ACTIVITY_CSV, events)
        bridge = self._write_bridge([{
            "title": "Cancùn",
            "artist": "Playboi Carti",
            "album": "NEON! [Lionel Scott]",
            "genre": "Local Files",
            "durationMs": 145815,
            "isCloud": True,
            "hasLocalFile": False,
        }])

        self._run_staged_local_music(music_library=bridge)

        rows = self.query("""
            SELECT a.start_utc::VARCHAR, a.duration_ms, o.duration_ms,
                   a.track_id, a.direct_recording_id, a.item_id, a.library_match,
                   a.artist_id, a.resolved_artist, a.resolved_genre, a.match_reason,
                   o.title, o.artist, o.album
            FROM activity_events a
            JOIN observations o ON o.row_id = a.event_id
            ORDER BY a.start_utc
        """)
        self.assertEqual(len(rows), len(events))
        # Exact millisecond conservation.
        self.assertEqual(sum(r[1] for r in rows), sum(int(e["Play Duration Milliseconds"]) for e in events))

        # Only first two events match.
        for r in rows[:2]:
            self.assertIsNotNone(r[3])  # track_id
            self.assertIsNone(r[4])     # direct_recording_id
            self.assertIsNone(r[5])     # item_id (no library membership)
            self.assertEqual(r[6], "unmatched")
            self.assertIsNotNone(r[7])  # artist_id
            self.assertEqual(r[8], "Playboi Carti")
            self.assertEqual(r[9], "Local Files")
            self.assertEqual(r[10], "local_duration_inferred")
            # Raw observation preserved as NULL.
            self.assertIsNone(r[11])
            self.assertIsNone(r[12])
            self.assertIsNone(r[13])
        self.assertEqual(rows[0][3], rows[1][3])

        for r in rows[2:]:
            self.assertIsNone(r[3])
            self.assertIsNone(r[8])
            self.assertIsNone(r[9])
            self.assertNotEqual(r[10], "local_duration_inferred")

        # Selected field_evidence present for matched events.
        ev_rows = self.query("""
            SELECT e.field_name, e.direction, e.selected, e.origin, count(*)
            FROM field_evidence e
            WHERE e.rule_code = 'local_duration_inferred'
            GROUP BY ALL
            ORDER BY e.field_name
        """)
        self.assertEqual(ev_rows, [
            ("artist_id", "supports", True, "tracks", 2),
            ("resolved_artist", "supports", True, "tracks", 2),
            ("resolved_genre", "supports", True, "tracks", 2),
            ("track_id", "supports", True, "tracks", 2),
        ])

        # No new plays, no daily matches, no recordings, no library membership changes.
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])
        self.assertEqual(self.query("SELECT match_reason, local_day FROM daily_track_counts"), [("daily_only", None)])

    def test_abstains_on_catalog_purchase_tag_matched_and_playlist_only_tracks(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(tid="t1", title="CatID", duration_ms=100001, apple_id="101"),
            self._track(tid="t2", title="PurchID", duration_ms=100002, purchased_id="102"),
            self._track(tid="t3", title="PurchFlag", duration_ms=100003, purchased=True),
            self._track(tid="t4", title="CatRef", duration_ms=100004, catalog_refs="104"),
            self._track(tid="t5", title="TagMatched", duration_ms=100005, tag_matched_id="105"),
            self._track(tid="t6", title="PlaylistOnly", duration_ms=100006, playlist_only=True),
            self._track(tid="t7", title="CleanLocal", duration_ms=100007),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts=f"2026-01-01T1{i}:00:00Z", play_ms=5000, media_ms=100001 + i)
            for i in range(7)
        ])
        self._run_staged_local_music()

        matched = self.query("""
            SELECT o.duration_ms, a.track_id, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY o.duration_ms
        """)
        for ms, tid, reason in matched[:-1]:
            self.assertIsNone(tid, f"duration {ms} should not match")
            self.assertNotEqual(reason, "local_duration_inferred")
        self.assertEqual(matched[-1][0], 100007)
        self.assertIsNotNone(matched[-1][1])
        self.assertEqual(matched[-1][2], "local_duration_inferred")

    def test_abstains_on_same_length_library_collisions_and_preserves_unselected_evidence(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [
            # Collision A: two noncatalog tracks
            self._track(tid="a1", title="Dup A", duration_ms=200001),
            self._track(tid="a2", title="Dup B", duration_ms=200001),
            # Collision B: one noncatalog + one catalog
            self._track(tid="b1", title="Local B", duration_ms=200002),
            self._track(tid="b2", title="Catalog B", duration_ms=200002, apple_id="202"),
            # Collision C: one noncatalog + one playlist_only
            self._track(tid="c1", title="Local C", duration_ms=200003),
            self._track(tid="c2", title="Playlist C", duration_ms=200003, playlist_only=True),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=10000, media_ms=200001),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=10000, media_ms=200002),
            self._event(ts="2026-01-01T12:00:00Z", play_ms=10000, media_ms=200003),
        ])
        self._run_staged_local_music()

        # None attributed.
        self.assertEqual(
            self.query("SELECT count(*) FROM activity_events WHERE track_id IS NOT NULL"),
            [(0,)],
        )
        # All colliding library rows preserved as unselected conflict evidence.
        conflicts = self.query("""
            SELECT o.duration_ms, count(*),
                   bool_and(NOT e.selected AND e.direction = 'conflicts' AND e.origin = 'tracks')
            FROM field_evidence e
            JOIN observations o ON o.row_id = e.row_id
            WHERE e.rule_code = 'local_duration_inferred'
              AND e.field_name = 'track_id'
            GROUP BY o.duration_ms
            ORDER BY o.duration_ms
        """)
        self.assertEqual(conflicts, [
            (200001, 2, True),
            (200002, 2, True),
            (200003, 2, True),
        ])

    def test_abstains_on_conflicting_music_library_bridge_including_cloud_only(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Kanye West"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(tid="imp", title="Improvise", artist="Kanye West", duration_ms=239360),
            self._track(tid="ok", title="Local Only", artist="Kanye West", duration_ms=123456),
            self._track(tid="tc", title="Same Artist", artist="Kanye West", duration_ms=123457),
            self._track(tid="ac", title="Same Title", artist="Kanye West", duration_ms=123458),
            self._track(tid="ma", title="No Bridge Artist", artist="Kanye West", duration_ms=123459),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=239360, media_ms=239360),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=10000, media_ms=123456),
            self._event(ts="2026-01-01T12:00:00Z", play_ms=10000, media_ms=123457),
            self._event(ts="2026-01-01T13:00:00Z", play_ms=10000, media_ms=123458),
            self._event(ts="2026-01-01T14:00:00Z", play_ms=10000, media_ms=123459),
        ])
        bridge = self._write_bridge([
            # Real-world cloud_only conflict (Improvise vs Rich Flex).
            {"title": "Improvise", "artist": "Kanye West", "durationMs": 239360, "isCloud": True, "hasLocalFile": False},
            {"title": "Rich Flex", "artist": "Drake & 21 Savage", "durationMs": 239360, "isCloud": True, "hasLocalFile": False},
            # Agreeing cloud_only bridge row.
            {"title": "Local Only", "artist": "Kanye West", "durationMs": 123456, "isCloud": True, "hasLocalFile": False},
            # Title conflict (local_file).
            {"title": "Other Title", "artist": "Kanye West", "durationMs": 123457, "isCloud": False, "hasLocalFile": True},
            # Artist conflict (local_file).
            {"title": "Same Title", "artist": "Other Artist", "durationMs": 123458, "isCloud": False, "hasLocalFile": True},
            # Missing bridge artist vs present library artist (cloud_only).
            {"title": "No Bridge Artist", "durationMs": 123459, "isCloud": True, "hasLocalFile": False},
        ])
        self._run_staged_local_music(music_library=bridge)

        results = self.query("""
            SELECT o.duration_ms, a.track_id IS NOT NULL, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY o.duration_ms
        """)
        self.assertEqual(results, [
            (123456, True, "local_duration_inferred"),
            (123457, False, "no_release_match"),
            (123458, False, "no_release_match"),
            (123459, False, "no_release_match"),
            (239360, False, "no_release_match"),
        ])

        # Improvise conflict preserves both the tracks candidate and the music_library conflict.
        imp_ev = self.query("""
            SELECT e.origin, e.direction, e.selected, bo.title
            FROM field_evidence e
            JOIN observations eo ON eo.row_id = e.row_id
            JOIN observations bo ON bo.row_id = e.evidence_row
            WHERE eo.duration_ms = 239360
              AND e.rule_code = 'local_duration_inferred'
              AND e.field_name = 'track_id'
            ORDER BY e.origin, bo.title
        """)
        self.assertEqual(imp_ev, [
            ("music_library", "conflicts", False, "Rich Flex"),
            ("tracks", "conflicts", False, "Improvise"),
        ])

    def test_requires_title_and_artist_agreement_when_present(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(tid="t1", title="Exact Song", artist="ArtistA", duration_ms=150000),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=5000, media_ms=150000),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=5000, media_ms=150000, song="Exact Song", artist="ArtistA"),
            self._event(ts="2026-01-01T12:00:00Z", play_ms=5000, media_ms=150000, song="Exact Song"),
            self._event(ts="2026-01-01T13:00:00Z", play_ms=5000, media_ms=150000, song="Wrong Song"),
            self._event(ts="2026-01-01T14:00:00Z", play_ms=5000, media_ms=150000, artist="Wrong Artist"),
            self._event(ts="2026-01-01T15:00:00Z", play_ms=5000, media_ms=150000, song="!!!"),
        ])
        self._run_staged_local_music()

        rows = self.query("""
            SELECT a.start_utc::VARCHAR, a.track_id IS NOT NULL, a.match_reason
            FROM activity_events a
            ORDER BY a.start_utc
        """)
        self.assertEqual([r[1] for r in rows], [True, True, True, False, False, False])
        self.assertEqual([r[2] for r in rows[:3]], ["local_duration_inferred"] * 3)
        # Mismatching rows record unselected conflict evidence.
        conflicts = self.query("""
            SELECT count(*)
            FROM field_evidence
            WHERE rule_code = 'local_duration_inferred'
              AND field_name = 'track_id'
              AND NOT selected
              AND direction = 'conflicts'
        """)
        self.assertEqual(conflicts, [(3,)])

    def test_preserves_null_artist_and_genre_and_is_idempotent(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(tid="t1", title="NoMeta", artist=None, genre=None, duration_ms=111111),
            self._track(tid="t2", title="NoGenre", artist="ArtistA", genre=None, duration_ms=111112),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=5000, media_ms=111111),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=5000, media_ms=111112),
        ])
        self._run_staged_local_music(resolve_twice=True)

        rows = self.query("""
            SELECT o.duration_ms, a.track_id IS NOT NULL, a.artist_id,
                   a.resolved_artist, a.resolved_genre, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY o.duration_ms
        """)
        self.assertEqual(rows[0][1:], (True, None, None, None, "local_duration_inferred"))
        self.assertTrue(rows[1][1])
        self.assertIsNotNone(rows[1][2])
        self.assertEqual(rows[1][3], "ArtistA")
        self.assertIsNone(rows[1][4])
        self.assertEqual(rows[1][5], "local_duration_inferred")

        # No fabricated evidence for NULL fields and no duplicates from running twice.
        ev = self.query("""
            SELECT o.duration_ms, e.field_name, count(*)
            FROM field_evidence e JOIN observations o ON o.row_id = e.row_id
            WHERE e.rule_code = 'local_duration_inferred'
            GROUP BY ALL
            ORDER BY o.duration_ms, e.field_name
        """)
        self.assertEqual(ev, [
            (111111, "track_id", 1),
            (111112, "artist_id", 1),
            (111112, "resolved_artist", 1),
            (111112, "track_id", 1),
        ])

    def test_skips_prelinked_events_and_track_with_catalog_alias_on_same_track_id(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(tid="t1", title="AliasTrack", artist="ArtistA", duration_ms=160000),
            self._track(tid="t2", title="CleanTrack", artist="ArtistA", duration_ms=160001),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=5000, media_ms=160000),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=5000, media_ms=160001),
        ])

        def inject_alias_and_prelink(db):
            # Attach an apple_music identifier onto t1's track_id from another row_id.
            t1_row = db.execute(
                "SELECT row_id, track_id FROM st_library_items WHERE library_ref = 't1'"
            ).fetchone()
            other_row = db.execute("SELECT row_id FROM st_source_rows WHERE row_id <> ? LIMIT 1", [t1_row[0]]).fetchone()[0]
            db.execute(
                "INSERT INTO st_track_identifiers VALUES (?, 'apple_music', '999', ?, 'confirmed', 'test')",
                [other_row, t1_row[1]],
            )
            # Prelink event 2 to t2 with a distinct reason so local_music must not overwrite it.
            t2_row = db.execute(
                "SELECT row_id, track_id FROM st_library_items WHERE library_ref = 't2'"
            ).fetchone()
            ev2 = db.execute("""
                SELECT a.event_id FROM st_activity_events a JOIN st_observations o ON o.row_id = a.event_id
                WHERE o.duration_ms = 160001
            """).fetchone()[0]
            db.execute(
                "UPDATE st_activity_events SET track_id = ?, match_reason = 'preexisting' WHERE event_id = ?",
                [t2_row[1], ev2],
            )
            db.execute(
                "INSERT INTO st_field_evidence VALUES (?, 'track_id', ?, 'preexisting', 'supports', true, 'tracks', '')",
                [ev2, t2_row[0]],
            )

        self._run_staged_local_music(pre_stage_hook=inject_alias_and_prelink)
        rows = self.query("""
            SELECT o.duration_ms, a.track_id IS NOT NULL, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY o.duration_ms
        """)
        self.assertEqual(rows, [
            (160000, False, "no_release_match"),
            (160001, True, "preexisting"),
        ])


if __name__ == "__main__":
    unittest.main()
