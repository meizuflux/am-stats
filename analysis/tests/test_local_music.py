import json
import unittest
from unittest import mock

from amstats.identity import local_music
from amstats.ingestion import library
from amstats.storage import facts, songs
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
               album_artist=None, genre="Local Files", duration_ms=145815, playlist_only=False,
               purchased=False, apple_id=None, purchased_id=None,
               tag_matched_id=None, catalog_refs=None, disc_no=None,
               track_no=None, explicit=None):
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
        if album_artist is not None:
            row["Album Artist"] = album_artist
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
        if disc_no is not None:
            row["Disc Number Of Album"] = disc_no
        if track_no is not None:
            row["Track Number On Album"] = track_no
        if explicit is not None:
            row["Track Rating"] = explicit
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

    def test_duplicate_confirmed_recording_uses_direct_recording_id_and_views(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Playboi Carti"}])
        self.archive(library.TRACKS_ZIP, [
            self._track(
                tid="r1",
                title="Shared Rec Song",
                artist="Playboi Carti",
                album="Local Tape",
                album_artist="Playboi Carti",
                genre="Local Files",
                duration_ms=256574,
                disc_no=1,
                track_no=1,
            ),
            self._track(
                tid="r2",
                title="Shared Rec Song",
                artist="Playboi Carti",
                album="Local Tape",
                album_artist="Playboi Carti",
                genre="Hip Hop/Rap",
                duration_ms=256574,
                disc_no=1,
                track_no=1,
            ),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=100000, media_ms=256574),
            self._event(ts="2026-01-01T11:00:00Z", play_ms=256574, media_ms=256574),
        ])
        bridge = self._write_bridge([{
            "title": "Shared Rec Song",
            "artist": "Playboi Carti",
            "album": "Local Tape",
            "durationMs": 256574,
            "isCloud": True,
            "hasLocalFile": False,
        }])

        self._run_staged_local_music(music_library=bridge, resolve_twice=True)
        songs.install(self.db)

        recs = self.query("""
            SELECT track_id, recording_id, recording_status
            FROM tracks
            WHERE recording_reason <> 'daily_only'
            ORDER BY track_id
        """)
        self.assertEqual(len(recs), 2)
        self.assertIsNotNone(recs[0][1])
        self.assertEqual(recs[0][1], recs[1][1])
        self.assertEqual(recs[0][2], "confirmed")
        rec_id = recs[0][1]

        ev_rows = self.query("""
            SELECT a.duration_ms, a.track_id, a.direct_recording_id, a.item_id,
                   a.library_match, a.artist_id IS NOT NULL, a.resolved_artist,
                   a.resolved_genre, a.match_reason, o.title, o.artist, o.album
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY a.start_utc
        """)
        self.assertEqual(len(ev_rows), 2)
        self.assertEqual(sum(r[0] for r in ev_rows), 356574)
        for r in ev_rows:
            self.assertIsNone(r[1])  # track_id must remain NULL
            self.assertEqual(r[2], rec_id)  # direct_recording_id set
            self.assertIsNone(r[3])  # no library membership claimed
            self.assertEqual(r[4], "unmatched")
            self.assertTrue(r[5])  # consensus artist_id
            self.assertEqual(r[6], "Playboi Carti")
            self.assertIsNone(r[7])  # genres disagree -> NULL
            self.assertEqual(r[8], "local_duration_inferred")
            self.assertIsNone(r[9])  # observation stays immutable
            self.assertIsNone(r[10])
            self.assertIsNone(r[11])

        # Selected evidence cites both member tracks for direct_recording_id and artist fields.
        ev_counts = self.query("""
            SELECT field_name, direction, selected, origin, count(*)
            FROM field_evidence
            WHERE rule_code = 'local_duration_inferred'
            GROUP BY ALL
            ORDER BY field_name
        """)
        self.assertEqual(ev_counts, [
            ("artist_id", "supports", True, "tracks", 4),
            ("direct_recording_id", "supports", True, "tracks", 4),
            ("resolved_artist", "supports", True, "tracks", 4),
        ])

        # Views handle direct_recording_id cleanly even with track_id IS NULL.
        self.assertEqual(
            self.query("""
                SELECT recording_id, recording_status, recording_reason, count(*)
                FROM v_activity GROUP BY ALL
            """),
            [(rec_id, "confirmed", None, 2)],
        )
        self.assertEqual(
            self.query("""
                SELECT recording_id, standalone_track_id, title, artist, release_count,
                       activity_ms, plays, is_source_only, has_inferred_activity, inferred_activity_ms
                FROM v_songs_catalog
                WHERE NOT is_source_only
            """),
            [(rec_id, None, "Shared Rec Song", "Playboi Carti", 2, 356574, None, False, True, 356574)],
        )
        self.assertEqual(
            self.query("""
                SELECT track_id, recording_id, standalone_track_id, title, artist, duration_ms
                FROM v_day_detail_events ORDER BY start_utc
            """),
            [
                (None, rec_id, None, "Shared Rec Song", "Playboi Carti", 100000),
                (None, rec_id, None, "Shared Rec Song", "Playboi Carti", 256574),
            ],
        )
        self.assertEqual(self.query("SELECT count(*) FROM v_unattributed"), [(0,)])
        self.assertEqual(self.query("SELECT count(*) FROM v_home_unattributed_summary"), [(0,)])
        self.assertEqual(
            self.query("SELECT recording_id, activity_ms, attribution_complete FROM v_song_activity_months"),
            [(rec_id, 356574, True)],
        )
        self.assertEqual(
            self.query("SELECT recording_id, activity_ms FROM v_song_artist_facts GROUP BY ALL ORDER BY activity_ms"),
            [(rec_id, 100000), (rec_id, 256574)],
        )
        detail = songs.detail(self.db, recs[0][0])
        self.assertEqual(detail["without_track"]["activity_ms"], 356574)
        self.assertEqual(detail["totals"]["activity_ms"], 356574)
        ranked = songs.rankings(self.db, basis="local", measure="activity_ms")
        self.assertEqual(len(ranked["rows"]), 1)
        self.assertEqual(ranked["rows"][0]["recording_id"], rec_id)
        self.assertEqual(ranked["rows"][0]["activity_ms"], 356574)

    def test_duplicate_unconfirmed_tracks_use_single_inferred_anchor_including_sparse_artist(self):
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Identifier": "a1", "Artist Name": "Shinse"},
            {"Artist Identifier": "a2", "Artist Name": "7_7"},
            {"Artist Identifier": "a3", "Artist Name": "The Weeknd"},
        ])
        self.archive(library.TRACKS_ZIP, [
            # Sparse 3-row unconfirmed group (like Mayonaka DanceHall!!!: 1/3 rows has artist).
            self._track(tid="m1", title="Mayonaka DanceHall!!! feat. Hannah Rite", artist="Shinse",
                        album=None, genre=None, duration_ms=309037),
            self._track(tid="m2", title="Mayonaka DanceHall!!! feat. Hannah Rite", artist=None,
                        album=None, genre=None, duration_ms=309037),
            self._track(tid="m3", title="Mayonaka DanceHall!!! feat. Hannah Rite", artist=None,
                        album=None, genre=None, duration_ms=309037),
            # Sparse 2-row group with agreeing bridge row carrying the known artist.
            self._track(tid="s1", title="signal", artist="7_7", album="IDK", genre=None, duration_ms=274080),
            self._track(tid="s2", title="signal", artist=None, album=None, genre=None, duration_ms=274080),
            # Unconfirmed 2-row group with agreeing genre and version suffix.
            self._track(tid="v1", title="Trust Issues (Remix)", artist="The Weeknd",
                        album="Single", genre="Local Files", duration_ms=188088, explicit="Explicit"),
            self._track(tid="v2", title="Trust Issues (Remix)", artist="The Weeknd",
                        album="Single", genre="Local Files", duration_ms=188088, explicit="Explicit"),
            # Unconfirmed 2-row group with disagreeing genres -> consensus genre NULL.
            self._track(tid="g1", title="Dual Genre", artist="The Weeknd",
                        album="Tape", genre="J-core", duration_ms=188969),
            self._track(tid="g2", title="Dual Genre", artist="The Weeknd",
                        album="Tape", genre="Local Files", duration_ms=188969),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event(ts="2026-01-01T10:00:00Z", play_ms=100000, media_ms=309037),
            # Over-duration event (> media length): must be conserved without clamping.
            self._event(ts="2026-01-01T11:00:00Z", play_ms=496668, media_ms=309037),
            self._event(ts="2026-01-01T12:00:00Z", play_ms=50000, media_ms=274080),
            self._event(ts="2026-01-01T13:00:00Z", play_ms=188088, media_ms=188088),
            self._event(ts="2026-01-01T14:00:00Z", play_ms=40000, media_ms=188969),
        ])
        bridge = self._write_bridge([{
            "title": "signal",
            "artist": "7_7",
            "album": "IDK",
            "durationMs": 274080,
            "isCloud": True,
            "hasLocalFile": False,
        }])

        def inject_explicit(db):
            db.execute("""
                UPDATE st_observations SET explicit_flag = true
                WHERE row_id IN (
                    SELECT row_id FROM st_library_items WHERE library_ref IN ('v1', 'v2')
                )
            """)

        self._run_staged_local_music(
            music_library=bridge,
            pre_stage_hook=inject_explicit,
            resolve_twice=True,
        )
        songs.install(self.db)

        orig_tids = {
            r[0] for r in self.query("SELECT track_id FROM library_items WHERE item_kind = 'track'")
        }
        self.assertEqual(len(orig_tids), 9)
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])

        # Check events for the 3-row sparse group share one separate inferred song anchor.
        may_rows = self.query("""
            SELECT a.track_id, a.direct_recording_id, a.item_id, a.library_match,
                   a.resolved_artist, a.resolved_genre, a.match_reason, a.duration_ms,
                   o.title, o.artist, o.album
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            WHERE o.duration_ms = 309037
            ORDER BY a.start_utc
        """)
        self.assertEqual(len(may_rows), 2)
        anchor = may_rows[0][0]
        self.assertIsNotNone(anchor)
        self.assertEqual(anchor, may_rows[1][0])
        self.assertNotIn(anchor, orig_tids)
        for r in may_rows:
            self.assertIsNone(r[1])
            self.assertIsNone(r[2])
            self.assertEqual(r[3], "unmatched")
            self.assertIsNone(r[4])  # never borrow artist from partial/deleted copy
            self.assertIsNone(r[5])
            self.assertEqual(r[6], "local_duration_inferred")
            self.assertIsNone(r[8])
            self.assertIsNone(r[9])
            self.assertIsNone(r[10])
        self.assertEqual([r[7] for r in may_rows], [100000, 496668])

        # Anchor row has no fabricated release, recording, or artist, and keeps title-only metadata.
        anchor_row = self.db.execute("""
            SELECT album_id, recording_id, title, version_label, genre, explicit_flag,
                   duration_ms, recording_status, recording_reason
            FROM tracks WHERE track_id = ?
        """, [anchor]).fetchall()[0]
        self.assertEqual(anchor_row, (
            None, None, "Mayonaka DanceHall!!! feat. Hannah Rite",
            None, None, None, 309037, "unresolved", "local_duration_inferred",
        ))
        self.assertEqual(
            self.db.execute("SELECT count(*) FROM track_artists WHERE track_id = ?", [anchor]).fetchall(),
            [(0,)],
        )

        # Evidence cites all 3 candidates for track_id and fabricates no artist evidence.
        may_ev = self.query("""
            SELECT e.field_name, e.direction, e.selected, e.origin, count(*)
            FROM field_evidence e
            JOIN observations o ON o.row_id = e.row_id
            WHERE o.duration_ms = 309037 AND e.rule_code = 'local_duration_inferred'
            GROUP BY ALL ORDER BY e.field_name
        """)
        self.assertEqual(may_ev, [
            ("track_id", "supports", True, "tracks", 6),
        ])

        # Sparse signal group matches cleanly (agreeing bridge row does not conflict),
        # and leaves artist NULL because one copy lacks artist.
        sig = self.query("""
            SELECT a.track_id, a.artist_id, a.resolved_artist, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            WHERE o.duration_ms = 274080
        """)[0]
        self.assertNotIn(sig[0], orig_tids)
        self.assertEqual(sig[1:], (None, None, "local_duration_inferred"))

        # Version + genre + explicit consensus preserved on anchor.
        ver_tid = self.query("""
            SELECT a.track_id FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            WHERE o.duration_ms = 188088
        """)[0][0]
        self.assertNotIn(ver_tid, orig_tids)
        self.assertEqual(
            self.db.execute("""
                SELECT title, version_label, genre, explicit_flag, recording_status, recording_reason
                FROM tracks WHERE track_id = ?
            """, [ver_tid]).fetchall(),
            [("Trust Issues (Remix)", "Remix", "Local Files", True, "unresolved", "local_duration_inferred")],
        )

        # Disagreeing genres produce NULL genre on event and anchor.
        dg = self.query("""
            SELECT a.track_id, a.resolved_genre, t.genre
            FROM activity_events a
            JOIN observations o ON o.row_id = a.event_id
            JOIN tracks t ON t.track_id = a.track_id
            WHERE o.duration_ms = 188969
        """)[0]
        self.assertNotIn(dg[0], orig_tids)
        self.assertIsNone(dg[1])
        self.assertIsNone(dg[2])

        # v_songs_catalog exposes each inferred anchor once with accurate totals and no fabricated album.
        cat = self.query("""
            SELECT title, artist, album, release_count, activity_ms, plays,
                   is_source_only, has_inferred_activity, inferred_activity_ms, recording_reason
            FROM v_songs_catalog
            WHERE recording_reason = 'local_duration_inferred'
            ORDER BY activity_ms DESC
        """)
        self.assertEqual(cat, [
            ("Mayonaka DanceHall!!! feat. Hannah Rite", None, None, 1, 596668, None, False, True, 596668, "local_duration_inferred"),
            ("Trust Issues (Remix)", "The Weeknd", None, 1, 188088, None, False, True, 188088, "local_duration_inferred"),
            ("signal", None, None, 1, 50000, None, False, True, 50000, "local_duration_inferred"),
            ("Dual Genre", "The Weeknd", None, 1, 40000, None, False, True, 40000, "local_duration_inferred"),
        ])
        self.assertEqual(self.query("SELECT sum(duration_ms) FROM activity_events"), [(874756,)])
        self.assertEqual(self.query("SELECT count(*) FROM v_unattributed"), [(0,)])

    def test_duplicate_abstains_on_metadata_eligibility_bridge_recording_and_rejected_conflicts(self):
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Identifier": "a1", "Artist Name": "ArtistA"},
            {"Artist Identifier": "a2", "Artist Name": "ArtistB"},
        ])
        self.archive(library.TRACKS_ZIP, [
            # 1. Different normalized titles
            self._track(tid="dt1", title="Title One", artist="ArtistA", duration_ms=201001),
            self._track(tid="dt2", title="Title Two", artist="ArtistA", duration_ms=201001),
            # 2. Missing title on one candidate
            self._track(tid="mt1", title="Titled Song", artist="ArtistA", duration_ms=201002),
            self._track(tid="mt2", title="", artist="ArtistA", duration_ms=201002),
            # 3. Conflicting artists
            self._track(tid="da1", title="Same Title", artist="ArtistA", duration_ms=201003),
            self._track(tid="da2", title="Same Title", artist="ArtistB", duration_ms=201003),
            # 4. Mixed eligible + catalog ineligible
            self._track(tid="el1", title="Mixed Cat", artist="ArtistA", duration_ms=201004),
            self._track(tid="el2", title="Mixed Cat", artist="ArtistA", duration_ms=201004, apple_id="999"),
            # 5. Conflicting version labels (same title_key, version_label injected pre-stage)
            self._track(tid="dv1", title="Same Ver", artist="ArtistA", duration_ms=201005),
            self._track(tid="dv2", title="Same Ver", artist="ArtistA", duration_ms=201005),
            # 6. Conflicting explicitness
            self._track(tid="dx1", title="Same Exp", artist="ArtistA", duration_ms=201006, explicit="Explicit"),
            self._track(tid="dx2", title="Same Exp", artist="ArtistA", duration_ms=201006, explicit="Not Explicit"),
            # 7. Conflicting bridge row (cloud_only different song)
            self._track(tid="br1", title="WICKED", artist="ArtistA", duration_ms=201007),
            self._track(tid="br2", title="WICKED", artist="ArtistA", duration_ms=201007),
            # 8. Bridge missing artist when group has known artist
            self._track(tid="ba1", title="Sparse Bridge", artist="ArtistA", duration_ms=201008),
            self._track(tid="ba2", title="Sparse Bridge", artist=None, duration_ms=201008),
            # 9. Mixed confirmed recording_id + unresolved NULL
            self._track(tid="mr1", title="Mixed Rec", artist="ArtistA", album="Alb1", album_artist="ArtistA", duration_ms=201009, disc_no=1, track_no=1),
            self._track(tid="mr2", title="Mixed Rec", artist="ArtistA", album="Alb1", album_artist="ArtistA", duration_ms=201009, disc_no=1, track_no=1),
            self._track(tid="mr3", title="Mixed Rec", artist="ArtistA", album=None, duration_ms=201009),
            # 10. Explicit rejected duplicate_candidates pair
            self._track(tid="rj1", title="Rejected Pair", artist="ArtistA", duration_ms=201010),
            self._track(tid="rj2", title="Rejected Pair", artist="ArtistA", duration_ms=201010),
            # 11. Valid group, but one event carries wrong artist metadata
            self._track(tid="ev1", title="Event Check", artist="ArtistA", duration_ms=201011),
            self._track(tid="ev2", title="Event Check", artist="ArtistA", duration_ms=201011),
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        events = [
            self._event(ts=f"2026-01-01T10:0{i}:00Z", play_ms=5000, media_ms=201001 + i)
            for i in range(10)
        ] + [
            self._event(ts="2026-01-01T11:00:00Z", play_ms=5000, media_ms=201011),
            self._event(ts="2026-01-01T11:01:00Z", play_ms=5000, media_ms=201011, artist="ArtistB"),
        ]
        self.csv(library.PLAY_ACTIVITY_CSV, events)
        bridge = self._write_bridge([
            {"title": "WICKED", "artist": "ArtistA", "durationMs": 201007, "isCloud": True, "hasLocalFile": False},
            {"title": "Other Song", "artist": "ArtistB", "durationMs": 201007, "isCloud": True, "hasLocalFile": False},
            {"title": "Sparse Bridge", "durationMs": 201008, "isCloud": True, "hasLocalFile": False},
        ])

        def inject_conflicts(db):
            # Inject version_label conflict on 201005 (Remix vs NULL).
            dv1_row = db.execute("SELECT row_id FROM st_library_items WHERE library_ref = 'dv1'").fetchone()[0]
            db.execute("UPDATE st_observations SET version_label = 'Remix' WHERE row_id = ?", [dv1_row])
            # Inject explicit_flag conflict on 201006 (True vs False).
            dx1_row = db.execute("SELECT row_id FROM st_library_items WHERE library_ref = 'dx1'").fetchone()[0]
            dx2_row = db.execute("SELECT row_id FROM st_library_items WHERE library_ref = 'dx2'").fetchone()[0]
            db.execute("UPDATE st_observations SET explicit_flag = true WHERE row_id = ?", [dx1_row])
            db.execute("UPDATE st_observations SET explicit_flag = false WHERE row_id = ?", [dx2_row])
            # Inject rejected duplicate_candidates pair on 201010.
            rj = sorted(r[0] for r in db.execute(
                "SELECT track_id FROM st_library_items WHERE library_ref IN ('rj1', 'rj2')"
            ).fetchall())
            existing_dc = db.execute(
                "SELECT 1 FROM st_duplicate_candidates WHERE left_track = ? AND right_track = ?",
                rj,
            ).fetchone()
            if existing_dc:
                db.execute(
                    "UPDATE st_duplicate_candidates SET status = 'rejected', reason = 'test_conflict' "
                    "WHERE left_track = ? AND right_track = ?",
                    rj,
                )
            else:
                db.execute(
                    "INSERT INTO st_duplicate_candidates VALUES (?, ?, 'rejected', 'test_conflict', 0)",
                    rj,
                )

        self._run_staged_local_music(music_library=bridge, pre_stage_hook=inject_conflicts)

        # First 10 conflict events must stay unattributed.
        rows = self.query("""
            SELECT o.duration_ms, a.track_id, a.direct_recording_id, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY a.start_utc
        """)
        for r in rows[:10]:
            self.assertIsNone(r[1], f"duration {r[0]} should abstain")
            self.assertIsNone(r[2], f"duration {r[0]} should abstain")
            self.assertNotEqual(r[3], "local_duration_inferred")

        # Bridge conflict preserves both tracks and music_library unselected conflict evidence.
        br_ev = self.query("""
            SELECT e.origin, e.direction, e.selected, count(*)
            FROM field_evidence e JOIN observations eo ON eo.row_id = e.row_id
            WHERE eo.duration_ms = 201007 AND e.rule_code = 'local_duration_inferred'
            GROUP BY ALL ORDER BY e.origin
        """)
        self.assertEqual(br_ev, [
            ("music_library", "conflicts", False, 1),
            ("tracks", "conflicts", False, 2),
        ])

        # Group 201011 matches the anonymous event and abstains on the conflicting-artist event.
        self.assertIsNotNone(rows[10][1])
        self.assertEqual(rows[10][3], "local_duration_inferred")
        self.assertIsNone(rows[11][1])
        self.assertNotEqual(rows[11][3], "local_duration_inferred")
        ev_conflict = self.query("""
            SELECT count(*)
            FROM field_evidence e JOIN observations eo ON eo.row_id = e.row_id
            WHERE eo.duration_ms = 201011 AND e.rule_code = 'local_duration_inferred'
              AND NOT e.selected AND e.direction = 'conflicts'
        """)
        self.assertEqual(ev_conflict, [(2,)])

        # Exact ms conservation across all 12 events.
        self.assertEqual(self.query("SELECT sum(duration_ms) FROM activity_events"), [(60000,)])

    def test_catalog_to_tag_matched_replacement_links_direct_recording_id(self):
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Identifier": "a1", "Artist Name": "My Bloody Valentine"},
        ])
        self.archive(library.TRACKS_ZIP, [
            {
                **self._track(
                    tid="old_ios",
                    title="I Only Said",
                    artist="my bloody valentine",
                    album="Loveless",
                    album_artist="my bloody valentine",
                    genre="Rock",
                    duration_ms=334400,
                    apple_id="288277684",
                    purchased_id="288277684",
                    disc_no=1,
                    track_no=5,
                ),
                "Date Added To Library": "2025-01-08T15:53:02Z",
            },
            {
                **self._track(
                    tid="new_ios",
                    title="I Only Said",
                    artist="My Bloody Valentine",
                    album="Loveless",
                    album_artist="My Bloody Valentine",
                    genre="Local Files",
                    duration_ms=334400,
                    tag_matched_id="288277684",
                    disc_no=1,
                    track_no=5,
                ),
                "Date Added To Library": "2026-06-19T23:42:28Z",
            },
        ])
        self.archive(library.ACTIVITY_ZIP, [
            {
                "Transaction Type": "deleteItems",
                "Transaction Date": "2026-06-19T23:42:13Z",
                "Track Identifiers": ["old_ios"],
            },
            {
                "Transaction Type": "addItems",
                "Transaction Date": "2026-06-19T23:43:23Z",
                "Tracks": [{"Track Identifier": "new_ios"}],
            },
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            # Pre-deletion named playback -> must NOT block post-replacement anon events.
            self._event(
                ts="2025-03-09T18:59:16Z", play_ms=334400, media_ms=334400,
                item_type="ITUNES_STORE_CONTENT", song="I Only Said",
                artist="my bloody valentine", album="Loveless",
            ),
            # Anonymous event BEFORE old deletion -> MUST abstain.
            self._event(ts="2026-06-19T20:00:00Z", play_ms=100000, media_ms=334400),
            # Anonymous event IN GAP between deletion (23:42:13) and addition (23:42:28) -> MUST abstain.
            self._event(ts="2026-06-19T23:42:20Z", play_ms=50000, media_ms=334400),
            # Anonymous events strictly AFTER replacement addition -> MUST match via direct_recording_id.
            self._event(ts="2026-06-20T03:18:57Z", play_ms=200000, media_ms=334400),
            self._event(ts="2026-10-29T15:31:39Z", play_ms=334400, media_ms=334400),
        ])
        bridge = self._write_bridge([{
            "title": "I Only Said",
            "artist": "My Bloody Valentine",
            "album": "Loveless",
            "durationMs": 334400,
            "isCloud": False,
            "hasLocalFile": True,
        }])

        def prelink_named(db):
            old_tid = db.execute(
                "SELECT track_id FROM st_library_items WHERE library_ref = 'old_ios'"
            ).fetchone()[0]
            named_ev = db.execute(
                "SELECT event_id FROM st_activity_events WHERE item_type = 'ITUNES_STORE_CONTENT'"
            ).fetchone()[0]
            db.execute(
                "UPDATE st_activity_events SET track_id = ?, direct_recording_id = NULL, match_reason = 'release_match' WHERE event_id = ?",
                [old_tid, named_ev],
            )
            db.execute(
                "INSERT INTO st_field_evidence VALUES (?, 'track_id', ?, 'release_match', 'supports', true, 'tracks', '')",
                [named_ev, old_tid],
            )

        self._run_staged_local_music(
            music_library=bridge,
            pre_stage_hook=prelink_named,
            resolve_twice=True,
        )
        songs.install(self.db)

        # Both versions remain preserved and share one confirmed recording_id.
        tracks = self.query("""
            SELECT track_id, recording_id, recording_status
            FROM tracks WHERE recording_reason <> 'daily_only' ORDER BY track_id
        """)
        self.assertEqual(len(tracks), 2)
        self.assertIsNotNone(tracks[0][1])
        self.assertEqual(tracks[0][1], tracks[1][1])
        self.assertEqual(tracks[0][2], "confirmed")
        rec_id = tracks[0][1]

        evs = self.query("""
            SELECT a.start_utc::VARCHAR, a.item_type, a.duration_ms,
                   a.track_id, a.direct_recording_id, a.item_id,
                   a.library_match, a.resolved_artist, a.resolved_genre,
                   a.match_reason, o.title, o.artist
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            ORDER BY a.start_utc
        """)
        # Exact ms conservation across all 5 events.
        self.assertEqual(sum(r[2] for r in evs), 334400 + 100000 + 50000 + 200000 + 334400)
        # Pre-deletion named event stays untouched.
        self.assertEqual(evs[0][1], "ITUNES_STORE_CONTENT")
        self.assertEqual(evs[0][9], "release_match")
        # Pre-delete and in-gap anonymous events abstain.
        for r in evs[1:3]:
            self.assertIsNone(r[3])
            self.assertIsNone(r[4])
            self.assertNotEqual(r[9], "local_duration_inferred")
        # Post-replacement anonymous events credit direct_recording_id only.
        for r in evs[3:]:
            self.assertIsNone(r[3])  # track_id NULL
            self.assertEqual(r[4], rec_id)
            self.assertIsNone(r[5])  # no library membership claimed
            self.assertEqual(r[6], "unmatched")
            self.assertIsNotNone(r[7])  # artist agreed (case-insensitive)
            self.assertIsNone(r[8])  # Rock vs Local Files -> NULL
            self.assertEqual(r[9], "local_duration_inferred")
            self.assertIsNone(r[10])  # raw observation immutable
            self.assertIsNone(r[11])

        # Selected field_evidence cites both tracks and transaction lifecycle rows.
        ev_origins = self.query("""
            SELECT field_name, origin, direction, selected, count(*)
            FROM field_evidence
            WHERE rule_code = 'local_duration_inferred' AND selected
            GROUP BY ALL
            ORDER BY field_name, origin
        """)
        self.assertEqual(ev_origins, [
            ("artist_id", "tracks", "supports", True, 4),
            ("direct_recording_id", "tracks", "supports", True, 4),
            ("direct_recording_id", "transactions", "supports", True, 4),
            ("resolved_artist", "tracks", "supports", True, 4),
        ])

        # Views include direct_recording_id ms without duplicating or losing time.
        self.assertEqual(
            self.query("""
                SELECT recording_id, activity_ms, has_inferred_activity, inferred_activity_ms
                FROM v_songs_catalog WHERE NOT is_source_only
            """),
            [(rec_id, 334400 + 200000 + 334400, True, 534400)],
        )
        detail = songs.detail(self.db, tracks[0][0])
        self.assertEqual(detail["without_track"]["activity_ms"], 534400)
        self.assertEqual(detail["totals"]["activity_ms"], 334400 + 534400)

    def test_catalog_to_tag_matched_replacement_abstains_on_conflicts(self):
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Identifier": "a1", "Artist Name": "My Bloody Valentine"},
            {"Artist Identifier": "a2", "Artist Name": "theabyss"},
            {"Artist Identifier": "a3", "Artist Name": "Lorde"},
        ])
        def pair(prefix, dur, *, old_id, new_id, old_artist="My Bloody Valentine",
                 new_artist="My Bloody Valentine", old_added="2025-01-08T15:53:02Z",
                 new_added="2026-06-19T23:42:28Z", disc_no=1, track_no=1):
            return [
                {
                    **self._track(
                        tid=f"{prefix}_old", title=f"Song {prefix}", artist=old_artist,
                        album="Loveless", album_artist=old_artist, genre="Rock",
                        duration_ms=dur, apple_id=old_id, disc_no=disc_no, track_no=track_no,
                    ),
                    "Date Added To Library": old_added,
                },
                {
                    **self._track(
                        tid=f"{prefix}_new", title=f"Song {prefix}", artist=new_artist,
                        album="Loveless", album_artist=new_artist, genre="Local Files",
                        duration_ms=dur, tag_matched_id=new_id, disc_no=disc_no, track_no=track_no,
                    ),
                    "Date Added To Library": new_added,
                },
            ]

        tracks = []
        # 1. Mismatched Apple IDs (like When You Sleep: 1846386661 vs 288277680).
        tracks += pair("id", 251001, old_id="1846386661", new_id="288277680")
        # 2. Different artists (same Apple ID, incompatible metadata).
        tracks += pair("ar", 251002, old_id="288277681", new_id="288277681", old_artist="theabyss")
        # 3. Missing shared confirmed recording_id (no disc/track no).
        tracks += pair("nr", 251003, old_id="288277682", new_id="288277682", disc_no=None, track_no=None)
        # 4. Missing deleteItems transaction on old track.
        tracks += pair("nd", 251004, old_id="288277683", new_id="288277683")
        # 5. Competing third library track at same duration (like Blown a Wish + White Teeth Teens).
        tracks += pair("cp", 251005, old_id="288277685", new_id="288277685")
        tracks.append(self._track(tid="cp_extra", title="White Teeth Teens", artist="Lorde", duration_ms=251005, apple_id="999"))
        # 6. Conflicting music_library bridge row.
        tracks += pair("br", 251006, old_id="288277686", new_id="288277686")
        # 7. Overlapping named playback after old deletion.
        tracks += pair("ov", 251007, old_id="288277687", new_id="288277687")
        # 8. Old deleted AFTER replacement added.
        tracks += pair("ord", 251008, old_id="288277688", new_id="288277688")
        # 9. Replacement deleted before anonymous event.
        tracks += pair("rd", 251009, old_id="288277689", new_id="288277689")
        # 10. Different durations (+1 ms between old and new).
        tracks += [
            {
                **self._track(
                    tid="dd_old", title="Song dd", artist="My Bloody Valentine",
                    album="Loveless", album_artist="My Bloody Valentine", genre="Rock",
                    duration_ms=251011, apple_id="288277690", disc_no=1, track_no=1,
                ),
                "Date Added To Library": "2025-01-08T15:53:02Z",
            },
            {
                **self._track(
                    tid="dd_new", title="Song dd", artist="My Bloody Valentine",
                    album="Loveless", album_artist="My Bloody Valentine", genre="Local Files",
                    duration_ms=251010, tag_matched_id="288277690", disc_no=1, track_no=1,
                ),
                "Date Added To Library": "2026-06-19T23:42:28Z",
            },
        ]
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ACTIVITY_ZIP, [
            {
                "Transaction Type": "deleteItems",
                "Transaction Date": "2026-06-19T23:42:13Z",
                "Track Identifiers": [f"{p}_old" for p in ("id", "ar", "nr", "cp", "br", "ov", "rd", "dd")],
            },
            {
                "Transaction Type": "deleteItems",
                "Transaction Date": "2026-06-20T00:00:00Z",
                "Track Identifiers": ["ord_old"],
            },
            {
                "Transaction Type": "deleteItems",
                "Transaction Date": "2026-06-25T00:00:00Z",
                "Track Identifiers": ["rd_new"],
            },
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        events = [
            self._event(ts=f"2026-07-01T10:0{i}:00Z", play_ms=10000, media_ms=251001 + i)
            for i in range(10)
        ] + [
            # Named playback overlapping replacement window for case 7 (251007).
            self._event(
                ts="2026-06-25T12:00:00Z", play_ms=10000, media_ms=251007,
                item_type="ITUNES_STORE_CONTENT", song="Song ov",
                artist="My Bloody Valentine", album="Loveless",
            ),
        ]
        self.csv(library.PLAY_ACTIVITY_CSV, events)
        bridge = self._write_bridge([
            {"title": "Song br", "artist": "My Bloody Valentine", "durationMs": 251006, "isCloud": False, "hasLocalFile": True},
            {"title": "Unrelated Song", "artist": "Lorde", "durationMs": 251006, "isCloud": True, "hasLocalFile": False},
        ])

        def prelink_overlap(db):
            ov_tid = db.execute(
                "SELECT track_id FROM st_library_items WHERE library_ref = 'ov_old'"
            ).fetchone()[0]
            ov_ev = db.execute(
                "SELECT event_id FROM st_activity_events WHERE item_type = 'ITUNES_STORE_CONTENT'"
            ).fetchone()[0]
            db.execute(
                "UPDATE st_activity_events SET track_id = ?, direct_recording_id = NULL, match_reason = 'release_match' WHERE event_id = ?",
                [ov_tid, ov_ev],
            )
            db.execute(
                "INSERT INTO st_field_evidence VALUES (?, 'track_id', ?, 'release_match', 'supports', true, 'tracks', '')",
                [ov_ev, ov_tid],
            )

        self._run_staged_local_music(music_library=bridge, pre_stage_hook=prelink_overlap)

        anon = self.query("""
            SELECT o.duration_ms, a.track_id, a.direct_recording_id, a.match_reason
            FROM activity_events a JOIN observations o ON o.row_id = a.event_id
            WHERE a.item_type = 'AGGREGATE_NON_CATALOG_PLAY_TIME'
            ORDER BY o.duration_ms
        """)
        self.assertEqual(len(anon), 10)
        for dur, tid, rec_id, reason in anon:
            self.assertIsNone(tid, f"duration {dur} should abstain")
            self.assertIsNone(rec_id, f"duration {dur} should abstain")
            self.assertNotEqual(reason, "local_duration_inferred", f"duration {dur} should abstain")

        # Bridge conflict on 251006 preserves unselected music_library conflict evidence.
        br_ev = self.query("""
            SELECT e.origin, e.direction, e.selected, count(*)
            FROM field_evidence e JOIN observations eo ON eo.row_id = e.row_id
            WHERE eo.duration_ms = 251006 AND e.rule_code = 'local_duration_inferred'
            GROUP BY ALL ORDER BY e.origin
        """)
        self.assertEqual(br_ev, [
            ("music_library", "conflicts", False, 1),
            ("tracks", "conflicts", False, 2),
        ])


if __name__ == "__main__":
    unittest.main()
