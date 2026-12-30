import datetime as dt
from pathlib import Path

import duckdb

from tests import test_resolution as fixtures
from amstats.ingestion import library
from amstats.storage import songs


REPORT_VIEWS_BIGINT = {
    "v_home_daily_activity": ("activity_ms", "event_count"),
    "v_home_daily_counts": ("plays", "skips", "reported_ms"),
    "v_home_daily_allocated": ("plays", "skips", "reported_ms"),
    "v_home_hourly": ("activity_ms", "event_count"),
    "v_home_artist_hourly": ("activity_ms", "event_count"),
    "v_home_top_playlists": ("activity_ms", "event_count"),
    "v_home_unattributed_summary": ("row_count", "activity_ms", "plays", "skips", "reported_ms"),
    "v_day_detail_events": ("duration_ms",),
    "v_day_play_coverage": (
        "plays", "skips", "reported_ms",
        "unallocated_rows", "unallocated_plays", "unallocated_skips", "unallocated_reported_ms",
    ),
    "v_songs_catalog": (
        "release_count", "playlist_position_count",
        "plays", "skips", "reported_ms", "activity_ms",
    ),
    "v_library_summary": (
        "item_count", "saved_item_count", "playlist_only_item_count", "unknown_item_count",
        "saved_items_played", "distinct_track_count", "saved_tracks_with_shared_activity",
        "unique_activity_ms", "shared_activity_ms", "matched_activity_ms",
    ),
    "v_song_artist_facts": ("activity_ms", "plays", "skips", "reported_ms"),
    "v_fact_genres": ("row_count", "activity_ms", "plays", "skips", "reported_ms"),
}


class ReportViewTests(fixtures.MusicFixture):
    def prepare_report_fixture(self):
        self.use_prepared_template("report", self._build_report_fixture)

    def _build_report_fixture(self):
        self.music(["Record", "Test - Single"], [20000, 20500])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{
                "Container Type": "PLAYLIST",
                "Container ID": "pl-hist-99",
                "Container Name": "Historic Mix",
                "Item Type": "SONG",
            }),
            dict(self.event, **{
                "Album Name": "Test - Single",
                "Event Start Timestamp": "2025-01-01T22:10:00Z",
                "Event End Timestamp": "2025-01-01T22:10:20Z",
                "Play Duration Milliseconds": "15000",
                "Item Type": "SONG",
            }),
            dict(self.event, **{
                "Song Name": "Unknown Track",
                "Album Name": "No Album",
                "Event Start Timestamp": "2025-01-03T10:00:00Z",
                "Event End Timestamp": "2025-01-03T10:00:10Z",
                "Play Duration Milliseconds": "5000",
                "Item Type": "PODCAST",
            }),
        ])
        daily = {
            "Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
            "Track Description": "Credit - Test", "Track Identifier": "100",
            "Play Count": "3", "Skip Count": "1", "Play Duration Milliseconds": "1200",
        }
        self.csv(library.DAILY_TRACKS_CSV, [
            daily,
            dict(daily, **{"Track Identifier": "101", "Play Count": "5", "Skip Count": "0",
                           "Play Duration Milliseconds": "", "Hours": "2"}),
            dict(daily, **{"Date Played": "20250104", "Track Identifier": "999",
                           "Track Description": "Other - Missing", "Play Count": "4",
                           "Skip Count": "", "Play Duration Milliseconds": "", "Hours": "5"}),
        ])
        self.resolve()
        songs.install(self.db)

    def test_coverage_bounds_and_songs_through_on_empty_db(self):
        empty = duckdb.connect()
        self.addCleanup(empty.close)
        empty.execute(Path("analysis/amstats/storage/schema.sql").read_text())
        songs.install(empty)
        bounds = songs.query(empty, "SELECT * FROM v_coverage_bounds")
        self.assertEqual(len(bounds), 1)
        b = bounds[0]
        self.assertIsNone(b["activity_start_day"])
        self.assertIsNone(b["activity_end_day"])
        self.assertFalse(b["activity_available"])
        self.assertEqual(b["activity_source_availability"], "missing")
        self.assertIsNone(b["daily_start_day"])
        self.assertIsNone(b["daily_through_day"])
        self.assertFalse(b["daily_available"])
        self.assertEqual(b["daily_source_availability"], "missing")
        self.assertEqual(songs.query(empty, "SELECT * FROM v_songs_through"), [{
            "daily_start_day": None,
            "daily_through_day": None,
            "daily_available": False,
            "daily_source_availability": "missing",
        }])
        lib_sum = songs.query(empty, "SELECT * FROM v_library_summary")[0]
        self.assertEqual(lib_sum["item_count"], 0)
        self.assertIsNone(lib_sum["unique_activity_ms"])

    def test_coverage_bounds_and_songs_through_use_partial_counter_eligibility(self):
        self.music(["Record"], [20000])
        self.csv(library.DAILY_TRACKS_CSV, [{
            "Media type": "AUDIO", "Date Played": "20250110", "Hours": "0",
            "Track Description": "Credit - Test", "Track Identifier": "100",
            "Play Count": "", "Skip Count": "", "Play Duration Milliseconds": "500",
        }])
        self.resolve()
        songs.install(self.db)
        b = songs.query(self.db, "SELECT * FROM v_coverage_bounds")[0]
        self.assertEqual(b["activity_start_day"], dt.date(2025, 1, 1))
        self.assertEqual(b["activity_end_day"], dt.date(2025, 1, 1))
        self.assertTrue(b["activity_available"])
        self.assertEqual(b["daily_start_day"], dt.date(2025, 1, 10))
        self.assertEqual(b["daily_through_day"], dt.date(2025, 1, 10))
        self.assertTrue(b["daily_available"])
        self.assertEqual(b["schema_version"], "2")
        self.assertEqual(songs.query(self.db, "SELECT daily_through_day FROM v_songs_through"),
                         [{"daily_through_day": dt.date(2025, 1, 10)}])

    def test_home_views_conserve_and_separate_bases(self):
        self.prepare_report_fixture()
        act_sum = self.query("SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_home_daily_activity")[0][0]
        raw_ms = self.query("SELECT CAST(sum(duration_ms) AS BIGINT) FROM activity_events")[0][0]
        self.assertEqual(act_sum, raw_ms)
        self.assertEqual(
            self.query("SELECT CAST(sum(activity_ms) AS BIGINT), CAST(sum(event_count) AS BIGINT) FROM v_home_hourly"),
            [(raw_ms, 3)],
        )
        src_plays = self.query("SELECT CAST(sum(plays) AS BIGINT) FROM v_home_daily_counts")[0][0]
        alloc_plays = self.query("SELECT CAST(sum(plays) AS BIGINT) FROM v_home_daily_allocated")[0][0]
        unalloc_plays = self.query("SELECT CAST(sum(plays) AS BIGINT) FROM v_unallocated")[0][0]
        raw_plays = self.query("SELECT CAST(sum(plays) AS BIGINT) FROM daily_track_counts")[0][0]
        self.assertEqual(src_plays, raw_plays)
        self.assertEqual(alloc_plays + unalloc_plays, raw_plays)
        # Historical/unlinked playlist stays keyed by ref rather than collapsing into NULL.
        pls = songs.query(self.db, "SELECT * FROM v_home_top_playlists")
        self.assertEqual(len(pls), 1)
        self.assertEqual(pls[0]["playlist_key"], "ref:pl-hist-99")
        self.assertIsNone(pls[0]["playlist_id"])
        self.assertEqual(pls[0]["playlist_title"], "Historic Mix")
        self.assertEqual(pls[0]["activity_ms"], 20000)
        # Unattributed summary matches v_unattributed totals.
        unattr_home = songs.query(self.db, """
            SELECT basis, CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
                   CAST(sum(plays) AS BIGINT) AS plays
            FROM v_home_unattributed_summary GROUP BY basis ORDER BY basis
        """)
        unattr_base = songs.query(self.db, """
            SELECT basis, CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
                   CAST(sum(plays) AS BIGINT) AS plays
            FROM v_unattributed GROUP BY basis ORDER BY basis
        """)
        self.assertEqual(unattr_home, unattr_base)

    def test_day_detail_and_play_coverage_preserve_grain(self):
        self.prepare_report_fixture()
        events = songs.query(self.db, "SELECT * FROM v_day_detail_events ORDER BY event_id")
        self.assertEqual(len(events), 3)
        self.assertEqual(sum(e["duration_ms"] for e in events), 40000)
        cov_src = songs.query(self.db, """
            SELECT * FROM v_day_play_coverage WHERE basis='source' AND day='2025-01-02'
        """)[0]
        self.assertEqual(cov_src["plays"], 8)
        self.assertEqual(cov_src["unallocated_rows"], 1)
        self.assertEqual(cov_src["unallocated_plays"], 5)
        self.assertTrue(cov_src["daily_available"])
        self.assertEqual(cov_src["daily_through_day"], dt.date(2025, 1, 4))
        # On local basis, unallocated_plays stays NULL so summing across local days cannot double-count.
        cov_loc = songs.query(self.db, """
            SELECT * FROM v_day_play_coverage WHERE basis='local' AND day='2025-01-01'
        """)[0]
        self.assertEqual(cov_loc["plays"], 3)
        self.assertTrue(cov_loc["has_unallocated_impact"])
        self.assertIsNone(cov_loc["unallocated_plays"])
        self.assertEqual(
            self.query("SELECT CAST(sum(unallocated_plays) AS BIGINT) FROM v_day_play_coverage WHERE basis='source'"),
            [(9,)],
        )
        self.assertEqual(
            self.query("SELECT CAST(sum(unallocated_plays) AS BIGINT) FROM v_day_play_coverage WHERE basis='local'"),
            [(None,)],
        )

    def test_songs_catalog_artwork_ids_and_library_summary(self):
        self.prepare_report_fixture()
        catalog = songs.query(self.db, """
            SELECT * FROM v_songs_catalog ORDER BY recording_id NULLS LAST, standalone_track_id
        """)
        # 1 confirmed recording + 1 source-only track ("999" from daily row).
        self.assertEqual(len(catalog), 2)
        c = catalog[0]
        self.assertEqual(c["title"], "Test")
        self.assertEqual(c["artist"], "Credit")
        self.assertEqual(c["release_count"], 2)
        self.assertEqual(c["playlist_position_count"], 2)
        self.assertEqual(c["plays"], 8)
        self.assertEqual(c["activity_ms"], 35000)
        self.assertEqual(c["plays_state"], "partial")
        self.assertEqual(c["activity_ms_state"], "partial")
        self.assertFalse(c["non_additive_across_artists"])
        self.assertFalse(c["has_probable_duplicates"])
        self.assertEqual(catalog[1]["plays"], 4)
        self.assertIsNone(catalog[1]["activity_ms"])

        art = songs.query(self.db, """
            SELECT namespace, external_id FROM v_artwork_catalog_ids ORDER BY external_id, namespace
        """)
        self.assertEqual(art, [
            {"namespace": "apple_music", "external_id": "100"},
            {"namespace": "service_matched", "external_id": "100"},
            {"namespace": "apple_music", "external_id": "101"},
            {"namespace": "service_matched", "external_id": "101"},
        ])

        lib_sum = songs.query(self.db, "SELECT * FROM v_library_summary")[0]
        self.assertEqual(lib_sum["item_count"], 2)
        self.assertEqual(lib_sum["saved_item_count"], 2)
        self.assertEqual(lib_sum["saved_items_played"], 2)
        self.assertEqual(lib_sum["unique_activity_ms"], 35000)
        self.assertIsNone(lib_sum["shared_activity_ms"])
        self.assertEqual(lib_sum["matched_activity_ms"], 35000)

    def test_song_counts_and_positions_are_native_only_but_retain_imported_items(self):
        self.music(["Record"], [20000])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        imports[0]["Track Positions"] = [{"playlistId": "exp-1", "position": 0}]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [{
            "Playlist Name": "Imported Mix", "Imported Playlist ID": "p.imp",
            "Exported Playlist ID": "exp-1",
        }])
        self.resolve()
        songs.install(self.db)
        self.assertEqual(self.query("""SELECT p.imported, count(*), count(pi.track_id)
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            GROUP BY p.imported ORDER BY p.imported"""), [
            (False, 2, 2), (True, 1, 1),
        ])
        self.assertEqual(self.query("""SELECT playlist_position_count
            FROM v_songs_catalog WHERE title='Test'"""), [(2,)])
        song = songs.detail(self.db, 1)
        self.assertEqual(len(song["positions"]), 2)
        self.assertTrue(all(p["playlist_id"] != self.query(
            "SELECT playlist_id FROM playlists WHERE imported")[0][0]
            for p in song["positions"]))
        from amstats.reports import library_insights
        insights = library_insights.build_insights(self.db)
        self.assertEqual(insights["summary"]["playlists"], 1)
        self.assertEqual(insights["summary"]["playlistItemReferences"], 2)
        self.assertEqual(insights["summary"]["playlistsWithItems"], 1)

    def test_song_artist_facts_and_fact_genres_are_honest(self):
        self.prepare_report_fixture()
        artist1 = self.query("SELECT artist_id FROM artists")[0][0]
        self.db.execute("""
            INSERT INTO artists(artist_id,source_row,name,name_key)
            SELECT 2, source_row, 'Guest', 'guest' FROM artists LIMIT 1
        """)
        self.db.execute("""
            INSERT INTO track_artists(track_id,credit_no,artist_id,credited_as,credit_role)
            VALUES (1, 2, 2, 'Guest', 'feat')
        """)
        artist_rows = songs.query(self.db, """
            SELECT artist_id, CAST(sum(activity_ms) AS BIGINT) AS activity_ms,
                   bool_or(non_additive_across_artists) AS multi
            FROM v_song_artist_facts WHERE basis='local' GROUP BY artist_id ORDER BY artist_id
        """)
        expected = sorted([
            {"artist_id": artist1, "activity_ms": 35000, "multi": True},
            {"artist_id": 2, "activity_ms": 20000, "multi": True},
        ], key=lambda row: row["artist_id"])
        self.assertEqual(artist_rows, expected)
        genre_ms = self.query(
            "SELECT CAST(sum(activity_ms) AS BIGINT) FROM v_fact_genres WHERE basis='local'"
        )[0][0]
        genre_plays = self.query(
            "SELECT CAST(sum(plays) AS BIGINT) FROM v_fact_genres WHERE basis='source'"
        )[0][0]
        self.assertEqual(genre_ms, 40000)
        self.assertEqual(genre_plays, 12)

    def test_report_views_bigint_and_idempotent_reinstall(self):
        self.prepare_report_fixture()
        songs.install(self.db)
        songs.install(self.db)
        for view, cols in REPORT_VIEWS_BIGINT.items():
            types = dict(self.query(f"SELECT column_name, column_type FROM (DESCRIBE {view})"))
            for col in cols:
                self.assertEqual(types[col], "BIGINT", f"{view}.{col} was {types[col]}")
