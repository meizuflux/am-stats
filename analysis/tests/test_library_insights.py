#!/usr/bin/env python3

from __future__ import annotations

import contextlib
import csv
import datetime as dt
import io
import json
import stat
import tempfile
import unittest
import zipfile
from pathlib import Path

import sys
_ANALYSIS_DIR = Path(__file__).resolve().parent.parent
if str(_ANALYSIS_DIR) not in sys.path:
    sys.path.insert(0, str(_ANALYSIS_DIR))

from amstats.reports import library_extended, library_insights


def write_json_zip(path: Path, payload) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr(path.name[: -len(".zip")], json.dumps(payload))


def write_csv(path: Path, rows: list[dict], fieldnames: list[str] | None = None) -> None:
    names = fieldnames or (list(rows[0].keys()) if rows else [])
    with open(path, "w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=names)
        writer.writeheader()
        writer.writerows(rows)


def write_play_activity(path: Path, rows: list[dict]) -> None:
    fieldnames = [
        "Event Type",
        "Media Type",
        "Event Start Timestamp",
        "UTC Offset In Seconds",
        "Play Duration Milliseconds",
        "Song Name",
        "Album Name",
    ]
    with open(path, "w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames)
        writer.writeheader()
        for row in rows:
            writer.writerow({name: row.get(name, "") for name in fieldnames})


def play_row(song, album, duration, timestamp="2024-02-01T10:00:00Z", offset="0",
             event="PLAY_END", media="AUDIO"):
    return {
        "Event Type": event,
        "Media Type": media,
        "Event Start Timestamp": timestamp,
        "UTC Offset In Seconds": offset,
        "Play Duration Milliseconds": duration,
        "Song Name": song,
        "Album Name": album,
    }


def build_fixture(root: Path, *, include_playlists=True) -> Path:
    activity = root / "nested" / "Apple Music Activity"
    activity.mkdir(parents=True)

    tracks = [
        {
            "Content Type": "Song",
            "Track Identifier": 987654321,
            "Title": "SecretTitleXYZ",
            "Album": "Album One",
            "Artist": "SecretArtistXYZ",
            "Date Added To Library": "2023-12-31T23:30:00Z",
            "Playlist Only Track": True,
            "Apple Music Track Identifier": 9001,
            "Purchased Track Identifier": None,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 102,
            "Title": "Beta Tune",
            "Album": "Album One",
            "Artist": "Artist B",
            "Date Added To Library": "2024-01-15T10:00:00Z",
            "Playlist Only Track": False,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 103,
            "Title": "Twin",
            "Album": "Shared",
            "Artist": "Artist C",
            "Date Added To Library": 1704067200000,
            "Playlist Only Track": None,
        },
        {
            "Content Type": "Song",
            "Track Identifier": 104,
            "Title": "Twin",
            "Album": "Shared",
            "Artist": "Artist D",
            "Date Added To Library": "",
            "Playlist Only Track": None,
        },
    ]
    write_json_zip(activity / library_insights.library.TRACKS_ZIP, tracks)

    albums = [
        {"Album ID": "a1", "Date Created In Library": "2024-02-10T00:00:00Z"},
        {"Album ID": "a2", "Date Created In Library": "2023-06-01T00:00:00Z"},
    ]
    write_json_zip(activity / library_insights.ALBUMS_ZIP, albums)

    artists = [
        {"Artist Identifier": "r1", "Date Created In Library": "2024-02-10T00:00:00Z"},
        {"Artist Identifier": "r2", "Date Created In Library": "2022-01-01T00:00:00Z"},
    ]
    write_json_zip(activity / library_insights.ARTISTS_ZIP, artists)

    if include_playlists:
        playlists = [
            {
                "Container Identifier": 1,
                "Title": "Rock Mix",
                "Container Type": "Playlist",
                "Playlist Item Identifiers": [987654321, 102, 987654321, 999],
                "Added Date": "2024-01-10T00:00:00Z",
                "Favorite Status - Playlist": True,
                "Last Played Date": "2024-05-01T00:00:00Z",
                "Playlist Is Shared": True,
            },
            {
                "Container Identifier": 2,
                "Title": "Chill",
                "Container Type": "Smart Playlist",
                "Playlist Item Identifiers": [102],
                "Added Date": "2024-03-05T00:00:00Z",
                "Favorite Status - Playlist": "true",
                "Playlist Is Shared": "false",
            },
            {
                "Container Identifier": 3,
                "Title": "Empty Folder",
                "Container Type": "Folder",
                "Playlist Item Identifiers": None,
                "Added Date": "2023-01-01T00:00:00Z",
            },
        ]
        write_json_zip(activity / library_insights.library.PLAYLISTS_ZIP, playlists)
    else:
        write_json_zip(activity / library_insights.library.PLAYLISTS_ZIP, [])

    imports = [
        {"Track ID": "i1", "Track Name": "SecretTitleXYZ"},
        {"Track ID": "i2", "Track Name": "Other"},
    ]
    write_json_zip(activity / library_insights.IMPORT_TRACKS_ZIP, imports)
    write_json_zip(activity / library_insights.IMPORT_PLAYLISTS_ZIP, [{"Playlist Name": "Imp"}])

    activity_rows = [
        {"Transaction Type": "addItems", "Transaction Date": "2023-05-01T00:00:00Z",
         "Tracks": [{"Track Identifier": 1}, {"Track Identifier": 2}]},
        {"Transaction Type": "deleteItems", "Transaction Date": "2024-04-05T00:00:00Z",
         "Track Identifiers": [1]},
        {"Transaction Type": "addContainer", "Transaction Date": "2024-04-05T00:00:00Z",
         "Playlist": {"Container Identifier": 10}},
        {"Transaction Type": "addContainers", "Transaction Date": "2023-05-02T00:00:00Z",
         "Playlists": [{}, {}, {}]},
        {"Transaction Type": "subscribeToPlaylist", "Transaction Date": "2024-02-02T00:00:00Z"},
        {"Transaction Type": "deleteContainer", "Transaction Date": "2023-05-03T00:00:00Z"},
        {"Transaction Type": "updateItems", "Transaction Date": "2024-04-05T00:00:00Z",
         "Tracks": [{"Track Identifier": 1}, {"Track Identifier": 2}, {"Track Identifier": 3}]},
        {"Transaction Type": "updateContainer", "Transaction Date": ""},
    ]
    write_json_zip(activity / library_insights.ACTIVITY_ZIP, activity_rows)

    favorites = [
        {"Favorite Type": "Song", "Item Reference": "1", "Last Modified": "2024-01-02T03:04:05Z", "Preference": "LIKE"},
        {"Favorite Type": "Song", "Item Reference": "2", "Last Modified": "2023-12-31T23:59:59.123Z", "Preference": "LIKE"},
        {"Favorite Type": "Album", "Item Reference": "3", "Last Modified": "2024-01-02T00:00:00Z", "Preference": "DISLIKE"},
        {"Favorite Type": "Playlist", "Item Reference": "4", "Last Modified": "not-a-date", "Preference": "LIKE"},
        {"Favorite Type": "Unknown", "Item Reference": "5", "Last Modified": "", "Preference": "NEUTRAL"},
    ]
    write_csv(activity / library_insights.FAVORITES_CSV, favorites)

    play_rows = [
        play_row("SecretTitleXYZ", "Album One", 100000, "2024-02-01T10:00:00Z", "0"),
        play_row("Beta Tune", "Album One", 50000, "2024-03-01T10:00:00Z", "0"),
        play_row("Twin", "Shared", 30000, "2024-02-02T10:00:00Z", "0"),
        play_row("Not There", "Nope", 20000, "2024-02-03T10:00:00Z", "0"),
        play_row("SecretTitleXYZ", "Album One", 0, "2024-02-04T10:00:00Z", "0"),
        play_row("SecretTitleXYZ", "Album One", 10000, "bad-timestamp", "0"),
        play_row("SecretTitleXYZ", "Album One", 10000, "2024-02-05T10:00:00Z", "0", media="VIDEO"),
        play_row("SecretTitleXYZ", "Album One", 10000, "2024-02-06T10:00:00Z", "0", event="PLAY_START"),
    ]
    write_play_activity(activity / library_insights.PLAY_ACTIVITY_CSV, play_rows)
    return activity


REQUIRED_SECTIONS = {
    "schemaVersion": int,
    "throughDate": (str, type(None)),
    "summary": dict,
    "additions": dict,
    "playlists": dict,
    "favorites": dict,
    "activity": dict,
    "listening": dict,
    "limitations": list,
}


class PlaylistTimelineTests(unittest.TestCase):
    def test_sparse_activity_and_unknown_initial_size(self):
        # Same display name, 26th playlist, and mixed timestamps in reverse order.
        playlists = [{"Container Identifier": str(i), "Title": "Mix",
                      "Added Date": "2020-01-01", "Playlist Item Identifiers": ["a", "b"]}
                     for i in range(1, 28)]
        def append(date):
            return {"Transaction Type": "appendContainerItems", "Transaction Date": date,
                    "Playlist Identifier": "27", "Playlist Item Identifiers Appended": ["c"]}
        rows = [
            append("2024-03-01T00:30:00Z"),
            {"Transaction Type": "updateContainer", "Transaction Date": "2024-03-01T01:00:00+01:00",
             "Playlist": {"Container Identifier": "27", "Playlist Item Identifiers": ["a", "b"]}},
            append("2024-01-02"),
            append("2024-07-01"),
        ]
        result = library_extended._build_playlist_ecosystem(
            playlists, rows, library_insights.parse_datetime, None)
        curves = {p["id"]: p for p in result["growth"]["playlists"]}
        self.assertEqual(len(curves), 27)
        self.assertEqual(curves["1"]["monthlyPoints"], [])
        self.assertEqual(curves["27"]["monthlyPoints"], [
            {"month": "2024-01", "count": 1, "edits": 1, "delta": 1, "hasSnapshot": False},
            {"month": "2024-03", "count": 3, "edits": 2, "delta": 0, "hasSnapshot": True},
            {"month": "2024-07", "count": 4, "edits": 1, "delta": 1, "hasSnapshot": True},
        ])

    def test_extended_playlist_shared_missing_ids_and_dynamic_years(self):
        playlists = [
            {
                "Container Identifier": "",
                "Title": "Shared One",
                "Playlist Is Shared": True,
                "Playlist Items Modified Date": "2027-02-01",
                "Playlist Item Identifiers": ["t1"],
            },
            {
                "Container Identifier": "",
                "Title": "Unshared Two",
                "Playlist Is Shared": False,
                "Shared Status": True,  # ignored legacy/wrong key
                "Playlist Items Modified Date": "2025-06-01",
                "Playlist Item Identifiers": ["t2"],
            },
        ]
        result = library_extended._build_playlist_ecosystem(
            playlists, [], library_insights.parse_datetime, dt.date(2027, 3, 1)
        )
        by_title = {p["title"]: p for p in result["growth"]["playlists"]}
        self.assertEqual(len(by_title), 2)
        self.assertTrue(by_title["Shared One"]["isShared"])
        self.assertTrue(by_title["Shared One"]["isActive2026"])
        self.assertFalse(by_title["Unshared Two"]["isShared"])
        self.assertFalse(by_title["Unshared Two"]["isActive2026"])
        self.assertEqual(result["freshness"]["modifiedIn2026"], 1)
        self.assertEqual(result["freshness"]["dormantBefore2025"], 1)

    def test_extended_engagement_conservation_ascii_digits_and_local_date(self):
        tracks = [
            {"Title": "Dup", "Album": "Alb", "Genre": "Rock", "Track Duration": 1000},
            {"Title": "Dup", "Album": "Alb", "Genre": "Rock", "Track Duration": 1000},
            {"Title": "Dup", "Album": "Alb", "Genre": "Rock", "Track Duration": 1000},
            {"Title": "Solo", "Album": "Alb", "Genre": "Pop", "Track Duration": 1000},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            csv_path = Path(tmp) / "activity.csv"
            with csv_path.open("w", encoding="utf-8", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow([
                    "Event Type", "Media Type", "Play Duration Milliseconds",
                    "Song Name", "Album Name", "Event Start Timestamp", "UTC Offset In Seconds",
                ])
                # 100 ms matching 3 duplicate rows must conserve all 100 ms without inflating playedTracks.
                writer.writerow(["PLAY_END", "AUDIO", "100", "Dup", "Alb", "2024-01-02T01:00:00Z", "-18000"])
                # Non-ASCII digit must be skipped without crashing.
                writer.writerow(["PLAY_END", "AUDIO", "²", "Solo", "Alb", "2024-01-02T01:00:00Z", "0"])
                # Local date 2024-01-01 (UTC 2024-01-02T01:00Z - 5h) is 180 days before 2024-06-29.
                writer.writerow(["PLAY_END", "AUDIO", "50", "Solo", "Alb", "2024-01-02T01:00:00Z", "-18000"])
            eng, genre_ms = library_extended._build_play_activity_engagement(
                csv_path, tracks, dt.date(2024, 6, 29)
            )
        self.assertEqual(eng["totalMatchedListenMs"], 150)
        self.assertEqual(eng["playedTracks"], 1)
        self.assertEqual(eng["playedNotTouched180Days"], 1)
        self.assertEqual(genre_ms["Rock"], 100)
        self.assertEqual(genre_ms["Pop"], 50)

    def test_extended_tx_deltas_track_year_and_unhashable_json(self):
        tracks = [
            {
                "Title": "Old", "Album": "A", "Genre": ["ListGenre"],
                "Track Year": "1899", "Date Added To Library": "2024-01-01",
            },
            {
                "Title": "New", "Album": "B", "Genre": "Pop",
                "Track Year": "2024", "Date Added To Library": "2024-01-01",
            },
        ]
        activity_rows = [
            {
                "Transaction Type": "addItems", "Transaction Date": "2024-01-01",
                "Tracks": [{"a": 1}], "Track Identifiers": ["1", "2"],
                "UserAgent": ["unhashable"],
            },
            {
                "Transaction Type": "deleteItems", "Transaction Date": "2024-01-01",
                "Track Identifiers": ["1"], "Tracks": [{"b": 2}, {"c": 3}],
                "UserAgent": {"bad": True},
            },
            {
                "Transaction Type": "addItems", "Transaction Date": "2024-01-01",
                "Tracks": "not-a-list",
            },
            {
                "Transaction Type": "deleteItems", "Transaction Date": "2024-01-01",
            },
        ]
        with tempfile.TemporaryDirectory() as tmp:
            ext = library_extended.build_extended_insights(
                tracks=tracks, playlists=[], activity_rows=activity_rows,
                favorites_section={}, play_activity_path=Path(tmp) / "missing.csv",
                parse_dt=library_insights.parse_datetime, through_date_str="2024-06-01",
            )
        jan = ext["growth"]["cumulativeByMonth"][0]
        self.assertEqual(jan["txAdded"], 3)
        self.assertEqual(jan["purged"], 3)
        years = {item["year"] for item in ext["composition"]["releaseYears"]}
        self.assertEqual(years, {"1899", "2024"})


class DateParsingTests(unittest.TestCase):
    def test_variants(self):
        parse = library_insights.parse_datetime
        expected = "2024-01-15T10:20:30Z"
        for raw in (
            "2024-01-15T10:20:30Z",
            "2024-01-15T10:20:30z",
            "2024-01-15T10:20:30+00:00",
            "2024-01-15T05:20:30-05:00",
            "2024-01-15 10:20:30",
            "2024-01-15 10:20:30 +0000",
            "2024-01-15",
            "2024/01/15",
            "20240115",
            1705314030,
            "1705314030",
            1705314030000,
            "1705314030000",
            1705314030000000,
            "2024-01-15T10:20:30.000Z",
        ):
            with self.subTest(raw=raw):
                parsed = parse(raw)
                self.assertIsNotNone(parsed)
                self.assertEqual(parsed.year, 2024)
                self.assertEqual(parsed.month, 1)
                self.assertIsNotNone(parsed.tzinfo)
        self.assertEqual(library_insights.iso_utc(parse("2024-01-15T10:20:30Z")), expected)

    def test_invalid_values(self):
        parse = library_insights.parse_datetime
        for raw in (None, "", "  ", True, False, "not-a-date", "2024-13-99", [], {}):
            self.assertIsNone(parse(raw), raw)

    def test_bool_normalization(self):
        nb = library_insights.normalize_bool
        for truthy in (True, "true", " TRUE ", "1", "yes", 1):
            self.assertTrue(nb(truthy))
        for falsy in (False, None, "", "false", "0", "no", 0, [], {}):
            self.assertFalse(nb(falsy))

    def test_local_event_start_semantics(self):
        parse = library_insights._parse_local_event_start
        self.assertEqual(
            parse("2024-01-01T02:00:00.000Z", "-14400").isoformat(),
            "2023-12-31T22:00:00",
        )
        self.assertEqual(
            parse("2024-01-01T00:00:00-05:00", "-18000").isoformat(),
            "2024-01-01T00:00:00",
        )
        for timestamp, offset in (
            ("2024-01-01T00:00:00", "0"),
            ("bad-timestamp", "0"),
            ("2024-01-01T00:00:00Z", ""),
            ("2024-01-01T00:00:00Z", "1.5"),
            ("2024-01-01T00:00:00Z", "50401"),
        ):
            with self.subTest(timestamp=timestamp, offset=offset):
                self.assertIsNone(parse(timestamp, offset))


class MissingAndMalformedTests(unittest.TestCase):
    def test_empty_directory_graceful(self):
        with tempfile.TemporaryDirectory() as tmp:
            payload = library_insights.build_insights(tmp)
            self.assertEqual(payload["schemaVersion"], 1)
            self.assertIsNone(payload["throughDate"])
            self.assertEqual(payload["summary"]["tracks"], 0)
            self.assertEqual(payload["summary"]["albums"], 0)
            self.assertEqual(payload["summary"]["artists"], 0)
            self.assertEqual(payload["summary"]["playlists"], 0)
            self.assertEqual(payload["summary"]["importedTracks"], 0)
            self.assertEqual(payload["summary"]["favorites"], 0)
            self.assertEqual(payload["additions"]["tracksByYear"], [])
            self.assertEqual(payload["additions"]["playlistsByYear"], [])
            self.assertEqual(payload["additions"]["playlistsByMonth"], [])
            self.assertIsNone(payload["additions"]["earliestTrackAdded"])
            self.assertIsNone(payload["additions"]["latestAlbumAdded"])
            self.assertEqual(payload["playlists"]["total"], 0)
            self.assertEqual(payload["playlists"]["averageItems"], 0.0)
            self.assertEqual(payload["playlists"]["largest"], [])
            self.assertEqual(payload["favorites"]["total"], 0)
            self.assertEqual(payload["favorites"]["byYear"], [])
            self.assertEqual(payload["favorites"]["byMonth"], [])
            self.assertEqual(payload["activity"]["byYear"], [])
            self.assertEqual(payload["activity"]["byMonth"], [])
            for key in ("addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"):
                self.assertEqual(payload["activity"][key], 0, key)
            self.assertIsNone(payload["activity"]["firstDate"])
            self.assertEqual(payload["listening"]["includedMs"], 0)
            self.assertEqual(payload["listening"]["inLibraryShare"], 0.0)
            self.assertEqual(payload["listening"]["topArtists"], [])
            self.assertTrue(payload["limitations"])

    def test_unreadable_zip_and_csv(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "Apple Music Activity"
            activity.mkdir()
            (activity / library_insights.library.TRACKS_ZIP).write_text("not a zip", encoding="utf-8")
            (activity / library_insights.library.PLAYLISTS_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.ALBUMS_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.ARTISTS_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.IMPORT_TRACKS_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.IMPORT_PLAYLISTS_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.ACTIVITY_ZIP).write_text("bad", encoding="utf-8")
            (activity / library_insights.FAVORITES_CSV).write_bytes(b"\xff\xfe\x00")
            (activity / library_insights.PLAY_ACTIVITY_CSV).write_text(
                "Event Type,Media Type\nPLAY_END,AUDIO\n", encoding="utf-8"
            )
            payload = library_insights.build_insights(root)
            self.assertEqual(payload["summary"]["tracks"], 0)
            self.assertEqual(payload["listening"]["includedMs"], 0)
            self.assertGreaterEqual(len(payload["limitations"]), 7)

    def test_missing_playlists_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity = build_fixture(Path(tmp), include_playlists=False)
            (activity / library_insights.library.PLAYLISTS_ZIP).unlink()
            payload = library_insights.build_insights(tmp)
            self.assertEqual(payload["summary"]["playlists"], 0)
            self.assertEqual(payload["summary"]["tracksInNoPlaylist"], 4)
            self.assertTrue(any("Playlists" in item for item in payload["limitations"]))
            self.assertEqual(payload["additions"]["playlistsByYear"], [])
            self.assertEqual(payload["additions"]["playlistsByMonth"], [])

    def test_malformed_playlist_dates_are_omitted_with_limitation(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity = build_fixture(Path(tmp))
            playlists = [
                {"Container Identifier": 1, "Title": "Dated", "Container Type": "Playlist",
                 "Added Date": "2024-02-01T00:00:00Z"},
                {"Container Identifier": 2, "Title": "Bad", "Container Type": "Playlist",
                 "Added Date": "not-a-date"},
                {"Container Identifier": 3, "Title": "Blank", "Container Type": "Folder",
                 "Added Date": ""},
                {"Container Identifier": 4, "Title": "Missing", "Container Type": "Playlist"},
            ]
            write_json_zip(activity / library_insights.library.PLAYLISTS_ZIP, playlists)
            payload = library_insights.build_insights(tmp)
            self.assertEqual(payload["summary"]["playlists"], 4)
            self.assertEqual(payload["additions"]["playlistsByYear"], [{"year": "2024", "count": 1}])
            self.assertEqual(payload["additions"]["playlistsByMonth"], [{"month": "2024-02", "count": 1}])
            self.assertTrue(any(
                "Playlists:" in item and "omitted from additions timelines" in item
                for item in payload["limitations"]
            ))

    def test_missing_favorites_and_activity_files_degrade_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            activity = build_fixture(Path(tmp))
            (activity / library_insights.FAVORITES_CSV).unlink()
            (activity / library_insights.ACTIVITY_ZIP).unlink()
            payload = library_insights.build_insights(tmp)
            self.assertEqual(payload["favorites"]["byMonth"], [])
            self.assertEqual(payload["favorites"]["byYear"], [])
            self.assertEqual(payload["activity"]["byMonth"], [])
            self.assertEqual(payload["activity"]["byYear"], [])
            self.assertEqual(payload["activity"]["addedTracks"], 0)
            self.assertTrue(any("Favorites CSV file is missing" in item for item in payload["limitations"]))
            self.assertTrue(any("Library Activity archive file is missing" in item for item in payload["limitations"]))


class FixtureContractTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.activity = build_fixture(self.root)
        self.payload = library_insights.build_insights(self.root)

    def tearDown(self):
        self.tmp.cleanup()

    def test_schema_contract_types(self):
        payload = self.payload
        for key, expected_type in REQUIRED_SECTIONS.items():
            self.assertIn(key, payload)
            self.assertIsInstance(payload[key], expected_type, key)
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["throughDate"], "2024-04-05")

        summary_keys = {
            "tracks": 4, "albums": 2, "artists": 2, "playlists": 3,
            "importedTracks": 2, "favoritePlaylists": 2, "favorites": 5,
            "tracksInPlaylists": 2, "tracksInNoPlaylist": 2,
            "playlistOnlyTracks": 1, "playlistItemReferences": 5,
            "playlistsWithItems": 2,
        }
        for key, value in summary_keys.items():
            self.assertEqual(payload["summary"][key], value, key)
            self.assertIsInstance(payload["summary"][key], int)

        additions = payload["additions"]
        for key in (
            "tracksByYear", "tracksByMonth", "albumsByYear", "albumsByMonth",
            "artistsByYear", "playlistsByYear", "playlistsByMonth",
        ):
            self.assertIsInstance(additions[key], list)
        self.assertEqual(additions["tracksByYear"], [{"year": "2023", "count": 1}, {"year": "2024", "count": 2}])
        self.assertEqual(additions["tracksByMonth"], [{"month": "2023-12", "count": 1}, {"month": "2024-01", "count": 2}])
        self.assertEqual(additions["albumsByYear"], [{"year": "2023", "count": 1}, {"year": "2024", "count": 1}])
        self.assertEqual(additions["playlistsByYear"], [{"year": "2023", "count": 1}, {"year": "2024", "count": 2}])
        self.assertEqual(additions["playlistsByMonth"], [
            {"month": "2023-01", "count": 1},
            {"month": "2024-01", "count": 1},
            {"month": "2024-03", "count": 1},
        ])
        self.assertEqual(additions["artistsByYear"], [{"year": "2022", "count": 1}, {"year": "2024", "count": 1}])
        self.assertEqual(additions["earliestTrackAdded"], "2023-12-31T23:30:00Z")
        self.assertEqual(additions["latestTrackAdded"], "2024-01-15T10:00:00Z")
        self.assertEqual(additions["earliestAlbumAdded"], "2023-06-01T00:00:00Z")
        self.assertEqual(additions["latestAlbumAdded"], "2024-02-10T00:00:00Z")

        playlists = payload["playlists"]
        self.assertEqual(playlists["total"], 3)
        self.assertEqual(playlists["withItems"], 2)
        self.assertEqual(playlists["totalItems"], 5)
        self.assertEqual(playlists["averageItems"], round(5 / 3, 4))
        self.assertEqual(
            playlists["byType"],
            [{"type": "Folder", "count": 1}, {"type": "Playlist", "count": 1}, {"type": "Smart Playlist", "count": 1}],
        )
        self.assertEqual(playlists["largest"][0], {
            "title": "Rock Mix", "trackCount": 4, "addedDate": "2024-01-10T00:00:00Z",
            "lastPlayedDate": "2024-05-01T00:00:00Z", "isFavorite": True, "isShared": True,
        })
        self.assertEqual([item["title"] for item in playlists["largest"]], ["Rock Mix", "Chill", "Empty Folder"])
        self.assertEqual([item["title"] for item in playlists["recentlyAdded"]], ["Chill", "Rock Mix", "Empty Folder"])
        self.assertEqual(playlists["recentlyAdded"][0]["trackCount"], 1)

        favorites = payload["favorites"]
        self.assertEqual(favorites["total"], 5)
        self.assertEqual(favorites["byType"], [
            {"type": "Song", "count": 2}, {"type": "Album", "count": 1},
            {"type": "Playlist", "count": 1}, {"type": "Unknown", "count": 1},
        ])
        self.assertEqual(favorites["byYear"], [{"year": "2023", "count": 1}, {"year": "2024", "count": 2}])
        self.assertEqual(favorites["byMonth"], [
            {"month": "2023-12", "count": 1},
            {"month": "2024-01", "count": 2},
        ])
        self.assertTrue(any("byYear and byMonth" in item for item in payload["limitations"]))

        activity = payload["activity"]
        self.assertEqual(activity["firstDate"], "2023-05-01")
        self.assertEqual(activity["lastDate"], "2024-04-05")
        self.assertEqual(len(activity["byYear"]), 2)
        by_year = {row["year"]: row for row in activity["byYear"]}
        self.assertEqual(by_year["2023"], {
            "year": "2023", "activityEvents": 3, "addedTracks": 2,
            "removedTracks": 0, "addedPlaylists": 3, "removedPlaylists": 1,
        })
        self.assertEqual(by_year["2024"], {
            "year": "2024", "activityEvents": 4, "addedTracks": 0,
            "removedTracks": 1, "addedPlaylists": 2, "removedPlaylists": 0,
        })
        self.assertEqual(activity["byMonth"], [
            {"month": "2023-05", "activityEvents": 3, "addedTracks": 2,
             "removedTracks": 0, "addedPlaylists": 3, "removedPlaylists": 1},
            {"month": "2024-02", "activityEvents": 1, "addedTracks": 0,
             "removedTracks": 0, "addedPlaylists": 1, "removedPlaylists": 0},
            {"month": "2024-04", "activityEvents": 3, "addedTracks": 0,
             "removedTracks": 1, "addedPlaylists": 1, "removedPlaylists": 0},
        ])
        self.assertEqual(activity["addedTracks"], 2)
        self.assertEqual(activity["removedTracks"], 1)
        self.assertEqual(activity["addedPlaylists"], 5)
        self.assertEqual(activity["removedPlaylists"], 1)
        self.assertEqual(sum(row["activityEvents"] for row in activity["byYear"]), 7)
        self.assertEqual(sum(row["activityEvents"] for row in activity["byMonth"]), 7)
        self.assertEqual(sum(t["count"] for t in activity["transactionTypes"]), 8)
        self.assertTrue(all(isinstance(t["type"], str) and isinstance(t["count"], int) for t in activity["transactionTypes"]))

        listening = payload["listening"]
        self.assertEqual(listening["inLibraryMs"], 150000)
        self.assertEqual(listening["notInLibraryMs"], 50000)
        self.assertEqual(listening["includedMs"], 200000)
        self.assertEqual(listening["ambiguousMs"], 30000)
        self.assertEqual(listening["unmatchedMs"], 20000)
        self.assertEqual(listening["inLibraryMs"] + listening["notInLibraryMs"], listening["includedMs"])
        self.assertEqual(listening["inLibraryShare"], 0.75)
        self.assertEqual(listening["libraryTracksPlayed"], 2)
        self.assertEqual(listening["libraryTracksUnplayed"], 2)
        self.assertEqual(listening["topArtists"], [
            {"name": "SecretArtistXYZ", "listenedMs": 100000},
            {"name": "Artist B", "listenedMs": 50000},
        ])
        self.assertIsInstance(payload["limitations"], list)
        self.assertTrue(all(isinstance(item, str) for item in payload["limitations"]))

    def test_series_conservation_and_order(self):
        additions = self.payload["additions"]
        for base in ("tracks", "albums", "playlists"):
            years = {row["year"]: row["count"] for row in additions[f"{base}ByYear"]}
            months = {row["month"]: row["count"] for row in additions[f"{base}ByMonth"]}
            self.assertEqual(list(years), sorted(years))
            self.assertEqual(list(months), sorted(months))
            self.assertEqual(sum(years.values()), sum(months.values()), base)
            for month, count in months.items():
                self.assertEqual(years.get(month[:4], 0) >= count, True, month)
            self.assertEqual(
                sum(months.values()),
                sum(row["count"] for row in additions[f"{base}ByMonth"]),
            )
        favorites = self.payload["favorites"]
        self.assertEqual(
            sum(row["count"] for row in favorites["byYear"]),
            sum(row["count"] for row in favorites["byMonth"]),
        )
        activity = self.payload["activity"]
        for field in ("activityEvents", "addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"):
            self.assertEqual(
                sum(row[field] for row in activity["byYear"]),
                sum(row[field] for row in activity["byMonth"]),
                field,
            )
        for field in ("addedTracks", "removedTracks", "addedPlaylists", "removedPlaylists"):
            self.assertEqual(
                sum(row[field] for row in activity["byYear"]),
                activity[field],
                field,
            )

    def test_playlist_weights_adjust_share_not_ambiguous(self):
        listening = self.payload["listening"]
        self.assertEqual(listening["libraryMatchingRows"], 2)
        self.assertEqual(listening["ambiguousRows"], 1)
        self.assertEqual(listening["unmatchedRows"], 1)
        self.assertEqual(listening["includedRows"], 4)
        self.assertEqual(listening["includedMs"], 200000)
        self.assertEqual(
            listening["notInLibraryMs"],
            listening["ambiguousMs"] + listening["unmatchedMs"],
        )
        self.assertEqual(
            listening["includedRows"],
            listening["libraryMatchingRows"]
            + listening["ambiguousRows"]
            + listening["unmatchedRows"],
        )

    def test_container_only_activity_does_not_claim_underivable_track_deltas(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "Apple Music Activity"
            activity.mkdir()
            rows = [
                {"Transaction Type": "addContainer", "Transaction Date": "2024-04-05T00:00:00Z",
                 "Playlist": {"Container Identifier": 10}},
                {"Transaction Type": "subscribeToPlaylist", "Transaction Date": "2024-05-02T00:00:00Z"},
            ]
            write_json_zip(activity / library_insights.ACTIVITY_ZIP, rows)
            payload = library_insights.build_insights(root)
            self.assertEqual(payload["activity"]["addedTracks"], 0)
            self.assertEqual(payload["activity"]["removedTracks"], 0)
            self.assertEqual(payload["activity"]["addedPlaylists"], 2)
            self.assertFalse(
                any("not derivable" in item for item in payload["limitations"])
            )

    def test_unrecognized_activity_type_reports_underivable_track_deltas(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "Apple Music Activity"
            activity.mkdir()
            rows = [
                {"Transaction Type": "unexpectedTransaction", "Transaction Date": "2024-04-05T00:00:00Z"},
            ]
            write_json_zip(activity / library_insights.ACTIVITY_ZIP, rows)
            payload = library_insights.build_insights(root)
            self.assertTrue(
                any("not derivable" in item for item in payload["limitations"])
            )

    def test_determinism(self):
        first = library_insights.build_insights(self.root)
        second = library_insights.build_insights(self.root)
        self.assertEqual(first, second)
        self.assertEqual(
            json.dumps(first, ensure_ascii=False, sort_keys=True),
            json.dumps(second, ensure_ascii=False, sort_keys=True),
        )

    def test_top_artists_cap(self):
        payload = library_insights.build_insights(self.root, top_artists=1)
        self.assertEqual(len(payload["listening"]["topArtists"]), 1)
        self.assertEqual(payload["listening"]["topArtists"][0]["listenedMs"], 100000)

    def test_private_atomic_cli_output_and_stdout_privacy(self):
        output = self.root / "local" / "library_insights.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = library_insights.main(["--input", str(self.root), "--output", str(output)])
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        printed = stdout.getvalue()
        self.assertIn("schemaVersion 1", printed)
        self.assertIn("inLibraryShare=0.75", printed)
        self.assertIn("Timelines: playlistYears=2 playlistMonths=3 favoriteYears=2 favoriteMonths=2 activityYears=2 activityMonths=3", printed)
        self.assertIn("Activity: events=7 addedTracks=2 removedTracks=1 addedPlaylists=5 removedPlaylists=1", printed)
        for private in ("SecretTitleXYZ", "SecretArtistXYZ", "Rock Mix", "987654321", "Album One"):
            self.assertNotIn(private, printed)
        self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o600)
        data = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(data, self.payload)
        leftover = [path.name for path in output.parent.iterdir() if path.name != output.name]
        self.assertEqual(leftover, [])

    def test_write_json_atomic_hardens_output_and_refuses_symlink(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            output = root / "private" / "nested" / "out.json"
            library_insights.write_json_atomic(output, {"name": "Årtist"})
            self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(output.parent.stat().st_mode), 0o700)
            self.assertEqual(
                output.read_text(encoding="utf-8"),
                '{\n  "name": "Årtist"\n}\n',
            )
            target = root / "target.json"
            target.write_text("original", encoding="utf-8")
            link = root / "link.json"
            link.symlink_to(target)
            with self.assertRaises(OSError):
                library_insights.write_json_atomic(link, {"name": "changed"})
            self.assertTrue(link.is_symlink())
            self.assertEqual(target.read_text(encoding="utf-8"), "original")

    def test_top_by_play_time_deduplicates_excludes_folders_and_picks_cover(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "Apple Music Activity"
            activity.mkdir()
            tracks = [
                {
                    "Track Identifier": 1,
                    "Apple Music Track Identifier": 1001,
                    "Title": "Alpha",
                    "Album": "A1",
                    "Artist": "Artist One",
                },
                {
                    "Track Identifier": 2,
                    "Apple Music Track Identifier": 1002,
                    "Title": "Alpha",
                    "Album": "A1",
                    "Artist": "Artist One",
                },
                {
                    "Track Identifier": 3,
                    "Apple Music Track Identifier": 1003,
                    "Title": "Beta",
                    "Album": "B1",
                    "Artist": "Artist Two",
                },
                {
                    "Track Identifier": 4,
                    "Apple Music Track Identifier": 1004,
                    "Title": "Gamma",
                    "Album": "C1",
                    "Artist": "Artist Three",
                },
            ]
            playlists = [
                {
                    "Container Identifier": 10,
                    "Title": "Huge Quiet",
                    "Container Type": "Playlist",
                    "Playlist Item Identifiers": [1, 2, 1],
                },
                {
                    "Container Identifier": 11,
                    "Title": "Short Heavy",
                    "Container Type": "Playlist",
                    "Playlist Item Identifiers": [3, 4],
                },
                {
                    "Container Identifier": 12,
                    "Title": "Folder Wrap",
                    "Container Type": "Folder",
                    "Playlist Item Identifiers": [3, 4],
                },
                {
                    "Container Identifier": 13,
                    "Title": "Unplayed",
                    "Container Type": "Playlist",
                    "Playlist Item Identifiers": [4],
                },
            ]
            play_rows = [
                play_row("Alpha", "A1", 120000),
                play_row("Beta", "B1", 300000),
            ]
            write_json_zip(activity / library_insights.library.TRACKS_ZIP, tracks)
            write_json_zip(activity / library_insights.library.PLAYLISTS_ZIP, playlists)
            write_play_activity(activity / library_insights.PLAY_ACTIVITY_CSV, play_rows)

            payload = library_insights.build_insights(root)
            top = payload["playlists"]["topByPlayTime"]
            self.assertEqual([item["title"] for item in top], ["Short Heavy", "Huge Quiet"])
            self.assertEqual(top[0]["listenedMs"], 300000)
            self.assertEqual(top[0]["representativeSongID"], "1003")
            self.assertEqual(top[0]["representativeTitle"], "Beta")
            self.assertEqual(top[0]["representativeArtist"], "Artist Two")
            self.assertEqual(top[1]["listenedMs"], 120000)
            self.assertEqual(top[1]["trackCount"], 3)
            self.assertEqual(top[1]["representativeSongID"], "1001")
            self.assertEqual(
                set(payload["playlists"]["largest"][0].keys()),
                {"title", "trackCount", "addedDate", "lastPlayedDate", "isFavorite", "isShared"},
            )
            self.assertTrue(
                any("playlists.topByPlayTime" in item for item in payload["limitations"])
            )

    def test_play_activity_polars_fast_path_matches_csv_path(self) -> None:
        try:
            import polars  # noqa: F401
        except ImportError:  # pragma: no cover - dependency is part of the project
            self.skipTest("polars unavailable")
        from unittest.mock import patch

        baseline = library_insights.build_insights(self.root)
        with patch.object(library_insights, "POLARS_ACTIVITY_MIN_BYTES", 0):
            fast = library_insights.build_insights(self.root)
        self.assertEqual(fast, baseline)

    def test_preloaded_tracks_and_play_activity_summary_parity(self) -> None:
        import csv as _csv

        baseline = library_insights.build_insights(self.root)
        activity = self.activity
        tracks = library_insights.library.load_json_zip(
            activity / library_insights.library.TRACKS_ZIP
        )
        tracks = [row for row in tracks if isinstance(row, dict)]
        csv_path = activity / library_insights.PLAY_ACTIVITY_CSV
        summary = library_insights.summarize_play_activity(csv_path, tracks)
        with open(csv_path, "r", encoding="utf-8-sig", newline="") as handle:
            loaded_rows = list(_csv.DictReader(handle))
        (activity / library_insights.library.TRACKS_ZIP).unlink()
        csv_path.unlink()

        for kwargs in (
            {"tracks": tracks, "play_activity": summary},
            {"tracks": tracks, "play_activity_summary": summary},
            {"tracks": tracks, "play_activity_rows": loaded_rows},
        ):
            with self.subTest(kwargs=tuple(sorted(kwargs))):
                payload = library_insights.build_insights(self.root, **kwargs)
                self.assertEqual(payload, baseline)

    def test_unicode_decimal_duration_is_included_in_listening(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = build_fixture(root)
            play_rows = [
                play_row("SecretTitleXYZ", "Album One", "１２３", "2024-02-01T10:00:00Z", "0")
            ]
            write_play_activity(activity / library_insights.PLAY_ACTIVITY_CSV, play_rows)
            payload = library_insights.build_insights(root)
            self.assertEqual(payload["listening"]["includedMs"], 123)
            self.assertEqual(payload["listening"]["libraryMatchingRows"], 1)

    def test_cli_missing_input_is_safe(self):
        stderr = io.StringIO()
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = library_insights.main([
                "--input", str(self.root / "does-not-exist"),
                "--output", str(self.root / "out.json"),
            ])
        self.assertEqual(code, 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("does not exist", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
