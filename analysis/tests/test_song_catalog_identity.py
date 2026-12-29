#!/usr/bin/env python3
"""Synthetic offline tests for analysis/amstats/identity/song_catalog.py.

Only fake Apple export archives and synthetic song rows are used. No real
exports, private paths, network calls, or personal metadata are involved.
"""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from amstats.ingestion import recording_sources  # noqa: E402
from amstats.identity.song_catalog import enrich_songs  # noqa: E402

TRACKS = recording_sources.TRACKS_ZIP
IMPORTS = recording_sources.IMPORT_TRACKS_ZIP
OPTIONAL_KEYS = (
    "recordingKey",
    "isrc",
    "albumTitle",
    "genre",
    "durationMS",
    "catalogID",
    "identityStatus",
    "metadataSource",
)
ISRC_A = "USABC2300001"
ISRC_B = "GBXYZ2400002"


def write_zip(path: Path, payload: object) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("data.json", json.dumps(payload))
    return path


def library_row(
    *,
    title: str = "Synthetic Song",
    artist: str = "Synthetic Artist",
    album: str = "Synthetic Album",
    genre: str = "Pop",
    duration: int = 180000,
    apple: object = 1001,
    purchased: object = None,
) -> dict[str, object]:
    return {
        "Title": title,
        "Artist": artist,
        "Album": album,
        "Genre": genre,
        "Track Duration": duration,
        "Apple Music Track Identifier": apple,
        "Purchased Track Identifier": purchased,
    }


def import_row(
    *,
    title: str = "Synthetic Song",
    artist: str = "Synthetic Artist",
    album: str = "Synthetic Album",
    duration: object = 180000,
    isrc: str = ISRC_A,
    matched_id: object = 1001,
    match_state: str = "MATCHED_BY_SERVICE",
    library_state: str = "ADDED",
) -> dict[str, object]:
    matched = [] if matched_id is None else [matched_id]
    return {
        "Track Name": title,
        "Track Artist Name": artist,
        "Album Name": album,
        "Track Duration": str(duration) if duration is not None else "",
        "ISRC ID": isrc,
        "Match State": match_state,
        "Library State": library_state,
        "Matched IDs": matched,
    }


def song(
    track_id: str,
    title: str = "Synthetic Song",
    artist: str | None = "Synthetic Artist",
    months: list[dict[str, object]] | None = None,
) -> dict[str, object]:
    return {
        "id": track_id,
        "title": title,
        "artist": artist,
        "months": months
        if months is not None
        else [{"month": "2024-03", "plays": 2, "skips": 1, "milliseconds": 360000}],
    }


class SongCatalogIdentityTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.activity = self.root / "Export" / "Apple Music Activity"
        self.activity.mkdir(parents=True)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write_tracks(self, rows: list[dict[str, object]]) -> None:
        write_zip(self.activity / TRACKS, rows)

    def write_imports(self, rows: list[dict[str, object]]) -> None:
        write_zip(self.activity / IMPORTS, rows)

    def enrich(self, songs: list[dict[str, object]]) -> None:
        enrich_songs(self.root, songs)

    def test_positive_two_id_grouping_with_cross_source_corroboration(self) -> None:
        self.write_tracks(
            [library_row(apple=1001, purchased=2001)]
        )
        self.write_imports([import_row(matched_id=1001, isrc=ISRC_A)])
        months_a = [{"month": "2024-03", "plays": 3, "skips": 0, "milliseconds": 100}]
        months_b = [{"month": "2024-02", "plays": 1, "skips": 1, "milliseconds": 200}]
        songs = [
            song("1001", months=months_a),
            song("2001", months=months_b),
        ]
        self.enrich(songs)

        for row, months in zip(songs, (months_a, months_b)):
            self.assertEqual(row["months"], months)
            self.assertEqual(row["title"], "Synthetic Song")
            self.assertEqual(row["artist"], "Synthetic Artist")
            self.assertEqual(row["recordingKey"], ISRC_A)
            self.assertEqual(row["isrc"], ISRC_A)
            self.assertEqual(row["albumTitle"], "Synthetic Album")
            self.assertEqual(row["genre"], "Pop")
            self.assertEqual(row["durationMS"], 180000)
            self.assertEqual(row["catalogID"], "1001")
            self.assertEqual(row["identityStatus"], "confirmed")
            self.assertEqual(
                row["metadataSource"],
                "library_tracks+library_import_tracks",
            )
        self.assertEqual(songs[0]["recordingKey"], songs[1]["recordingKey"])

    def test_library_only_populates_metadata_without_recording_key(self) -> None:
        self.write_tracks([library_row(apple=1002, purchased=None)])
        songs = [song("1002")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["isrc"])
        self.assertEqual(row["albumTitle"], "Synthetic Album")
        self.assertEqual(row["genre"], "Pop")
        self.assertEqual(row["durationMS"], 180000)
        self.assertEqual(row["catalogID"], "1002")
        self.assertEqual(row["identityStatus"], "probable")
        self.assertEqual(row["metadataSource"], "library_tracks")

    def test_import_only_does_not_self_corroborate_recording_key(self) -> None:
        self.write_imports([import_row(matched_id=1003, isrc=ISRC_A)])
        songs = [song("1003")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertEqual(row["isrc"], ISRC_A)
        self.assertEqual(row["albumTitle"], "Synthetic Album")
        self.assertEqual(row["durationMS"], 180000)
        self.assertEqual(row["catalogID"], "1003")
        self.assertEqual(row["identityStatus"], "probable")
        self.assertEqual(row["metadataSource"], "library_import_tracks")

    def test_purchased_only_namespace_never_becomes_apple_catalog_id(self) -> None:
        self.write_tracks(
            [library_row(apple=None, purchased=2002)]
        )
        self.write_imports([import_row(matched_id=2002, isrc=ISRC_A)])
        songs = [song("2002")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["catalogID"])
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["isrc"])
        self.assertEqual(row["albumTitle"], "Synthetic Album")
        self.assertEqual(row["genre"], "Pop")
        self.assertEqual(row["durationMS"], 180000)
        self.assertEqual(row["identityStatus"], "probable")
        self.assertEqual(row["metadataSource"], "library_tracks")

    def test_unlinked_song_never_guesses_from_artist_and_title(self) -> None:
        self.write_tracks([library_row(apple=1001)])
        self.write_imports([import_row(matched_id=1001, isrc=ISRC_A)])
        songs = [song("9999")]
        self.enrich(songs)
        row = songs[0]
        for key in OPTIONAL_KEYS:
            self.assertIn(key, row)
        self.assertEqual(row["identityStatus"], "unresolved")
        self.assertIsNone(row["metadataSource"])
        for key in OPTIONAL_KEYS:
            if key != "identityStatus":
                self.assertIsNone(row[key], key)

    def test_inconsistent_title_or_artist_stays_ambiguous_and_nil(self) -> None:
        self.write_tracks([library_row(apple=1001)])
        self.write_imports(
            [import_row(matched_id=1001, isrc=ISRC_A, title="Different Song")]
        )
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertEqual(row["identityStatus"], "ambiguous")
        for key in (
            "recordingKey",
            "isrc",
            "albumTitle",
            "genre",
            "durationMS",
            "catalogID",
        ):
            self.assertIsNone(row[key], key)

    def test_inconsistent_artist_stays_ambiguous(self) -> None:
        self.write_tracks([library_row(apple=1001)])
        self.write_imports(
            [import_row(matched_id=1001, isrc=ISRC_A, artist="Other Artist")]
        )
        songs = [song("1001")]
        self.enrich(songs)
        self.assertEqual(songs[0]["identityStatus"], "ambiguous")
        self.assertIsNone(songs[0]["recordingKey"])
        self.assertIsNone(songs[0]["isrc"])

    def test_inconsistent_release_blocks_key_but_keeps_source_isrc(self) -> None:
        self.write_tracks([library_row(apple=1001, album="Album One")])
        self.write_imports(
            [import_row(matched_id=1001, isrc=ISRC_A, album="Album Two")]
        )
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["albumTitle"])
        self.assertEqual(row["isrc"], ISRC_A)
        self.assertEqual(row["identityStatus"], "ambiguous")

    def test_inconsistent_duration_blocks_key_and_keeps_duration_nil(self) -> None:
        self.write_tracks([library_row(apple=1001, duration=180000)])
        self.write_imports(
            [import_row(matched_id=1001, isrc=ISRC_A, duration=210000)]
        )
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["durationMS"])
        self.assertEqual(row["albumTitle"], "Synthetic Album")
        self.assertEqual(row["isrc"], ISRC_A)
        self.assertEqual(row["identityStatus"], "ambiguous")

    def test_conflicting_key_groups_block_isrc_and_key(self) -> None:
        self.write_tracks([library_row(apple=1001)])
        self.write_imports(
            [
                import_row(matched_id=1001, isrc=ISRC_A),
                import_row(matched_id=1001, isrc=ISRC_B),
            ]
        )
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["isrc"])
        self.assertEqual(row["albumTitle"], "Synthetic Album")
        self.assertEqual(row["genre"], "Pop")
        self.assertEqual(row["durationMS"], 180000)
        self.assertEqual(row["catalogID"], "1001")
        self.assertEqual(row["identityStatus"], "ambiguous")

    def test_global_isrc_collision_blocks_key(self) -> None:
        self.write_tracks(
            [
                library_row(apple=1001, title="Song One"),
                library_row(apple=1002, title="Song Two"),
            ]
        )
        self.write_imports(
            [
                import_row(matched_id=1001, isrc=ISRC_A, title="Song One"),
                import_row(matched_id=1002, isrc=ISRC_A, title="Song Two"),
            ]
        )
        songs = [song("1001", title="Song One")]
        self.enrich(songs)
        row = songs[0]
        self.assertIsNone(row["recordingKey"])
        self.assertEqual(row["isrc"], ISRC_A)
        self.assertEqual(row["identityStatus"], "ambiguous")

    def test_repeated_library_id_with_conflicting_rows_is_ambiguous(self) -> None:
        self.write_tracks(
            [
                library_row(apple=1001, album="Album One"),
                library_row(apple=1001, album="Album Two"),
            ]
        )
        self.write_imports([import_row(matched_id=1001, isrc=ISRC_A)])
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertEqual(row["identityStatus"], "ambiguous")
        for key in (
            "recordingKey",
            "isrc",
            "albumTitle",
            "genre",
            "durationMS",
            "catalogID",
            "metadataSource",
        ):
            self.assertIsNone(row[key], key)

    def test_missing_sources_degrade_to_unresolved_rows(self) -> None:
        songs = [song("1001")]
        self.enrich(songs)
        row = songs[0]
        self.assertEqual(row["identityStatus"], "unresolved")
        self.assertIsNone(row["recordingKey"])
        self.assertIsNone(row["metadataSource"])
        self.assertEqual(
            row["months"],
            [{"month": "2024-03", "plays": 2, "skips": 1, "milliseconds": 360000}],
        )

    def test_itunes_lookup_only_row_populates_metadata_and_emits_catalog_id(
        self,
    ) -> None:
        self.write_tracks([library_row(apple=1001)])
        itunes_candidate = {
            "title": "Remote Song",
            "artist": "Remote Artist",
            "album": "Remote Album",
            "genre": "Electronic",
            "duration_ms": 205000,
            "isrc": None,
            "catalog_id": "5005",
            "source": recording_sources.SOURCE_ITUNES_LOOKUP_US,
        }
        songs = [song("5005", title="Remote Song", artist="Remote Artist")]
        base_candidates = recording_sources.load_candidates(self.root)
        enrich_songs(self.root, songs, candidates=base_candidates + [itunes_candidate])
        row = songs[0]
        self.assertEqual(row["identityStatus"], "probable")
        self.assertEqual(row["metadataSource"], "itunes_lookup_us")
        self.assertEqual(row["albumTitle"], "Remote Album")
        self.assertEqual(row["genre"], "Electronic")
        self.assertEqual(row["durationMS"], 205000)
        self.assertEqual(row["catalogID"], "5005")
        self.assertIsNone(row["recordingKey"])

    def test_itunes_lookup_does_not_regress_clean_library_track(self) -> None:
        self.write_tracks(
            [library_row(apple=1001, album="Synthetic Explicit Album")]
        )
        itunes_candidate = {
            "title": "Synthetic Song",
            "artist": "Synthetic Artist",
            "album": "Synthetic E******t Album",
            "genre": "Pop",
            "duration_ms": 180000,
            "isrc": None,
            "catalog_id": "1001",
            "source": recording_sources.SOURCE_ITUNES_LOOKUP_US,
        }
        songs = [song("1001")]
        base_candidates = recording_sources.load_candidates(self.root)
        enrich_songs(self.root, songs, candidates=base_candidates + [itunes_candidate])
        row = songs[0]
        self.assertEqual(row["identityStatus"], "probable")
        self.assertEqual(row["metadataSource"], "library_tracks")
        self.assertEqual(row["albumTitle"], "Synthetic Explicit Album")
        self.assertEqual(row["genre"], "Pop")
        self.assertEqual(row["catalogID"], "1001")

    def test_spotify_import_formatting_differences_preserve_clean_library_match(
        self,
    ) -> None:
        self.write_tracks(
            [
                library_row(
                    apple=1010,
                    title="Track One (feat. Guest)",
                    artist="Primary Artist",
                    album="Album One",
                    genre="Hip-Hop/Rap",
                    duration=200000,
                ),
                library_row(
                    apple=1011,
                    title="Track Two",
                    artist="Primary Artist",
                    album="Track Two - Single",
                    genre="Alternative",
                    duration=190000,
                ),
                library_row(
                    apple=1012,
                    title="Track Three",
                    artist="Primary Artist & Guest Artist",
                    album="Collab Album",
                    genre="R&B/Soul",
                    duration=210000,
                ),
            ]
        )
        self.write_imports(
            [
                import_row(
                    matched_id=1010,
                    title="Track One",
                    artist="Primary Artist",
                    album="Album One",
                    duration=200100,
                    isrc="USABC2300010",
                ),
                import_row(
                    matched_id=1011,
                    title="Track Two",
                    artist="Primary Artist",
                    album="Track Two",
                    duration=190000,
                    isrc="USABC2300011",
                ),
                import_row(
                    matched_id=1012,
                    title="Track Three",
                    artist="Primary Artist",
                    album="Collab Album",
                    duration=210000,
                    isrc="USABC2300012",
                ),
            ]
        )
        songs = [
            song("1010", title="Track One (feat. Guest)", artist="Primary Artist"),
            song("1011", title="Track Two", artist="Primary Artist"),
            song(
                "1012",
                title="Track Three",
                artist="Primary Artist & Guest Artist",
            ),
        ]
        self.enrich(songs)
        expected = [
            ("Album One", "Hip-Hop/Rap", 200000, "1010", "USABC2300010"),
            ("Track Two - Single", "Alternative", 190000, "1011", "USABC2300011"),
            ("Collab Album", "R&B/Soul", 210000, "1012", "USABC2300012"),
        ]
        for row, (album, genre, dur, cid, isrc) in zip(songs, expected):
            self.assertEqual(row["identityStatus"], "probable")
            self.assertIsNone(row["recordingKey"])
            self.assertEqual(row["albumTitle"], album)
            self.assertEqual(row["genre"], genre)
            self.assertEqual(row["durationMS"], dur)
            self.assertEqual(row["catalogID"], cid)
            self.assertEqual(row["isrc"], isrc)
            self.assertEqual(
                row["metadataSource"], "library_tracks+library_import_tracks"
            )

    def test_formatting_equivalent_import_still_flags_global_isrc_collision(
        self,
    ) -> None:
        self.write_tracks(
            [
                library_row(
                    apple=1020,
                    title="Track Alpha (feat. Guest)",
                    artist="Artist A",
                    album="Album A",
                ),
                library_row(
                    apple=1021,
                    title="Track Beta",
                    artist="Artist B",
                    album="Album B",
                ),
            ]
        )
        self.write_imports(
            [
                import_row(
                    matched_id=1020,
                    title="Track Alpha",
                    artist="Artist A",
                    album="Album A",
                    isrc=ISRC_A,
                ),
                import_row(
                    matched_id=1021,
                    title="Track Beta",
                    artist="Artist B",
                    album="Album B",
                    isrc=ISRC_A,
                ),
            ]
        )
        songs = [song("1020", title="Track Alpha (feat. Guest)", artist="Artist A")]
        self.enrich(songs)
        self.assertEqual(songs[0]["identityStatus"], "ambiguous")
        self.assertIsNone(songs[0]["recordingKey"])
        self.assertEqual(songs[0]["isrc"], ISRC_A)


if __name__ == "__main__":
    unittest.main()
