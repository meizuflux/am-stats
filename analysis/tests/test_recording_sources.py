#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/recording_sources.py (no personal data)."""

from __future__ import annotations

import csv
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.ingestion import recording_sources  # noqa: E402

TRACKS = recording_sources.TRACKS_ZIP
IMPORTS = recording_sources.IMPORT_TRACKS_ZIP
PLAY = recording_sources.PLAY_ACTIVITY_CSV
KEYS = {
    "title",
    "artist",
    "album",
    "genre",
    "duration_ms",
    "isrc",
    "catalog_id",
    "source",
}


def write_zip(path: Path, payload: object, member: str = "data.json") -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr(member, json.dumps(payload))
    return path


def write_play_csv(path: Path, header: list[str], rows: list[list[object]]) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(header)
        writer.writerows(rows)
    return path


PLAY_HEADER = [
    "Item Type",
    "Media Type",
    "Song Name",
    "Album Name",
    "Media Duration In Milliseconds",
]


class RecordingSourcesTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.activity = self.root / "Export" / "Apple Music Activity"
        self.activity.mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def assert_candidate_shape(self, candidates: list[dict[str, object]]) -> None:
        for candidate in candidates:
            self.assertEqual(set(candidate), KEYS)
            for field in ("title", "artist", "album", "genre", "isrc", "catalog_id", "source"):
                self.assertTrue(
                    candidate[field] is None or isinstance(candidate[field], str),
                    (field, type(candidate[field])),
                )
            duration = candidate["duration_ms"]
            self.assertTrue(duration is None or type(duration) is int)
            if candidate["catalog_id"] is not None:
                self.assertTrue(candidate["catalog_id"].isdigit())

    def test_loads_all_three_apple_sources_and_preserves_provenance(self) -> None:
        write_zip(
            self.activity / TRACKS,
            [
                {
                    "Title": "  Synthetic   Track ",
                    "Artist": "Test Artist",
                    "Album": "Test Album",
                    "Genre": "Rock",
                    "Track Duration": 180000,
                    "Apple Music Track Identifier": 111,
                    "Purchased Track Identifier": 111,
                },
                {
                    "Title": "Synthetic Track",
                    "Artist": "Conflicting Library Artist",
                    "Album": "Test Album",
                    "Genre": "Jazz",
                    "Track Duration": 181000,
                    "Apple Music Track Identifier": None,
                    "Purchased Track Identifier": 222,
                },
                {
                    "Title": " ",
                    "Artist": "Ignored",
                    "Album": "Ignored",
                    "Genre": "Ignored",
                    "Track Duration": 1000,
                    "Apple Music Track Identifier": 333,
                    "Purchased Track Identifier": None,
                },
            ],
        )
        write_zip(
            self.activity / IMPORTS,
            [
                {
                    "Track Name": "Imported Song",
                    "Track Artist Name": "Import Artist",
                    "Album Name": "Import Album",
                    "Track Duration": "205000",
                    "ISRC ID": " usabc1234567 ",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Library State": "ADDED",
                    "Matched IDs": ["9876543210"],
                },
                {
                    "Track Name": "Import With Bad ISRC",
                    "Track Artist Name": "Import Artist",
                    "Album Name": "Import Album",
                    "Track Duration": "1",
                    "ISRC ID": "not-an-isrc",
                    "Match State": "NO_MATCHES",
                    "Library State": "NOT_ADDABLE",
                    "Matched IDs": [],
                },
                {
                    "Track Name": "Import Ambiguous Match",
                    "Track Artist Name": "Import Artist",
                    "Album Name": "Import Album",
                    "Track Duration": "x",
                    "ISRC ID": "USABC1234568",
                    "Match State": "MATCHED_BY_SERVICE",
                    "Library State": "ADDED",
                    "Matched IDs": ["1", "2"],
                },
            ],
        )
        write_play_csv(
            self.activity / PLAY,
            PLAY_HEADER,
            [
                ["ITUNES_STORE_CONTENT", "AUDIO", "Historical Song", "Historical Album", "210000"],
                ["ITUNES_STORE_CONTENT", "AUDIO", "Historical Song", "Historical Album", "210000"],
                ["ITUNES_STORE_CONTENT", "AUDIO", "No Duration", "Album", "0"],
                ["ITUNES_STORE_CONTENT", "AUDIO", "Bad Duration", "Album", "1.5"],
                ["ITUNES_STORE_CONTENT", "VIDEO", "Video Song", "Album", "120000"],
                ["INVALID", "AUDIO", "Invalid Song", "Album", "120000"],
                ["STREAM", "AUDIO", "Stream Song", "Album", "120000"],
            ],
        )

        candidates = recording_sources.load_candidates(self.root)
        self.assert_candidate_shape(candidates)
        sources = {candidate["source"] for candidate in candidates}
        self.assertEqual(
            sources,
            {
                recording_sources.SOURCE_LIBRARY_TRACKS,
                recording_sources.SOURCE_IMPORT_TRACKS,
                recording_sources.SOURCE_PLAY_ACTIVITY,
            },
        )
        self.assertEqual(len(candidates), 6)

        by_source = {}
        for candidate in candidates:
            by_source.setdefault(candidate["source"], []).append(candidate)

        library = by_source[recording_sources.SOURCE_LIBRARY_TRACKS]
        self.assertEqual(len(library), 2)
        self.assertEqual(library[0]["title"], "Synthetic Track")
        self.assertEqual(library[0]["artist"], "Test Artist")
        self.assertEqual(library[0]["album"], "Test Album")
        self.assertEqual(library[0]["genre"], "Rock")
        self.assertEqual(library[0]["duration_ms"], 180000)
        self.assertEqual(library[0]["catalog_id"], "111")
        self.assertIsNone(library[0]["isrc"])
        self.assertEqual(library[1]["artist"], "Conflicting Library Artist")
        self.assertEqual(library[1]["catalog_id"], "222")

        imported = {
            candidate["title"]: candidate
            for candidate in by_source[recording_sources.SOURCE_IMPORT_TRACKS]
        }
        self.assertEqual(imported["Imported Song"]["isrc"], "USABC1234567")
        self.assertEqual(imported["Imported Song"]["duration_ms"], 205000)
        self.assertEqual(imported["Imported Song"]["catalog_id"], "9876543210")
        self.assertIsNone(imported["Import With Bad ISRC"]["isrc"])
        self.assertIsNone(imported["Import With Bad ISRC"]["catalog_id"])
        self.assertIsNone(imported["Import Ambiguous Match"]["duration_ms"])
        self.assertIsNone(imported["Import Ambiguous Match"]["catalog_id"])

        history = by_source[recording_sources.SOURCE_PLAY_ACTIVITY]
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]["title"], "Historical Song")
        self.assertEqual(history[0]["album"], "Historical Album")
        self.assertEqual(history[0]["duration_ms"], 210000)
        self.assertIsNone(history[0]["artist"])
        self.assertIsNone(history[0]["genre"])
        self.assertIsNone(history[0]["isrc"])
        self.assertIsNone(history[0]["catalog_id"])

    def test_conflicting_namespace_ids_become_separate_candidates(self) -> None:
        write_zip(
            self.activity / TRACKS,
            [
                {
                    "Title": "Dual ID Song",
                    "Artist": "Artist",
                    "Album": "Album",
                    "Genre": "Pop",
                    "Track Duration": 1000,
                    "Apple Music Track Identifier": 10,
                    "Purchased Track Identifier": 20,
                }
            ],
        )
        candidates = recording_sources.load_candidates(self.root)
        self.assertEqual([c["catalog_id"] for c in candidates], ["10", "20"])
        self.assertEqual({c["source"] for c in candidates}, {"library_tracks"})

    def test_untrusted_genre_and_blank_optional_fields_are_normalized(self) -> None:
        write_zip(
            self.activity / TRACKS,
            [
                {
                    "Title": "Song",
                    "Artist": "  ",
                    "Album": None,
                    "Genre": "Music",
                    "Track Duration": -5,
                    "Apple Music Track Identifier": True,
                }
            ],
        )
        candidates = recording_sources.load_candidates(self.root)
        self.assertEqual(len(candidates), 1)
        candidate = candidates[0]
        self.assertIsNone(candidate["artist"])
        self.assertIsNone(candidate["album"])
        self.assertIsNone(candidate["genre"])
        self.assertIsNone(candidate["duration_ms"])
        self.assertIsNone(candidate["catalog_id"])

    def test_missing_individual_sources_are_optional(self) -> None:
        self.assertEqual(recording_sources.load_candidates(self.root), [])
        write_play_csv(
            self.activity / PLAY,
            PLAY_HEADER,
            [["ITUNES_STORE_CONTENT", "AUDIO", "Only History", "", "1000"]],
        )
        candidates = recording_sources.load_candidates(self.root)
        self.assertEqual(len(candidates), 1)
        self.assertIsNone(candidates[0]["album"])

    def test_root_errors_and_ambiguous_files(self) -> None:
        with self.assertRaises(recording_sources.RecordingSourcesError):
            recording_sources.load_candidates(self.root / "missing")
        write_zip(self.root / "a" / TRACKS, [])
        write_zip(self.root / "b" / TRACKS, [])
        with self.assertRaisesRegex(recording_sources.RecordingSourcesError, "Ambiguous"):
            recording_sources.load_candidates(self.root)

    def test_malformed_apple_inputs_raise_safe_errors(self) -> None:
        write_zip(self.activity / TRACKS, {"not": "a list"})
        with self.assertRaises(recording_sources.RecordingSourcesError):
            recording_sources.load_candidates(self.root)
        (self.activity / TRACKS).unlink()
        (self.activity / TRACKS).write_text("not a zip", encoding="utf-8")
        with self.assertRaises(recording_sources.RecordingSourcesError):
            recording_sources.load_candidates(self.root)
        (self.activity / TRACKS).unlink()
        with zipfile.ZipFile(self.activity / TRACKS, "w") as archive:
            archive.writestr("readme.txt", "no json")
        with self.assertRaises(recording_sources.RecordingSourcesError):
            recording_sources.load_candidates(self.root)
        (self.activity / TRACKS).unlink()

        write_play_csv(self.activity / PLAY, ["Item Type"], [["X"]])
        with self.assertRaisesRegex(recording_sources.RecordingSourcesError, "missing"):
            recording_sources.load_candidates(self.root)
        write_play_csv(self.activity / PLAY, PLAY_HEADER, [["X"]])
        with self.assertRaisesRegex(recording_sources.RecordingSourcesError, "Malformed"):
            recording_sources.load_candidates(self.root)

    def test_supplemental_music_snapshot_and_itunes_cache(self) -> None:
        music = self.root / "music.json"
        music.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "tracks": [
                        {
                            "title": " Snapshot Song ",
                            "album": "Snapshot Album",
                            "artist": "Snapshot Artist",
                            "genre": "Classical",
                            "durationMs": 120000,
                            "isCloud": True,
                            "hasLocalFile": False,
                        },
                        {
                            "title": "Snapshot Duplicate",
                            "album": "Snapshot Album",
                            "artist": None,
                            "genre": "other",
                            "durationMs": None,
                            "isCloud": None,
                            "hasLocalFile": None,
                        },
                    ],
                }
            ),
            encoding="utf-8",
        )
        cache = self.root / "cache.json"
        good_attributes = {
            "trackId": 555,
            "trackName": "Cache Song",
            "artistName": "Cache Artist",
            "collectionName": "Cache Album",
            "primaryGenreName": "Electronic",
            "trackTimeMillis": 240000,
            "isrc": "gbabc0987654",
            "kind": "song",
            "country": "USA",
        }
        cache.write_text(
            json.dumps(
                {
                    "schemaVersion": 1,
                    "provider": "itunes-lookup",
                    "entries": {
                        "itunes-lookup:us:555": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "555",
                            "status": "ok",
                            "attributes": good_attributes,
                        },
                        "itunes-lookup:us:556": {
                            "provider": "itunes-lookup",
                            "scope": "gb",
                            "catalogId": "556",
                            "status": "ok",
                            "attributes": {**good_attributes, "trackId": 556},
                        },
                        "itunes-lookup:us:557": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "557",
                            "status": "not_found",
                            "attributes": {},
                        },
                        "itunes-lookup:us:558": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "558",
                            "status": "ok",
                            "attributes": {**good_attributes, "trackId": 999},
                        },
                        "itunes-lookup:us:559": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "559",
                            "status": "ok",
                            "attributes": {
                                **good_attributes,
                                "trackId": 559,
                                "kind": "album",
                            },
                        },
                        "itunes-lookup:us:560": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "560",
                            "status": "ok",
                            "attributes": {
                                **good_attributes,
                                "trackId": 560,
                                "country": "GBR",
                            },
                        },
                        "itunes-lookup:us:561": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "561",
                            "status": "ok",
                            "attributes": {
                                **good_attributes,
                                "trackId": 561,
                                "trackName": " ",
                            },
                        },
                        "itunes-lookup:us:562": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "562",
                            "status": "ok",
                            "attributes": {
                                **good_attributes,
                                "trackId": 562,
                                "trackTimeMillis": 0,
                            },
                        },
                        "itunes-lookup:us:563": {
                            "provider": "itunes-lookup",
                            "scope": "us",
                            "catalogId": "563",
                            "status": "ok",
                            "attributes": {
                                **good_attributes,
                                "trackId": 563,
                                "primaryGenreName": "Music",
                                "isrc": "bad",
                            },
                        },
                    },
                }
            ),
            encoding="utf-8",
        )

        candidates = recording_sources.load_supplemental(music, cache)
        self.assert_candidate_shape(candidates)
        self.assertEqual(len(candidates), 4)
        by_source = {}
        for candidate in candidates:
            by_source.setdefault(candidate["source"], []).append(candidate)

        snapshot = by_source[recording_sources.SOURCE_MUSIC_LIBRARY]
        self.assertEqual(len(snapshot), 2)
        self.assertEqual(snapshot[0]["title"], "Snapshot Song")
        self.assertEqual(snapshot[0]["artist"], "Snapshot Artist")
        self.assertEqual(snapshot[0]["genre"], "Classical")
        self.assertEqual(snapshot[0]["duration_ms"], 120000)
        self.assertIsNone(snapshot[0]["isrc"])
        self.assertIsNone(snapshot[0]["catalog_id"])
        self.assertIsNone(snapshot[1]["genre"])

        itunes = by_source[recording_sources.SOURCE_ITUNES_LOOKUP_US]
        self.assertEqual(len(itunes), 2)
        self.assertEqual(
            itunes[0],
            {
                "title": "Cache Song",
                "artist": "Cache Artist",
                "album": "Cache Album",
                "genre": "Electronic",
                "duration_ms": 240000,
                "isrc": "GBABC0987654",
                "catalog_id": "555",
                "source": "itunes_lookup_us",
            },
        )
        self.assertIsNone(itunes[1]["genre"])
        self.assertIsNone(itunes[1]["isrc"])
        self.assertEqual(itunes[1]["catalog_id"], "563")

    def test_supplemental_optional_and_validation_errors(self) -> None:
        self.assertEqual(recording_sources.load_supplemental(), [])
        with self.assertRaises(recording_sources.RecordingSourcesError):
            recording_sources.load_supplemental(self.root / "missing.json")

        bad_music = self.root / "bad-music.json"
        for payload in (
            [],
            {"schemaVersion": 2, "tracks": []},
            {"schemaVersion": True, "tracks": []},
            {"schemaVersion": 1, "tracks": "no"},
            {"schemaVersion": 1, "tracks": ["not a track"]},
            {
                "schemaVersion": 1,
                "tracks": [
                    {
                        "title": "Song",
                        "durationMs": "100",
                    }
                ],
            },
        ):
            bad_music.write_text(json.dumps(payload), encoding="utf-8")
            with self.subTest(payload=payload):
                with self.assertRaises(recording_sources.RecordingSourcesError):
                    recording_sources.load_supplemental(bad_music)

        bad_cache = self.root / "bad-cache.json"
        for payload in (
            [],
            {"schemaVersion": 1, "provider": "other", "entries": {}},
            {"schemaVersion": 1, "provider": "itunes-lookup", "entries": []},
        ):
            bad_cache.write_text(json.dumps(payload), encoding="utf-8")
            with self.subTest(payload=payload):
                with self.assertRaises(recording_sources.RecordingSourcesError):
                    recording_sources.load_supplemental(itunes_cache=bad_cache)

    def test_history_csvs_extract_only_conservative_artist_title_splits(self):
        histories = {
            recording_sources.TRACK_PLAY_HISTORY_CSV: (
                "Track Name",
                [
                    "Artist Alpha - Song One",
                    "Artist Beta - Ambiguous - Extra",
                    "No Separator Song",
                    " - Missing Artist",
                    "Missing Title - ",
                ],
                recording_sources.SOURCE_TRACK_PLAY_HISTORY,
            ),
            recording_sources.DAILY_TRACKS_CSV: (
                "Track Description",
                ["Artist Alpha - Song One"],
                recording_sources.SOURCE_DAILY_TRACKS_HISTORY,
            ),
            recording_sources.RECENTLY_PLAYED_TRACKS_CSV: (
                "Track Description",
                ["Artist Delta - Song Three"],
                recording_sources.SOURCE_RECENTLY_PLAYED_TRACKS,
            ),
            recording_sources.FAVORITES_CSV: (
                "Item Description",
                ["Artist Epsilon - Song Four"],
                recording_sources.SOURCE_FAVORITES_HISTORY,
            ),
        }
        for filename, (column, values, _source) in histories.items():
            with (self.activity / filename).open(
                "w", encoding="utf-8", newline=""
            ) as handle:
                writer = csv.DictWriter(
                    handle, fieldnames=[column, "Unrelated"]
                )
                writer.writeheader()
                for value in values:
                    writer.writerow({column: value, "Unrelated": "x"})
        candidates = recording_sources.load_candidates(self.root)
        self.assert_candidate_shape(candidates)
        self.assertEqual(
            len(candidates), 4
        )  # duplicate Song One rows stay distinct by source
        by_source = {}
        for row in candidates:
            by_source.setdefault(row["source"], []).append(row)
        self.assertEqual(
            set(by_source),
            {
                recording_sources.SOURCE_DAILY_TRACKS_HISTORY,
                recording_sources.SOURCE_TRACK_PLAY_HISTORY,
                recording_sources.SOURCE_RECENTLY_PLAYED_TRACKS,
                recording_sources.SOURCE_FAVORITES_HISTORY,
            },
        )
        for row in candidates:
            self.assertIsNone(row["album"])
            self.assertIsNone(row["duration_ms"])
            self.assertIsNone(row["genre"])
            self.assertIsNone(row["isrc"])
            self.assertIsNone(row["catalog_id"])
        self.assertEqual(
            [
                (row["artist"], row["title"])
                for row in by_source[
                    recording_sources.SOURCE_TRACK_PLAY_HISTORY
                ]
            ],
            [("Artist Alpha", "Song One")],
        )

    def test_history_and_album_metadata_malformed_or_missing_degrade(self):
        self.assertEqual(recording_sources.load_album_metadata(self.root), [])
        with (self.activity / recording_sources.CONTAINER_DETAILS_CSV).open(
            "w", encoding="utf-8", newline=""
        ) as handle:
            writer = csv.DictWriter(handle, fieldnames=["Wrong Column"])
            writer.writeheader()
            writer.writerow({"Wrong Column": "value"})
        self.assertEqual(recording_sources.load_album_metadata(self.root), [])
        with (self.activity / recording_sources.TRACK_PLAY_HISTORY_CSV).open(
            "w", encoding="utf-8", newline=""
        ) as handle:
            writer = csv.DictWriter(handle, fieldnames=["Wrong Column"])
            writer.writeheader()
            writer.writerow({"Wrong Column": "value"})
        self.assertEqual(recording_sources.load_candidates(self.root), [])

    def test_album_metadata_extracts_only_album_containers(self):
        path = self.activity / recording_sources.CONTAINER_DETAILS_CSV
        with open(path, "w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(
                handle,
                fieldnames=["Container Description", "Container Type", "Artists"],
            )
            writer.writeheader()
            writer.writerows(
                [
                    {
                        "Container Description": " Artist Alpha - Album One ",
                        "Container Type": "ALBUM",
                        "Artists": "Artist Alpha",
                    },
                    {
                        "Container Description": " Artist Alpha - Album One ",
                        "Container Type": "ALBUM",
                        "Artists": "Artist Alpha",
                    },
                    {
                        "Container Description": "Artist Beta - Album Two",
                        "Container Type": "ALBUM",
                        "Artists": "Artist Beta, Artist Gamma",
                    },
                    {
                        "Container Description": "Playlist Name",
                        "Container Type": "PLAYLIST",
                        "Artists": "Artist Delta",
                    },
                    {
                        "Container Description": "No Separator",
                        "Container Type": "ALBUM",
                        "Artists": "Artist Epsilon",
                    },
                ]
            )
        records = recording_sources.load_album_metadata(self.root)
        self.assertEqual(len(records), 2)
        self.assertEqual(
            records[0],
            {
                "album": "Album One",
                "artist": "Artist Alpha",
                "artists": "Artist Alpha",
                "source": recording_sources.SOURCE_CONTAINER_DETAILS_ALBUM,
            },
        )
        self.assertEqual(records[1]["album"], "Album Two")
        self.assertEqual(records[1]["artists"], "Artist Beta, Artist Gamma")

    def test_play_activity_filters_to_play_end_when_column_present(self) -> None:
        write_play_csv(
            self.activity / recording_sources.PLAY_ACTIVITY_CSV,
            [
                "Event Type",
                "Item Type",
                "Media Type",
                "Song Name",
                "Album Name",
                "Media Duration In Milliseconds",
            ],
            [
                ["PLAY_END", "ITUNES_STORE_CONTENT", "AUDIO", "Kept Song", "Alb", "200000"],
                ["PLAY_START", "ITUNES_STORE_CONTENT", "AUDIO", "Start Song", "Alb", "200000"],
                ["LYRICS_VIEW", "ITUNES_STORE_CONTENT", "AUDIO", "Lyrics Song", "Alb", "200000"],
            ],
        )
        candidates = recording_sources.load_candidates(self.root)
        titles = [row["title"] for row in candidates]
        self.assertEqual(titles, ["Kept Song"])


if __name__ == "__main__":
    unittest.main()
