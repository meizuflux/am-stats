import shutil
import tempfile
from pathlib import Path

import duckdb
from tests import test_facts as fixtures
from amstats.storage import facts
from amstats.ingestion import library


class MusicFixture(fixtures.FactFixture):
    def use_prepared_template(self, key, build):
        cls = type(self)
        templates = cls.__dict__.get("_prepared_templates")
        if templates is None:
            templates = {}
            cls._prepared_templates = templates
        if key not in templates:
            original_root, original_db = self.root, self.db
            tmp = tempfile.TemporaryDirectory(prefix="amstats-fixture-template-")
            cls.addClassCleanup(tmp.cleanup)
            self.root = Path(tmp.name)
            self.db = duckdb.connect(str(self.root / "template.duckdb"))
            try:
                build()
            finally:
                self.db.close()
                self.root, self.db = original_root, original_db
            templates[key] = Path(tmp.name) / "template.duckdb"
        destination = self.root / "prepared-template.duckdb"
        shutil.copyfile(templates[key], destination)
        self.db = duckdb.connect(str(destination))
        self.addCleanup(self.db.close)

    def resolve(self, *, verified=True):
        return facts.build(self.db, self.root, "test", resolve=True, utc_end=verified)

    def music(self, albums, lengths, *, titles=None, ids=None, codes=None):
        tracks, imports = [], []
        for i, (album, length) in enumerate(zip(albums, lengths, strict=True)):
            title = titles[i] if titles else "Test"
            code = codes[i] if codes else "USABC2300001"
            catalog = ids[i] if ids else str(100 + i)
            tracks.append({"Title": title, "Album": album, "Artist": "Credit",
                           "Album Artist": "Credit", "Track Duration": length,
                           "Apple Music Track Identifier": catalog, "Track Identifier": str(i+1),
                           "Playlist Only Track": False})
            if code:
                imports.append({"Track Name": title, "Track Artist Name": "Credit",
                                "Album Name": album, "Track Duration": length,
                                "ISRC ID": code, "Match State": "MATCHED_BY_SERVICE",
                                "Library State": "ADDED", "Matched IDs": [catalog],
                                "Imported Library Track ID": str(i+1)})
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.archive(library.ALBUMS_ZIP, [{"Title": a, "Album ID": i+1}
                                     for i,a in enumerate(dict.fromkeys(albums))])
        self.archive(library.ARTISTS_ZIP, [{"Artist Name": "Credit", "Artist Identifier": 1}])
        self.archive(library.PLAYLISTS_ZIP, [{"Playlist Item Identifiers": ["1","1"]}])
        self.csv(library.DAILY_TRACKS_CSV, [{"Media type":"AUDIO", "Date Played":"20250102",
            "Hours":"0", "Track Description":"Credit - Test", "Track Identifier":"100",
            "Play Count":"3", "Skip Count":"0"}])
        self.event = {"Event Type":"PLAY_END", "Media Type":"AUDIO",
                      "Event Start Timestamp":"2025-01-01T23:59:50Z",
                      "Event End Timestamp":"2025-01-02T00:00:10Z",
                      "UTC Offset In Seconds":"0", "Play Duration Milliseconds":"20000",
                      "Song Name":"Test", "Album Name":albums[0],
                      "Media Duration In Milliseconds":str(lengths[0])}
        self.csv(library.PLAY_ACTIVITY_CSV, [self.event])


class ResolutionTests(MusicFixture):
    def test_separate_releases_one_recording(self):
        self.music(["Record", "Record (Deluxe)", "Test - Single"], [20000, 20500, 21000])
        report = self.resolve()
        self.assertEqual(report["plays"], 3)
        self.assertEqual(self.query("SELECT count(*),count(distinct album_id),count(distinct recording_id) FROM tracks"),
                         [(3,3,1)])
        self.assertEqual(self.query("SELECT count(*) FROM duplicate_candidates WHERE status='confirmed'"), [(3,)])
        self.assertEqual(self.query("SELECT count(track_id),count(distinct item_id) FROM playlist_items"), [(2,1)])
        self.assertEqual(self.query("""SELECT day(local_day), library_match, a.artist_id=d.artist_id,
            a.track_id=d.track_id FROM activity_events a CROSS JOIN daily_track_counts d"""),
            [(1,"unique",True,True)])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence e JOIN activity_events a
            ON e.evidence_row=a.event_id WHERE field_name='local_day' AND selected"""), [(1,)])

    def test_duration_chain_cannot_merge(self):
        self.music(["Record", "Record (Deluxe)", "Test - Single"], [20000,21000,22000])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])

    def test_duration_chain_includes_secondary_library_aliases(self):
        self.music(["Record","Record","Test - Single"], [20000,21000,19000],
                   ids=["100","100","101"], codes=["USABC2300001",None,"USABC2300001"])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])

    def test_favorites_require_type_and_corroboration(self):
        self.music(["Record"], [20000])
        favorite = {"Favorite Type":"Song", "Item Reference":"100",
                    "Item Description":"Credit - Test"}
        self.csv(library.FAVORITES_CSV,[favorite,dict(favorite, **{"Favorite Type":"Album"}),
                                     dict(favorite, **{"Item Description":"Credit - Other"})])
        self.resolve()
        self.assertEqual(self.query("SELECT count(track_id),count(album_id) FROM favorites"), [(1,0)])

    def test_same_label_without_isrc_and_version_collision(self):
        self.music(["Record", "Record (Deluxe)", "Record"], [20000]*3,
                   titles=["Test","Test","Test (Live)"], codes=["USABC2300001",None,"USABC2300001"])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertTrue(self.query("SELECT 1 FROM duplicate_candidates WHERE status='rejected'"))

    def test_conflicting_identifier(self):
        self.music(["Record","Other"], [20000]*2, ids=["100","100"])
        self.resolve()
        self.assertEqual(self.query("SELECT track_id FROM daily_track_counts"), [(None,)])
        self.assertEqual(self.query("SELECT count(track_id) FROM track_identifiers WHERE namespace='apple_music'"), [(0,)])

    def test_unverified_clock(self):
        self.music(["Record"], [20000])
        self.resolve(verified=False)
        self.assertEqual(self.query("SELECT day_status,local_day FROM daily_track_counts"), [("unsupported",None)])

    def test_daily_only_same_label_stays_separate(self):
        self.music(["Record"], [20000])
        day = {"Media type":"AUDIO", "Date Played":"20250102","Hours":"0",
               "Track Description":"Credit - Test","Track Identifier":"999","Play Count":"2"}
        self.csv(library.DAILY_TRACKS_CSV, [day,day])
        self.resolve()
        self.assertEqual(self.query("SELECT status FROM duplicate_candidates"), [("ambiguous",)])
        self.assertEqual(self.query("SELECT count(*), count(recording_id) FROM tracks"), [(2,1)])
        self.assertEqual(self.query("SELECT sum(plays),count(local_day) FROM daily_track_counts"), [(4,0)])

    def test_album_version_marker_prevents_silent_merge(self):
        self.music(["Record","Record (Live)"], [20000,20000])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])

    def test_conflicting_import_reference_quarantined(self):
        self.music(["Record","Record (Deluxe)"], [20000,20000])
        data = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        for row in data:
            row["Track ID"] = "reused"
        self.archive(library.IMPORT_TRACKS_ZIP, data)
        self.resolve()
        self.assertEqual(self.query("""SELECT count(track_id) FROM track_identifiers
                                      WHERE namespace='import_track'"""), [(0,)])

    def test_no_library_no_self_corroboration(self):
        self.resolve()
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])
        self.assertEqual(self.query("SELECT count(track_id) FROM activity_events"), [(0,)])

    def test_same_release_alias_shared_membership(self):
        self.music(["Record","Record"], [20000,20000],ids=["100","100"],codes=[None,None])
        self.resolve()
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(1,)])
        self.assertEqual(self.query("SELECT library_match, item_id FROM activity_events"), [("shared",None)])
        self.assertEqual(self.query("SELECT sum(plays) FROM daily_track_counts"), [(3,)])

    def test_all_hours_and_multiple_local_days(self):
        self.music(["Record"], [20000])
        self.csv(library.PLAY_ACTIVITY_CSV,[self.event,dict(self.event, **{"UTC Offset In Seconds":"3600"})])
        daily = {"Media type":"AUDIO", "Date Played":"20250102","Hours":"0",
                 "Track Description":"Credit - Test","Track Identifier":"100","Play Count":"2"}
        self.csv(library.DAILY_TRACKS_CSV,[daily,dict(daily,Hours="0,1")])
        self.resolve()
        self.assertEqual(self.query("SELECT day_status,local_day FROM daily_track_counts ORDER BY count_id"),
                         [("ambiguous",None),("unmatched",None)])

    def test_alternative_release_candidate_can_veto_a_day(self):
        self.music(["Record","Record"], [20000,23000], codes=[None,None])
        alternative = dict(self.event, **{"UTC Offset In Seconds":"3600",
                                         "Media Duration In Milliseconds":""})
        self.csv(library.PLAY_ACTIVITY_CSV,[self.event,alternative])
        self.resolve()
        self.assertEqual(self.query("SELECT day_status,local_day FROM daily_track_counts"), [("ambiguous",None)])

    def test_group_toggle_leaves_placements_and_quantities_intact(self):
        self.music(["Record","Record (Deluxe)"], [20000,20000])
        self.resolve()
        def measures():
            return [self.query(sql) for sql in (
                "SELECT track_id,album_id FROM tracks ORDER BY track_id",
                "SELECT track_id,plays,skips FROM daily_track_counts",
                "SELECT track_id,duration_ms FROM activity_events",
                "SELECT position,track_id FROM playlist_items ORDER BY position")]
        before = measures()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(2,)])
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        for row in imports:
            del row["ISRC ID"]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertEqual(before,measures())

    def test_masked_title_matches_daily_and_activity_and_allocates_day(self):
        self.music(["Record"], [20000], titles=["F**k Song"])
        self.csv(library.DAILY_TRACKS_CSV, [{"Media type":"AUDIO", "Date Played":"20250102",
            "Hours":"0", "Track Description":"Credit - Fuck Song", "Track Identifier":"100",
            "Play Count":"4", "Skip Count":"1"}])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Song Name":"Fuck Song", "Artist Name":"", "Album Name":"Record"})])
        self.resolve()
        self.assertEqual(self.query("""SELECT d.match_reason, a.match_reason, d.track_id=a.track_id,
            d.day_status, day(d.local_day), d.plays
            FROM daily_track_counts d CROSS JOIN activity_events a"""),
            [("typed_id_and_masked_title", "release_match_masked", True, "unique", 1, 4)])

    def test_masked_title_rejects_ordinary_words_and_exact_duration_conflicts(self):
        self.music(["Record", "Other"], [20000, 20000], titles=["S**t", "F**k"])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Shot", "Track Identifier":"100", "Play Count":"1"},
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Fork", "Track Identifier":"101", "Play Count":"1"},
        ])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{"Song Name":"Shot", "Artist Name":"", "Album Name":"Record",
                                "Media Duration In Milliseconds":"20000"}),
            dict(self.event, **{"Song Name":"Fork", "Artist Name":"", "Album Name":"Other",
                                "Media Duration In Milliseconds":"20000"}),
        ])
        self.resolve()
        self.assertEqual(self.query("SELECT raw_track_id, match_reason FROM daily_track_counts ORDER BY raw_track_id"),
                         [("100", "credit_conflict"), ("101", "credit_conflict")])
        self.assertEqual(
            self.query("""SELECT count(*) FROM activity_events a
                LEFT JOIN tracks t ON t.track_id=a.track_id
                WHERE a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'"""),
            [(0,)],
        )

        # Exact-title duration conflict on same album must NOT be overridden by a masked track.
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        self.music(["Record", "Record"], [20000, 90000], titles=["F**k", "Fuck"], codes=[None, None])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{"Song Name":"Fuck", "Artist Name":"Credit", "Album Name":"Record",
                                "Media Duration In Milliseconds":"20000"}),
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT t.recording_reason, a.match_reason
            FROM activity_events a LEFT JOIN tracks t ON t.track_id=a.track_id"""),
                         [("activity_only", "metadata_conflict")])
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence
            WHERE rule_code='release_match_masked'"""), [(0,)])

    def test_masked_title_rejects_full_mask_non_alpha_missing_duration_and_daily_only(self):
        self.music(["Record", "Other", "Third"], [20000, 20000, 20000],
                   titles=["****", "F**k", "S**t"])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Fuck", "Track Identifier":"100", "Play Count":"1"},
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - F12k", "Track Identifier":"101", "Play Count":"1"},
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Shit", "Track Identifier":"999", "Play Count":"2"},
        ])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{"Song Name":"Fuck", "Artist Name":"Credit", "Album Name":"Other",
                                "Media Duration In Milliseconds":""}),
            dict(self.event, **{"Song Name":"Fuck", "Artist Name":"Wrong Artist", "Album Name":"Other",
                                "Media Duration In Milliseconds":"20000"}),
            dict(self.event, **{"Song Name":"Fuck", "Artist Name":"Credit", "Album Name":"Other",
                                "Media Duration In Milliseconds":"22000"}),
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT raw_track_id, match_reason FROM daily_track_counts
            ORDER BY raw_track_id"""),
            [("100", "credit_conflict"), ("101", "credit_conflict"), ("999", "daily_only")])
        self.assertEqual(
            self.query("""SELECT count(*) FROM activity_events a
                LEFT JOIN tracks t ON t.track_id=a.track_id
                WHERE a.track_id IS NOT NULL AND coalesce(t.recording_reason,'')<>'activity_only'"""),
            [(0,)],
        )

    def test_full_description_fallback_for_dash_in_title(self):
        self.music(["Record"], [20000], titles=["Part 1 - Part 2"])
        self.csv(library.DAILY_TRACKS_CSV, [{"Media type":"AUDIO", "Date Played":"20250102",
            "Hours":"0", "Track Description":"Credit - Part 1 - Part 2", "Track Identifier":"100",
            "Play Count":"6"}])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Song Name":"Part 1 - Part 2", "Artist Name":"Credit", "Album Name":"Record"})])
        self.resolve()
        self.assertEqual(self.query("""SELECT d.match_reason, d.track_id=a.track_id, d.day_status, day(d.local_day)
            FROM daily_track_counts d CROSS JOIN activity_events a"""),
            [("typed_id_and_full_description", True, "unique", 1)])

    def test_unpurchased_shadow_alias_does_not_block_purchased_catalog_link(self):
        self.music(["Record"], [20000], ids=["100"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "100"
        tracks.append({"Title":"Test", "Album":"Custom Upload", "Artist":"Credit",
                       "Album Artist":"Credit", "Track Duration":20050,
                       "Apple Music Track Identifier":"100", "Track Identifier":"2",
                       "Playlist Only Track":False})
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [{"Title":"Record", "Album ID":1},
                                      {"Title":"Custom Upload", "Album ID":2}])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Artist Name":"Credit", "Album Name":"Record"})])
        self.resolve()
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(2,)])
        self.assertEqual(self.query("""SELECT count(*), count(track_id) FROM track_identifiers
            WHERE namespace='apple_music' AND external_id='100'"""), [(2, 0)])
        self.assertEqual(self.query("""SELECT d.match_reason, d.track_id=a.track_id, d.day_status,
            day(d.local_day), d.plays FROM daily_track_counts d CROSS JOIN activity_events a"""),
            [("purchased_id_and_credit", True, "unique", 1, 3)])
        self.assertTrue(self.query("""SELECT 1 FROM field_evidence
            WHERE rule_code='unpurchased_apple_music_shadow' AND NOT selected"""))

    def test_duplicate_catalog_rows_still_resolve_over_unpurchased_shadow(self):
        self.music(["Record"], [20000], ids=["100"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "100"
        second_catalog = dict(tracks[0], **{"Track Identifier":"2", "Playlist Only Track":True})
        shadow = {"Title":"Test", "Album":"Custom Upload", "Artist":"Credit",
                  "Album Artist":"Credit", "Track Duration":20050,
                  "Apple Music Track Identifier":"100", "Track Identifier":"3",
                  "Playlist Only Track":False}
        self.archive(library.TRACKS_ZIP, [tracks[0], second_catalog, shadow])
        self.archive(library.ALBUMS_ZIP, [{"Title":"Record", "Album ID":1},
                                      {"Title":"Custom Upload", "Album ID":2}])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Artist Name":"", "Album Name":"Record"})])
        self.resolve()
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(2,)])
        self.assertEqual(self.query("""SELECT count(*), count(track_id) FROM track_identifiers
            WHERE namespace='apple_music' AND external_id='100'"""), [(3, 0)])
        self.assertEqual(self.query("""SELECT d.match_reason, d.track_id=a.track_id, d.day_status,
            day(d.local_day), d.plays FROM daily_track_counts d CROSS JOIN activity_events a"""),
            [("purchased_id_and_credit", True, "unique", 1, 3)])
        self.assertTrue(self.query("""SELECT 1 FROM field_evidence
            WHERE rule_code='unpurchased_apple_music_shadow' AND NOT selected"""))

    def test_zero_media_duration_is_unknown_and_still_matches(self):
        self.music(["Record"], [20000])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Media Duration In Milliseconds": "0"})])
        self.resolve()
        self.assertEqual(self.query("""SELECT a.match_reason, a.track_id IS NOT NULL,
            o.duration_ms FROM activity_events a JOIN observations o ON o.row_id=a.event_id"""),
            [("release_match", True, None)])

    def test_zero_library_track_duration_is_unknown_for_release_grouping(self):
        self.music(["Record", "Record"], [20000, 20000], ids=["100", "100"], codes=[None, None])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Track Duration"] = "0"
        self.archive(library.TRACKS_ZIP, tracks)
        self.resolve()
        self.assertEqual(self.query("SELECT count(*) FROM tracks"), [(1,)])
        self.assertEqual(self.query("""SELECT count(duration_ms) FROM observations
            JOIN library_tracks USING(row_id)"""), [(1,)])

    def test_unpurchased_shadow_with_large_duration_delta_or_two_purchased_stays_unlinked(self):
        self.music(["Record", "Custom Upload"], [20000, 25000], ids=["100", "100"], codes=[None, None])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "100"
        self.archive(library.TRACKS_ZIP, tracks)
        self.resolve()
        self.assertEqual(self.query("SELECT match_reason, track_id FROM daily_track_counts"),
                         [("identifier_conflict", None)])

        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        tracks[1]["Track Duration"] = 20050
        tracks[1]["Purchased Track Identifier"] = "100"
        self.archive(library.TRACKS_ZIP, tracks)
        self.resolve()
        self.assertEqual(self.query("SELECT match_reason, track_id FROM daily_track_counts"),
                         [("identifier_conflict", None)])

    def test_purchased_shadow_rejects_unrelated_artist_or_title(self):
        self.music(["Record"], [20000], ids=["100"], codes=[None])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "100"
        tracks.append({"Title":"Different Song", "Album":"Other Album", "Artist":"Other Artist",
                       "Album Artist":"Other Artist", "Track Duration":20050,
                       "Apple Music Track Identifier":"100", "Track Identifier":"2",
                       "Playlist Only Track":False})
        self.archive(library.TRACKS_ZIP, tracks)
        self.resolve()
        self.assertEqual(self.query("SELECT match_reason, track_id FROM daily_track_counts"),
                         [("identifier_conflict", None)])

    def test_unpurchased_shadow_preserves_import_isrc_confirmation(self):
        self.music(["Record"], [20000], ids=["100"], codes=["USABC2300001"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "100"
        tracks.append({"Title":"Test", "Album":"Custom Upload", "Artist":"Credit",
                       "Album Artist":"Credit", "Track Duration":20050,
                       "Apple Music Track Identifier":"100", "Track Identifier":"2",
                       "Playlist Only Track":False})
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [{"Title":"Record", "Album ID":1},
                                      {"Title":"Custom Upload", "Album ID":2}])
        self.resolve()
        self.assertEqual(self.query("""SELECT recording_status, recording_id IS NOT NULL
            FROM tracks WHERE track_id=1"""), [("confirmed", True)])

    def test_itunes_cache_populates_explicit_flag_and_blocks_clean_explicit_merge(self):
        self.music(["Record", "Record (Clean)"], [20000, 20000], ids=["100", "101"], codes=["USABC2300001", "USABC2300001"])
        cache = self.root / "itunes.json"
        import json
        cache.write_text(json.dumps({
            "schemaVersion": 1, "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:100": {
                    "provider": "itunes-lookup", "scope": "us", "catalogId": "100", "status": "ok",
                    "attributes": {"trackId": 100, "kind": "song", "country": "USA",
                                   "trackName": "Test", "artistName": "Credit", "collectionName": "Record",
                                   "trackTimeMillis": 20000, "trackExplicitness": "explicit"},
                },
                "itunes-lookup:us:101": {
                    "provider": "itunes-lookup", "scope": "us", "catalogId": "101", "status": "ok",
                    "attributes": {"trackId": 101, "kind": "song", "country": "USA",
                                   "trackName": "Test", "artistName": "Credit", "collectionName": "Record (Clean)",
                                   "trackTimeMillis": 20000, "trackExplicitness": "cleaned"},
                },
            },
        }))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("SELECT track_id, explicit_flag, recording_id FROM tracks ORDER BY track_id"),
                         [(1, True, None), (2, False, None)])

    def test_exact_recordings_does_not_merge_known_explicit_with_unknown(self):
        import json
        self.music(["Album One", "Album Two"], [20000, 20000], ids=["100", "101"], codes=[None, None])
        cache = self.root / "itunes.json"
        cache.write_text(json.dumps({
            "schemaVersion": 1, "provider": "itunes-lookup",
            "entries": {
                "itunes-lookup:us:100": {
                    "provider": "itunes-lookup", "scope": "us", "catalogId": "100", "status": "ok",
                    "attributes": {"trackId": 100, "kind": "song", "country": "USA",
                                   "trackName": "Test", "artistName": "Credit", "collectionName": "Album One",
                                   "trackTimeMillis": 20000, "trackExplicitness": "explicit"},
                },
            },
        }))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(
            self.query("SELECT track_id, explicit_flag, recording_id FROM tracks ORDER BY track_id"),
            [(1, True, None), (2, None, None)],
        )

    def test_multiple_distinct_matched_ids_preserve_individual_evidence(self):
        self.music(["Record", "Other"], [20000, 20000], ids=["100", "101"])
        self.archive(library.IMPORT_TRACKS_ZIP, [{
            "Track Name": "Test", "Track Artist Name": "Credit",
            "Album Name": "Record", "Track Duration": 20000,
            "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
            "Library State": "ADDED", "Matched IDs": ["100", "101"],
            "Imported Library Track ID": "1",
        }])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertEqual(self.query("""SELECT count(*) FROM track_identifiers
            WHERE namespace='service_matched'"""), [(2,)])
        self.assertEqual(self.query("""SELECT external_id, field_name, direction, selected, origin
            FROM field_evidence WHERE field_name='identifier.service_matched'
            ORDER BY external_id"""), [
            ("100", "identifier.service_matched", "missing", False, "imports"),
            ("101", "identifier.service_matched", "missing", False, "imports"),
        ])

    def test_validate_evidence_origin_supports_multipart_sources(self):
        from amstats.validation import snapshot

        self.music(["Record", "Record (Deluxe)"], [20000, 20000])
        self.resolve()
        next_source = self.query("SELECT max(source_id) + 1 FROM sources")[0][0]
        next_row = self.query("SELECT max(row_id) + 1 FROM source_rows")[0][0]
        self.db.execute(
            "INSERT INTO sources VALUES (?, 'tracks', 1, 'available', 'utc', NULL, NULL, 1)",
            [next_source],
        )
        self.db.execute(
            "INSERT INTO source_rows VALUES (?, ?, 1, 0, 'included', NULL)",
            [next_row, next_source],
        )
        self.db.execute("""INSERT INTO field_evidence
            (row_id, field_name, evidence_row, rule_code, direction, selected, origin)
            VALUES (?, 'genre', ?, 'multipart_fixture', 'supports', true, 'tracks')""",
            [next_row, next_row])
        snapshot.validate(self.db)
        self.db.execute("""INSERT INTO field_evidence
            (row_id, field_name, evidence_row, rule_code, direction, selected, origin)
            VALUES (?, 'genre', ?, 'wrong_origin_fixture', 'supports', true, 'imports')""",
            [next_row, next_row])
        with self.assertRaisesRegex(ValueError, "Incorrect evidence origin"):
            snapshot.validate(self.db)

    def test_evidence_direction_for_unselected_identifier_activity_and_day_rows(self):
        self.music(["Record", "Record"], [20000, 20000], ids=["100", "101"], codes=[None, None])
        self.archive(library.IMPORT_TRACKS_ZIP, [{
            "Track Name": "Test", "Track Artist Name": "Credit",
            "Album Name": "Record", "Track Duration": 20000,
            "Match State": "NO_MATCH", "Library State": "ADDED",
            "Imported Library Track ID": "9",
        }])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{"UTC Offset In Seconds": "0"}),
            dict(self.event, **{"UTC Offset In Seconds": "3600"}),
        ])
        daily = {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
                 "Track Description": "Credit - Test", "Track Identifier": "100", "Play Count": "2"}
        self.csv(library.DAILY_TRACKS_CSV, [daily, dict(daily, Hours="0,1")])
        self.resolve()
        self.assertEqual(self.query("""SELECT count(*) FROM field_evidence
            WHERE NOT selected AND direction='supports'"""), [(0,)])
        self.assertEqual(self.query("""SELECT direction, selected FROM field_evidence
            WHERE field_name='identifier.import_library'"""), [("missing", False)])
        self.assertEqual(self.query("""SELECT DISTINCT field_name, direction, selected
            FROM field_evidence WHERE rule_code='multiple_placements'
              AND field_name IN ('track_id', 'library_match')
            ORDER BY field_name"""), [
            ("library_match", "conflicts", False),
            ("track_id", "conflicts", False),
        ])
        self.assertEqual(self.query("""SELECT d.day_status, e.direction, e.selected
            FROM field_evidence e JOIN daily_track_counts d ON d.count_id=e.row_id
            WHERE e.field_name='local_day'
            GROUP BY ALL ORDER BY d.day_status"""), [
            ("ambiguous", "conflicts", False),
            ("unmatched", "missing", False),
        ])

    def test_edition_reason_and_recording_display_are_order_independent(self):
        pair = [
            ("Record Deluxe", 20000, "Test", "100", "USABC2300001"),
            ("Record Expanded", 20500, "test", "101", "USABC2300001"),
        ]
        results = []
        for ordered in (pair, list(reversed(pair))):
            self.db = duckdb.connect()
            self.addCleanup(self.db.close)
            albums, lengths, titles, ids, codes = map(list, zip(*ordered))
            self.music(albums, lengths, titles=titles, ids=ids, codes=codes)
            self.resolve()
            results.append((
                self.query("SELECT status, reason, duration_delta_ms FROM duplicate_candidates"),
                self.query("SELECT title, title_key, isrc, duration_ms FROM recordings"),
            ))
        self.assertEqual(results[0], results[1])
        self.assertEqual(results[0][0], [("confirmed", "corroborated_isrc:deluxe", 500)])
        self.assertEqual(results[0][1], [("Test", "test", "USABC2300001", 20000)])

    def test_dst_travel_offset_allocates_local_day_from_utc_end(self):
        self.music(["Record"], [20000])
        event = dict(self.event, **{
            "Event Start Timestamp": "2025-03-10T01:59:50Z",
            "Event End Timestamp": "2025-03-10T02:00:10Z",
            "UTC Offset In Seconds": "-14400",
        })
        self.csv(library.PLAY_ACTIVITY_CSV, [event])
        daily = {"Media type": "AUDIO", "Date Played": "20250310", "Hours": "2",
                 "Track Description": "Credit - Test", "Track Identifier": "100",
                 "Play Count": "3", "Skip Count": "0"}
        self.csv(library.DAILY_TRACKS_CSV, [daily])
        self.resolve()
        self.assertEqual(self.query("SELECT day(local_start), offset_s FROM activity_events"),
                         [(9, -14400)])
        self.assertEqual(self.query("""SELECT day(local_day), day_status, day_reason
            FROM daily_track_counts"""), [(9, "unique", "all_utc_end_hours")])

    def test_repeated_matched_id_is_not_treated_as_single_match(self):
        self.music(["Record"], [20000], ids=["100"])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        imports[0]["Matched IDs"] = ["100", "100"]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.resolve()
        self.assertEqual(self.query("""SELECT matched_id_count, track_id FROM import_tracks"""), [(2, None)])
        self.assertEqual(self.query("""SELECT external_id, match_status, track_id
            FROM track_identifiers WHERE namespace='service_matched'"""),
            [("100", "unresolved", None)])
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])

    def test_unmatched_or_blank_duration_import_does_not_poison_valid_isrc_bucket(self):
        self.music(["Record", "Record (Deluxe)"], [20000, 20500], ids=["100", "101"])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        imports.extend([
            {"Track Name": "Test", "Track Artist Name": "Credit",
             "Album Name": "Record", "Track Duration": "",
             "ISRC ID": "USABC2300001", "Match State": "NO_MATCH",
             "Library State": "NOT_ADDED", "Matched IDs": [],
             "Imported Library Track ID": "90"},
            {"Track Name": "Other Variant", "Track Artist Name": "Credit",
             "Album Name": "Other Album", "Track Duration": 45000,
             "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
             "Library State": "ADDED", "Matched IDs": ["100", "101"],
             "Imported Library Track ID": "91"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.resolve()
        self.assertEqual(self.query("SELECT count(DISTINCT recording_id), count(recording_id) FROM tracks"),
                         [(1, 2)])
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(1,)])

    def test_formatting_equivalent_import_is_non_corroborating_and_not_conflict(self):
        self.music(["Record"], [20000], titles=["Test (feat. Guest)"], ids=["100"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Artist"] = "Credit & Guest"
        tracks[0]["Album Artist"] = "Credit & Guest"
        tracks[0]["Album"] = "Record - Single"
        tracks[0]["Release Date"] = "2024-01-01T00:00:00Z"
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [{"Title": "Record - Single", "Album ID": 1}])
        self.archive(library.ARTISTS_ZIP, [{"Artist Name": "Credit & Guest", "Artist Identifier": 1}])
        self.archive(library.IMPORT_TRACKS_ZIP, [{
            "Track Name": "Test", "Track Artist Name": "Credit",
            "Album Name": "Record", "Track Duration": 20200,
            "Release Date": "2024-01-02T00:00:00Z",
            "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
            "Library State": "ADDED", "Matched IDs": ["100"],
            "Imported Library Track ID": "1",
        }])
        self.resolve()
        # Formatting-equivalent import must NOT confirm a recording key, and
        # must record distinct non-corroborating evidence instead of import_conflict.
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])
        self.assertEqual(self.query("""SELECT rule_code, direction, selected, origin
            FROM field_evidence WHERE rule_code IN ('import_conflict', 'import_formatting_equivalent')
            ORDER BY rule_code"""), [
            ("import_formatting_equivalent", "missing", False, "imports"),
        ])

    def test_formatting_equivalent_import_still_blocks_cross_track_isrc_collision(self):
        self.music(["Record", "Other"], [20000, 20000], titles=["Test (feat. Guest)", "Other"], ids=["100", "101"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Artist"] = "Credit & Guest"
        tracks[0]["Album Artist"] = "Credit & Guest"
        tracks[0]["Album"] = "Record - Single"
        tracks[1]["Artist"] = "Second Artist"
        tracks[1]["Album Artist"] = "Second Artist"
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [
            {"Title": "Record - Single", "Album ID": 1},
            {"Title": "Other", "Album ID": 2},
        ])
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Name": "Credit & Guest", "Artist Identifier": 1},
            {"Artist Name": "Second Artist", "Artist Identifier": 2},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [
            {"Track Name": "Test", "Track Artist Name": "Credit",
             "Album Name": "Record", "Track Duration": 20000,
             "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
             "Library State": "ADDED", "Matched IDs": ["100"],
             "Imported Library Track ID": "1"},
            {"Track Name": "Other", "Track Artist Name": "Second Artist",
             "Album Name": "Other", "Track Duration": 20000,
             "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
             "Library State": "ADDED", "Matched IDs": ["101"],
             "Imported Library Track ID": "2"},
        ])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])

    def test_compilation_album_retains_album_id_when_album_artist_blank(self):
        tracks = [
            {"Title": "Song One", "Album": "Sampler", "Artist": "Alpha",
             "Album Artist": "", "Track Duration": 20000, "Is Part of Compilation": True,
             "Track Year": 2022, "Release Date": "2022-05-01T00:00:00Z",
             "Apple Music Track Identifier": "100", "Track Identifier": "1"},
            {"Title": "Song Two", "Album": "Sampler", "Artist": "Beta",
             "Album Artist": "", "Track Duration": 21000, "Is Part of Compilation": True,
             "Track Year": 2022, "Release Date": "2022-05-01T00:00:00Z",
             "Apple Music Track Identifier": "101", "Track Identifier": "2"},
        ]
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [{"Title": "Sampler", "Album ID": 1}])
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Name": "Alpha", "Artist Identifier": 1},
            {"Artist Name": "Beta", "Artist Identifier": 2},
        ])
        self.resolve()
        self.assertEqual(self.query("SELECT count(album_id), count(DISTINCT album_id) FROM tracks"),
                         [(2, 1)])
        # Non-compilation album with distinct track artists and blank album artist stays unlinked.
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        for row in tracks:
            row["Is Part of Compilation"] = False
        self.archive(library.TRACKS_ZIP, tracks)
        self.resolve()
        self.assertEqual(self.query("SELECT count(album_id) FROM tracks"), [(0,)])

    def test_daily_links_normalizes_descriptions_and_prefers_non_blank_anchor(self):
        self.music(["Record"], [20000], ids=["100"])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
             "Track Description": "Credit  -  Test", "Track Identifier": "100", "Play Count": "2"},
            {"Media type": "AUDIO", "Date Played": "20250103", "Hours": "0",
             "Track Description": "credit - test", "Track Identifier": "100", "Play Count": "3"},
            {"Media type": "AUDIO", "Date Played": "20250102", "Hours": "0",
             "Track Description": "", "Track Identifier": "999", "Play Count": "1"},
            {"Media type": "AUDIO", "Date Played": "20250103", "Hours": "0",
             "Track Description": "Other - Unknown", "Track Identifier": "999", "Play Count": "4"},
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT raw_track_id, match_reason, sum(plays)
            FROM daily_track_counts GROUP BY ALL ORDER BY raw_track_id"""), [
            ("100", "typed_id_and_credit", 5),
            ("999", "daily_only", 5),
        ])
        self.assertEqual(self.query("""SELECT t.title, ta.credited_as FROM tracks t
            LEFT JOIN track_artists ta ON ta.track_id=t.track_id AND ta.credit_no=1
            WHERE t.recording_reason='daily_only'"""), [("Unknown", "Other")])

    def test_favorites_normalizes_playlists_ignores_imported_and_matches_purchased_song(self):
        self.music(["Record"], [20000], ids=["100"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "555"
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.PLAYLISTS_ZIP, [
            {"Title": "Late   Night\u00a0Mix", "Container Identifier": "p1",
             "Playlist Item Identifiers": ["1"]},
        ])
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [
            {"Playlist Name": "Late Night Mix", "Imported Playlist ID": "p1",
             "Playlist Item Identifiers": ["1"]},
        ])
        self.csv(library.FAVORITES_CSV, [
            {"Favorite Type": "Song", "Item Reference": "555",
             "Item Description": "Credit - Test"},
            {"Favorite Type": "Playlist", "Item Reference": "p1",
             "Item Description": "late night mix"},
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT lower(favorite_type), track_id IS NOT NULL,
            playlist_id IS NOT NULL FROM favorites ORDER BY lower(favorite_type)"""), [
            ("playlist", False, True),
            ("song", True, False),
        ])

    def test_snapshot_validate_checks_daily_direct_recording_explicit_and_artist(self):
        from amstats.validation import snapshot

        self.music(["Record", "Record (Deluxe)"], [20000, 20500])
        self.resolve()
        # 1. direct_recording_id on daily_track_counts requires selected evidence.
        row = self.db.execute("SELECT * FROM daily_track_counts").fetchone()
        self.db.execute("DELETE FROM daily_track_counts")
        # columns: count_id=0, ..., track_id=10, direct_recording_id=11
        cols = [d[0] for d in self.db.execute("SELECT * FROM daily_track_counts LIMIT 0").description]
        vals = list(row)
        vals[cols.index("track_id")] = None
        vals[cols.index("direct_recording_id")] = 1
        placeholders = ",".join("?" for _ in cols)
        self.db.execute(f"INSERT INTO daily_track_counts VALUES ({placeholders})", vals)
        with self.assertRaisesRegex(ValueError, "Missing evidence in daily_track_counts"):
            snapshot.validate(self.db)
        # Restore valid state.
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        self.resolve()
        # 2. explicit_flag mismatch among recording members must fail.
        tids = [r[0] for r in self.query("SELECT track_id FROM tracks ORDER BY track_id")]
        self.db.execute("UPDATE tracks SET explicit_flag=true WHERE track_id=?", [tids[0]])
        self.db.execute("UPDATE tracks SET explicit_flag=false WHERE track_id=?", [tids[1]])
        with self.assertRaisesRegex(ValueError, "Incompatible recording members"):
            snapshot.validate(self.db)
        # 3. primary artist mismatch among recording members must fail.
        self.db.execute("UPDATE tracks SET explicit_flag=NULL")
        row = self.db.execute(
            "SELECT * FROM track_artists WHERE track_id=? AND credit_no=1",
            [tids[1]],
        ).fetchone()
        self.db.execute("DELETE FROM track_artists WHERE track_id=? AND credit_no=1", [tids[1]])
        self.db.execute(
            "INSERT INTO track_artists VALUES (?, ?, ?, ?, ?)",
            [row[0], row[1], None, "Other Artist", row[4]],
        )
        with self.assertRaisesRegex(ValueError, "Incompatible recording members"):
            snapshot.validate(self.db)
        # 4. missing/empty primary artist on a recording member must also fail.
        self.db.execute("DELETE FROM track_artists WHERE track_id=? AND credit_no=1", [tids[1]])
        obs_row = self.db.execute(
            "SELECT * FROM observations WHERE row_id=(SELECT source_row FROM tracks WHERE track_id=?)",
            [tids[1]],
        ).fetchone()
        obs_cols = [d[0] for d in self.db.execute("SELECT * FROM observations LIMIT 0").description]
        obs_vals = list(obs_row)
        obs_vals[obs_cols.index("artist")] = None
        obs_vals[obs_cols.index("artist_key")] = None
        self.db.execute("DELETE FROM observations WHERE row_id=?", [obs_row[0]])
        obs_ph = ",".join("?" for _ in obs_cols)
        self.db.execute(f"INSERT INTO observations VALUES ({obs_ph})", obs_vals)
        with self.assertRaisesRegex(ValueError, "Incompatible recording members"):
            snapshot.validate(self.db)

    def test_album_metadata_columns_populated_without_guessing_conflicts(self):
        tracks = [
            {"Title": "One", "Album": "Consistent", "Artist": "Credit",
             "Album Artist": "Credit", "Track Duration": 20000,
             "Track Year": 2021, "Release Date": "2021-06-15T00:00:00Z",
             "Is Part of Compilation": True,
             "Apple Music Track Identifier": "100", "Track Identifier": "1"},
            {"Title": "Two", "Album": "Consistent", "Artist": "Credit",
             "Album Artist": "Credit", "Track Duration": 21000,
             "Track Year": 2021, "Release Date": "2021-06-15T00:00:00Z",
             "Is Part of Compilation": True,
             "Apple Music Track Identifier": "101", "Track Identifier": "2"},
            {"Title": "Three", "Album": "Conflicting", "Artist": "Credit",
             "Album Artist": "Credit", "Track Duration": 20000,
             "Track Year": 2019, "Release Date": "2019-01-01T00:00:00Z",
             "Is Part of Compilation": False,
             "Apple Music Track Identifier": "102", "Track Identifier": "3"},
            {"Title": "Four", "Album": "Conflicting", "Artist": "Credit",
             "Album Artist": "Credit", "Track Duration": 21000,
             "Track Year": 2020, "Release Date": "2020-02-02T00:00:00Z",
             "Is Part of Compilation": True,
             "Apple Music Track Identifier": "103", "Track Identifier": "4"},
        ]
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.ALBUMS_ZIP, [
            {"Title": "Consistent", "Album ID": 1},
            {"Title": "Conflicting", "Album ID": 2},
        ])
        self.archive(library.ARTISTS_ZIP, [{"Artist Name": "Credit", "Artist Identifier": 1}])
        self.resolve()
        import datetime as dt
        self.assertEqual(self.query("""SELECT title, release_year, release_date, compilation
            FROM albums ORDER BY title"""), [
            ("Conflicting", None, None, None),
            ("Consistent", 2021, dt.date(2021, 6, 15), True),
        ])

    def test_playlist_and_transaction_items_resolve_catalog_and_purchased_refs(self):
        self.music(["Record", "Other", "Third"], [20000, 20000, 20000], ids=["100", "200", "300"])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        # Track 1 (library=1, apple=100, purchased=500); Track 2 (library=2, apple=200);
        # Track 3 (library=3, apple=300) and a fourth row sharing apple=300 (conflicting alias).
        tracks[0]["Purchased Track Identifier"] = "500"
        tracks.append({
            "Title": "Conflict", "Album": "Fourth", "Artist": "Credit",
            "Album Artist": "Credit", "Track Duration": 20000,
            "Apple Music Track Identifier": "300", "Track Identifier": "4",
            "Playlist Only Track": False,
        })
        # Also test a track_ref where library_ref="200" (points to Track 2) conflicts with
        # apple_music alias "200" (we instead make library_ref="500" point to Track 2 while
        # purchased="500" points to Track 1).
        tracks[1]["Track Identifier"] = "500"
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.PLAYLISTS_ZIP, [
            {"Playlist Item Identifiers": ["100", "500", "300"]},
        ])
        self.archive(library.ACTIVITY_ZIP, [
            {"Transaction Type": "addItems",
             "Track Identifiers": ["100", "200", "500", "300"]},
        ])
        self.resolve()
        # Playlist pos 1 ("100" -> apple_music unique -> track 1, item_id=1)
        # Playlist pos 2 ("500" -> library_ref=Track 2 vs purchased=Track 1 -> conflict, unlinked!)
        # Playlist pos 3 ("300" -> conflicting apple_music alias -> unlinked!)
        # Also test clean purchased ref on a separate playlist row via second DB below.
        self.assertEqual(self.query("""SELECT position, item_ref, item_id IS NOT NULL,
            track_id IS NOT NULL, match_reason FROM playlist_items ORDER BY position"""), [
            (1, "100", True, True, "catalog_ref"),
            (2, "500", False, False, "unknown_or_conflicting_ref"),
            (3, "300", False, False, "unknown_or_conflicting_ref"),
        ])
        self.assertEqual(self.query("""SELECT position, item_ref, item_id IS NOT NULL
            FROM transaction_items ORDER BY position"""), [
            (1, "100", True),
            (2, "200", True),
            (3, "500", False),
            (4, "300", False),
        ])
        self.assertEqual(self.query("""SELECT t.position, e.rule_code
            FROM transaction_items t JOIN field_evidence e ON e.row_id=t.row_id
            WHERE e.field_name='item_id' AND e.selected
            ORDER BY t.position"""), [
            (1, "catalog_ref"),
            (2, "catalog_ref"),
        ])

        # Clean purchased ref AND shared alias (track_id resolved directly, item_id NULL).
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        self.music(["Record", "Record"], [20000, 20000], ids=["100", "100"], codes=[None, None])
        tracks = library.load_json_zip(self.root / library.TRACKS_ZIP)
        tracks[0]["Purchased Track Identifier"] = "700"
        tracks[1]["Purchased Track Identifier"] = "700"
        self.archive(library.TRACKS_ZIP, tracks)
        self.archive(library.PLAYLISTS_ZIP, [
            {"Playlist Item Identifiers": ["700", "100"]},
        ])
        self.archive(library.ACTIVITY_ZIP, [
            {"Transaction Type": "addItems", "Track Identifiers": ["700"]},
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT position, item_ref, item_id, track_id, match_reason
            FROM playlist_items ORDER BY position"""), [
            (1, "700", None, 1, "purchased_ref"),
            (2, "100", None, 1, "catalog_ref"),
        ])
        self.assertEqual(self.query("SELECT count(item_id) FROM transaction_items"), [(0,)])

    def test_imported_playlist_positions_link_to_import_items_and_keep_native_playlists(self):
        self.music(["Record", "Other"], [20000, 20000])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        for index, row in enumerate(imports):
            row["Track Positions"] = [{"playlistId": "exp-1", "position": index}]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [{
            "Playlist Name": "Imported Mix", "Imported Playlist ID": "p.imp",
            "Exported Playlist ID": "exp-1", "Session ID": "s1",
        }])
        report = self.resolve()
        self.assertEqual(report["sources"]["imports"]["children"], 2)
        self.assertEqual(self.query("""SELECT p.imported, pi.position, pi.item_ref,
            pi.item_id IS NOT NULL, pi.import_item_id IS NOT NULL, pi.track_id IS NOT NULL, pi.match_reason
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            ORDER BY p.imported, pi.position"""), [
            (False, 1, "1", True, False, True, "library_ref"),
            (False, 2, "1", True, False, True, "library_ref"),
            (True, 1, "1", False, True, True, "library_ref"),
            (True, 2, "2", False, True, True, "library_ref"),
        ])
        with self.assertRaisesRegex(duckdb.ConstraintException, "CHECK"):
            self.db.execute("""INSERT INTO playlist_items(row_id,playlist_id,position,item_id,import_item_id,match_reason)
                SELECT (SELECT min(event_id) FROM activity_events), playlist_id, 99,
                       (SELECT min(item_id) FROM library_tracks), import_item_id, 'both'
                FROM playlist_items WHERE import_item_id IS NOT NULL LIMIT 1""")
        self.assertEqual(self.query("""SELECT pi.track_id = i.track_id
            FROM playlist_items pi JOIN playlists p USING(playlist_id)
            JOIN import_tracks i USING(import_item_id)
            WHERE p.imported ORDER BY pi.position"""), [(True,), (True,)])
        self.assertEqual(self.query("""SELECT count(*)
            FROM playlist_items pi JOIN source_rows sr ON sr.row_id=pi.row_id
            JOIN sources s USING(source_id)
            WHERE s.source_kind='imports' AND sr.subrow > 0"""), [(2,)])

    def test_unlinked_import_playlist_item_keeps_item_provenance_and_distinct_reason(self):
        self.music(["Record"], [20000])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        imports[0]["Library State"] = "NOT_ADDABLE"
        imports[0]["Track Positions"] = [{"playlistId": "exp-1", "position": 0}]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [{
            "Playlist Name": "Imported Mix", "Imported Playlist ID": "p.imp",
            "Exported Playlist ID": "exp-1",
        }])
        self.resolve()
        self.assertEqual(self.query("""SELECT pi.import_item_id IS NOT NULL, pi.track_id,
            pi.match_reason FROM playlist_items pi JOIN playlists p USING(playlist_id)
            WHERE p.imported"""), [(True, None, "unlinked_import_item")])
        self.assertEqual(self.query("""SELECT e.field_name, e.rule_code, e.selected, e.origin
            FROM field_evidence e JOIN playlist_items pi ON pi.row_id=e.row_id
            JOIN playlists p USING(playlist_id)
            WHERE p.imported ORDER BY e.field_name"""), [
            ("import_item_id", "unlinked_import_item", True, "imports"),
        ])
        self.assertEqual(self.query("SELECT count(*) FROM field_evidence e JOIN playlist_items pi ON pi.row_id=e.row_id WHERE pi.track_id IS NULL AND e.field_name='track_id'"), [(0,)])

    def test_import_rating_conflict_with_itunes_explicit_prevents_link(self):
        self.music(["Record"], [20000])
        imports = library.load_json_zip(self.root / library.IMPORT_TRACKS_ZIP)
        imports[0]["Track Rating"] = "not explicit"
        imports[0]["Track Positions"] = [{"playlistId": "exp-1", "position": 0}]
        self.archive(library.IMPORT_TRACKS_ZIP, imports)
        self.archive(library.IMPORT_PLAYLISTS_ZIP, [{
            "Playlist Name": "Imported Mix", "Imported Playlist ID": "p.imp",
            "Exported Playlist ID": "exp-1",
        }])
        cache = self.root / "itunes.json"
        cache.write_text(__import__("json").dumps({
            "schemaVersion": 1, "provider": "itunes-lookup",
            "entries": {"itunes-lookup:us:100": {
                "provider": "itunes-lookup", "scope": "us", "status": "ok",
                "catalogId": "100", "attributes": {
                    "trackId": 100, "kind": "song", "country": "USA",
                    "trackName": "Test", "artistName": "Credit",
                    "collectionName": "Record", "trackTimeMillis": 20000,
                    "trackExplicitness": "explicit"}}}}))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("SELECT explicit_flag FROM tracks"), [(True,)])
        self.assertEqual(self.query("""SELECT o.explicit_flag
            FROM import_tracks i JOIN observations o USING(row_id)"""), [(False,)])
        self.assertEqual(self.query("""SELECT pi.import_item_id IS NOT NULL, pi.track_id,
            pi.match_reason FROM playlist_items pi JOIN playlists p USING(playlist_id)
            WHERE p.imported"""), [(True, None, "unlinked_import_item")])

    def test_inverted_activity_end_is_excluded_from_day_allocation(self):
        self.music(["Record"], [20000])
        inverted = dict(self.event, **{
            "Event Start Timestamp": "2025-01-02T00:10:00Z",
            "Event End Timestamp": "2025-01-02T00:05:00Z",
            "UTC Offset In Seconds": "0",
        })
        self.csv(library.PLAY_ACTIVITY_CSV, [inverted])
        self.resolve()
        self.assertEqual(self.query("""SELECT r.reason, d.day_status, d.local_day, d.day_reason
            FROM activity_events a JOIN source_rows r ON r.row_id=a.event_id
            CROSS JOIN daily_track_counts d"""),
            [("end_before_start", "unmatched", None, "no_matching_end")])

    def test_favorites_matches_any_entry_in_catalog_refs_array(self):
        self.archive(library.ALBUMS_ZIP, [
            {"Title": "Multi Catalog", "Album ID": "a1",
             "Catalog Identifiers - Album": ["100", "200"]},
            {"Title": "Shared Conflict", "Album ID": "a2",
             "Catalog Identifiers - Album": ["300", "400"]},
            {"Title": "Shared Conflict", "Album ID": "a3",
             "Catalog Identifiers - Album": ["300"]},
        ])
        self.archive(library.ARTISTS_ZIP, [
            {"Artist Name": "Multi Artist", "Artist Identifier": "r1",
             "Catalog Identifiers - Artist": ["500", "600"]},
        ])
        self.csv(library.FAVORITES_CSV, [
            {"Favorite Type": "Album", "Item Reference": "200",
             "Item Description": "Multi Catalog"},
            {"Favorite Type": "Album", "Item Reference": "300",
             "Item Description": "Shared Conflict"},
            {"Favorite Type": "Artist", "Item Reference": "600",
             "Item Description": "Multi Artist"},
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT target_ref, album_id IS NOT NULL, artist_id IS NOT NULL
            FROM favorites ORDER BY target_ref"""), [
            ("200", True, False),
            ("300", False, False),
            ("600", False, True),
        ])

    def test_reversed_multi_artist_same_slot_groups_without_merging_different_sets(self):
        self.archive(library.ARTISTS_ZIP, [])
        self.archive(library.ALBUMS_ZIP, [{"Title": "Collab", "Album ID": 1}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Track One", "Artist": "Alpha & Beta", "Album Artist": "Alpha & Beta",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 1,
             "Track Identifier": "1", "Apple Music Track Identifier": "100"},
            {"Title": "Track One", "Artist": "Beta & Alpha", "Album Artist": "Beta & Alpha",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 1,
             "Track Identifier": "2", "Apple Music Track Identifier": "101"},
            {"Title": "Track Two", "Artist": "Alpha & Gamma", "Album Artist": "Alpha & Gamma",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 2,
             "Track Identifier": "3", "Apple Music Track Identifier": "102"},
            {"Title": "Track Two", "Artist": "Beta & Alpha", "Album Artist": "Beta & Alpha",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 2,
             "Track Identifier": "4", "Apple Music Track Identifier": "103"},
            {"Title": "Solo", "Artist": "Solo", "Album Artist": "Solo",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 3,
             "Track Identifier": "5", "Apple Music Track Identifier": "104"},
            {"Title": "Solo", "Artist": "Solo & Solo", "Album Artist": "Solo & Solo",
             "Album": "Collab", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 3,
             "Track Identifier": "6", "Apple Music Track Identifier": "105"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.resolve()
        self.assertEqual(self.query("""
            SELECT title, count(*), count(DISTINCT recording_id),
                   count(*) FILTER (WHERE recording_id IS NOT NULL)
            FROM tracks WHERE title IS NOT NULL GROUP BY title ORDER BY title
        """), [
            ("Solo", 2, 0, 0),
            ("Track One", 2, 1, 2),
            ("Track Two", 2, 0, 0),
        ])
        self.assertEqual(self.query("""
            SELECT status, reason FROM duplicate_candidates WHERE status='confirmed'
        """), [("confirmed", "shared_release_position:same_release_label")])

    def test_mixed_shared_position_and_distinct_album_exact_duration_groups(self):
        import json
        self.archive(library.ARTISTS_ZIP, [{"Artist Identifier": "a1", "Artist Name": "Credit"}])
        self.archive(library.ALBUMS_ZIP, [{"Title": "Main", "Album ID": 1}])
        self.archive(library.TRACKS_ZIP, [
            {"Title": "Test", "Artist": "Credit", "Album Artist": "Credit",
             "Album": "Main", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 1,
             "Track Identifier": "1", "Apple Music Track Identifier": "100"},
            {"Title": "Test", "Artist": "Credit", "Album Artist": "Credit",
             "Album": "Main", "Track Duration": 20000, "Disc Number Of Album": 1, "Track Number On Album": 1,
             "Track Identifier": "2", "Apple Music Track Identifier": "101"},
        ])
        self.archive(library.IMPORT_TRACKS_ZIP, [])
        self.csv(library.PLAY_ACTIVITY_CSV, [{
            "Event Type": "PLAY_END", "Media Type": "AUDIO", "Item Type": "ITUNES_STORE_CONTENT",
            "Event Start Timestamp": "2026-01-01T12:00:00Z",
            "Event End Timestamp": "2026-01-01T12:00:20Z",
            "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "20000",
            "Song Name": "Test", "Artist Name": "Credit", "Album Name": "Main (Deluxe)",
            "Media Duration In Milliseconds": "20000",
        }])
        cache = self.root / "cache.json"
        cache.write_text(json.dumps(dict(schemaVersion=1, provider="itunes-lookup", entries={
            "itunes-lookup:us:200": dict(provider="itunes-lookup", scope="us",
                catalogId="200", status="ok", attributes=dict(trackId=200, kind="song",
                    country="USA", trackName="Test", artistName="Credit",
                    collectionName="Main (Deluxe)", trackTimeMillis=20000,
                    primaryGenreName="Hip-Hop")),
        })))
        facts.build(self.db, self.root, "test", resolve=True, utc_end=True,
                    supplements={"itunes_lookup_us": cache})
        self.assertEqual(self.query("""
            SELECT count(*), count(DISTINCT recording_id),
                   count(*) FILTER (WHERE recording_id IS NOT NULL)
            FROM tracks WHERE title IS NOT NULL
        """), [(3, 1, 3)])
        self.assertEqual(sorted(self.query("SELECT recording_reason FROM tracks WHERE title IS NOT NULL")),
                         [("exact_credit_duration",), ("shared_release_position",), ("shared_release_position",)])

    def test_extended_version_edition_label_groups_exact_duration(self):
        self.music(["Album", "Album (Extended Version)"], [20000, 20000], codes=[None, None])
        self.resolve()
        self.assertEqual(self.query("""
            SELECT count(*), count(DISTINCT recording_id),
                   count(*) FILTER (WHERE recording_id IS NOT NULL)
            FROM tracks
        """), [(2, 1, 2)])
        # Negative guard: "Extended Mix" is an alternate-audio mix and must stay ungrouped.
        self.db = duckdb.connect()
        self.addCleanup(self.db.close)
        self.music(["Album", "Album (Extended Mix)"], [20000, 20000], codes=[None, None])
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
