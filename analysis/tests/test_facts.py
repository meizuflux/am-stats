import csv
import datetime as dt
import json
import tempfile
import unittest
import zipfile
from pathlib import Path

import duckdb

from amstats.storage import facts, keys, songs
from amstats.ingestion import library


class FactFixture(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        event = {"Event Type": "PLAY_END", "Media Type": "AUDIO",
                 "Event Start Timestamp": "2025-01-01T01:00:00Z",
                 "UTC Offset In Seconds": "-7200", "Play Duration Milliseconds": "123",
                 "Device Identifier": "secret", "Media Duration In Milliseconds": "500"}
        daily = {"Media type": "AUDIO", "Date Played": "20250101",
                 "Track Identifier": "001", "Track Description": "",
                 "Play Count": "0", "Skip Count": "bad", "Hours": "1,2"}
        self.csv(library.PLAY_ACTIVITY_CSV, [event, event, dict(event, **{"Event Type": "OTHER"})])
        self.csv(library.DAILY_TRACKS_CSV, [
            daily, dict(daily, Hours="24", **{"Play Count": "", "Skip Count": "9"}),
            dict(daily, **{"Play Count": "-1"}), dict(daily, **{"Date Played": ""})])

    def csv(self, name, rows):
        with (self.root / name).open("w", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=rows[0])
            writer.writeheader()
            writer.writerows(rows)

    def archive(self, name, rows):
        with zipfile.ZipFile(self.root / name, "w") as out:
            out.writestr("data.json", json.dumps(rows))

    def query(self, sql):
        return self.db.execute(sql).fetchall()

    def build(self):
        return facts.build(self.db, self.root, "synthetic")


class FactImportTests(FactFixture):
    def test_conservation_without_library(self):
        report = self.build()
        self.assertEqual(report["activity_ms"], 246)
        self.assertEqual(self.query("""SELECT day(local_start), hour(start_utc), end_utc,
            library_match FROM activity_events"""), [(31, 1, None, "unavailable")] * 2)
        self.assertEqual(self.query("""SELECT plays, skips, reported_ms, reported_hours,
            raw_track_id FROM daily_track_counts ORDER BY count_id"""),
            [(0, None, None, [1, 2], "001"), (None, 9, None, None, "001")])
        self.assertEqual(self.query("SELECT count(*) FROM source_rows"), [(7,)])
        self.assertEqual(self.query("SELECT count(*) FROM sources WHERE availability='missing'"), [(8,)])
        self.assertEqual(self.query("SELECT count(*) FROM observations WHERE duration_ms=500"), [(2,)])
        self.assertIn("malformed_hours", self.query(
            "SELECT day_reason FROM daily_track_counts ORDER BY count_id DESC LIMIT 1")[0][0])
        self.db.execute("INSERT INTO source_rows SELECT * REPLACE (999 AS row_id) FROM source_rows LIMIT 1")
        with self.assertRaisesRegex(ValueError, r"UNIQUE violated: source_rows\(source_id, ordinal, subrow\)"):
            keys.check(self.db, facts.BULK)

    def test_conflicts_and_children(self):
        self.archive(library.TRACKS_ZIP, [{"Apple Music Track Identifier": "001",
            "Track Identifier": 8, "Title": name, "Track Play Count": 500}
            for name in ("First", "Second")])
        self.archive(library.PLAYLISTS_ZIP, [{"Playlist Item Identifiers": [8, 8]}, {}, None])
        self.archive(library.ACTIVITY_ZIP, [{"Transaction Type": "addItems",
            "Tracks": [{"Track Identifier": 8}], "Track Identifiers": [8, 8],
            "Playlists": [{"Playlist Item Identifiers": [8]}], "UserAgent": "secret"}])
        self.archive(library.IMPORT_TRACKS_ZIP, [{"Matched IDs": ["001","002"]}])
        self.build()
        self.assertEqual(self.query("SELECT position,item_ref FROM playlist_items ORDER BY position"),
                         [(1,"8"), (2,"8")])
        self.assertEqual(self.query("SELECT count(*) FROM transaction_items"), [(5,)])
        self.assertEqual(self.query("SELECT count(*) FROM source_rows WHERE subrow>0"), [(7,)])
        self.assertEqual(self.query("""SELECT count(*),count(track_id) FROM track_identifiers
            WHERE external_id='001' AND namespace='apple_music'"""), [(2,0)])
        self.assertEqual(self.query("SELECT sum(plays),sum(skips) FROM daily_track_counts"), [(0,9)])
        self.assertEqual(self.query("SELECT device_model FROM library_transactions"), [("Other",)])
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(0,)])

    def test_unreadable_optional_input(self):
        (self.root / library.ARTISTS_ZIP).write_bytes(b"broken")
        self.build()
        self.assertEqual(self.query("SELECT availability FROM sources WHERE source_kind='artists'"),
                         [("unreadable",)])

    def test_comma_separated_catalog_identifiers_split_safely(self):
        self.archive(library.ALBUMS_ZIP, [
            {"Title": "Comma Album", "Album ID": "a1",
             "Catalog Identifiers - Album": " 100, 200 ,100,, N/A "},
            {"Title": "Single Album", "Album ID": "a2",
             "Catalog Identifiers - Album": "300"},
            {"Title": "List Album", "Album ID": "a3",
             "Catalog Identifiers - Album": ["400, 500", " 500 ", ""]},
        ])
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Name": "Comma Artist", "Artist Identifier": "r1",
             "Catalog Identifiers - Artist": "600,601"},
            {"Artist Name": "Single Artist", "Artist Identifier": "r2",
             "Catalog Identifiers - Artist": "700"},
        ])
        self.build()
        self.assertEqual(self.query("""SELECT library_ref, catalog_ref, catalog_refs
            FROM library_albums ORDER BY library_ref"""), [
            ("a1", None, ["100", "200"]),
            ("a2", "300", ["300"]),
            ("a3", None, ["400", "500"]),
        ])
        self.assertEqual(self.query("""SELECT library_ref, catalog_ref, catalog_refs
            FROM library_artists ORDER BY library_ref"""), [
            ("r1", None, ["600", "601"]),
            ("r2", "700", ["700"]),
        ])

    def test_import_track_rating_maps_explicit_with_unknown_null(self):
        self.archive(library.IMPORT_TRACKS_ZIP, [
            {"Track Name": "Explicit", "Imported Library Track ID": "1",
             "Track Rating": " explicit "},
            {"Track Name": "Clean", "Imported Library Track ID": "2",
             "Track Rating": "not explicit"},
            {"Track Name": "Missing Rating", "Imported Library Track ID": "3",
             "Track Rating": "N/A"},
            {"Track Name": "Other Rating", "Imported Library Track ID": "4",
             "Track Rating": "unknown-rating"},
        ])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Library Track", "Track Identifier": "5",
            "Track Rating": "explicit",
        }])
        self.build()
        self.assertEqual(self.query("""SELECT i.library_ref, o.explicit_flag
            FROM import_tracks i JOIN observations o USING(row_id)
            ORDER BY i.library_ref"""), [
            ("1", True), ("2", False), ("3", None), ("4", None),
        ])
        self.assertEqual(self.query("""SELECT o.explicit_flag
            FROM library_tracks i JOIN observations o USING(row_id)"""), [(None,)])

    def test_import_track_positions_populate_imported_playlists_with_ambiguity_handling(self):
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [
            {"Playlist Name": "Valid", "Imported Playlist ID": "p1",
             "Exported Playlist ID": "exp-valid"},
            {"Playlist Name": "Dup A", "Imported Playlist ID": "p2a",
             "Exported Playlist ID": "exp-dup"},
            {"Playlist Name": "Dup B", "Imported Playlist ID": "p2b",
             "Exported Playlist ID": "exp-dup"},
            {"Playlist Name": "Conflict", "Imported Playlist ID": "p3",
             "Exported Playlist ID": "exp-conflict"},
            {"Playlist Name": "Explicit", "Imported Playlist ID": "p4",
             "Exported Playlist ID": "exp-explicit",
             "Playlist Item Identifiers": ["7"]},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [
            {"Track Name": "A", "Imported Library Track ID": "101",
             "Track Positions": [
                 {"playlistId": "exp-valid", "position": 0},
                 {"playlistId": "exp-conflict", "position": 0},
                 {"playlistId": "exp-dup", "position": 0},
                 {"playlistId": "exp-missing", "position": 0},
                 {"playlistId": "exp-explicit", "position": 0},
                 {"playlistId": "exp-valid", "position": -1},
                 "bad",
             ]},
            {"Track Name": "B", "Imported Library Track ID": "102",
             "Track Positions": [
                 {"playlistId": "exp-valid", "position": 1},
                 {"playlistId": "exp-conflict", "position": 0},
             ]},
        ])
        report = self.build()
        self.assertEqual(report["sources"]["imports"]["children"], 9)
        self.assertEqual(self.query("""SELECT p.playlist_ref, pi.position, pi.item_ref,
            pi.match_reason
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            WHERE p.imported ORDER BY p.playlist_ref, pi.position"""), [
            ("p1", 1, "101", "pending"),
            ("p1", 2, "102", "pending"),
            ("p4", 1, "7", "pending"),
        ])
        self.assertEqual(self.query("""SELECT pi.import_item_id = i.import_item_id
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            JOIN import_tracks i ON i.library_ref=pi.item_ref
            WHERE p.playlist_ref='p1' ORDER BY pi.position"""), [(True,), (True,)])
        self.assertEqual(self.query("""SELECT sr.reason, count(*)
            FROM source_rows sr JOIN sources s USING(source_id)
            WHERE s.source_kind='imports' AND sr.subrow > 0
              AND sr.disposition='excluded'
            GROUP BY 1 ORDER BY 1"""), [
            ("ambiguous_exported_playlist", 1),
            ("duplicate_position", 2),
            ("explicit_playlist_items", 1),
            ("invalid_track_position", 2),
            ("missing_exported_playlist", 1),
        ])
        self.assertEqual(self.query("""SELECT count(*)
            FROM playlist_items pi JOIN source_rows sr ON sr.row_id=pi.row_id
            JOIN sources s USING(source_id)
            WHERE s.source_kind='imports' AND sr.subrow > 0"""), [(2,)])
        self.assertEqual(self.query("""SELECT playlist_ref, items_available
            FROM playlists ORDER BY playlist_ref"""), [
            ("p1", True), ("p2a", False), ("p2b", False),
            ("p3", False), ("p4", True),
        ])

    def test_track_positions_bounds_types_empty_refs_and_items_available(self):
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [
            {"Playlist Name": "Valid", "Imported Playlist ID": "p1",
             "Exported Playlist ID": "exp-valid"},
            {"Playlist Name": "Empty Explicit", "Imported Playlist ID": "p2",
             "Exported Playlist ID": "exp-empty", "Playlist Item Identifiers": []},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [
            {"Track Name": "A", "Imported Library Track ID": "201",
             "Track Positions": [
                 {"playlistId": "exp-valid", "position": 2**31 - 1},
                 {"playlistId": "exp-valid", "position": 2**31 - 2},
                 {"playlistId": "exp-valid", "position": True},
                 {"playlistId": "exp-valid", "position": 1.5},
                 {"playlistId": "exp-valid", "position": "0"},
                 {"playlistId": "exp-empty", "position": 0},
             ]},
            {"Track Name": "Missing Ref",
             "Track Positions": [{"playlistId": "exp-valid", "position": 0}]},
        ])
        report = self.build()
        self.assertEqual(report["sources"]["imports"]["children"], 7)
        self.assertEqual(self.query("""SELECT p.playlist_ref, pi.position, pi.item_ref,
            pi.import_item_id IS NOT NULL
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            ORDER BY p.playlist_ref, pi.position"""), [
            ("p1", 1, None, True),
            ("p1", 2**31 - 1, "201", True),
            ("p2", 1, "201", True),
        ])
        self.assertEqual(self.query("""SELECT reason, count(*)
            FROM source_rows sr JOIN sources s USING(source_id)
            WHERE s.source_kind='imports' AND sr.subrow > 0
              AND sr.disposition='excluded'
            GROUP BY 1"""), [("invalid_track_position", 4)])
        self.assertEqual(self.query("""SELECT playlist_ref, items_available
            FROM playlists ORDER BY playlist_ref"""), [("p1", True), ("p2", True)])

    def test_container_refs_do_not_masquerade_as_titles_in_fast_and_fallback_paths(self):
        base = {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-01T01:00:00Z",
            "Event End Timestamp": "2025-01-01T01:00:05Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "5000",
            "Media Duration In Milliseconds": "10000",
        }
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(base, **{"Container Type": "ALBUM", "Container ID": "catalog-1",
                          "Container Name": "l.albumRef"}),
            dict(base, **{"Container Type": "ALBUM", "Container ID": "",
                          "Container Name": "l.albumOnly"}),
            dict(base, **{"Container Type": "PLAYLIST", "Container ID": "container-p",
                          "Container Name": "pl.playlistRef"}),
            dict(base, **{"Container Type": "PLAYLIST", "Container ID": "container-t",
                          "Container Name": "Real Mix"}),
            dict(base, **{"Container Type": "ALBUM", "Container ID": "",
                          "Container Name": "p.m."}),
            dict(base, **{"Container Type": "ALBUM", "Container ID": "",
                          "Container Name": "l.a."}),
            dict(base, **{"Container Type": "ALBUM", "Container ID": "",
                          "Container Name": "r.e.m."}),
            dict(base, **{"Container Type": "ALBUM", "Container ID": "",
                          "Container Name": "p.s."}),
        ])
        expected = [
            ("ALBUM", "catalog-1", None, None, None),
            ("ALBUM", "l.albumOnly", None, None, None),
            ("PLAYLIST", "container-p", None, "container-p", None),
            ("PLAYLIST", "container-t", "Real Mix", "container-t", "Real Mix"),
            ("ALBUM", None, "p.m.", None, None),
            ("ALBUM", None, "l.a.", None, None),
            ("ALBUM", None, "r.e.m.", None, None),
            ("ALBUM", None, "p.s.", None, None),
        ]
        db_fast = duckdb.connect()
        db_py = duckdb.connect()
        self.addCleanup(db_fast.close)
        self.addCleanup(db_py.close)
        orig = facts._ingest_activity_fast
        facts.build(db_fast, self.root, "refs-fast", resolve=False)

        def force_fallback(*args, **kwargs):
            raise ValueError("force fallback")

        facts._ingest_activity_fast = force_fallback
        try:
            facts.build(db_py, self.root, "refs-py", resolve=False)
        finally:
            facts._ingest_activity_fast = orig
        query = """SELECT context_type, container_ref, container_title,
                   playlist_ref, playlist_title FROM activity_events ORDER BY event_id"""
        self.assertEqual(db_fast.execute(query).fetchall(), expected)
        self.assertEqual(db_py.execute(query).fetchall(), expected)

    def test_historical_playlists_are_separate_and_restart_positions(self):
        self.archive(library.ACTIVITY_ZIP, [
            {"Playlist": {"Container Identifier": "x", "Playlist Item Identifiers": [5, 5]},
             "Playlists": [{"Container Identifier": "y", "Playlist Item Identifiers": [8]}]}])
        report = self.build()
        self.assertEqual(report["sources"]["transactions"]["children"], 5)
        self.assertEqual(self.query("""SELECT parent_subrow, position, item_ref FROM transaction_items
            WHERE operation='playlist_item' ORDER BY parent_subrow, position"""),
            [(1, 1, "5"), (1, 2, "5"), (4, 1, "8")])
        self.assertEqual(self.query("SELECT count(*) FROM playlist_items"), [(0,)])

    def test_counter_without_observations_is_unknown(self):
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Date Played": "20250101", "Media type": "AUDIO", "Play Count": "0"}])
        result = self.build()
        self.assertEqual(result["plays"], 0)
        self.assertIsNone(result["skips"])
        self.assertIsNone(result["reported_ms"])

    def test_mismatched_baseline_stops_comparison(self):
        report = self.build()
        inventory = {kind: {"rows": info["rows"]} for kind, info in report["sources"].items()}
        inventory["activity"]["eligibility"] = {"ms": 246, "included": 2}
        inventory["daily"]["eligible"] = {"rows": 2, "plays": 0, "skips": 9, "ms": None}
        facts.compare(report, {"inventory": inventory})
        inventory["daily"]["eligible"]["ms"] = 0
        with self.assertRaisesRegex(ValueError, "measure mismatch"):
            facts.compare(report, {"inventory": inventory})

    def test_only_structured_device_fields_survive(self):
        self.archive(library.ACTIVITY_ZIP, [
            {"UserAgent": "secret model/iPhone14,2 iOS/17.1"},
            {"UserAgent": "unparsed-private-token/1.0"},
            {"UserAgent": ""},
            {"UserAgent": "Internal test"},
        ])
        self.build()
        self.assertEqual(self.query("""SELECT device_model, os_family, os_version
            FROM library_transactions ORDER BY row_id"""), [
            ("iPhone14,2", "iOS", "17.1"),
            ("Other", "Other", None),
            ("Unknown", "Unknown", None),
            ("Internal", "Internal", None),
        ])

    def test_playlist_modified_at_falls_back_to_name_or_description_modified_date(self):
        self.archive(library.PLAYLISTS_ZIP, [
            {"Container Identifier": "p1", "Title": "One",
             "Playlist Items Modified Date": "2024-03-01T00:00:00Z",
             "Name or Description Modified Date": "2024-04-01T00:00:00Z"},
            {"Container Identifier": "p2", "Title": "Two",
             "Name or Description Modified Date": "2024-05-02T12:00:00Z"},
        ])
        self.build()
        import datetime as dt
        self.assertEqual(self.query("""SELECT playlist_ref, modified_at
            FROM playlists ORDER BY playlist_ref"""), [
            ("p1", dt.datetime(2024, 3, 1, 0, 0)),
            ("p2", dt.datetime(2024, 5, 2, 12, 0)),
        ])

    def test_album_contract_and_array_identifiers(self):
        self.archive(library.ALBUMS_ZIP, [{"Title":"Release","Album ID":"01",
            "Catalog Identifiers - Album":["001","002"]}])
        self.archive(library.ARTISTS_ZIP, [{"Artist Name":"Credit","Catalog Identifiers - Artist":["003"]}])
        self.archive(library.ACTIVITY_ZIP, [{"Albums":[{"Album Identifier":"01"}],"UserAgent":"Internal test"}])
        self.build()
        self.assertEqual(self.query("""SELECT album,library_ref,catalog_refs FROM observations
            JOIN library_albums USING(row_id)"""), [("Release","01",["001","002"])])
        self.assertEqual(self.query("SELECT catalog_ref FROM library_artists"), [("003",)])
        self.assertEqual(self.query("SELECT item_ref FROM transaction_items"), [("01",)])
        self.assertEqual(self.query("SELECT os_family FROM library_transactions"), [("Internal",)])

    def test_missing_daily(self):
        (self.root / library.DAILY_TRACKS_CSV).unlink()
        report = facts.build(self.db,self.root,"test",resolve=True)
        self.assertIsNone(report["plays"])
        self.assertEqual(report["activity_ms"],246)

    def test_constraints(self):
        self.build()
        for sql in [
            "INSERT INTO coverage(day,basis,measure,state,reason) VALUES ('2025-01-01','source','activity_ms','complete','test')",
            "INSERT INTO track_identifiers VALUES (1,'library','x',NULL,'confirmed','test')",
            "INSERT INTO track_identifiers VALUES (1,'library','x',NULL,'unexpected','test')"]:
            with self.assertRaises(duckdb.ConstraintException):
                self.db.execute(sql)

    def test_supplement_observations_never_add_facts(self):
        from amstats.ingestion import recording_sources as rs
        self.csv(rs.TRACK_PLAY_HISTORY_CSV,[{"Track Name":"A - B"}]*2)
        bridge = self.root / "bridge.json"
        bridge.write_text(json.dumps({"schemaVersion":1,"tracks":[{"title":"B","artist":"A"}]}))
        result = facts.build(self.db,self.root,"test",resolve=True,supplements={"music_library":bridge})
        self.assertEqual(result["sources"]["track_play_history"]["included"],2)
        self.assertEqual(result["sources"]["music_library"]["included"],1)
        self.assertEqual(result["activity_ms"],246)
        self.assertEqual(self.query("SELECT count(track_id) FROM activity_events"),[(0,)])

    def test_evidence_only_sources_do_not_emit_identifier_evidence(self):
        from amstats.ingestion import recording_sources as rs
        self.csv(rs.RECENTLY_PLAYED_TRACKS_CSV, [{
            "Track Description": "Credit - Synthetic",
            "Track Reference": "ref-1",
            "Media duration in millis": "1000"}])
        cache = self.root / "itunes-cache.json"
        cache.write_text(json.dumps({
            "schemaVersion": 1, "provider": "itunes-lookup",
            "entries": {"itunes-lookup:us:42": {
                "provider": "itunes-lookup", "scope": "us", "status": "ok",
                "catalogId": "42", "attributes": {
                    "trackId": 42, "kind": "song", "country": "USA",
                    "trackName": "Synthetic", "artistName": "Credit",
                    "trackTimeMillis": 1000}}}}))
        result = facts.build(self.db, self.root, "test", resolve=True,
                             supplements={"itunes_lookup_us": cache})
        self.assertEqual(result["sources"]["recently_played_tracks"]["included"], 1)
        self.assertEqual(result["sources"]["itunes_lookup_us"]["included"], 1)
        self.assertEqual(self.query("SELECT count(*) FROM observations WHERE title='Synthetic'"), [(2,)])
        self.assertEqual(self.query("""SELECT i.namespace, i.external_id FROM track_identifiers i
            JOIN source_rows r USING(row_id) JOIN sources s USING(source_id)
            WHERE s.source_kind IN ('recently_played_tracks','itunes_lookup_us')"""),
            [("itunes_lookup_us", "42")])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence
            WHERE origin IN ('recently_played_tracks','itunes_lookup_us')"""), [(0,)])

    def test_itunes_playlist_reference_preferred_over_container_fallback(self):
        event = {"Event Type": "PLAY_END", "Media Type": "AUDIO",
                 "Event Start Timestamp": "2025-01-01T01:00:00Z",
                 "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "123",
                 "Media Duration In Milliseconds": "500", "Container Type": "PLAYLIST",
                 "Container ID": "container-fallback",
                 "Container iTunes Playlist ID": "itunes-101",
                 "Container Name": "Synthetic Playlist"}
        self.csv(library.PLAY_ACTIVITY_CSV, [
            event, dict(event, **{"Container iTunes Playlist ID": ""})])
        self.build()
        self.assertEqual(self.query("""SELECT playlist_ref, container_ref, playlist_title
            FROM activity_events ORDER BY event_id"""),
            [("itunes-101", "container-fallback", "Synthetic Playlist"),
             ("container-fallback", "container-fallback", "Synthetic Playlist")])

    def test_historical_transaction_tracks_do_not_emit_identifier_evidence(self):
        self.archive(library.ACTIVITY_ZIP, [{"Transaction Type": "addItems",
            "Tracks": [{"Track Identifier": "hist-1",
                        "Apple Music Track Identifier": "hist-am-1",
                        "Title": "Historic", "Artist": "Credit", "Album": "Release",
                        "Track Duration": "1234"}]}])
        facts.build(self.db, self.root, "test", resolve=True)
        self.assertEqual(self.query("SELECT item_ref FROM transaction_items"), [("hist-1",)])
        self.assertEqual(self.query("SELECT title FROM observations WHERE title='Historic'"),
                         [("Historic",)])
        self.assertEqual(self.query("""SELECT count(*) FROM track_identifiers i
            JOIN source_rows r USING(row_id) JOIN sources s USING(source_id)
            WHERE s.source_kind='transactions'"""), [(0,)])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence
            WHERE origin='transactions'"""), [(0,)])

    def test_zero_duration_observations_are_unknown(self):
        tracks = [{"Title": "Synthetic", "Album": "Record", "Artist": "Credit",
                   "Track Duration": "0", "Track Identifier": "1"}]
        self.archive(library.TRACKS_ZIP, tracks)
        self.build()
        self.assertEqual(self.query("""SELECT o.duration_ms FROM observations o
            JOIN library_tracks i USING(row_id)"""), [(None,)])

    def test_unreadable_daily(self):
        (self.root / library.DAILY_TRACKS_CSV).write_bytes(b"broken")
        report = self.build()
        self.assertEqual(report["sources"]["daily"]["availability"],"unreadable")
        self.assertIsNone(report["plays"])

    def test_utc_timestamps_survive_read_only_reopen_in_non_utc_timezone(self):
        event = {"Event Type": "PLAY_END", "Media Type": "AUDIO",
                 "Event Start Timestamp": "2025-01-02T01:00:00Z",
                 "Event End Timestamp": "2025-01-02T01:00:02Z",
                 "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "2000",
                 "Song Name": "Test", "Album Name": "Record",
                 "Media Duration In Milliseconds": "3000"}
        self.csv(library.PLAY_ACTIVITY_CSV, [event])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Test", "Artist": "Credit", "Album": "Record",
            "Album Artist": "Credit", "Track Duration": 3000,
            "Track Identifier": "1", "Apple Music Track Identifier": "100",
            "Date Added To Library": "2025-01-02T01:00:00Z",
            "Last Played Date": "2025-01-03T02:30:00Z"}])
        self.archive(library.PLAYLISTS_ZIP, [{
            "Title": "Mix", "Container Identifier": "p1",
            "Added Date": "2025-01-02T01:00:00Z",
            "Playlist Items Modified Date": "2025-01-02T02:00:00Z",
            "Last Played Date": "2025-01-02T03:00:00Z",
            "Playlist Item Identifiers": []}])
        self.csv(library.FAVORITES_CSV, [{
            "Favorite Type": "Song", "Item Reference": "100",
            "Item Description": "Credit - Test", "Preference": "favorite",
            "Last Modified": "2025-01-02T04:00:00Z"}])
        self.archive(library.ACTIVITY_ZIP, [{
            "Transaction Type": "addItems",
            "Transaction Date": "2025-01-02T05:00:00Z",
            "UserAgent": "Internal"}])
        db_path = self.root / "v2.duckdb"
        with duckdb.connect(str(db_path), config={"TimeZone": "America/New_York"}) as db:
            facts.build(db, self.root, "synthetic")
            songs.install(db)
            db.execute("CHECKPOINT")
        with duckdb.connect(str(db_path), read_only=True,
                            config={"TimeZone": "America/New_York"}) as db:
            self.assertEqual(db.execute("SELECT current_setting('TimeZone')").fetchone(),
                             ("America/New_York",))
            self.assertEqual(len(db.execute("SELECT * FROM v_activity").fetchall()), 1)
            self.assertEqual(db.execute(
                "SELECT start_utc::DATE, hour(start_utc) FROM v_activity").fetchall(),
                [(dt.date(2025, 1, 2), 1)])
            self.assertEqual(db.execute("SELECT start_utc, end_utc FROM v_activity").fetchall(),
                             [(dt.datetime(2025, 1, 2, 1, 0),
                               dt.datetime(2025, 1, 2, 1, 0, 2))])
            self.assertEqual(db.execute("SELECT added_at, last_played_at FROM library_tracks").fetchall(),
                             [(dt.datetime(2025, 1, 2, 1, 0),
                               dt.datetime(2025, 1, 3, 2, 30))])
            self.assertEqual(db.execute(
                "SELECT added_at, modified_at, last_played_at FROM playlists").fetchall(),
                [(dt.datetime(2025, 1, 2, 1, 0),
                  dt.datetime(2025, 1, 2, 2, 0),
                  dt.datetime(2025, 1, 2, 3, 0))])
            self.assertEqual(db.execute("SELECT modified_at FROM favorites").fetchall(),
                             [(dt.datetime(2025, 1, 2, 4, 0),)])
            self.assertEqual(db.execute("SELECT occurred_at FROM library_transactions").fetchall(),
                             [(dt.datetime(2025, 1, 2, 5, 0),)])

    def test_dst_and_travel_offsets_use_recorded_value(self):
        event = {"Event Type": "PLAY_END", "Media Type": "AUDIO",
                 "Event Start Timestamp": "2025-03-09T06:30:00Z",
                 "Event End Timestamp": "2025-03-09T06:30:30Z",
                 "UTC Offset In Seconds": "-18000",
                 "Play Duration Milliseconds": "100",
                 "Media Duration In Milliseconds": "500"}
        self.csv(library.PLAY_ACTIVITY_CSV, [
            event,
            dict(event, **{"Event Start Timestamp": "2025-03-09T07:30:00Z",
                           "Event End Timestamp": "2025-03-09T07:30:30Z",
                           "UTC Offset In Seconds": "-14400",
                           "Play Duration Milliseconds": "200"}),
            dict(event, **{"Event Start Timestamp": "2025-03-10T02:15:00Z",
                           "Event End Timestamp": "2025-03-10T02:15:30Z",
                           "UTC Offset In Seconds": "3600",
                           "Play Duration Milliseconds": "300"}),
            dict(event, **{"Event Start Timestamp": "2025-03-10T02:15:00Z",
                           "Event End Timestamp": "2025-03-10T02:15:30Z",
                           "UTC Offset In Seconds": "-18000",
                           "Play Duration Milliseconds": "400"}),
        ])
        report = self.build()
        self.assertEqual(report["activity_ms"], 1000)
        self.assertEqual(self.query("""SELECT day(local_start), hour(local_start),
            minute(local_start), offset_s, duration_ms FROM activity_events
            ORDER BY duration_ms"""),
            [(9, 1, 30, -18000, 100), (9, 3, 30, -14400, 200),
             (10, 3, 15, 3600, 300), (9, 21, 15, -18000, 400)])
        self.assertEqual(self.query("""SELECT count(DISTINCT start_utc)
            FROM activity_events WHERE duration_ms IN (300, 400)"""), [(1,)])
        self.assertEqual(self.query("SELECT count(*) FROM activity_events WHERE local_end IS NOT NULL"), [(4,)])

    def test_missing_bridge_snapshot_is_recorded_optional(self):
        missing = self.root / "missing-bridge.json"
        report = facts.build(self.db, self.root, "test", resolve=True,
                             supplements={"music_library": missing})
        self.assertEqual(self.query("""SELECT availability, rows_seen, date_rule
            FROM sources WHERE source_kind='music_library'"""),
            [("missing", None, "evidence_only")])
        self.assertEqual(report["sources"]["music_library"]["availability"], "missing")
        self.assertIsNone(report["sources"]["music_library"]["rows"])
        self.assertEqual(report["activity_ms"], 246)
        self.assertEqual(self.query("""SELECT count(*) FROM source_rows JOIN sources
            USING(source_id) WHERE source_kind='music_library'"""), [(0,)])

    def test_unreadable_bridge_snapshot_is_recorded_optional(self):
        bridge = self.root / "bridge.json"
        bridge.write_bytes(b"broken")
        report = facts.build(self.db, self.root, "test", resolve=True,
                             supplements={"music_library": bridge})
        self.assertEqual(self.query("""SELECT availability, rows_seen, date_rule
            FROM sources WHERE source_kind='music_library'"""),
            [("unreadable", None, "evidence_only")])
        self.assertEqual(report["sources"]["music_library"]["availability"], "unreadable")
        self.assertIsNone(report["sources"]["music_library"]["rows"])
        self.assertEqual(report["activity_ms"], 246)

    def test_null_markers_are_unknown_not_zero(self):
        self.csv(library.DAILY_TRACKS_CSV, [{
            "Media type": "AUDIO", "Date Played": "20250101",
            "Track Identifier": "001", "Play Count": "0",
            "Skip Count": "N/A", "Play Duration Milliseconds": "",
            "Hours": "1"}])
        self.archive(library.TRACKS_ZIP, [{
            "Title": "Synthetic", "Artist": "Credit", "Album": "Release",
            "Track Duration": "N/A", "Track Play Count": "0",
            "Is Purchased": "N/A",
            "Apple Music Track Identifier": "001"}])
        report = self.build()
        self.assertEqual(report["plays"], 0)
        self.assertIsNone(report["skips"])
        self.assertIsNone(report["reported_ms"])
        self.assertEqual(self.query("SELECT plays, skips, reported_ms FROM daily_track_counts"),
                         [(0, None, None)])
        self.assertEqual(self.query("""SELECT o.duration_ms, i.metadata_plays,
            i.purchased FROM library_tracks i
            JOIN observations o USING(row_id)"""),
            [(None, 0, None)])

    def test_coverage_complete_without_evidence_rejected(self):
        self.build()
        for sql in [
            "INSERT INTO coverage(day,basis,measure,state,reason) VALUES ('2025-01-01','source','plays','complete','unproven')",
            "INSERT INTO coverage(day,basis,measure,state,reason,evidence_id) VALUES ('2025-01-01','source','plays','complete','missing_fk',999)",
            "INSERT INTO coverage_evidence(evidence_id,origin,rule_code,basis,measure,first_day,last_day,independent) VALUES (1,'self','same','source','plays','2025-01-01','2025-01-01',false)",
        ]:
            with self.assertRaises(duckdb.ConstraintException):
                self.db.execute(sql)

    def test_relative_supplement_path_resolves_against_cwd(self):
        import os
        rel_dir = self.root / "rel_sup"
        rel_dir.mkdir()
        bridge = rel_dir / "bridge.json"
        bridge.write_text(json.dumps({"schemaVersion": 1, "tracks": [{"title": "B", "artist": "A"}]}))
        activity_dir = self.root / "Apple Music Activity"
        activity_dir.mkdir()
        for name in (library.PLAY_ACTIVITY_CSV, library.DAILY_TRACKS_CSV):
            (self.root / name).rename(activity_dir / name)
        prev_cwd = Path.cwd()
        os.chdir(self.root)
        try:
            report = facts.build(
                self.db, self.root, "test", resolve=True,
                supplements={
                    "music_library": Path("rel_sup/bridge.json"),
                    "itunes_lookup_us": Path("rel_sup/missing.json"),
                },
            )
        finally:
            os.chdir(prev_cwd)
        self.assertEqual(report["sources"]["music_library"]["availability"], "available")
        self.assertEqual(report["sources"]["music_library"]["included"], 1)
        self.assertEqual(report["sources"]["itunes_lookup_us"]["availability"], "missing")

    def test_inverted_activity_timestamp_records_reason(self):
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-01T02:00:00Z",
            "Event End Timestamp": "2025-01-01T01:59:00Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "60000",
        }])
        self.build()
        self.assertEqual(self.query("""SELECT r.disposition, r.reason
            FROM source_rows r JOIN activity_events a ON a.event_id=r.row_id"""),
            [("included", "end_before_start")])

    def test_supplement_csv_namespace_isolation_and_header_validation(self):
        from amstats.ingestion import recording_sources as rs
        self.csv(rs.TRACK_PLAY_HISTORY_CSV, [{"Track Name": "A - B", "Track Reference": "ref1"}])
        self.csv(rs.RECENTLY_PLAYED_TRACKS_CSV, [{"Track Description": "C - D", "Track Reference": "ref2"}])
        self.csv(rs.CONTAINER_DETAILS_CSV, [{"Wrong Header": "x"}])
        report = facts.build(self.db, self.root, "test", resolve=True, supplements={})
        self.assertEqual(report["sources"]["track_play_history"]["availability"], "available")
        self.assertEqual(report["sources"]["recently_played_tracks"]["availability"], "available")
        self.assertEqual(report["sources"]["container_details_album"]["availability"], "unsupported")
        self.assertIsNone(report["sources"]["container_details_album"]["rows"])
        self.assertEqual(self.query("""SELECT namespace, external_id FROM track_identifiers
            JOIN source_rows USING(row_id) JOIN sources USING(source_id)
            WHERE date_rule='evidence_only' ORDER BY namespace"""), [])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence e
            JOIN source_rows r ON r.row_id=e.row_id
            JOIN sources s ON s.source_id=r.source_id
            WHERE s.date_rule='evidence_only' AND e.field_name LIKE 'identifier.%'"""), [(0,)])
        # Verify itunes_lookup_us catalog_id is retained in track_identifiers without field_evidence noise.
        itunes_path = self.root / "itunes.json"
        itunes_path.write_text(json.dumps({
            "schemaVersion": 1,
            "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:12345": {
                    "provider": "itunes-lookup", "scope": "us", "status": "ok",
                    "catalogId": "12345",
                    "attributes": {
                        "trackId": 12345, "trackName": "Song", "artistName": "Artist",
                        "collectionName": "Album", "kind": "song", "country": "USA",
                        "trackTimeMillis": 200000, "trackExplicitness": "explicit",
                    },
                },
            },
        }), encoding="utf-8")
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        facts.build(self.db, self.root, "test_itunes", resolve=True,
                    supplements={"itunes_lookup_us": itunes_path})
        self.assertEqual(self.query("""SELECT namespace, external_id FROM track_identifiers
            WHERE namespace='itunes_lookup_us'"""), [("itunes_lookup_us", "12345")])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence e
            JOIN source_rows r ON r.row_id=e.row_id
            JOIN sources s ON s.source_id=r.source_id
            WHERE s.source_kind='itunes_lookup_us' AND e.field_name LIKE 'identifier.%'"""), [(0,)])
        # Also verify malformed track_play_history header becomes unsupported (not NULL observations).
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        self.csv(rs.TRACK_PLAY_HISTORY_CSV, [{"BadCol": "A - B"}])
        report2 = facts.build(self.db, self.root, "test2", resolve=True, supplements={})
        self.assertEqual(report2["sources"]["track_play_history"]["availability"], "unsupported")
        self.assertEqual(self.query("""SELECT count(*) FROM observations
            JOIN source_rows USING(row_id) JOIN sources USING(source_id)
            WHERE source_kind='track_play_history'"""), [(0,)])

    def test_progress_callbacks_monotonic_and_privacy_safe(self):
        events = []
        facts.build(
            self.db, self.root, "prog-test", resolve=True,
            progress=lambda phase, frac, detail="": events.append((phase, frac, detail)),
        )
        phases = [p for p, _, _ in events]
        fracs = [f for _, f, _ in events]
        self.assertTrue(events)
        self.assertTrue(all(0.0 <= f <= 1.0 for f in fracs))
        self.assertTrue(all(a <= b for a, b in zip(fracs, fracs[1:])))
        self.assertEqual(fracs[-1], 1.0)
        for required in (
            "ingest:activity", "ingest:daily",
            "resolve:evidence", "resolve:catalog", "resolve:supplements",
            "resolve:recordings", "resolve:activity", "resolve:daily", "resolve:allocate",
            "finish:copy", "finish:validate", "reconcile",
        ):
            self.assertIn(required, phases)
        # Ensure no filesystem paths leak into progress phases or details.
        for phase, _, detail in events:
            self.assertNotIn(str(self.root), phase)
            self.assertNotIn(str(self.root), detail)
            self.assertNotIn("/", detail)

    def test_fast_ingest_parity_with_unicode_edge_cases_and_fallbacks(self):
        base = {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-01T01:00:00Z",
            "Event End Timestamp": "2025-01-01T01:00:05Z",
            "UTC Offset In Seconds": "0",
            "Play Duration Milliseconds": "5000",
            "Media Duration In Milliseconds": "10000",
            "Song Name": "Cafe\u0301",
            "Artist Name": "\u00a0Artist\u00a0",
            "Album Name": "NULL",
            "Item Type": "\u00a0ITEM\u00a0",
            "Shuffle Play": "\u00a0SHUFFLE_ON\u00a0",
            "Auto Play": "AUTO_OFF",
            "Transition Type": " ",
            "User's Transition Type": "CrossFade",
            "Repeat Play": "repeat_one",
            "Start Position In Milliseconds": "0", "End Position In Milliseconds": "-5",
            "Feature Name": "\u00a0library / songs\u00a0", "Container Origin Type": "N/A",
            "Device OS Name": "iOS", "Device OS Version": "18.1", "Device App Name": "Music",
            "Client Device Name": "Music/3.1 iOS/18.1 model/iPhone15,2 build/22B83 (6; dt:1)",
        }
        act_rows = [
            base,
            dict(base, **{"Event Start Timestamp": "2025-01-01T03:00:00+02:00",
                          "Event End Timestamp": "2025-01-01T03:00:05.1234567+02:00",
                          "Play Duration Milliseconds": "5000.0",
                          "Media Duration In Milliseconds": "999999999999999999999",
                          "Transition Type": "", "User's Transition Type": "",
                          "Start Position In Milliseconds": "99999999999999999999",
                          "End Position In Milliseconds": "", "Client Device Name": "model/Somebody's phone",
                          "Repeat Play": "REPEAT_UNKNOWN"}),
            dict(base, **{"Play Duration Milliseconds": "NaN"}),
            dict(base, **{"Play Duration Milliseconds": "1.5"}),
            dict(base, **{"Play Duration Milliseconds": "0"}),
            dict(base, **{"Play Duration Milliseconds": "-3"}),
            dict(base, **{"Play Duration Milliseconds": " "}),
            dict(base, **{"Event Start Timestamp": "not-a-ts"}),
            dict(base, **{"UTC Offset In Seconds": "999999"}),
            dict(base, **{"Event Start Timestamp": "2025-01-01T02:00:00Z",
                          "Event End Timestamp": "2025-01-01T01:59:00Z"}),
        ]
        self.csv(library.PLAY_ACTIVITY_CSV, act_rows)
        daily_rows = [
            {"Media type": " AUDIO ", "Date Played": "20250101",
             "Track Identifier": "NULL", "Track Description": "Artist - Cafe\u0301",
             "Play Count": "1", "Skip Count": "   ", "Play Duration Milliseconds": "",
             "Hours": "0, 23"},
            {"Media type": "AUDIO", "Date Played": "20250102",
             "Track Identifier": "002", "Track Description": "Apple Music 1",
             "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "10",
             "Hours": "1"},
            {"Media type": "VIDEO", "Date Played": "20250102",
             "Track Identifier": "003", "Track Description": "A - B",
             "Play Count": "1", "Skip Count": "0", "Play Duration Milliseconds": "10",
             "Hours": "1"},
            {"Media type": "AUDIO", "Date Played": "20250102",
             "Track Identifier": "004", "Track Description": "A - B",
             "Play Count": "   ", "Skip Count": "", "Play Duration Milliseconds": "bad",
             "Hours": "1"},
        ]
        self.csv(library.DAILY_TRACKS_CSV, daily_rows)

        db_fast = duckdb.connect()
        db_py = duckdb.connect()
        self.addCleanup(db_fast.close)
        self.addCleanup(db_py.close)
        orig_act, orig_daily = facts._ingest_activity_fast, facts._ingest_daily_fast
        facts.build(db_fast, self.root, "edge", resolve=False)

        def force_fallback(*a, **kw):
            raise ValueError("force fallback")

        facts._ingest_activity_fast = force_fallback
        facts._ingest_daily_fast = force_fallback
        try:
            facts.build(db_py, self.root, "edge", resolve=False)
        finally:
            facts._ingest_activity_fast = orig_act
            facts._ingest_daily_fast = orig_daily

        for table in ("sources", "source_rows", "observations", "activity_events",
                      "daily_track_counts", "track_identifiers"):
            fast_rows = db_fast.execute(f"SELECT * FROM {table} ORDER BY ALL").fetchall()
            py_rows = db_py.execute(f"SELECT * FROM {table} ORDER BY ALL").fetchall()
            self.assertEqual(fast_rows, py_rows, f"Mismatch in {table}")
        self.assertEqual(db_fast.execute("""SELECT start_position_ms, end_position_ms, feature_name,
            container_origin_type, os_name, os_version, app_name, device_model
            FROM activity_events ORDER BY event_id LIMIT 2""").fetchall(), [
            (0, -5, "library / songs", None, "iOS", "18.1", "Music", "iPhone15,2"),
            (None, None, "library / songs", None, "iOS", "18.1", "Music", None)])

    def test_csv_ordinals_follow_file_order_across_threads_and_row_groups(self):
        path = self.root / "order.csv"
        # Bigger than one scan buffer and one 122,880-row group.
        with path.open("w", newline="", encoding="utf-8") as out:
            writer = csv.writer(out)
            writer.writerow(["n", "pad"])
            writer.writerows((f"\t{i} ", "x" * 300) for i in range(1, 150_001))
        db = duckdb.connect()
        self.addCleanup(db.close)
        facts._load_csv_temp(db, "t", path, ["n", "pad"], {"n": 0, "pad": 1},
                             [("n", "n"), ("pad", "pad"), ("gone", "Missing")], trimmed={"n", "gone"})
        self.assertEqual(db.execute("""SELECT count(*), count(*) FILTER (WHERE n_t::BIGINT = rowid + 1),
            count(*) FILTER (WHERE n = chr(9) || n_t || ' '), count(gone_t) FROM t""").fetchone(),
            (150_000, 150_000, 150_000, 0))

    def test_fast_ingest_duplicate_headers_and_empty_csv(self):
        act_path = self.root / library.PLAY_ACTIVITY_CSV
        with act_path.open("w", newline="", encoding="utf-8-sig") as out:
            writer = csv.writer(out)
            writer.writerow(["Event Type", "Media Type", "Event Start Timestamp",
                             "UTC Offset In Seconds", "Play Duration Milliseconds", "Play Duration Milliseconds"])
            writer.writerow(["PLAY_END", "AUDIO", "2025-01-01T01:00:00Z", "0", "111", "222"])
        daily_path = self.root / library.DAILY_TRACKS_CSV
        with daily_path.open("w", newline="", encoding="utf-8-sig") as out:
            writer = csv.writer(out)
            writer.writerow(["Media type", "Date Played", "Play Count"])
        report = self.build()
        self.assertEqual(report["activity_ms"], 222)
        self.assertEqual(report["sources"]["daily"]["availability"], "available")
        self.assertEqual(report["sources"]["daily"]["rows"], 0)
        self.assertIsNone(report["plays"])

    def test_fast_ingest_mid_insert_failure_rolls_back_and_falls_back_cleanly(self):
        event = {
            "Event Type": "PLAY_END", "Media Type": "AUDIO",
            "Event Start Timestamp": "2025-01-01T01:00:00Z",
            "Event End Timestamp": "2025-01-01T01:03:00Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "180000",
            "Media Duration In Milliseconds": "180000",
            "Song Name": "Track One", "Album Name": "Album One",
        }
        daily = {
            "Media type": "AUDIO", "Date Played": "20250101", "Hours": "1",
            "Track Identifier": "100", "Track Description": "Artist - Track One",
            "Play Count": "2", "Skip Count": "1", "Play Duration Milliseconds": "360000",
        }
        self.csv(library.PLAY_ACTIVITY_CSV, [event])
        self.csv(library.DAILY_TRACKS_CSV, [daily])

        real_exec = facts._exec_fast_insert
        for fail_table in ("st_observations", "st_activity_events", "st_daily_track_counts"):
            with self.subTest(fail_table=fail_table):
                db = duckdb.connect()
                self.addCleanup(db.close)

                def failing_exec(con, table, sql):
                    if table == fail_table:
                        raise duckdb.InternalException(f"synthetic failure on {table}")
                    return real_exec(con, table, sql)

                facts._exec_fast_insert = failing_exec
                try:
                    report = facts.build(db, self.root, f"rollback-{fail_table}", resolve=False)
                finally:
                    facts._exec_fast_insert = real_exec

                self.assertEqual(report["activity_ms"], 180000)
                self.assertEqual(report["plays"], 2)
                self.assertEqual(report["skips"], 1)
                self.assertEqual(report["reported_ms"], 360000)
                self.assertEqual(
                    db.execute("SELECT COUNT(*) FROM activity_events").fetchone()[0], 1
                )
                self.assertEqual(
                    db.execute("SELECT COUNT(*) FROM daily_track_counts").fetchone()[0], 1
                )


class SharedExportDataTests(FactFixture):
    def test_shared_cache_avoids_reparse_and_preserves_export_mirror(self):
        from amstats.storage import export_tables

        self.archive(library.TRACKS_ZIP, [
            {"Title": "Track One", "Track Identifier": 1, "Artist": "Artist One",
             "Album": "Album One", "Track Play Count": 2},
            {"Title": "Track Two", "Track Identifier": 2, "Artist": "Artist One",
             "Album": "Album One"},
        ])
        shared = facts.SharedExportData()
        facts.build(self.db, self.root, "shared", shared=shared)

        # If export_tables re-parsed these files it would see the corrupt bytes.
        (self.root / library.PLAY_ACTIVITY_CSV).write_text("broken\n", encoding="utf-8")
        (self.root / library.TRACKS_ZIP).write_bytes(b"broken")
        report = export_tables.load(self.db, self.root, shared=shared)

        self.assertEqual(report["export_play_activity"]["availability"], "available")
        self.assertEqual(report["export_library_tracks"]["availability"], "available")
        self.assertEqual(self.query("SELECT count(*) FROM export_play_activity"), [(3,)])
        self.assertEqual(self.query("SELECT count(*) FROM export_library_tracks"), [(2,)])
        self.assertEqual(
            self.query("""SELECT count(*) FROM export_play_activity e
                JOIN source_rows s ON s.row_id = e.row_id
                JOIN sources so ON so.source_id = s.source_id
                WHERE so.source_kind = 'activity'"""),
            [(3,)],
        )
        self.assertEqual(
            self.query("SELECT title, track_identifier FROM export_library_tracks ORDER BY ordinal"),
            [("Track One", 1), ("Track Two", 2)],
        )

    def test_shared_and_standalone_export_tables_match(self):
        from amstats.storage import export_tables

        self.archive(library.TRACKS_ZIP, [
            {"Title": "A", "Track Identifier": 1, "Track Play Count": "2",
             "Favorite Status - Track": True, "Content Type": "Song"},
            {"Title": "B", "Track Identifier": "oops", "Track Play Count": "bad",
             "Catalog Identifiers - Track": ["1", "2"]},
            {"Title": "C", "Track Identifier": 3, "Unknown": None},
        ])
        self.archive(library.PLAYLISTS_ZIP, [
            {"Title": "P", "Playlist Item Identifiers": [1, 2]},
            {"Title": "Q"},
            None,
        ])
        db_shared = duckdb.connect()
        db_plain = duckdb.connect()
        self.addCleanup(db_shared.close)
        self.addCleanup(db_plain.close)
        shared = facts.SharedExportData()
        facts.build(db_shared, self.root, "shared", shared=shared)
        facts.build(db_plain, self.root, "plain")
        report_shared = export_tables.load(db_shared, self.root, shared=shared)
        report_plain = export_tables.load(db_plain, self.root)
        self.assertEqual(report_shared, report_plain)
        for table in export_tables.FILES:
            self.assertEqual(
                db_shared.execute(f"SELECT * FROM {table} ORDER BY ALL").fetchall(),
                db_plain.execute(f"SELECT * FROM {table} ORDER BY ALL").fetchall(),
                table,
            )

    def test_shared_csv_tables_reuse_fact_aliases_instead_of_duplicate_raw_columns(self):
        self.archive(library.TRACKS_ZIP, [{"Title": "Track One", "Track Identifier": 1}])
        shared = facts.SharedExportData()
        facts.build(self.db, self.root, "dedup-columns", shared=shared)
        activity_columns = [
            row[0] for row in self.db.execute("SELECT * FROM temp._fast_act LIMIT 0").description
        ]
        daily_columns = [
            row[0] for row in self.db.execute("SELECT * FROM temp._fast_daily LIMIT 0").description
        ]
        self.assertIn("event_type", activity_columns)
        self.assertNotIn("c0", activity_columns)
        self.assertIn("media_raw", daily_columns)
        self.assertNotIn("c0", daily_columns)
        from amstats.storage import export_tables
        report = export_tables.load(self.db, self.root, shared=shared)
        self.assertEqual(report["export_play_activity"]["availability"], "available")
        self.assertEqual(report["export_daily_tracks"]["availability"], "available")

    def test_shared_json_cache_is_bounded_and_falls_back_to_standalone_read(self):
        from amstats.storage import export_tables

        self.archive(library.TRACKS_ZIP, [
            {"Title": "Track One", "Track Identifier": 1},
            {"Title": "Track Two", "Track Identifier": 2},
        ])
        shared = facts.SharedExportData(max_json_records=1)
        facts.build(self.db, self.root, "bounded", shared=shared)
        (self.root / library.TRACKS_ZIP).write_bytes(b"broken")
        report = export_tables.load(self.db, self.root, shared=shared)
        self.assertEqual(report["export_library_tracks"]["availability"], "unreadable")
