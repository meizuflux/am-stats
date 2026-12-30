import json

from amstats.ingestion import library
from amstats.storage import facts, songs
from tests.test_resolution import MusicFixture


class ActivityFallbackTests(MusicFixture):
    def _event_row(self, **overrides):
        row = {
            "Event Type": "PLAY_END",
            "Media Type": "AUDIO",
            "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:03:52Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "232000",
            "Song Name": "Signal",
            "Artist Name": "",
            "Album Name": "Signal - Single",
            "Media Duration In Milliseconds": "232000",
        }
        row.update(overrides)
        return row

    def test_source_only_activity_groups_minor_lengths_and_stays_separate_from_deluxe(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Signal",
            "Artist": "ArtistA",
            "Album": "Full Record (Deluxe)",
            "Track Duration": 231999,
            "Genre": "Pop",
            "Track Identifier": "lib1",
            "Apple Music Track Identifier": "100",
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        (self.root / library.DAILY_TRACKS_CSV).unlink(missing_ok=True)
        lengths = [231000, 231998, 231999, 232042, 232046, 232064]
        events = [
            self._event_row(
                **{
                    "Event Start Timestamp": f"2026-01-01T1{i}:00:00Z",
                    "Event End Timestamp": f"2026-01-01T1{i}:03:52Z",
                    "Play Duration Milliseconds": str(100000 + i),
                    "Media Duration In Milliseconds": str(length),
                }
            )
            for i, length in enumerate(lengths)
        ]
        # Separate linked release with same title on a different album.
        events.append(
            self._event_row(
                **{
                    "Event Start Timestamp": "2026-01-02T12:00:00Z",
                    "Event End Timestamp": "2026-01-02T12:03:52Z",
                    "Album Name": "Full Record (Deluxe)",
                    "Play Duration Milliseconds": "50000",
                    "Media Duration In Milliseconds": "231999",
                }
            )
        )
        self.csv(library.PLAY_ACTIVITY_CSV, events)
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        songs.install(self.db)

        expected_single_ms = sum(100000 + i for i in range(len(lengths)))
        catalog = songs.query(
            self.db,
            """
            SELECT title, artist, album, plays, skips, reported_ms, activity_ms,
                   release_count, playlist_position_count,
                   recording_id, standalone_track_id,
                   recording_status, recording_reason, is_source_only
            FROM v_songs_catalog
            ORDER BY album
            """,
        )
        self.assertEqual(len(catalog), 2)
        deluxe, single = catalog
        self.assertEqual(deluxe["album"], "Full Record (Deluxe)")
        self.assertEqual(deluxe["artist"], "ArtistA")
        self.assertEqual(deluxe["activity_ms"], 50000)
        self.assertFalse(deluxe["is_source_only"])

        self.assertEqual(single["title"], "Signal")
        self.assertIsNone(single["artist"])
        self.assertEqual(single["album"], "Signal - Single")
        self.assertIsNone(single["plays"])
        self.assertIsNone(single["skips"])
        self.assertIsNone(single["reported_ms"])
        self.assertEqual(single["activity_ms"], expected_single_ms)
        self.assertEqual(single["release_count"], 1)
        self.assertEqual(single["playlist_position_count"], 0)
        self.assertIsNone(single["recording_id"])
        self.assertIsNotNone(single["standalone_track_id"])
        self.assertEqual(single["recording_status"], "unresolved")
        self.assertEqual(single["recording_reason"], "activity_only")
        self.assertTrue(single["is_source_only"])

        # No library membership or artwork catalog IDs invented.
        self.assertEqual(self.query("SELECT count(*) FROM library_items WHERE item_kind='track'"), [(1,)])
        self.assertEqual(self.query("SELECT count(*) FROM v_artwork_catalog_ids"), [(1,)])
        # Underlying match_reason preserved and direct_recording_id/item_id stay NULL.
        self.assertEqual(
            self.query(
                """
                SELECT DISTINCT a.match_reason, a.direct_recording_id, a.item_id, a.library_match
                FROM activity_events a
                JOIN tracks t ON t.track_id = a.track_id
                WHERE t.recording_reason = 'activity_only'
                """
            ),
            [("no_release_match", None, None, "unmatched")],
        )
        # Unattributed views and attribution_complete keep activity_only visible as unresolved.
        self.assertEqual(
            self.query("SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_unattributed WHERE basis='local'"),
            [(expected_single_ms,)],
        )
        self.assertEqual(
            self.query("SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_home_unattributed_summary WHERE basis='local'"),
            [(expected_single_ms,)],
        )
        self.assertEqual(
            self.db.execute(
                """
                SELECT attribution_complete FROM v_song_activity_months
                WHERE standalone_track_id = ?
                """,
                [single["standalone_track_id"]],
            ).fetchall(),
            [(False,)],
        )
        # Exact total activity_ms conservation (no double-counting).
        self.assertEqual(
            self.query("SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_songs_catalog"),
            [(expected_single_ms + 50000,)],
        )

    def test_source_only_activity_negative_cases(self):
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(
            library.PLAY_ACTIVITY_CSV,
            [
                # Non-store item types must never become activity_only songs.
                self._event_row(
                    **{
                        "Item Type": "AGGREGATE_NON_CATALOG_PLAY_TIME",
                        "Song Name": "Radio Mix",
                        "Album Name": "Station",
                        "Event Start Timestamp": "2026-01-01T10:00:00Z",
                        "Event End Timestamp": "2026-01-01T10:01:00Z",
                        "Play Duration Milliseconds": "60000",
                    }
                ),
                self._event_row(
                    **{
                        "Item Type": "STREAM",
                        "Song Name": "Live Stream",
                        "Album Name": "Stream",
                        "Event Start Timestamp": "2026-01-01T10:05:00Z",
                        "Event End Timestamp": "2026-01-01T10:06:00Z",
                        "Play Duration Milliseconds": "60000",
                    }
                ),
                self._event_row(
                    **{
                        "Item Type": "TIMED_METADATA_PING",
                        "Song Name": "Ping Song",
                        "Album Name": "Ping",
                        "Event Start Timestamp": "2026-01-01T10:10:00Z",
                        "Event End Timestamp": "2026-01-01T10:10:10Z",
                        "Play Duration Milliseconds": "10000",
                    }
                ),
                # Blank title must never become an activity_only song.
                self._event_row(
                    **{
                        "Song Name": "   ",
                        "Album Name": "Mystery Album",
                        "Event Start Timestamp": "2026-01-01T10:15:00Z",
                        "Event End Timestamp": "2026-01-01T10:16:00Z",
                        "Play Duration Milliseconds": "20000",
                    }
                ),
                # Two title-only rows with missing album & missing artist must stay separate.
                self._event_row(
                    **{
                        "Song Name": "Echo",
                        "Album Name": "",
                        "Artist Name": "",
                        "Event Start Timestamp": "2026-01-01T11:00:00Z",
                        "Event End Timestamp": "2026-01-01T11:01:00Z",
                        "Play Duration Milliseconds": "11000",
                    }
                ),
                self._event_row(
                    **{
                        "Song Name": "Echo",
                        "Album Name": "",
                        "Artist Name": "",
                        "Event Start Timestamp": "2026-01-01T11:05:00Z",
                        "Event End Timestamp": "2026-01-01T11:06:00Z",
                        "Play Duration Milliseconds": "12000",
                    }
                ),
            ],
        )
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        songs.install(self.db)

        self.assertEqual(
            self.query(
                """
                SELECT count(*) FROM activity_events
                WHERE item_type IN ('AGGREGATE_NON_CATALOG_PLAY_TIME', 'STREAM', 'TIMED_METADATA_PING')
                  AND track_id IS NOT NULL
                """
            ),
            [(0,)],
        )
        self.assertEqual(
            self.query(
                """
                SELECT count(*) FROM activity_events a
                JOIN observations o ON o.row_id = a.event_id
                WHERE coalesce(trim(o.title), '') = '' AND a.track_id IS NOT NULL
                """
            ),
            [(0,)],
        )
        # Echo events must be 2 separate activity_only rows (never title-only merged).
        self.assertEqual(
            self.query(
                """
                SELECT activity_ms, recording_reason, is_source_only
                FROM v_songs_catalog WHERE title = 'Echo' ORDER BY activity_ms
                """
            ),
            [(11000, "activity_only", True), (12000, "activity_only", True)],
        )

    def test_source_only_activity_separates_explicitness_and_exposes_local_inferred(self):
        import duckdb
        from amstats.identity import attribution

        db = duckdb.connect(":memory:")
        try:
            db.execute("""
                CREATE TEMP TABLE st_observations(
                    row_id BIGINT, title VARCHAR, title_key VARCHAR, artist VARCHAR,
                    album VARCHAR, album_key VARCHAR, duration_ms BIGINT, explicit_flag BOOLEAN
                );
                CREATE TEMP TABLE st_activity_events(
                    event_id BIGINT, track_id BIGINT, direct_recording_id BIGINT,
                    item_type VARCHAR, match_reason VARCHAR, resolved_artist VARCHAR,
                    artist_id BIGINT, resolved_genre VARCHAR
                );
                CREATE TEMP TABLE st_tracks(
                    track_id BIGINT, source_row BIGINT, title VARCHAR, title_key VARCHAR,
                    genre VARCHAR, duration_ms BIGINT, explicit_flag BOOLEAN,
                    recording_status VARCHAR, recording_reason VARCHAR
                );
                CREATE TEMP TABLE st_track_artists(
                    track_id BIGINT, credit_no INT, artist_id BIGINT,
                    credited_as VARCHAR, credit_role VARCHAR
                );
                CREATE TEMP TABLE st_field_evidence(
                    row_id BIGINT, field_name VARCHAR, evidence_row BIGINT, rule_code VARCHAR,
                    direction VARCHAR, selected BOOLEAN, origin VARCHAR, external_id VARCHAR
                );
                INSERT INTO st_observations VALUES
                    (1, 'Rated', 'rated', NULL, 'Rated - Single', 'rated - single', 180000, true),
                    (2, 'Rated', 'rated', NULL, 'Rated - Single', 'rated - single', 180000, false),
                    (3, 'Rated', 'rated', NULL, 'Rated - Single', 'rated - single', 180000, NULL);
                INSERT INTO st_activity_events VALUES
                    (1, NULL, NULL, 'ITUNES_STORE_CONTENT', 'no_release_match', NULL, NULL, NULL),
                    (2, NULL, NULL, 'ITUNES_STORE_CONTENT', 'no_release_match', NULL, NULL, NULL),
                    (3, NULL, NULL, 'ITUNES_STORE_CONTENT', 'no_release_match', NULL, NULL, NULL);
            """)
            attribution.activity_only_songs(db)
            self.assertEqual(
                db.execute(
                    "SELECT track_id, explicit_flag, recording_reason FROM st_tracks ORDER BY track_id"
                ).fetchall(),
                [(1, True, "activity_only"), (2, False, "activity_only"), (3, None, "activity_only")],
            )
        finally:
            db.close()

        # Verify v_songs_catalog exposes local_duration_inferred separately from is_source_only.
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "ArtistA"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Known Song", "Artist": "ArtistA", "Album": "Known Album",
            "Track Duration": 200000, "Track Identifier": "lib1",
            "Apple Music Track Identifier": "100",
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            self._event_row(**{
                "Song Name": "Known Song", "Album Name": "Known Album",
                "Play Duration Milliseconds": "30000", "Media Duration In Milliseconds": "200000",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:00:30Z",
            }),
            self._event_row(**{
                "Song Name": "Known Song", "Album Name": "Known Album",
                "Play Duration Milliseconds": "15000", "Media Duration In Milliseconds": "200000",
                "Event Start Timestamp": "2026-01-01T13:00:00Z",
                "Event End Timestamp": "2026-01-01T13:00:15Z",
            }),
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        # Simulate local_music.py assigning local_duration_inferred to the second event.
        second_ev = self.query("SELECT max(event_id) FROM activity_events")[0][0]
        self.db.execute(
            "UPDATE activity_events SET match_reason='local_duration_inferred' WHERE event_id=?",
            [second_ev],
        )
        songs.install(self.db)
        self.assertEqual(
            self.query(
                """
                SELECT title, activity_ms, is_source_only, has_inferred_activity, inferred_activity_ms
                FROM v_songs_catalog WHERE title='Known Song'
                """
            ),
            [("Known Song", 45000, False, True, 15000)],
        )

    def test_duration_drift_links_direct_recording_when_multiple_placements_agree(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(
            library.TRACKS_ZIP,
            [
                {
                    "Title": "Same Rec",
                    "Artist": "Credit",
                    "Album": "Main Album",
                    "Track Duration": 200000,
                    "Genre": "Pop",
                    "Track Identifier": "lib1",
                    "Apple Music Track Identifier": "101",
                },
                {
                    "Title": "Same Rec",
                    "Artist": "Credit",
                    "Album": "Main Album",
                    "Track Duration": 200000,
                    "Genre": "Pop",
                    "Track Identifier": "lib2",
                    "Apple Music Track Identifier": "102",
                },
                # Negative: two tracks with different ISRCs on same album/title.
                {
                    "Title": "Diff Rec",
                    "Artist": "Credit",
                    "Album": "Other Album",
                    "Track Duration": 200000,
                    "Genre": "Pop",
                    "Track Identifier": "lib3",
                    "Apple Music Track Identifier": "103",
                },
                {
                    "Title": "Diff Rec",
                    "Artist": "Credit",
                    "Album": "Other Album",
                    "Track Duration": 200000,
                    "Genre": "Pop",
                    "Track Identifier": "lib4",
                    "Apple Music Track Identifier": "104",
                },
            ],
        )
        self.archive(
            library.IMPORT_TRACKS_ZIP,
            [
                {
                    "Track Name": "Same Rec",
                    "Track Artist Name": "Credit",
                    "Album Name": "Main Album",
                    "Track Duration": 200000,
                    "ISRC ID": "USRC10000001",
                    "Library State": "ADDED",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Matched IDs": ["101"],
                    "Imported Library Track ID": "lib1",
                },
                {
                    "Track Name": "Same Rec",
                    "Track Artist Name": "Credit",
                    "Album Name": "Main Album",
                    "Track Duration": 200000,
                    "ISRC ID": "USRC10000001",
                    "Library State": "ADDED",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Matched IDs": ["102"],
                    "Imported Library Track ID": "lib2",
                },
                {
                    "Track Name": "Diff Rec",
                    "Track Artist Name": "Credit",
                    "Album Name": "Other Album",
                    "Track Duration": 200000,
                    "ISRC ID": "USRC10000002",
                    "Library State": "ADDED",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Matched IDs": ["103"],
                    "Imported Library Track ID": "lib3",
                },
                {
                    "Track Name": "Diff Rec",
                    "Track Artist Name": "Credit",
                    "Album Name": "Other Album",
                    "Track Duration": 200000,
                    "ISRC ID": "USRC10000003",
                    "Library State": "ADDED",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Matched IDs": ["104"],
                    "Imported Library Track ID": "lib4",
                },
            ],
        )
        self.csv(
            library.PLAY_ACTIVITY_CSV,
            [
                # Should resolve via direct_recording_id (drift = 1200ms <= 5000ms).
                self._event_row(
                    **{
                        "Song Name": "Same Rec",
                        "Album Name": "Main Album",
                        "Play Duration Milliseconds": "20000",
                        "Media Duration In Milliseconds": "201200",
                        "Event Start Timestamp": "2026-01-01T12:00:00Z",
                        "Event End Timestamp": "2026-01-01T12:00:20Z",
                    }
                ),
                # Negative: drift > 5000ms must stay metadata_conflict (activity_only).
                self._event_row(
                    **{
                        "Song Name": "Same Rec",
                        "Album Name": "Main Album",
                        "Play Duration Milliseconds": "21000",
                        "Media Duration In Milliseconds": "206500",
                        "Event Start Timestamp": "2026-01-01T13:00:00Z",
                        "Event End Timestamp": "2026-01-01T13:00:21Z",
                    }
                ),
                # Negative: conflicting recordings must stay metadata_conflict (activity_only).
                self._event_row(
                    **{
                        "Song Name": "Diff Rec",
                        "Album Name": "Other Album",
                        "Play Duration Milliseconds": "22000",
                        "Media Duration In Milliseconds": "201200",
                        "Event Start Timestamp": "2026-01-01T14:00:00Z",
                        "Event End Timestamp": "2026-01-01T14:00:22Z",
                    }
                ),
            ],
        )
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        rows = self.query(
            """
            SELECT a.duration_ms, a.match_reason, a.track_id IS NOT NULL,
                   a.direct_recording_id IS NOT NULL, a.resolved_artist,
                   t.recording_reason
            FROM activity_events a
            LEFT JOIN tracks t ON t.track_id = a.track_id
            ORDER BY a.duration_ms
            """
        )
        self.assertEqual(
            rows,
            [
                (20000, "release_match_duration_drift", False, True, "Credit", None),
                (21000, "metadata_conflict", True, False, None, "activity_only"),
                (22000, "metadata_conflict", True, False, None, "activity_only"),
            ],
        )

    def test_supplement_qualifier_and_album_base_match_with_risk_vetoes(self):
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(
            library.PLAY_ACTIVITY_CSV,
            [
                # Safe qualifier match: "Original" is not audio-variant risk.
                self._event_row(
                    **{
                        "Song Name": "Track One",
                        "Album Name": "Tape (Original)",
                        "Play Duration Milliseconds": "20000",
                        "Media Duration In Milliseconds": "200000",
                        "Event Start Timestamp": "2026-01-01T12:00:00Z",
                        "Event End Timestamp": "2026-01-01T12:00:20Z",
                    }
                ),
                # Risky qualifier veto: event has no qualifier, supplement is (Remix).
                self._event_row(
                    **{
                        "Song Name": "Track Two",
                        "Album Name": "Mix EP",
                        "Play Duration Milliseconds": "21000",
                        "Media Duration In Milliseconds": "180000",
                        "Event Start Timestamp": "2026-01-01T12:05:00Z",
                        "Event End Timestamp": "2026-01-01T12:05:21Z",
                    }
                ),
                # Safe album_base match: (Deluxe) -> base album.
                self._event_row(
                    **{
                        "Song Name": "Track Three",
                        "Album Name": "Main LP (Deluxe)",
                        "Play Duration Milliseconds": "22000",
                        "Media Duration In Milliseconds": "210000",
                        "Event Start Timestamp": "2026-01-01T12:10:00Z",
                        "Event End Timestamp": "2026-01-01T12:10:22Z",
                    }
                ),
                # Risky album_base veto: (Live) must not match studio LP.
                self._event_row(
                    **{
                        "Song Name": "Track Four",
                        "Album Name": "Studio LP (Live)",
                        "Play Duration Milliseconds": "23000",
                        "Media Duration In Milliseconds": "190000",
                        "Event Start Timestamp": "2026-01-01T12:15:00Z",
                        "Event End Timestamp": "2026-01-01T12:15:23Z",
                    }
                ),
            ],
        )
        cache = self.root / "cache.json"
        cache.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "provider": "itunes-lookup",
                    "entries": {
                        "itunes-lookup:us:501": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "501",
                            "status": "ok",
                            "attributes": {
                                "trackId": 501,
                                "kind": "song",
                                "country": "USA",
                                "trackName": "Track One (Original)",
                                "artistName": "Artist One",
                                "collectionName": "Tape (Original)",
                                "trackTimeMillis": 200000,
                                "primaryGenreName": "R&B/Soul",
                            },
                        },
                        "itunes-lookup:us:502": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "502",
                            "status": "ok",
                            "attributes": {
                                "trackId": 502,
                                "kind": "song",
                                "country": "USA",
                                "trackName": "Track Two (Club Remix)",
                                "artistName": "Artist Two",
                                "collectionName": "Mix EP",
                                "trackTimeMillis": 180000,
                                "primaryGenreName": "Dance",
                            },
                        },
                        "itunes-lookup:us:503": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "503",
                            "status": "ok",
                            "attributes": {
                                "trackId": 503,
                                "kind": "song",
                                "country": "USA",
                                "trackName": "Track Three",
                                "artistName": "Artist Three",
                                "collectionName": "Main LP",
                                "trackTimeMillis": 210000,
                                "primaryGenreName": "Pop",
                            },
                        },
                        "itunes-lookup:us:504": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "504",
                            "status": "ok",
                            "attributes": {
                                "trackId": 504,
                                "kind": "song",
                                "country": "USA",
                                "trackName": "Track Four",
                                "artistName": "Artist Four",
                                "collectionName": "Studio LP",
                                "trackTimeMillis": 190000,
                                "primaryGenreName": "Rock",
                            },
                        },
                    },
                }
            )
        )
        facts.build(
            self.db,
            self.root,
            "test",
            resolve=True,
            utc_end=True,
            supplements={"itunes_lookup_us": cache},
        )
        rows = self.query(
            """
            SELECT a.duration_ms, a.match_reason, a.resolved_artist, t.recording_reason
            FROM activity_events a
            LEFT JOIN tracks t ON t.track_id = a.track_id
            ORDER BY a.duration_ms
            """
        )
        self.assertEqual(
            rows,
            [
                (20000, "itunes_lookup_us", "Artist One", "insufficient_evidence"),
                (21000, "no_release_match", None, "activity_only"),
                (22000, "itunes_lookup_us", "Artist Three", "insufficient_evidence"),
                (23000, "no_release_match", None, "activity_only"),
            ],
        )
