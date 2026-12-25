#!/usr/bin/env python3
"""Unit tests for analysis/library.py using synthetic fixture data only."""

import csv
import json
import tempfile
import unittest
import zipfile
from pathlib import Path

import sys
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.ingestion import library


def write_json_zip(path, payload):
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def make_play_row(song, album, duration_ms, end_timestamp, offset, media="AUDIO", event="PLAY_END"):
    return {
        "Media Type": media,
        "Event Type": event,
        "Song Name": song,
        "Album Name": album,
        "Play Duration Milliseconds": duration_ms,
        "Event End Timestamp": end_timestamp,
        "UTC Offset In Seconds": offset,
        "Container Artist Name": "",
    }


def make_daily_row(track_id, date_played, hours, duration_ms, media="AUDIO", source="IPHONE", end_reason="NATURAL_END_OF_TRACK", play_count="1", skip_count="0", reference=None, description="Fixture - Track"):
    return {
        "Country": "US",
        "Track Identifier": track_id,
        "Media type": media,
        "Date Played": date_played,
        "Hours": hours,
        "Play Duration Milliseconds": duration_ms,
        "End Reason Type": end_reason,
        "Source Type": source,
        "Play Count": play_count,
        "Skip Count": skip_count,
        "Track Reference": track_id if reference is None else reference,
        "Track Description": description,
    }


def write_csv(path, rows):
    fieldnames = list(rows[0].keys())
    with open(path, "w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def build_fixture(root):
    activity_dir = root / "nested export" / "Apple Music Activity"
    activity_dir.mkdir(parents=True)

    tracks = [
        {
            "Content Type": "Song",
            "Track Identifier": 101,
            "Title": "Alpha Song",
            "Album": "Album One",
            "Artist": "Artist A",
            "Genre": "Rock",
            "Track Duration": 200000,
            "Track Play Count": 4,
            "Last Played Date": "2024-01-01",
            "Playlist Only Track": True,
            "Favorite Status - Track": True,
            "Favorite Status - Album": True,
            "Apple Music Track Identifier": 9001,
            "Purchased Track Identifier": 9001,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 102,
            "Title": "alpha song",
            "Album": " album  one ",
            "Artist": "artist a",
            "Genre": "rock",
            "Track Duration": 200000,
            "Track Play Count": 0,
            "Last Played Date": "",
            "Playlist Only Track": False,
            "Apple Music Track Identifier": 9001,
            "Purchased Track Identifier": 9001,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 103,
            "Title": "Twin Song",
            "Album": "Same Album",
            "Artist": "Artist X",
            "Genre": "Pop",
            "Track Duration": 180000,
            "Track Play Count": 0,
            "Playlist Only Track": None,
            "Apple Music Track Identifier": 9003,
            "Purchased Track Identifier": None,
        },
        {
            "Content Type": "Music Video",
            "Track Identifier": 104,
            "Title": "Twin Song",
            "Album": "Same Album",
            "Artist": "Artist Y",
            "Genre": "Jazz",
            "Track Duration": 180000,
            "Track Play Count": 0,
            "Playlist Only Track": None,
            "Apple Music Track Identifier": 9003,
            "Purchased Track Identifier": None,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 105,
            "Title": "No Artist Song",
            "Album": "Mystery Album",
            "Artist": "",
            "Genre": None,
            "Track Duration": 150000,
            "Track Play Count": 0,
            "Playlist Only Track": False,
            "Apple Music Track Identifier": None,
            "Purchased Track Identifier": None,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 106,
            "Title": "Repeat Song",
            "Album": "Loop Album",
            "Artist": "Artist R",
            "Genre": "Electronic",
            "Track Duration": 210000,
            "Track Play Count": 3,
            "Playlist Only Track": None,
            "Apple Music Track Identifier": 9002,
            "Purchased Track Identifier": None,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 107,
            "Title": "",
            "Album": "Orphan Album",
            "Artist": "Artist O",
            "Genre": "Other",
            "Track Duration": 0,
            "Track Play Count": 0,
            "Playlist Only Track": "",
            "Apple Music Track Identifier": None,
            "Purchased Track Identifier": None,
        },
    ]

    playlists = [
        {
            "Container Type": "Playlist",
            "Container Identifier": 501,
            "Title": "Playlist One",
            "Playlist Item Identifiers": [101, 102, 103, 101],
        },
        {
            "Container Type": "Playlist",
            "Container Identifier": 502,
            "Title": "Playlist Two",
            "Playlist Item Identifiers": [101, 104, 105, 106, 999],
        },
        {
            "Container Type": "Folder",
            "Container Identifier": 503,
            "Title": "Folder",
            "Playlist Item Identifiers": None,
        },
        {
            "Container Type": "Smart Playlist",
            "Container Identifier": 504,
            "Title": "Smart",
            "Playlist Item Identifiers": None,
        },
        {
            "Container Type": "Subscribed Playlist",
            "Container Identifier": 505,
            "Title": "Subscribed",
            "Playlist Item Identifiers": None,
        },
    ]

    activity_rows = [
        make_play_row("Alpha Song", "Album One", "1000", "2024-01-01T23:30:00Z", "3600"),
        make_play_row("alpha song", "album one", "2000", "2024-01-01T23:45:00Z", "3600"),
        make_play_row("Twin Song", "Same Album", "500", "2024-01-01T12:00:00Z", "0"),
        make_play_row("No Artist Song", "Mystery Album", "400", "2024-01-01T06:00:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "300", "2024-01-01T18:00:00Z", "0"),
        make_play_row("", "", "100", "2024-01-01T04:00:00Z", "0"),
        make_play_row("Repeat Song", "Loop Album", "250", "2024-01-02T06:00:00Z", "-18000"),
        make_play_row("Repeat Song", "Loop Album", "750", "2024-01-02T01:30:00Z", "0"),
        make_play_row("Repeat Song", "Loop Album", "90000000", "2024-01-02T02:00:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "0", "2024-01-01T19:00:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "-50", "2024-01-01T19:05:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "12.5", "2024-01-01T19:10:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "abc", "2024-01-01T19:15:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "NaN", "2024-01-01T19:20:00Z", "0"),
        make_play_row("Unknown Song", "Unknown Album", "", "2024-01-01T19:25:00Z", "0"),
        make_play_row("Alpha Song", "Album One", "9999", "2024-01-01T23:50:00Z", "0", media="VIDEO"),
        make_play_row("Alpha Song", "Album One", "1234", "2024-01-01T23:55:00Z", "0", event="PLAY_START"),
        make_play_row("Alpha Song", "Album One", "1111", "2024-01-01T23:58:00Z", "0", event="LYRIC_DISPLAY"),
    ]

    daily_rows = [
        make_daily_row("9001", "20240101", "0, 1", "1000", description="Fixture Artist - Alpha Song"),
        make_daily_row("9002", "20240102", "12", "0", media="VIDEO", source="WINDOWS", play_count="0", skip_count="1", reference="N/A", description="Fixture Artist - Repeat Song"),
        make_daily_row("8888", "20240103", "23", "500", description="Fixture Other - Unknown Song"),
    ]

    write_json_zip(activity_dir / library.TRACKS_ZIP, tracks)
    write_json_zip(activity_dir / library.PLAYLISTS_ZIP, playlists)
    write_csv(activity_dir / library.PLAY_ACTIVITY_CSV, activity_rows)
    write_csv(activity_dir / library.DAILY_TRACKS_CSV, daily_rows)
    return root, activity_dir


class LibraryFixtureTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls._tmp.name)
        cls.export_root, cls.activity_dir = build_fixture(cls.root)
        cls.output_dir = cls.root / "private" / "local"
        cls.result, cls.report_path, cls.json_path = library.run_analysis(
            cls.export_root, output_dir=cls.output_dir, top_n=5
        )
        cls.report_text = cls.report_path.read_text(encoding="utf-8")
        cls.json_data = json.loads(cls.json_path.read_text(encoding="utf-8"))

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_recursive_locator_finds_activity_folder(self):
        found = library.locate_activity_dir(self.export_root)
        self.assertEqual(found.resolve(), self.activity_dir.resolve())
        self.assertEqual(library.locate_activity_dir(self.activity_dir), self.activity_dir)

    def test_ambiguity_and_consistent_duplicate_matching(self):
        match = self.result["play_activity"]["match_summary"]
        ambiguous = match["by_status"]["ambiguous"]
        self.assertEqual(ambiguous["events"], 1)
        self.assertEqual(ambiguous["ms"], 500)
        self.assertAlmostEqual(ambiguous["event_share_pct"], 6.67, places=2)
        unique = match["by_status"]["unique"]
        self.assertEqual(unique["events"], 6)
        self.assertEqual(unique["ms"], 90_004_400)
        artist_names = [entry["name"] for entry in self.result["play_activity"]["top_artists"]]
        self.assertEqual(artist_names, ["Artist R", "Artist A"])
        self.assertNotIn("Artist X", artist_names)
        self.assertNotIn("Artist Y", artist_names)
        alpha_entry = next(
            entry
            for entry in self.result["play_activity"]["top_artists"]
            if entry["name"] == "Artist A"
        )
        self.assertEqual(alpha_entry["events"], 2)
        self.assertEqual(alpha_entry["ms"], 3000)

    def test_missing_metadata_buckets_and_unmatched_reasons(self):
        activity = self.result["play_activity"]
        match = activity["match_summary"]
        unmatched = match["by_status"]["unmatched"]
        self.assertEqual(unmatched["events"], 8)
        self.assertEqual(unmatched["ms"], 400)
        reasons = unmatched["by_reason"]
        self.assertEqual(reasons["missing_title_or_album"], {"events": 1, "ms": 100})
        self.assertEqual(reasons["not_in_library"], {"events": 7, "ms": 300})
        self.assertEqual(activity["unknown_artist_bucket"]["events"], 1)
        self.assertEqual(activity["unknown_artist_bucket"]["ms"], 400)
        self.assertEqual(activity["unknown_genre_bucket"]["events"], 1)
        self.assertEqual(activity["unknown_genre_bucket"]["ms"], 400)
        index = activity["matching_index"]
        self.assertEqual(index["indexable_tracks"], 6)
        self.assertEqual(index["unique_title_album_keys"], 4)
        self.assertEqual(index["duplicate_keys"], 2)
        self.assertEqual(index["consistent_duplicate_keys"], 1)
        self.assertEqual(index["conflicting_duplicate_keys"], 1)
        metadata = activity["metadata_coverage"]
        self.assertEqual(metadata["song_name_nonempty"], 14)
        self.assertEqual(metadata["album_name_nonempty"], 14)
        self.assertEqual(metadata["both_song_and_album_nonempty"], 14)
        self.assertEqual(metadata["both_song_and_album_blank"], 1)

    def test_repeated_tracks_and_duration_anomalies(self):
        activity = self.result["play_activity"]
        self.assertEqual(activity["total_play_activity_rows"], 18)
        self.assertEqual(activity["audio_play_end_rows"], 15)
        duration = activity["duration_parsing"]
        self.assertEqual(duration["positive_integer_events_included"], 9)
        self.assertEqual(duration["comparable_ms_total"], 90_005_300)
        anomalies = duration["anomalies"]
        excluded = anomalies["excluded_from_time_sums"]
        self.assertEqual(excluded["total_events"], 6)
        self.assertEqual(excluded["zero_ms"], 1)
        self.assertEqual(excluded["negative_ms"], 1)
        self.assertEqual(excluded["non_integer_ms"], 1)
        self.assertEqual(excluded["non_numeric_ms"], 1)
        self.assertEqual(excluded["non_finite_ms"], 1)
        self.assertEqual(excluded["blank_ms"], 1)
        flagged = anomalies["included_but_flagged"]
        self.assertEqual(flagged["over_24h_ms_events"], 1)
        self.assertEqual(flagged["over_24h_ms"], 90_000_000)
        repeat_entry = next(
            entry
            for entry in activity["top_artists"]
            if entry["name"] == "Artist R"
        )
        self.assertEqual(repeat_entry["events"], 3)
        self.assertEqual(repeat_entry["ms"], 90_001_000)

    def test_local_hour_and_daypart_breakdowns(self):
        local_time = self.result["play_activity"]["local_time"]
        self.assertEqual(local_time["time_parse_failures"], 0)
        hourly = {row["hour"]: row for row in local_time["hourly"]}
        self.assertEqual(hourly[0]["matched_events"], 2)
        self.assertEqual(hourly[0]["matched_ms"], 3000)
        self.assertEqual(hourly[1]["matched_ms"], 1000)
        self.assertEqual(hourly[2]["matched_ms"], 90_000_000)
        self.assertEqual(hourly[4]["unmatched_events"], 1)
        self.assertEqual(hourly[4]["unmatched_ms"], 100)
        self.assertEqual(hourly[6]["matched_ms"], 400)
        self.assertEqual(hourly[12]["ambiguous_ms"], 500)
        self.assertEqual(hourly[18]["unmatched_ms"], 300)
        self.assertEqual(hourly[19]["unmatched_events"], 6)
        self.assertEqual(hourly[19]["unmatched_ms"], 0)
        self.assertEqual(hourly[2]["unknown_ms"], 0)
        dayparts = {row["key"]: row for row in local_time["daypart"]}
        night = dayparts["night_00_05"]
        self.assertEqual(night["matched_ms"], 90_004_000)
        self.assertEqual(night["matched_events"], 5)
        self.assertEqual(night["unknown_events"], 1)
        self.assertEqual(night["unknown_ms"], 100)
        self.assertEqual(dayparts["morning_06_11"]["matched_ms"], 400)
        self.assertEqual(dayparts["afternoon_12_17"]["ambiguous_ms"], 500)
        evening = dayparts["evening_18_23"]
        self.assertEqual(evening["unmatched_events"], 7)
        self.assertEqual(evening["unmatched_ms"], 300)

    def test_playlist_membership_overlap_and_id_compatibility(self):
        library_section = self.result["library"]
        tracks = library_section["tracks"]
        self.assertEqual(tracks["total_tracks"], 7)
        self.assertEqual(
            tracks["membership_flag_counts"],
            {"playlist_only": 1, "saved": 2, "unknown_membership": 4},
        )
        self.assertEqual(tracks["track_duration_positive"], 6)
        self.assertEqual(tracks["track_duration_missing_or_invalid"], 1)
        favorites = tracks["favorites_coverage"]
        self.assertEqual(favorites["track_favorite_true_rows"], 1)
        self.assertEqual(favorites["album_favorite_true_rows"], 1)
        self.assertEqual(favorites["track_favorite_field_nonempty_rows"], 1)
        self.assertEqual(favorites["album_favorite_field_nonempty_rows"], 1)
        playlists = library_section["playlists"]
        self.assertEqual(playlists["total_playlist_containers"], 5)
        self.assertEqual(playlists["containers_with_item_lists"], 2)
        self.assertEqual(playlists["total_item_references"], 9)
        self.assertEqual(playlists["unique_referenced_tracks"], 6)
        self.assertEqual(playlists["duplicate_references_within_same_playlist"], 1)
        self.assertEqual(playlists["unresolved_item_references"], 1)
        self.assertEqual(playlists["tracks_in_any_playlist"], 6)
        self.assertEqual(playlists["tracks_in_no_playlist"], 1)
        ref = playlists["membership_by_playlist_reference"]
        self.assertEqual(ref["playlist_only"], {"referenced": 1, "not_referenced": 0})
        self.assertEqual(ref["saved"], {"referenced": 2, "not_referenced": 0})
        self.assertEqual(ref["unknown_membership"], {"referenced": 3, "not_referenced": 1})
        self.assertEqual(
            playlists["playlist_count_per_track_distribution"],
            {"0": 1, "1": 5, "2": 1},
        )
        overlap = playlists["playlist_overlap"]
        self.assertEqual(overlap["playlist_pairs"], 1)
        self.assertEqual(overlap["pairs_with_any_overlap"], 1)
        self.assertEqual(overlap["pairs_without_overlap"], 0)
        self.assertEqual(overlap["max_pairwise_intersection"], 1)
        self.assertEqual(overlap["median_nonzero_intersection"], 1)
        pid = playlists["playlist_id_compatibility"]
        self.assertEqual(pid["unique_playlist_item_ids_matching_track_identifier"], 6)
        self.assertEqual(pid["unique_playlist_item_ids_matching_apple_music_track_identifier"], 0)
        self.assertEqual(pid["unique_playlist_item_ids_matching_purchased_track_identifier"], 0)
        self.assertEqual(pid["unresolved_item_references"], 1)
        ids = library_section["id_compatibility"]
        self.assertEqual(ids["fields"]["Track Identifier"]["unique_values"], 7)
        self.assertEqual(ids["fields"]["Apple Music Track Identifier"]["nonempty_rows"], 5)
        self.assertEqual(ids["fields"]["Apple Music Track Identifier"]["unique_values"], 3)
        self.assertEqual(ids["fields"]["Apple Music Track Identifier"]["duplicate_values"], 2)
        self.assertEqual(ids["fields"]["Purchased Track Identifier"]["nonempty_rows"], 2)
        self.assertEqual(
            ids["catalog_namespace_cross_tab"],
            {"both": 1, "apple_music_only": 2, "purchased_only": 0, "either": 3},
        )

    def test_daily_csv_profile_and_id_compatibility(self):
        daily = self.result["daily_tracks"]
        self.assertEqual(daily["total_rows"], 3)
        self.assertEqual(daily["distinct_track_identifiers"], 3)
        self.assertEqual(daily["date_range"]["min"], "2024-01-01")
        self.assertEqual(daily["date_range"]["max"], "2024-01-03")
        self.assertEqual(daily["date_range"]["distinct_days"], 3)
        self.assertEqual(daily["date_range"]["span_days_inclusive"], 3)
        self.assertEqual(daily["duration_categories"]["positive_integer"], 2)
        self.assertEqual(daily["duration_categories"]["zero"], 1)
        self.assertEqual(daily["positive_duration_ms_total"], 1500)
        self.assertEqual(daily["rows_with_nonzero_play_count"], 2)
        self.assertEqual(daily["rows_with_nonzero_skip_count"], 1)
        self.assertEqual(daily["hours_field"]["rows_with_valid_hour_lists"], 3)
        self.assertEqual(daily["hours_field"]["hour_list_length_distribution"], {"1": 2, "2": 1})
        self.assertEqual(daily["metadata_coverage"]["track_reference_na"], 1)
        self.assertEqual(daily["metadata_coverage"]["track_description_with_hyphen_separator"], 3)
        idc = daily["id_compatibility"]
        self.assertEqual(idc["distinct_daily_ids_matching_track_identifier"], 0)
        self.assertEqual(idc["distinct_daily_ids_matching_apple_music_track_identifier"], 2)
        self.assertEqual(idc["distinct_daily_ids_matching_purchased_track_identifier"], 1)
        self.assertEqual(
            idc["distinct_daily_id_cross_tab"],
            {"both": 1, "apple_music_only": 1, "purchased_only": 0, "neither": 1},
        )
        self.assertEqual(idc["rows_matching_either_catalog_identifier"], 2)
        self.assertEqual(idc["rows_matching_track_identifier"], 0)

    def test_daily_catalog_id_audit_fixture(self):
        audit = self.result["daily_tracks"]["catalog_id_audit"]
        all_history = audit["all_history"]
        self.assertEqual(all_history["distinct_ids"], 3)
        self.assertEqual(all_history["rows"], 3)
        self.assertEqual(all_history["positive_duration_rows"], 2)
        self.assertEqual(all_history["duration_ms"], 1500)
        self.assertEqual(all_history["hours"], 0.0004)
        self.assertEqual(all_history["repeat"]["repeat_row_ids"], 0)
        self.assertEqual(all_history["repeat"]["single_row_ids"], 3)

        matched = audit["matched_catalog_ids"]
        self.assertEqual(matched["distinct_ids"], 2)
        self.assertEqual(matched["rows"], 2)
        self.assertEqual(matched["positive_duration_rows"], 1)
        self.assertEqual(matched["duration_ms"], 1000)
        self.assertEqual(matched["distinct_id_share_pct_of_all_history"], 66.67)
        self.assertEqual(matched["ms_share_pct_of_all_history"], 66.67)
        self.assertEqual(matched["ms_share_pct_of_matched_history"], 100.0)

        namespaces = audit["catalog_namespace_groups"]
        self.assertEqual(namespaces["both_namespaces"]["distinct_ids"], 1)
        self.assertEqual(namespaces["both_namespaces"]["duration_ms"], 1000)
        self.assertEqual(namespaces["apple_music_only"]["distinct_ids"], 1)
        self.assertEqual(namespaces["apple_music_only"]["duration_ms"], 0)
        self.assertEqual(namespaces["purchased_only"]["distinct_ids"], 0)
        self.assertEqual(namespaces["unmatched"]["distinct_ids"], 1)
        self.assertEqual(namespaces["unmatched"]["duration_ms"], 500)
        self.assertEqual(namespaces["unmatched"]["ms_share_pct_of_all_history"], 33.33)
        self.assertEqual(namespaces["both_namespaces"]["ms_share_pct_of_all_history"], 66.67)

        cardinality = audit["library_track_cardinality_groups"]
        self.assertEqual(cardinality["single_library_track"]["distinct_ids"], 1)
        self.assertEqual(cardinality["single_library_track"]["duration_ms"], 0)
        self.assertEqual(cardinality["duplicate_catalog_id"]["distinct_ids"], 1)
        self.assertEqual(cardinality["duplicate_catalog_id"]["duration_ms"], 1000)
        self.assertEqual(cardinality["unmatched"]["duration_ms"], 500)
        self.assertEqual(
            cardinality["duplicate_catalog_id"]["distinct_id_share_pct_of_all_history"],
            33.33,
        )

        attributes = audit["matched_attribute_audit"]
        field_states = attributes["playlist_only_field_state_groups"]
        self.assertEqual(field_states["true_false_conflict"]["distinct_ids"], 1)
        self.assertEqual(field_states["true_false_conflict"]["duration_ms"], 1000)
        self.assertEqual(field_states["all_absent"]["distinct_ids"], 1)
        self.assertEqual(field_states["all_absent"]["duration_ms"], 0)
        self.assertEqual(field_states["all_true"]["distinct_ids"], 0)
        self.assertEqual(field_states["all_false"]["distinct_ids"], 0)
        reference_states = attributes["playlist_reference_state_groups"]
        self.assertEqual(reference_states["all_referenced"]["distinct_ids"], 2)
        self.assertEqual(reference_states["all_referenced"]["duration_ms"], 1000)
        self.assertEqual(reference_states["mixed_reference"]["distinct_ids"], 0)
        cross = attributes["playlist_only_by_reference_cross_tab"]
        self.assertEqual(
            cross["true_false_conflict"]["all_referenced"]["distinct_ids"], 1
        )
        self.assertEqual(
            cross["true_false_conflict"]["all_referenced"]["ms_share_pct_of_matched_history"],
            100.0,
        )
        self.assertEqual(cross["all_absent"]["all_referenced"]["distinct_ids"], 1)
        self.assertEqual(cross["all_absent"]["all_referenced"]["duration_ms"], 0)
        self.assertEqual(cross["all_true"]["all_referenced"]["distinct_ids"], 0)

        duplicate = audit["duplicate_catalog_id_audit"]
        self.assertEqual(duplicate["summary"]["distinct_ids"], 1)
        self.assertEqual(duplicate["summary"]["rows"], 1)
        self.assertEqual(duplicate["summary"]["duration_ms"], 1000)
        self.assertEqual(duplicate["library_track_multiplicity_distribution"], {"2": 1})
        self.assertEqual(duplicate["true_false_flag_conflict_distinct_ids"], 1)
        self.assertEqual(duplicate["present_flag_with_absent_mixed_distinct_ids"], 0)
        self.assertEqual(duplicate["any_nonuniform_flag_state_distinct_ids"], 1)
        self.assertEqual(duplicate["mixed_playlist_reference_distinct_ids"], 0)

        unmatched = audit["unmatched_audit"]
        self.assertTrue(unmatched["included_in_all_history_totals"])
        self.assertEqual(unmatched["summary"]["distinct_ids"], 1)
        self.assertEqual(unmatched["summary"]["rows"], 1)
        self.assertEqual(unmatched["summary"]["duration_ms"], 500)
        self.assertEqual(unmatched["summary"]["ms_share_pct_of_all_history"], 33.33)
        self.assertEqual(
            audit["denominators"]["all_history"],
            {
                "distinct_ids": 3,
                "rows": 3,
                "positive_duration_rows": 2,
                "duration_ms": 1500,
                "hours": 0.0004,
            },
        )

    def test_daily_catalog_id_audit_repeat_and_mixed_states(self):
        tracks = [
            {
                "Track Identifier": 1,
                "Apple Music Track Identifier": 7001,
                "Purchased Track Identifier": None,
                "Playlist Only Track": True,
            },
            {
                "Track Identifier": 2,
                "Apple Music Track Identifier": 7001,
                "Purchased Track Identifier": None,
                "Playlist Only Track": None,
            },
            {
                "Track Identifier": 3,
                "Apple Music Track Identifier": None,
                "Purchased Track Identifier": 7002,
                "Playlist Only Track": False,
            },
        ]
        playlists = [
            {
                "Container Type": "Playlist",
                "Container Identifier": 1,
                "Playlist Item Identifiers": [1],
            }
        ]
        daily_rows = [
            make_daily_row("7001", "20240101", "0", "1000"),
            make_daily_row("7001", "20240101", "1", "2000"),
            make_daily_row("7001", "20240102", "2", "0"),
            make_daily_row("7002", "20240101", "3", "500"),
            make_daily_row("7002", "20240102", "4", "1500"),
            make_daily_row("7999", "20240101", "5", "250"),
            make_daily_row("7999", "20240101", "6", "750"),
        ]
        audit = library.audit_daily_catalog_ids(daily_rows, tracks, playlists)
        all_history = audit["all_history"]
        self.assertEqual(all_history["distinct_ids"], 3)
        self.assertEqual(all_history["rows"], 7)
        self.assertEqual(all_history["positive_duration_rows"], 6)
        self.assertEqual(all_history["duration_ms"], 6000)
        self.assertEqual(all_history["hours"], 0.0017)
        repeat = all_history["repeat"]
        self.assertEqual(repeat["repeat_row_ids"], 3)
        self.assertEqual(repeat["repeat_row_id_share_pct"], 100.0)
        self.assertEqual(repeat["rows_from_repeat_row_ids"], 7)
        self.assertEqual(repeat["ms_from_repeat_row_ids"], 6000)
        self.assertEqual(repeat["repeat_date_ids"], 2)
        self.assertEqual(repeat["repeat_date_id_share_pct"], 66.67)
        self.assertEqual(repeat["max_rows_per_id"], 3)
        self.assertEqual(repeat["max_distinct_dates_per_id"], 2)
        self.assertEqual(repeat["rows_per_id_distribution"]["2-4"], 3)
        self.assertEqual(repeat["dates_per_id_distribution"]["1"], 1)
        self.assertEqual(repeat["dates_per_id_distribution"]["2-4"], 2)
        same_day = audit["repeat_behavior"]["same_id_date_repeats"]
        self.assertEqual(same_day["distinct_id_date_pairs"], 5)
        self.assertEqual(same_day["pairs_with_multiple_rows"], 2)
        self.assertEqual(same_day["extra_rows_from_same_id_date_repeats"], 2)
        self.assertEqual(same_day["max_rows_per_id_date"], 2)

        namespaces = audit["catalog_namespace_groups"]
        self.assertEqual(namespaces["apple_music_only"]["distinct_ids"], 1)
        self.assertEqual(namespaces["apple_music_only"]["rows"], 3)
        self.assertEqual(namespaces["purchased_only"]["distinct_ids"], 1)
        self.assertEqual(namespaces["purchased_only"]["rows"], 2)
        self.assertEqual(namespaces["purchased_only"]["duration_ms"], 2000)
        self.assertEqual(namespaces["unmatched"]["distinct_ids"], 1)
        self.assertEqual(namespaces["unmatched"]["rows"], 2)
        self.assertEqual(namespaces["unmatched"]["duration_ms"], 1000)

        cardinality = audit["library_track_cardinality_groups"]
        self.assertEqual(cardinality["duplicate_catalog_id"]["rows"], 3)
        self.assertEqual(cardinality["duplicate_catalog_id"]["duration_ms"], 3000)
        self.assertEqual(cardinality["single_library_track"]["rows"], 2)
        self.assertEqual(cardinality["single_library_track"]["duration_ms"], 2000)
        self.assertEqual(cardinality["single_library_track"]["repeat"]["repeat_row_ids"], 1)
        self.assertEqual(
            cardinality["single_library_track"]["repeat"]["repeat_row_id_share_pct"],
            100.0,
        )

        attributes = audit["matched_attribute_audit"]
        field_states = attributes["playlist_only_field_state_groups"]
        self.assertEqual(field_states["true_and_absent_mixed"]["distinct_ids"], 1)
        self.assertEqual(field_states["true_and_absent_mixed"]["duration_ms"], 3000)
        self.assertEqual(field_states["all_false"]["distinct_ids"], 1)
        self.assertEqual(field_states["all_false"]["duration_ms"], 2000)
        reference_states = attributes["playlist_reference_state_groups"]
        self.assertEqual(reference_states["mixed_reference"]["distinct_ids"], 1)
        self.assertEqual(reference_states["mixed_reference"]["duration_ms"], 3000)
        self.assertEqual(reference_states["all_not_referenced"]["distinct_ids"], 1)
        self.assertEqual(reference_states["all_not_referenced"]["duration_ms"], 2000)
        cross = attributes["playlist_only_by_reference_cross_tab"]
        self.assertEqual(
            cross["true_and_absent_mixed"]["mixed_reference"]["distinct_ids"], 1
        )
        self.assertEqual(
            cross["true_and_absent_mixed"]["mixed_reference"]["rows_share_pct_of_matched_history"],
            60.0,
        )
        self.assertEqual(cross["all_false"]["all_not_referenced"]["distinct_ids"], 1)

        duplicate = audit["duplicate_catalog_id_audit"]
        self.assertEqual(duplicate["summary"]["distinct_ids"], 1)
        self.assertEqual(duplicate["summary"]["rows"], 3)
        self.assertEqual(duplicate["summary"]["duration_ms"], 3000)
        self.assertEqual(duplicate["true_false_flag_conflict_distinct_ids"], 0)
        self.assertEqual(duplicate["present_flag_with_absent_mixed_distinct_ids"], 1)
        self.assertEqual(duplicate["any_nonuniform_flag_state_distinct_ids"], 1)
        self.assertEqual(duplicate["mixed_playlist_reference_distinct_ids"], 1)
        self.assertEqual(
            duplicate["playlist_only_field_state_groups"]["true_and_absent_mixed"]["distinct_ids"],
            1,
        )
        self.assertEqual(
            duplicate["playlist_reference_state_groups"]["mixed_reference"]["distinct_ids"],
            1,
        )

    def test_track_duration_non_finite_is_missing(self):
        tracks = [
            {"Track Duration": "Infinity"},
            {"Track Duration": "NaN"},
            {"Track Duration": "-Infinity"},
            {"Track Duration": "1500"},
            {"Track Duration": 200000},
            {"Track Duration": "0"},
            {"Track Duration": ""},
        ]
        profile = library.profile_tracks(tracks)
        self.assertEqual(profile["track_duration_positive"], 2)
        self.assertEqual(profile["track_duration_missing_or_invalid"], 5)

    def test_daily_profile_rejects_short_numeric_dates(self):
        rows = [
            make_daily_row("1", "20240102", "1", "1000"),
            make_daily_row("2", "202411", "1", "1000"),
            make_daily_row("3", "2024111", "1", "1000"),
            make_daily_row("4", "202401", "1", "1000"),
            make_daily_row("5", "2024-01-02", "1", "1000"),
        ]
        daily = library.profile_daily_tracks(rows, [])
        self.assertEqual(daily["total_rows"], 5)
        self.assertEqual(daily["date_range"]["min"], "2024-01-02")
        self.assertEqual(daily["date_range"]["max"], "2024-01-02")
        self.assertEqual(daily["date_range"]["distinct_days"], 1)
        self.assertEqual(daily["date_range"]["unparsed_dates"], 4)

    def test_outputs_and_safe_summary(self):
        self.assertTrue(self.report_path.is_file())
        self.assertTrue(self.json_path.is_file())
        self.assertEqual(self.json_data["label"], "provisional descriptive analysis")
        self.assertIn("Provisional descriptive analysis", self.report_text)
        self.assertIn("no fuzzy guesses", self.report_text)
        self.assertIn("Unknown artist bucket", self.report_text)
        self.assertIn("Local hour breakdown", self.report_text)
        summary = library.safe_summary_line(self.result)
        self.assertIn("AUDIO PLAY_END rows=15", summary)
        self.assertIn("comparable_ms=90005300", summary)
        self.assertNotIn("Artist A", summary)
        self.assertNotIn("Alpha Song", summary)


class HelperFunctionTest(unittest.TestCase):
    def test_normalize_text(self):
        self.assertEqual(library.normalize_text(None), "")
        self.assertEqual(library.normalize_text("  Alpha\t Song \n"), "alpha song")
        self.assertEqual(library.normalize_text("Ａlpha"), "ａlpha")
        self.assertNotEqual(library.normalize_text("Song (Remix)"), library.normalize_text("Song"))

    def test_parse_duration_categories(self):
        self.assertEqual(library.parse_duration_ms("1000"), (1000, "positive_integer"))
        self.assertEqual(library.parse_duration_ms(" 1000.0 "), (1000, "positive_integer"))
        self.assertEqual(library.parse_duration_ms("0"), (None, "zero"))
        self.assertEqual(library.parse_duration_ms("-1"), (None, "negative"))
        self.assertEqual(library.parse_duration_ms("1.5"), (None, "non_integer"))
        self.assertEqual(library.parse_duration_ms("abc"), (None, "non_numeric"))
        self.assertEqual(library.parse_duration_ms("NaN"), (None, "non_finite"))
        self.assertEqual(library.parse_duration_ms("Infinity"), (None, "non_finite"))
        self.assertEqual(library.parse_duration_ms(""), (None, "blank"))

    def test_membership_classification(self):
        self.assertEqual(library.classify_membership_flag(True), "playlist_only")
        self.assertEqual(library.classify_membership_flag("true"), "playlist_only")
        self.assertEqual(library.classify_membership_flag(False), "saved")
        self.assertEqual(library.classify_membership_flag("False"), "saved")
        self.assertEqual(library.classify_membership_flag(None), "unknown_membership")
        self.assertEqual(library.classify_membership_flag(""), "unknown_membership")
        self.assertEqual(library.classify_membership_flag("other"), "unknown_membership")

    def test_local_time_and_daypart(self):
        local = library.local_from_event("2024-01-01T23:30:00Z", "3600")
        self.assertEqual(local, library.dt.datetime(2024, 1, 2, 0, 30))
        self.assertEqual(library.daypart_key_for_hour(local.hour), "night_00_05")
        self.assertIsNone(library.local_from_event("not-a-date", "0"))
        self.assertIsNone(library.local_from_event("2024-01-01T00:00:00Z", "bad"))


if __name__ == "__main__":
    unittest.main()
