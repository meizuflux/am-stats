import json

from amstats.ingestion import library
from amstats.storage import facts
from tests.test_resolution import MusicFixture


class SupplementTests(MusicFixture):
    def build_stream(self, ids=(), artists=("Credit",), saved=False):
        self.music(["Album"], [20000])
        if saved:
            self.archive(library.TRACKS_ZIP, [{"Title": "Test", "Artist": "Credit",
                "Album": "Earlier name", "Track Duration": 20000, "Track Identifier": "1",
                "Apple Music Track Identifier": "100"}])
        else:
            self.archive(library.TRACKS_ZIP, [])
        bridge = self.root / "bridge.json"
        bridge.write_text(json.dumps({"schemaVersion": 1, "tracks": [
            dict(title="Test", artist=a, album="Album", durationMs=20000,
                 genre="Rock", isCloud=True, hasLocalFile=False) for a in artists
        ]}))
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            f"itunes-lookup:us:{i}": dict(provider="itunes-lookup", scope="us",
                catalogId=str(i), status="ok", attributes=dict(trackId=i, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20500, primaryGenreName="Rock")) for i in ids
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"music_library": bridge, "itunes_lookup_us": cache})
        return self.query("""SELECT
            (a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'),
            CASE WHEN t.recording_reason='activity_only' THEN NULL ELSE a.track_id=d.track_id END,
            resolved_artist, resolved_genre, day_status, a.item_id
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
            CROSS JOIN daily_track_counts d""")

    def test_catalog_connects_day_without_membership(self):
        self.assertEqual(self.build_stream([100]),
                         [(True, True, "Credit", "Rock", "unique", None)])
        self.assertEqual(self.query("""SELECT a.title, t.duration_ms, t.genre
            FROM tracks t JOIN albums a USING(album_id)"""), [("Album", 20500, "Rock")])

    def test_bridge_does_not_infer_daily_id(self):
        self.assertEqual(self.build_stream(), [(True, False, "Credit", "Rock", "unmatched", None)])

    def test_catalog_id_reuses_track_after_album_rename(self):
        self.assertEqual(self.build_stream([100], saved=True),
                         [(True, True, "Credit", "Rock", "unique", None)])
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(1,)])

    def test_daily_does_not_break_catalog_tie(self):
        # Conflicting catalog metadata (explicit vs cleaned) must stay unlinked.
        self.music(["Album"], [20000])
        self.archive(library.TRACKS_ZIP, [])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="explicit")),
            "itunes-lookup:us:101": dict(provider="itunes-lookup", scope="us",
                catalogId="101", status="ok", attributes=dict(trackId=101, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="cleaned")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""SELECT
            (a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'),
            CASE WHEN t.recording_reason='activity_only' THEN NULL ELSE a.track_id=d.track_id END,
            resolved_artist, resolved_genre, day_status, a.item_id
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
            CROSS JOIN daily_track_counts d"""),
            [(False, None, "Credit", "Rock", "unmatched", None)])

    def test_identical_metadata_multi_id_tie_breaks_deterministically(self):
        self.assertEqual(self.build_stream([100, 101]),
                         [(True, True, "Credit", "Rock", "unique", None)])
        self.assertEqual(self.query("SELECT match_reason, library_match, item_id FROM activity_events"),
                         [("itunes_lookup_us", "unmatched", None)])

    def test_multi_id_explicitness_conflict_stays_blocked(self):
        self.music(["Album"], [20000])
        self.archive(library.TRACKS_ZIP, [])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="explicit")),
            "itunes-lookup:us:101": dict(provider="itunes-lookup", scope="us",
                catalogId="101", status="ok", attributes=dict(trackId=101, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="cleaned")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""SELECT a.match_reason, t.recording_reason
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id"""),
                         [("supplement_credit_only", "activity_only")])

    def test_supplement_saved_prefers_complete_match_over_blank_album_shadow(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "Renamed EP", "Track Duration": 20000,
             "Genre": "Electronic", "Track Identifier": "1",
             "Apple Music Track Identifier": "100", "Purchased Track Identifier": "100"},
            {"Title": "Test Demo", "Artist": None, "Album": None, "Track Duration": 20052,
             "Track Identifier": "2", "Apple Music Track Identifier": "100"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "", "Album Name": "EP",
            "Media Duration In Milliseconds": "20000",
        }])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="EP",
                    trackTimeMillis=20000, primaryGenreName="Electronic")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT a.match_reason, li.library_ref, a.artist_id IS NOT NULL, a.item_id
            FROM activity_events a JOIN library_items li ON li.track_id=a.track_id
        """), [("catalog_saved_track", "1", True, None)])

    def test_supplement_saved_rejects_conflicting_nonblank_album_copy(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "Renamed EP", "Track Duration": 20000,
             "Track Identifier": "1", "Apple Music Track Identifier": "100"},
            {"Title": "Test", "Artist": "Credit", "Album": "Other EP", "Track Duration": 20000,
             "Track Identifier": "2", "Apple Music Track Identifier": "100"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "", "Album Name": "EP",
            "Media Duration In Milliseconds": "20000",
        }])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="EP",
                    trackTimeMillis=20000, primaryGenreName="Electronic")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""SELECT a.match_reason, t.recording_reason
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id"""),
                         [("supplement_credit_only", "activity_only")])

    def test_supplement_masked_title_promotes_and_links_daily(self):
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
             "Track Description": "Credit - Fuck Song", "Track Identifier": "200",
             "Play Count": "2", "Skip Count": "0"},
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "1",
             "Track Description": "Credit - Extravagant Bullshit//Nunchucks", "Track Identifier": "201",
             "Play Count": "1", "Skip Count": "0"},
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "2",
             "Track Description": "Credit - Fukk Song", "Track Identifier": "202",
             "Play Count": "1", "Skip Count": "0"},
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "3",
             "Track Description": "Credit - Shot Song", "Track Identifier": "203",
             "Play Count": "1", "Skip Count": "0"},
        ])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {"Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
             "Event Start Timestamp": "2025-01-01T23:59:50Z",
             "Event End Timestamp": "2025-01-02T00:00:10Z", "UTC Offset In Seconds": "0",
             "Play Duration Milliseconds": "20000", "Song Name": "Fuck Song",
             "Album Name": "Album", "Media Duration In Milliseconds": "20000"},
            {"Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
             "Event Start Timestamp": "2025-01-02T00:59:50Z",
             "Event End Timestamp": "2025-01-02T01:00:10Z", "UTC Offset In Seconds": "0",
             "Play Duration Milliseconds": "20000", "Song Name": "Extravagant Bullshit//Nunchucks",
             "Album Name": "Album", "Media Duration In Milliseconds": "20000"},
            {"Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
             "Event Start Timestamp": "2025-01-02T01:59:50Z",
             "Event End Timestamp": "2025-01-02T02:00:10Z", "UTC Offset In Seconds": "0",
             "Play Duration Milliseconds": "20000", "Song Name": "Fukk Song",
             "Album Name": "Album", "Media Duration In Milliseconds": "20000"},
            {"Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
             "Event Start Timestamp": "2025-01-02T02:59:50Z",
             "Event End Timestamp": "2025-01-02T03:00:10Z", "UTC Offset In Seconds": "0",
             "Play Duration Milliseconds": "20000", "Song Name": "Shot Song",
             "Album Name": "Album", "Media Duration In Milliseconds": "20000"},
        ])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:200": dict(provider="itunes-lookup", scope="us",
                catalogId="200", status="ok", attributes=dict(trackId=200, kind="song",
                    country="USA", trackName="F**k Song", artistName="Credit",
                    collectionName="Album", trackTimeMillis=20000, primaryGenreName="Hip-Hop")),
            "itunes-lookup:us:201": dict(provider="itunes-lookup", scope="us",
                catalogId="201", status="ok", attributes=dict(trackId=201, kind="song",
                    country="USA", trackName="Extravagant B******t//Nunchucks", artistName="Credit",
                    collectionName="Album", trackTimeMillis=20000, primaryGenreName="Hip-Hop")),
            "itunes-lookup:us:202": dict(provider="itunes-lookup", scope="us",
                catalogId="202", status="ok", attributes=dict(trackId=202, kind="song",
                    country="USA", trackName="F**k Song", artistName="Credit",
                    collectionName="Album", trackTimeMillis=20000, primaryGenreName="Hip-Hop")),
            "itunes-lookup:us:203": dict(provider="itunes-lookup", scope="us",
                catalogId="203", status="ok", attributes=dict(trackId=203, kind="song",
                    country="USA", trackName="S**t Song", artistName="Credit",
                    collectionName="Album", trackTimeMillis=20000, primaryGenreName="Hip-Hop")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT raw_track_id, match_reason, day_status
            FROM daily_track_counts ORDER BY raw_track_id
        """), [
            ("200", "itunes_lookup_us", "unique"),
            ("201", "itunes_lookup_us", "unique"),
            ("202", "daily_only", "unmatched"),
            ("203", "daily_only", "unmatched"),
        ])

    def test_enrich_daily_order_insensitive_multi_artist(self):
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
             "Track Description": "Alpha & Beta - Score", "Track Identifier": "300",
             "Play Count": "1", "Skip Count": "0"},
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "1",
             "Track Description": "Alpha & Gamma - Other", "Track Identifier": "301",
             "Play Count": "1", "Skip Count": "0"},
        ])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:300": dict(provider="itunes-lookup", scope="us",
                catalogId="300", status="ok", attributes=dict(trackId=300, kind="song",
                    country="USA", trackName="Score", artistName="Beta & Alpha",
                    collectionName="OST", trackTimeMillis=20000, primaryGenreName="Soundtrack")),
            "itunes-lookup:us:301": dict(provider="itunes-lookup", scope="us",
                catalogId="301", status="ok", attributes=dict(trackId=301, kind="song",
                    country="USA", trackName="Other", artistName="Beta & Alpha",
                    collectionName="OST", trackTimeMillis=20000, primaryGenreName="Soundtrack")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT d.raw_track_id, t.genre, t.album_id IS NOT NULL, d.artist_id IS NOT NULL
            FROM daily_track_counts d JOIN tracks t ON t.track_id=d.track_id
            ORDER BY d.raw_track_id
        """), [
            ("300", "Soundtrack", True, True),
            ("301", None, False, False),
        ])

    def test_conflicting_artist_vetoes_link(self):
        self.assertEqual(self.build_stream([100], ["Other"]),
                         [(False, None, None, None, "unmatched", None)])

    def test_lossless_supplement_ingestion_enriches_library_and_provenance(self):
        self.music(["Album"], [20000])
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.ALBUMS_ZIP, [{"Album ID": "al1", "Title": "Album"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Test", "Artist": "Credit", "Album": "Album",
            "Album Artist": "Credit", "Track Duration": 20000,
            "Track Identifier": "1", "Apple Music Track Identifier": "100",
        }])
        bridge = self.root / "bridge.json"
        bridge.write_text(json.dumps({"schemaVersion": 1, "tracks": [
            dict(title="Test", artist="Credit", album="Album", durationMs=20000,
                 genre="Rock", isCloud=True, hasLocalFile=False),
            dict(title="Local", artist="Credit", album="Album", durationMs=20000,
                 genre="Rock", isCloud=False, hasLocalFile=True),
            dict(title="Both", artist="Credit", album="Album", durationMs=20000,
                 genre="Rock", isCloud=True, hasLocalFile=True),
        ]}))
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock",
                    trackExplicitness="explicit", discNumber=2, trackNumber=7,
                    releaseDate="2020-05-01T07:00:00Z"))
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"music_library": bridge, "itunes_lookup_us": cache})
        self.assertEqual(self.query(
            "SELECT explicit_flag, disc_no, track_no FROM tracks"
        ), [(True, 2, 7)])
        self.assertEqual(set(self.query("""
            SELECT field_name, origin, rule_code FROM field_evidence
            WHERE rule_code='catalog_enrichment' AND selected
        """)), {
            ("explicit_flag", "itunes_lookup_us", "catalog_enrichment"),
            ("disc_no", "itunes_lookup_us", "catalog_enrichment"),
            ("track_no", "itunes_lookup_us", "catalog_enrichment"),
            ("release_date", "itunes_lookup_us", "catalog_enrichment"),
        })
        self.assertEqual(set(self.query("""
            SELECT o.title, r.reason FROM source_rows r
            JOIN sources s USING(source_id) JOIN observations o USING(row_id)
            WHERE s.source_kind='music_library'
        """)), {("Test", "cloud_only"), ("Local", "local_file"), ("Both", "local_and_cloud")})

    def test_supplement_credit_only_recovers_shared_artist_id(self):
        self.music(["Stream Album"], [20000])
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "First", "Track Duration": 20000,
             "Track Identifier": "1", "Apple Music Track Identifier": "100"},
            {"Title": "Test", "Artist": "Credit", "Album": "Second", "Track Duration": 20000,
             "Track Identifier": "2", "Apple Music Track Identifier": "100"},
        ])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit",
                    collectionName="Stream Album", trackTimeMillis=20000,
                    primaryGenreName="Rock"))
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT a.match_reason, t.recording_reason, a.artist_id IS NOT NULL, a.resolved_artist, a.resolved_genre
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
        """), [("supplement_credit_only", "activity_only", True, "Credit", "Rock")])

    def test_promoted_supplement_groups_with_saved_library_track(self):
        self.music(["Test - Single"], [20000])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Test", "Artist": "Credit", "Album": "Main Album",
            "Track Duration": 20000, "Track Identifier": "1",
            "Apple Music Track Identifier": "100",
        }])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:200": dict(provider="itunes-lookup", scope="us",
                catalogId="200", status="ok", attributes=dict(trackId=200, kind="song",
                    country="USA", trackName="Test", artistName="Credit",
                    collectionName="Test - Single", trackTimeMillis=20000,
                    primaryGenreName="Rock"))
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        # Two tracks (1 saved library, 1 non-library supplement), zero extra library_items,
        # grouped automatically into ONE shared recording_id!
        self.assertEqual(self.query("SELECT count(*) FROM library_items WHERE item_kind='track'"), [(1,)])
        self.assertEqual(self.query("""
            SELECT count(*), count(DISTINCT recording_id),
                   count(*) FILTER (WHERE recording_id IS NOT NULL)
            FROM tracks
        """), [(2, 1, 2)])
        self.assertEqual(self.query("""
            SELECT status, reason FROM duplicate_candidates
        """), [("confirmed", "exact_credit_duration:single")])
        self.assertEqual(self.query("""
            SELECT a.match_reason, a.library_match, a.item_id, t.recording_id IS NOT NULL
            FROM activity_events a JOIN tracks t USING(track_id)
        """), [("itunes_lookup_us", "unmatched", None, True)])

    def test_playlist_context_match_recovers_album_rename(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Test", "Artist": "Credit", "Album": "Library Album",
            "Track Duration": 20000, "Genre": "Rock",
            "Track Identifier": "lib1", "Apple Music Track Identifier": "100",
        }])
        self.archive(library.PLAYLISTS_ZIP, [{
            "Container Identifier": "pl1", "Title": "My Mix", "Container Type": "PLAYLIST",
            "Playlist Item Identifiers": ["lib1"],
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Renamed Album",
            "Media Duration In Milliseconds": "20000",
            "Container Type": "PLAYLIST", "Container iTunes Playlist ID": "pl1",
        }])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT match_reason, track_id IS NOT NULL, artist_id IS NOT NULL,
                   resolved_artist, resolved_genre, item_id
            FROM activity_events
        """), [("playlist_context_match", True, True, "Credit", "Rock", None)])

    def test_playlist_tie_break_resolves_multiple_placements(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "Album",
             "Track Duration": 20000, "Genre": "Rock",
             "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
            {"Title": "Test", "Artist": "Credit", "Album": "Album",
             "Track Duration": 20000, "Genre": "Rock",
             "Track Identifier": "lib2", "Apple Music Track Identifier": "101"},
        ])
        self.archive(library.PLAYLISTS_ZIP, [{
            "Container Identifier": "pl1", "Title": "My Mix", "Container Type": "PLAYLIST",
            "Playlist Item Identifiers": ["lib2"],
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Album",
            "Media Duration In Milliseconds": "20000",
            "Container Type": "PLAYLIST", "Container iTunes Playlist ID": "pl1",
        }])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT a.match_reason, li.library_ref
            FROM activity_events a JOIN library_items li ON li.track_id=a.track_id
        """), [("playlist_tie_break", "lib2")])

    def test_playlist_context_ambiguity_leaves_unlinked(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "First",
             "Track Duration": 20000, "Genre": "Rock",
             "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
            {"Title": "Test", "Artist": "Credit", "Album": "Second",
             "Track Duration": 20000, "Genre": "Rock",
             "Track Identifier": "lib2", "Apple Music Track Identifier": "101"},
        ])
        self.archive(library.PLAYLISTS_ZIP, [{
            "Container Identifier": "pl1", "Title": "My Mix", "Container Type": "PLAYLIST",
            "Playlist Item Identifiers": ["lib1", "lib2"],
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Third",
            "Media Duration In Milliseconds": "20000",
            "Container Type": "PLAYLIST", "Container iTunes Playlist ID": "pl1",
        }])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        # Both playlist items share one confirmed recording_id (exact_credit_duration),
        # so direct_recording_id links unambiguously without picking a release track.
        self.assertEqual(self.query("""SELECT a.match_reason, a.track_id, a.direct_recording_id IS NOT NULL
            FROM activity_events a"""),
                         [("playlist_context_match", None, True)])

        # Distinct recordings (different ISRCs) in the same playlist remain unlinked (activity_only).
        import duckdb
        db2 = duckdb.connect(":memory:")
        try:
            self.archive(library.IMPORT_TRACKS_ZIP, [
                {"Track Name": "Test", "Track Artist Name": "Credit", "Album Name": "First",
                 "Track Duration": 20000, "ISRC ID": "USRC10000010", "Library State": "ADDED",
                 "Match State": "MATCHED_BY_SERVICE", "Matched IDs": ["100"],
                 "Imported Library Track ID": "lib1"},
                {"Track Name": "Test", "Track Artist Name": "Credit", "Album Name": "Second",
                 "Track Duration": 20000, "ISRC ID": "USRC10000011", "Library State": "ADDED",
                 "Match State": "MATCHED_BY_SERVICE", "Matched IDs": ["101"],
                 "Imported Library Track ID": "lib2"},
            ])
            facts.build(db2, self.root, "test", resolve=True, utc_end=True)
            self.assertEqual(db2.execute("""SELECT a.match_reason, a.direct_recording_id, t.recording_reason
                FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id""").fetchall(),
                [("no_release_match", None, "activity_only")])
        finally:
            db2.close()

    def test_exact_album_duration_drift_within_5s_only(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Test", "Artist": "Credit", "Album": "Album",
            "Track Duration": 200000, "Genre": "Rock",
            "Track Identifier": "lib1", "Apple Music Track Identifier": "100",
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:03:21Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Album",
                "Media Duration In Milliseconds": "201800",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T13:00:00Z",
                "Event End Timestamp": "2026-01-01T13:03:26Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Album",
                "Media Duration In Milliseconds": "206000",
            },
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT a.match_reason,
                   (a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'),
                   a.artist_id IS NOT NULL, a.resolved_genre
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
            ORDER BY a.start_utc
        """), [
            ("release_match_duration_drift", True, True, "Rock"),
            ("metadata_conflict", False, False, None),
        ])

    def test_album_base_match_recovers_deluxe_label_and_vetoes_live(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album": "Main Record",
             "Track Duration": 200000, "Genre": "Rock",
             "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Main Record (Deluxe Edition)",
                "Media Duration In Milliseconds": "200500",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T13:00:00Z",
                "Event End Timestamp": "2026-01-01T13:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Main Record (Live)",
                "Media Duration In Milliseconds": "200500",
            },
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT a.match_reason,
                   (a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'),
                   a.artist_id IS NOT NULL, a.resolved_genre
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
            ORDER BY a.start_utc
        """), [
            ("album_base_match", True, True, "Rock"),
            ("no_release_match", False, False, None),
        ])

    def test_exact_album_qualifier_match_requires_sole_base_track_and_blocks_risk_conflict(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Song (Remastered)", "Artist": "Credit", "Album": "Record",
             "Track Duration": 200000, "Genre": "Rock",
             "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
            {"Title": "Dup (Part 1)", "Artist": "Credit", "Album": "Record",
             "Track Duration": 200000, "Genre": "Rock",
             "Track Identifier": "lib2", "Apple Music Track Identifier": "101"},
            {"Title": "Dup (Part 2)", "Artist": "Credit", "Album": "Record",
             "Track Duration": 200000, "Genre": "Rock",
             "Track Identifier": "lib3", "Apple Music Track Identifier": "102"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Song", "Artist Name": "Credit", "Album Name": "Record",
                "Media Duration In Milliseconds": "200400",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T13:00:00Z",
                "Event End Timestamp": "2026-01-01T13:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Song (Live)", "Artist Name": "Credit", "Album Name": "Record",
                "Media Duration In Milliseconds": "200400",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T14:00:00Z",
                "Event End Timestamp": "2026-01-01T14:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Dup", "Artist Name": "Credit", "Album Name": "Record",
                "Media Duration In Milliseconds": "200400",
            },
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT a.match_reason,
                   (a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'),
                   a.artist_id IS NOT NULL, a.resolved_genre
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
            ORDER BY a.start_utc
        """), [
            ("exact_album_qualifier_match", True, True, "Rock"),
            ("no_release_match", False, False, None),
            ("no_release_match", False, False, None),
        ])

    def test_supplement_credit_only_recovers_unique_artist_id_by_name(self):
        self.music(["Album"], [20000])
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="explicit")),
            "itunes-lookup:us:101": dict(provider="itunes-lookup", scope="us",
                catalogId="101", status="ok", attributes=dict(trackId=101, kind="song",
                    country="USA", trackName="Test", artistName="Credit", collectionName="Album",
                    trackTimeMillis=20000, primaryGenreName="Rock", trackExplicitness="cleaned")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT a.match_reason, t.recording_reason, a.artist_id IS NOT NULL, a.resolved_artist, a.resolved_genre
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id
        """), [("supplement_credit_only", "activity_only", True, "Credit", "Rock")])

    def test_stacked_trailing_qualifiers_match_unique_duration_on_album(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Apashe"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Uebok (feat. Instasamka) [VIP]", "Artist": "Apashe", "Album": "Renaissance (Remixes)",
             "Track Duration": 174000, "Genre": "Electronic",
             "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
            {"Title": "Uebok (feat. Instasamka) [Other Remix]", "Artist": "Apashe", "Album": "Renaissance (Remixes)",
             "Track Duration": 261000, "Genre": "Electronic",
             "Track Identifier": "lib2", "Apple Music Track Identifier": "101"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:02:54Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "174000",
                "Song Name": "Uebok (feat. Instasamka)", "Artist Name": "Apashe",
                "Album Name": "Renaissance (Remixes)",
                "Media Duration In Milliseconds": "174000",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T13:00:00Z",
                "Event End Timestamp": "2026-01-01T13:03:20Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
                "Song Name": "Uebok (feat. Instasamka)", "Artist Name": "Apashe",
                "Album Name": "Renaissance (Remixes)",
                "Media Duration In Milliseconds": "200000",
            },
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT a.match_reason,
                   CASE WHEN t.recording_reason='activity_only' THEN NULL ELSE t.title END
            FROM activity_events a LEFT JOIN tracks t USING(track_id)
            ORDER BY a.start_utc
        """), [
            ("exact_album_qualifier_match", "Uebok (feat. Instasamka) [VIP]"),
            ("no_release_match", None),
        ])

    def test_localized_daily_title_links_on_id_artist_and_repeated_duration(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "TUYU"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "I'm Getting On the Bus to the Other World, See Ya!",
            "Artist": "TUYU", "Album": "It's Raining After All",
            "Track Duration": 194692, "Genre": "J-Pop",
            "Track Identifier": "lib1", "Apple Music Track Identifier": "1502346485",
            "Purchased Track Identifier": "1502346485",
        }])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-01T12:00:00Z",
                "Event End Timestamp": "2026-01-01T12:03:15Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "194691",
                "Song Name": "Localized One", "Album Name": "Localized Album",
                "Media Duration In Milliseconds": "194691",
            },
            {
                "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
                "Event Start Timestamp": "2026-01-02T14:00:00Z",
                "Event End Timestamp": "2026-01-02T14:03:15Z",
                "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "194691",
                "Song Name": "Localized One", "Album Name": "Localized Album",
                "Media Duration In Milliseconds": "194691",
            },
        ])
        self.csv(library.DAILY_TRACKS_CSV, [
            {
                "Date Played": "20260101", "Media type": "AUDIO", "Hours": "12",
                "Track Identifier": "1502346485", "Track Description": "TUYU - あの世行きのバスに乗ってさらば。",
                "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "194691",
            },
            {
                "Date Played": "20260102", "Media type": "AUDIO", "Hours": "14",
                "Track Identifier": "1502346485", "Track Description": "TUYU - あの世行きのバスに乗ってさらば。",
                "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "194691",
            },
        ])
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True)
        self.assertEqual(self.query("""
            SELECT DISTINCT match_reason, track_id IS NOT NULL
            FROM daily_track_counts
        """), [("typed_id_artist_duration", True)])

    def test_shared_release_position_allows_missing_explicit_but_blocks_conflict(self):
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Song", "Artist": "Credit", "Album": "Record", "Album Artist": "Credit",
             "Disc Number Of Album": 1, "Track Number On Album": 7,
             "Track Duration": 200000, "Track Identifier": "lib1", "Apple Music Track Identifier": "100"},
            {"Title": "Song", "Artist": "Credit", "Album": "Record", "Album Artist": "Credit",
             "Disc Number Of Album": 1, "Track Number On Album": 7,
             "Track Duration": 200000, "Track Identifier": "lib2", "Apple Music Track Identifier": "101"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:03:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
            "Song Name": "Song", "Artist Name": "Credit", "Album Name": "Record",
            "Media Duration In Milliseconds": "200000",
        }])
        cache_ok = self.root / "cache_ok.json"
        cache_ok.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                    country="USA", trackName="Song", artistName="Credit", collectionName="Record",
                    trackTimeMillis=200000, trackExplicitness="explicit")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache_ok})
        self.assertEqual(self.query(
            "SELECT count(DISTINCT recording_id), count(*) FILTER (WHERE recording_id IS NOT NULL) FROM tracks"
        ), [(1, 2)])

        # Now explicit vs clean MUST stay blocked!
        import duckdb
        db2 = duckdb.connect(":memory:")
        try:
            cache_bad = self.root / "cache_bad.json"
            cache_bad.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
                "itunes-lookup:us:100": dict(provider="itunes-lookup", scope="us",
                    catalogId="100", status="ok", attributes=dict(trackId=100, kind="song",
                        country="USA", trackName="Song", artistName="Credit", collectionName="Record",
                        trackTimeMillis=200000, trackExplicitness="explicit")),
                "itunes-lookup:us:101": dict(provider="itunes-lookup", scope="us",
                    catalogId="101", status="ok", attributes=dict(trackId=101, kind="song",
                        country="USA", trackName="Song", artistName="Credit", collectionName="Record",
                        trackTimeMillis=200000, trackExplicitness="cleaned")),
            })))
            facts.build(db2, self.root, "test", resolve=True, utc_end=True,
                        supplements={"itunes_lookup_us": cache_bad})
            self.assertEqual(db2.execute(
                "SELECT count(*) FILTER (WHERE recording_id IS NOT NULL) FROM tracks"
            ).fetchall(), [(0,)])
        finally:
            db2.close()
