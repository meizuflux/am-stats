import duckdb
from tests import test_facts as fixtures
from amstats.storage import facts
from amstats.ingestion import library
from amstats.reports import library_insights as lib


class MusicFixture(fixtures.FactFixture):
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
        self.archive(lib.IMPORT_TRACKS_ZIP, imports)
        self.archive(lib.ALBUMS_ZIP, [{"Title": a, "Album ID": i+1}
                                     for i,a in enumerate(dict.fromkeys(albums))])
        self.archive(lib.ARTISTS_ZIP, [{"Artist Name": "Credit", "Artist Identifier": 1}])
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
        self.csv(lib.FAVORITES_CSV,[favorite,dict(favorite, **{"Favorite Type":"Album"}),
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
        data = library.load_json_zip(self.root / lib.IMPORT_TRACKS_ZIP)
        for row in data:
            row["Track ID"] = "reused"
        self.archive(lib.IMPORT_TRACKS_ZIP, data)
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
        imports = library.load_json_zip(self.root / lib.IMPORT_TRACKS_ZIP)
        for row in imports:
            del row["ISRC ID"]
        self.archive(lib.IMPORT_TRACKS_ZIP, imports)
        self.resolve()
        self.assertEqual(self.query("SELECT count(recording_id) FROM tracks"), [(0,)])
        self.assertEqual(before,measures())

    def test_masked_title_matches_daily_and_activity_and_allocates_day(self):
        self.music(["Record"], [20000], titles=["M**k Song"])
        self.csv(library.DAILY_TRACKS_CSV, [{"Media type":"AUDIO", "Date Played":"20250102",
            "Hours":"0", "Track Description":"Credit - Mark Song", "Track Identifier":"100",
            "Play Count":"4", "Skip Count":"1"}])
        self.csv(library.PLAY_ACTIVITY_CSV, [dict(self.event, **{
            "Song Name":"Mark Song", "Artist Name":"", "Album Name":"Record"})])
        self.resolve()
        self.assertEqual(self.query("""SELECT d.match_reason, a.match_reason, d.track_id=a.track_id,
            d.day_status, day(d.local_day), d.plays
            FROM daily_track_counts d CROSS JOIN activity_events a"""),
            [("typed_id_and_masked_title", "release_match_masked", True, "unique", 1, 4)])

    def test_masked_title_rejects_full_mask_non_alpha_missing_duration_and_daily_only(self):
        self.music(["Record", "Other", "Third"], [20000, 20000, 20000],
                   titles=["****", "M**k", "P**t"])
        self.csv(library.DAILY_TRACKS_CSV, [
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Mark", "Track Identifier":"100", "Play Count":"1"},
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - M12k", "Track Identifier":"101", "Play Count":"1"},
            {"Media type":"AUDIO", "Date Played":"20250102", "Hours":"0",
             "Track Description":"Credit - Part", "Track Identifier":"999", "Play Count":"2"},
        ])
        self.csv(library.PLAY_ACTIVITY_CSV, [
            dict(self.event, **{"Song Name":"Mark", "Artist Name":"Credit", "Album Name":"Other",
                                "Media Duration In Milliseconds":""}),
            dict(self.event, **{"Song Name":"Mark", "Artist Name":"Wrong Artist", "Album Name":"Other",
                                "Media Duration In Milliseconds":"20000"}),
            dict(self.event, **{"Song Name":"Mark", "Artist Name":"Credit", "Album Name":"Other",
                                "Media Duration In Milliseconds":"22000"}),
        ])
        self.resolve()
        self.assertEqual(self.query("""SELECT raw_track_id, match_reason FROM daily_track_counts
            ORDER BY raw_track_id"""),
            [("100", "credit_conflict"), ("101", "credit_conflict"), ("999", "daily_only")])
        self.assertEqual(self.query("SELECT count(track_id) FROM activity_events"), [(0,)])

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
        self.archive(lib.ALBUMS_ZIP, [{"Title":"Record", "Album ID":1},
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
        self.archive(lib.ALBUMS_ZIP, [{"Title":"Record", "Album ID":1},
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
            JOIN library_items USING(row_id) WHERE item_kind='track'"""), [(1,)])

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

    def test_multiple_distinct_matched_ids_preserve_individual_evidence(self):
        self.music(["Record", "Other"], [20000, 20000], ids=["100", "101"])
        self.archive(lib.IMPORT_TRACKS_ZIP, [{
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
        self.archive(lib.IMPORT_TRACKS_ZIP, [{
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
        imports = library.load_json_zip(self.root / lib.IMPORT_TRACKS_ZIP)
        imports[0]["Matched IDs"] = ["100", "100"]
        self.archive(lib.IMPORT_TRACKS_ZIP, imports)
        self.resolve()
        self.assertEqual(self.query("""SELECT matched_id_count, track_id FROM library_items
            WHERE item_kind='import_track'"""), [(2, None)])
        self.assertEqual(self.query("""SELECT external_id, match_status, track_id
            FROM track_identifiers WHERE namespace='service_matched'"""),
            [("100", "unresolved", None)])
        self.assertEqual(self.query("SELECT count(*) FROM recordings"), [(0,)])
