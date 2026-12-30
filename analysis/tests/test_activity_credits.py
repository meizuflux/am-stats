"""Focused positive and adversarial tests for high-confidence activity_only artist recovery."""

import json

import duckdb

from amstats.ingestion import library, recording_sources as rs
from amstats.storage import facts, songs
from tests.test_resolution import MusicFixture


class ActivityCreditsTests(MusicFixture):
    def _event_row(self, **overrides):
        row = {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-02-01T12:00:00Z",
            "Event End Timestamp": "2026-02-01T12:03:20Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "120000",
            "Song Name": "Beacon",
            "Artist Name": "",
            "Album Name": "Beacon - Single",
            "Media Duration In Milliseconds": "200000",
        }
        row.update(overrides)
        return row

    def _daily_row(self, **overrides):
        row = {
            "Media type": "AUDIO",
            "Date Played": "20260201",
            "Hours": "12",
            "Track Description": "ArtistA - Beacon",
            "Track Identifier": "9001",
            "Play Count": "1",
            "Skip Count": "",
            "Play Duration Milliseconds": "",
        }
        row.update(overrides)
        return row

    def _seed_base(self, *, artists=(), tracks=(), imports=(), daily=(), events=(),
                   supplements=None):
        self.archive(library.ARTISTS_ZIP, list(artists))
        self.archive(library.TRACKS_ZIP, list(tracks))
        self.archive(library.IMPORT_TRACKS_ZIP, list(imports))
        if daily:
            self.csv(library.DAILY_TRACKS_CSV, list(daily))
        else:
            (self.root / library.DAILY_TRACKS_CSV).unlink(missing_ok=True)
        self.csv(library.PLAY_ACTIVITY_CSV, list(events))
        facts.build(
            self.db,
            self.root,
            "test",
            resolve=True,
            utc_end=True,
            supplements=supplements or {},
        )
        songs.install(self.db)

    def _write_json(self, name, payload):
        path = self.root / name
        path.write_text(json.dumps(payload), encoding="utf-8")
        return path

    def _activity_only_summary(self):
        return self.query("""
            SELECT t.track_id, t.recording_reason, t.album_id, t.recording_id,
                   ta.credited_as, ta.artist_id,
                   a.event_id, a.resolved_artist, a.artist_id, a.library_match,
                   a.item_id, a.duration_ms, o.artist, o.album
            FROM tracks t
            JOIN activity_events a ON a.track_id = t.track_id
            JOIN observations o ON o.row_id = a.event_id
            LEFT JOIN track_artists ta ON ta.track_id = t.track_id AND ta.credit_no = 1
            WHERE t.recording_reason = 'activity_only'
            ORDER BY t.track_id, a.event_id
        """)

    def test_daily_utc_end_hour_recovers_coherent_group_and_reuses_unique_artist_id(self):
        # Two events in one coherent activity_only group; only event 1 falls in Daily reported_hours.
        # Daily row has nullable skips and reported_ms.
        events = [
            self._event_row(
                **{
                    "Event Start Timestamp": "2026-02-01T12:00:00Z",
                    "Event End Timestamp": "2026-02-01T12:03:20Z",
                    "Play Duration Milliseconds": "120000",
                    "Media Duration In Milliseconds": "200000",
                }
            ),
            self._event_row(
                **{
                    "Event Start Timestamp": "2026-02-02T09:00:00Z",
                    "Event End Timestamp": "2026-02-02T09:03:20Z",
                    "Play Duration Milliseconds": "80000",
                    "Media Duration In Milliseconds": "200400",
                }
            ),
        ]
        self._seed_base(
            artists=[{"Artist Identifier": "a1", "Artist Name": "ArtistA"}],
            daily=[self._daily_row()],
            events=events,
        )

        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 2)
        artist_id_db = self.query("SELECT artist_id FROM artists WHERE name = 'ArtistA'")[0][0]
        for row in rows:
            (tid, reason, album_id, rec_id, credited_as, ta_aid,
             eid, res_art, ev_aid, lib_match, item_id, listen_ms, obs_art, obs_alb) = row
            self.assertEqual(reason, "activity_only")
            self.assertIsNone(album_id)
            self.assertIsNone(rec_id)
            self.assertEqual(credited_as, "ArtistA")
            self.assertEqual(res_art, "ArtistA")
            self.assertEqual(ta_aid, artist_id_db)
            self.assertEqual(ev_aid, artist_id_db)
            self.assertEqual(lib_match, "unmatched")
            self.assertIsNone(item_id)
            self.assertIsNone(obs_art)  # raw observation stays immutable
            self.assertEqual(obs_alb, "Beacon - Single")
        self.assertEqual([r[11] for r in rows], [120000, 80000])
        self.assertEqual(
            self.query("SELECT plays, skips, reported_ms, local_day FROM daily_track_counts"),
            [(1, None, None, None)],
        )
        ev_rows = self.query("""
            SELECT field_name, rule_code, origin, selected
            FROM field_evidence
            WHERE field_name = 'resolved_artist' AND rule_code = 'daily_time_title_hour'
        """)
        self.assertEqual(len(ev_rows), 2)
        self.assertTrue(all(r[2] == "daily" and r[3] for r in ev_rows))

    def test_daily_nullable_plays_and_skips_with_reported_ms_only(self):
        self._seed_base(
            daily=[self._daily_row(**{"Play Count": "", "Skip Count": "", "Play Duration Milliseconds": "45000"})],
            events=[self._event_row()],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][4], "ArtistA")
        self.assertEqual(rows[0][7], "ArtistA")
        self.assertEqual(
            self.query("SELECT plays, skips, reported_ms FROM daily_track_counts"),
            [(None, None, 45000)],
        )

    def test_daily_repeated_consistent_credits_across_days_recover(self):
        self._seed_base(
            daily=[
                self._daily_row(**{"Date Played": "20260201", "Hours": "12", "Track Description": "ArtistA - Beacon", "Track Identifier": "9001"}),
                self._daily_row(**{"Date Played": "20260202", "Hours": "14", "Track Description": "ArtistA - Beacon", "Track Identifier": "9002"}),
            ],
            events=[
                self._event_row(**{"Event Start Timestamp": "2026-02-01T12:00:00Z", "Event End Timestamp": "2026-02-01T12:03:20Z"}),
                self._event_row(**{"Event Start Timestamp": "2026-02-02T14:00:00Z", "Event End Timestamp": "2026-02-02T14:03:20Z"}),
            ],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 2)
        self.assertTrue(all(r[4] == "ArtistA" and r[7] == "ArtistA" for r in rows))

    def test_daily_conflicting_repeated_credits_vetoed(self):
        self._seed_base(
            daily=[
                self._daily_row(**{"Date Played": "20260201", "Hours": "12", "Track Description": "ArtistA - Beacon", "Track Identifier": "9001"}),
                self._daily_row(**{"Date Played": "20260202", "Hours": "14", "Track Description": "ArtistB - Beacon", "Track Identifier": "9002"}),
            ],
            events=[
                self._event_row(**{"Event Start Timestamp": "2026-02-01T12:00:00Z", "Event End Timestamp": "2026-02-01T12:03:20Z"}),
                self._event_row(**{"Event Start Timestamp": "2026-02-02T14:00:00Z", "Event End Timestamp": "2026-02-02T14:03:20Z"}),
            ],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 2)
        self.assertTrue(all(r[4] is None and r[7] is None for r in rows))

    def test_daily_subset_credits_not_merged(self):
        self._seed_base(
            daily=[
                self._daily_row(**{"Track Description": "Solo - Beacon", "Track Identifier": "9001"}),
                self._daily_row(**{"Track Description": "Solo & Guest - Beacon", "Track Identifier": "9002"}),
            ],
            events=[self._event_row()],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        anchor_id = rows[0][0]
        self.assertEqual(anchor_id, rows[0][6])
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])
        conflict_ev = self.db.execute("""
            SELECT row_id, field_name, direction, selected, rule_code, origin
            FROM field_evidence
            WHERE row_id = ? AND field_name = 'resolved_artist'
              AND direction = 'conflicts' AND NOT selected
              AND rule_code = 'daily_artist_conflict'
        """, [anchor_id]).fetchall()
        self.assertEqual(len(conflict_ev), 2)
        self.assertTrue(all(r[5] == "daily" for r in conflict_ev))

    def test_daily_timing_mismatch_and_unverified_clock_do_not_recover(self):
        self._seed_base(
            daily=[self._daily_row(**{"Hours": "13"})],
            events=[self._event_row()],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])

        # Also verify utc_end=False disables Daily timestamp alignment.
        self.db.close()
        self.db = duckdb.connect(str(self.root / "unverified.duckdb"))
        self.csv(library.DAILY_TRACKS_CSV, [self._daily_row(**{"Hours": "12"})])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=False)
        rows2 = self._activity_only_summary()
        self.assertEqual(len(rows2), 1)
        self.assertIsNone(rows2[0][4])
        self.assertIsNone(rows2[0][7])

    def test_daily_strong_conflict_with_title_duration_vetoes(self):
        bridge = self._write_json("bridge.json", {
            "schemaVersion": 1,
            "tracks": [{
                "title": "Beacon",
                "artist": "RealArtist",
                "album": "Different Album",
                "durationMs": 200100,
                "isCloud": True,
                "hasLocalFile": False,
            }],
        })
        self._seed_base(
            tracks=[{
                "Title": "Beacon",
                "Artist": "RealArtist",
                "Album": "Different Album",
                "Track Duration": 200100,
                "Track Identifier": "lib1",
            }],
            daily=[self._daily_row(**{"Track Description": "BootlegArtist - Beacon"})],
            events=[self._event_row()],
            supplements={"music_library": bridge},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])
        conflicts = self.query("""
            SELECT direction, selected, origin
            FROM field_evidence
            WHERE field_name = 'resolved_artist' AND direction = 'conflicts'
        """)
        self.assertTrue(conflicts)
        self.assertTrue(all(not r[1] for r in conflicts))

    def test_play_history_corroborated_by_title_duration_recovers_with_both_sources(self):
        self.csv(rs.TRACK_PLAY_HISTORY_CSV, [{"Track Name": "ArtistPH - Beacon"}])
        bridge = self._write_json("bridge.json", {
            "schemaVersion": 1,
            "tracks": [{
                "title": "Beacon",
                "artist": "ArtistPH",
                "album": "Other Record",
                "durationMs": 200250,
                "isCloud": True,
                "hasLocalFile": False,
            }],
        })
        self._seed_base(
            events=[self._event_row()],
            supplements={"music_library": bridge},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][4], "ArtistPH")
        self.assertEqual(rows[0][7], "ArtistPH")
        origins = {
            r[0]
            for r in self.query("""
                SELECT origin FROM field_evidence
                WHERE field_name = 'resolved_artist'
                  AND rule_code = 'play_history_title_duration'
                  AND selected
            """)
        }
        self.assertEqual(origins, {"track_play_history", "music_library"})

    def test_meta_title_duration_order_insensitive_multi_artist_consensus(self):
        bridge = self._write_json("bridge.json", {
            "schemaVersion": 1,
            "tracks": [{
                "title": "Beacon",
                "artist": "Beta & Alpha",
                "album": "Other Release",
                "durationMs": 200300,
                "isCloud": True,
                "hasLocalFile": False,
            }],
        })
        self._seed_base(
            artists=[{"Artist Identifier": "a1", "Artist Name": "Alpha"}],
            tracks=[{
                "Title": "Beacon",
                "Artist": "Alpha & Beta",
                "Album": "Another Release",
                "Track Duration": 200100,
                "Track Identifier": "lib1",
            }],
            events=[self._event_row()],
            supplements={"music_library": bridge},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertIn(rows[0][4], ("Alpha & Beta", "Beta & Alpha"))
        self.assertEqual(rows[0][4], rows[0][7])
        # Never collapse a multi-artist credit onto a solo artist_id.
        self.assertIsNone(rows[0][5])
        self.assertIsNone(rows[0][8])
        origins = {
            r[0]
            for r in self.query("""
                SELECT origin FROM field_evidence
                WHERE field_name = 'resolved_artist'
                  AND rule_code = 'meta_title_duration'
                  AND selected
            """)
        }
        self.assertEqual(origins, {"tracks", "music_library"})

    def test_catalog_title_album_alternate_edition_recovers_without_release_upgrade(self):
        # Two saved editions of the exact same title+album by the same artist (4s/3.5s drift)
        # prevent Tier 40 from picking a unique release, so it stays activity_only;
        # catalog_title_album recovers the unanimous artist without upgrading the release.
        cache = self._write_json("cache.json", {
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:555": {
                    "provider": "itunes-lookup",
                    "scope": "us",
                    "catalogId": "555",
                    "status": "ok",
                    "attributes": {
                        "trackId": 555,
                        "kind": "song",
                        "country": "USA",
                        "trackName": "Beacon",
                        "artistName": "ArtistCat",
                        "collectionName": "Beacon - Single",
                        "trackTimeMillis": 204000,
                    },
                }
            },
        })
        self._seed_base(
            tracks=[
                {
                    "Title": "Beacon",
                    "Artist": "ArtistCat",
                    "Album": "Beacon - Single",
                    "Track Duration": 204000,
                    "Track Identifier": "lib1",
                    "Apple Music Track Identifier": "555",
                },
                {
                    "Title": "Beacon",
                    "Artist": "ArtistCat",
                    "Album": "Beacon - Single",
                    "Track Duration": 203500,
                    "Track Identifier": "lib2",
                    "Apple Music Track Identifier": "556",
                },
            ],
            events=[self._event_row()],
            supplements={"itunes_lookup_us": cache},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][1], "activity_only")
        self.assertIsNone(rows[0][2])  # album_id stays NULL (no release upgrade)
        self.assertIsNone(rows[0][3])  # recording_id stays NULL
        self.assertEqual(rows[0][4], "ArtistCat")
        self.assertEqual(rows[0][7], "ArtistCat")
        self.assertEqual(rows[0][9], "unmatched")

    def test_rejects_uncorroborated_title_only_single_local_album_only_and_qualifiers(self):
        # Play History only (no td match)
        self.csv(rs.TRACK_PLAY_HISTORY_CSV, [{"Track Name": "ArtistPH - Beacon"}])
        # Unqualified catalog row must not match "(Live)" qualifier
        cache = self._write_json("cache.json", {
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:777": {
                    "provider": "itunes-lookup",
                    "scope": "us",
                    "catalogId": "777",
                    "status": "ok",
                    "attributes": {
                        "trackId": 777,
                        "kind": "song",
                        "country": "USA",
                        "trackName": "Wave",
                        "artistName": "ArtistWave",
                        "collectionName": "Wave - Single",
                        "trackTimeMillis": 200000,
                    },
                }
            },
        })
        self._seed_base(
            tracks=[
                {
                    "Title": "OtherSong",
                    "Artist": "AlbumOnlyArtist",
                    "Album": "AlbumOnly - LP",
                    "Track Duration": 200000,
                    "Track Identifier": "lib1",
                },
                {
                    "Title": "LocalOnly",
                    "Artist": "LocalArtist",
                    "Album": "Local Release",
                    "Track Duration": 200000,
                    "Track Identifier": "lib2",
                },
            ],
            events=[
                self._event_row(**{"Song Name": "Beacon", "Album Name": "Beacon - Single"}),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T13:00:00Z",
                    "Event End Timestamp": "2026-02-01T13:03:20Z",
                    "Song Name": "Wave (Live)",
                    "Album Name": "Wave - Single",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T14:00:00Z",
                    "Event End Timestamp": "2026-02-01T14:03:20Z",
                    "Song Name": "TargetOnSharedAlbum",
                    "Album Name": "AlbumOnly - LP",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T15:00:00Z",
                    "Event End Timestamp": "2026-02-01T15:03:20Z",
                    "Song Name": "LocalOnly",
                    "Album Name": "Different Album",
                }),
            ],
            supplements={"itunes_lookup_us": cache},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 4)
        self.assertTrue(all(r[4] is None and r[7] is None for r in rows))

    def test_duration_outliers_and_incoherent_group_vetoed(self):
        # Single local title+album with 100s outlier + extreme 2.5x iTunes outlier + incoherent group spread
        cache = self._write_json("cache.json", {
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:888": {
                    "provider": "itunes-lookup",
                    "scope": "us",
                    "catalogId": "888",
                    "status": "ok",
                    "attributes": {
                        "trackId": 888,
                        "kind": "song",
                        "country": "USA",
                        "trackName": "ExtremeLen",
                        "artistName": "ArtistExt",
                        "collectionName": "ExtremeLen - Single",
                        "trackTimeMillis": 60000,
                    },
                }
            },
        })
        self._seed_base(
            tracks=[{
                "Title": "LocalOutlier",
                "Artist": "ArtistOut",
                "Album": "LocalOutlier - Single",
                "Track Duration": 100000,
                "Track Identifier": "lib1",
            }],
            daily=[self._daily_row(**{"Track Description": "ArtistGrp - GroupSong", "Hours": "12"})],
            events=[
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T11:00:00Z",
                    "Event End Timestamp": "2026-02-01T11:03:20Z",
                    "Song Name": "LocalOutlier",
                    "Album Name": "LocalOutlier - Single",
                    "Media Duration In Milliseconds": "200000",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T11:30:00Z",
                    "Event End Timestamp": "2026-02-01T11:33:20Z",
                    "Song Name": "ExtremeLen",
                    "Album Name": "ExtremeLen - Single",
                    "Media Duration In Milliseconds": "180000",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T12:00:00Z",
                    "Event End Timestamp": "2026-02-01T12:03:00Z",
                    "Song Name": "GroupSong",
                    "Album Name": "GroupSong - Single",
                    "Media Duration In Milliseconds": "180000",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-02T12:00:00Z",
                    "Event End Timestamp": "2026-02-02T12:04:10Z",
                    "Song Name": "GroupSong",
                    "Album Name": "GroupSong - Single",
                    "Media Duration In Milliseconds": "250000",
                }),
            ],
            supplements={"itunes_lookup_us": cache},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 4)
        self.assertTrue(all(r[4] is None and r[7] is None for r in rows))

    def test_duplicate_artist_name_leaves_artist_id_null(self):
        self._seed_base(
            artists=[
                {"Artist Identifier": "a1", "Artist Name": "SameName"},
                {"Artist Identifier": "a2", "Artist Name": "SameName"},
            ],
            daily=[self._daily_row(**{"Track Description": "SameName - Beacon"})],
            events=[self._event_row()],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][4], "SameName")
        self.assertEqual(rows[0][7], "SameName")
        self.assertIsNone(rows[0][5])
        self.assertIsNone(rows[0][8])

    def test_activity_derived_daily_credit_is_not_reused_as_evidence(self):
        # Directly verify staged behavior when a daily row's credit evidence originates from activity.
        from amstats.identity import activity_credits

        self._seed_base(
            daily=[self._daily_row(**{"Track Description": "ArtistA - Beacon", "Hours": "12"})],
            events=[self._event_row()],
        )
        # Re-create staging tables from a fresh DB with no daily credit before calling activity_credits.
        self.db.close()
        self.db = duckdb.connect(str(self.root / "circular.duckdb"))
        (self.root / library.DAILY_TRACKS_CSV).unlink(missing_ok=True)
        self.archive(library.ARTISTS_ZIP, [])
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [self._event_row()])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)

        # Build st_* views/tables mimicking attribution staging, inserting a Daily row whose
        # credit field_evidence explicitly came from origin='activity'.
        for table in facts.TABLES:
            self.db.execute(f"CREATE TEMP TABLE st_{table} AS SELECT * FROM {table}")
        ev_id = self.db.execute("SELECT event_id FROM st_activity_events").fetchone()[0]
        src_id = self.db.execute("SELECT coalesce(max(source_id), 0) + 1 FROM st_sources").fetchone()[0]
        rid = self.db.execute("SELECT max(row_id) + 1 FROM st_source_rows").fetchone()[0]
        self.db.execute(
            "INSERT INTO st_sources VALUES (?, 'daily', 0, 'available', 'utc_end_to_local_start', DATE '2026-02-01', DATE '2026-02-01', 1)",
            [src_id],
        )
        self.db.execute(
            "INSERT INTO st_source_rows VALUES (?, ?, 1, 0, 'included', NULL)",
            [rid, src_id],
        )
        self.db.execute(
            """
            INSERT INTO st_observations (row_id, description, title, artist, title_key, artist_key)
            VALUES (?, 'CircularArtist - Beacon', 'Beacon', 'CircularArtist', 'beacon', 'circularartist')
            """,
            [rid],
        )
        self.db.execute(
            """
            INSERT INTO st_daily_track_counts
              (count_id, source_day, raw_track_id, reported_hours, plays, skips, reported_ms,
               match_reason, day_status, day_reason)
            VALUES (?, DATE '2026-02-01', '9999', [12]::UTINYINT[], 1, NULL, NULL,
                    'daily_only', 'unmatched', 'no_identity')
            """,
            [rid],
        )
        self.db.execute(
            """
            INSERT INTO st_field_evidence
              (row_id, field_name, evidence_row, rule_code, direction, selected, origin, external_id)
            VALUES (?, 'credit', ?, 'exact_title', 'supports', true, 'activity', '')
            """,
            [rid, ev_id],
        )
        activity_credits.recover(self.db)
        self.assertEqual(self.db.execute("SELECT count(*) FROM st_track_artists").fetchone()[0], 0)
        self.assertIsNone(
            self.db.execute("SELECT resolved_artist FROM st_activity_events WHERE event_id = ?", [ev_id]).fetchone()[0],
        )

    def test_ambiguous_daily_cluster_never_falls_through_to_catalog_td(self):
        # Synthetic Hydrocodone/530 pattern: Daily has disjoint artists at the same title/hour,
        # while iTunes + library agree on one side. Must veto instead of falling through.
        cache = self._write_json("cache.json", {
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:101": {
                    "provider": "itunes-lookup",
                    "scope": "us",
                    "catalogId": "101",
                    "status": "ok",
                    "attributes": {
                        "trackId": 101,
                        "kind": "song",
                        "country": "USA",
                        "trackName": "Colliding",
                        "artistName": "ArtistOne",
                        "collectionName": "Different Album",
                        "trackTimeMillis": 200000,
                    },
                }
            },
        })
        self._seed_base(
            tracks=[{
                "Title": "Colliding",
                "Artist": "ArtistOne",
                "Album": "Another Album",
                "Track Duration": 200000,
                "Track Identifier": "lib1",
                "Apple Music Track Identifier": "101",
            }],
            daily=[
                self._daily_row(**{"Track Description": "ArtistOne - Colliding", "Track Identifier": "101"}),
                self._daily_row(**{"Track Description": "ArtistTwo - Colliding", "Track Identifier": "202"}),
            ],
            events=[self._event_row(**{"Song Name": "Colliding", "Album Name": "Colliding - Single"})],
            supplements={"itunes_lookup_us": cache},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        anchor_id = rows[0][0]
        self.assertEqual(anchor_id, rows[0][6])
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])
        conflict_ev = self.db.execute("""
            SELECT row_id, field_name, direction, selected, rule_code, origin
            FROM field_evidence
            WHERE row_id = ? AND field_name = 'resolved_artist'
              AND direction = 'conflicts' AND NOT selected
              AND rule_code = 'daily_artist_conflict'
        """, [anchor_id]).fetchall()
        self.assertEqual(len(conflict_ev), 2)
        self.assertTrue(all(r[5] == "daily" for r in conflict_ev))

    def test_daily_conflicting_raw_id_alias_vetoes(self):
        # Uploaded/matched library track shares raw_track_id with Daily row but has a conflicting artist.
        self._seed_base(
            tracks=[{
                "Title": "OriginalTitle",
                "Artist": "RealLibraryArtist",
                "Album": "Real Album",
                "Track Duration": 210000,
                "Track Identifier": "lib1",
                "Apple Music Track Identifier": "9001",
            }],
            daily=[self._daily_row(**{"Track Description": "UploadedAliasArtist - Beacon", "Track Identifier": "9001"})],
            events=[self._event_row()],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])
        conflicts = self.db.execute("""
            SELECT rule_code, direction, selected
            FROM field_evidence
            WHERE row_id = ? AND field_name = 'resolved_artist'
              AND rule_code = 'daily_raw_alias_conflict'
        """, [rows[0][0]]).fetchall()
        self.assertTrue(conflicts)
        self.assertTrue(all(r[1] == "conflicts" and not r[2] for r in conflicts))

    def test_catalog_title_album_large_duration_diff_rejected_even_multi_source(self):
        # Synthetic Good Time/HAPPY/Metamorphosis pattern: exact title+album across iTunes + tracks
        # with >5s duration delta must NOT be auto-promoted.
        cache = self._write_json("cache.json", {
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:303": {
                    "provider": "itunes-lookup",
                    "scope": "us",
                    "catalogId": "303",
                    "status": "ok",
                    "attributes": {
                        "trackId": 303,
                        "kind": "song",
                        "country": "USA",
                        "trackName": "CommonTitle",
                        "artistName": "OtherArtist",
                        "collectionName": "CommonTitle - Single",
                        "trackTimeMillis": 245000,
                    },
                }
            },
        })
        self._seed_base(
            tracks=[{
                "Title": "CommonTitle",
                "Artist": "OtherArtist",
                "Album": "CommonTitle - Single",
                "Track Duration": 245000,
                "Track Identifier": "lib1",
            }],
            events=[self._event_row(**{
                "Song Name": "CommonTitle",
                "Album Name": "CommonTitle - Single",
                "Media Duration In Milliseconds": "200000",
            })],
            supplements={"itunes_lookup_us": cache},
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0][4])
        self.assertIsNone(rows[0][7])
        conflicts = self.db.execute("""
            SELECT rule_code, direction, selected
            FROM field_evidence
            WHERE row_id = ? AND field_name = 'resolved_artist'
              AND rule_code = 'catalog_ta_duration_outlier'
        """, [rows[0][0]]).fetchall()
        self.assertTrue(conflicts)
        self.assertTrue(all(r[1] == "conflicts" and not r[2] for r in conflicts))

    def test_single_uncorroborated_timestamp_does_not_propagate_across_duration_spread(self):
        # Two events with 2s duration spread (>1s tolerance, <=5s group drift): a single
        # uncorroborated Daily hit must not broadcast across potentially different versions.
        self._seed_base(
            daily=[self._daily_row()],
            events=[
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-01T12:00:00Z",
                    "Event End Timestamp": "2026-02-01T12:03:20Z",
                    "Media Duration In Milliseconds": "200000",
                }),
                self._event_row(**{
                    "Event Start Timestamp": "2026-02-02T09:00:00Z",
                    "Event End Timestamp": "2026-02-02T09:03:20Z",
                    "Media Duration In Milliseconds": "202000",
                }),
            ],
        )
        rows = self._activity_only_summary()
        self.assertEqual(len(rows), 2)
        self.assertTrue(all(r[4] is None and r[7] is None for r in rows))
