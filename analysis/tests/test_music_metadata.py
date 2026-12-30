#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/music_metadata.py (no personal data)."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from amstats.ingestion import music_metadata  # noqa: E402


def track(**overrides: object) -> dict[str, object]:
    base: dict[str, object] = {
        "title": "Song",
        "album": "Album",
        "artist": "Artist",
        "genre": "Rock",
        "durationMs": 1000,
        "isCloud": None,
        "hasLocalFile": None,
    }
    base.update(overrides)
    return base


class MusicMetadataTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write_snapshot(
        self, tracks: object, *, version: object = 1
    ) -> Path:
        path = self.root / "music-library.json"
        path.write_text(
            json.dumps({"schemaVersion": version, "tracks": tracks}),
            encoding="utf-8",
        )
        return path

    def test_tolerance_only_relaxes_full_media_duration(self) -> None:
        path = self.write_snapshot([track(durationMs=180000)])
        exact = music_metadata.load(path)
        relaxed = music_metadata.load(path, duration_tolerance_ms=1000)
        fields = dict(known_artist=None, known_genre=None)
        for ms in (179000, 181000):
            self.assertEqual(exact.resolve("Song", "Album", media_duration_ms=ms, **fields)[2], "duration_conflict")
            self.assertEqual(relaxed.resolve("Song", "Album", media_duration_ms=ms, **fields)[2], "matched")
        for ms in (178999, 181001):
            self.assertEqual(relaxed.resolve("Song", "Album", media_duration_ms=ms, **fields)[2], "duration_conflict")
        self.assertEqual(relaxed.resolve("Song", "Album", play_duration_ms=179999, **fields)[2], "matched")
        self.assertEqual(relaxed.resolve("Song", "Album", play_duration_ms=180001, **fields)[2], "duration_conflict")
        self.assertEqual(relaxed.resolve("Song", "Album", media_duration_ms=179999,
                                         known_artist="Other", known_genre=None)[2], "artist_conflict")
        for invalid in (-1, 1001):
            with self.assertRaises(music_metadata.MusicMetadataError):
                music_metadata.load(path, duration_tolerance_ms=invalid)

    def test_exact_normalized_match_fills_and_keeps_known(self) -> None:
        index = music_metadata.load(
            self.write_snapshot(
                [track(title="  Alpha   Song ", album="ALBUM", artist="Artist A", genre="Rock")]
            )
        )
        artist, genre, outcome = index.resolve(
            "alpha song",
            "album",
            known_artist=None,
            known_genre=None,
            play_duration_ms=1000,
        )
        self.assertEqual((artist, genre, outcome), ("Artist A", "Rock", "matched"))
        artist, genre, outcome = index.resolve(
            "Alpha Song",
            "Album",
            known_artist="Artist A",
            known_genre="Metal",
            play_duration_ms=1000,
        )
        self.assertEqual((artist, genre, outcome), ("Artist A", "Metal", "genre_conflict"))
        artist, genre, outcome = index.resolve(
            "Alpha Song",
            "Album",
            known_artist="Artist A",
            known_genre=None,
            play_duration_ms=1000,
        )
        self.assertEqual((artist, genre, outcome), ("Artist A", "Rock", "matched"))

    def test_artist_agreement_and_duration_consistency(self) -> None:
        index = music_metadata.load(self.write_snapshot([track(durationMs=1500)]))
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist="Other", known_genre=None,
                play_duration_ms=1500,
            )[2],
            "artist_conflict",
        )
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist="Artist", known_genre=None,
                play_duration_ms=1500, media_duration_ms=2000,
            )[2],
            "duration_conflict",
        )
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist="Artist", known_genre="Rock",
                play_duration_ms=999, media_duration_ms=1500,
            )[2],
            "no_new_fields",
        )
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist=None, known_genre=None,
                play_duration_ms=999,
            )[2],
            "matched",
        )
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist=None, known_genre=None,
                play_duration_ms=1501,
            )[2],
            "duration_conflict",
        )
        # durationMs=0 is treated as unknown length, never as a 0 ms recording.
        zero_index = music_metadata.load(self.write_snapshot([track(durationMs=0)]))
        self.assertEqual(
            zero_index.resolve(
                "Song", "Album", known_artist=None, known_genre=None,
                media_duration_ms=180000,
            )[2],
            "matched",
        )

    def test_duration_never_guesses_without_title_album(self) -> None:
        index = music_metadata.load(self.write_snapshot([track(durationMs=1000)]))
        self.assertEqual(
            index.resolve(
                "Other", "Album", known_artist=None, known_genre=None,
                play_duration_ms=1000,
            )[2],
            "no_match",
        )
        self.assertEqual(
            index.resolve(
                "Song", "", known_artist=None, known_genre=None,
                play_duration_ms=1000,
            )[2],
            "missing_key",
        )

    def test_collisions_rejected_and_identical_duplicates_merge(self) -> None:
        index = music_metadata.load(
            self.write_snapshot(
                [
                    track(artist="One"),
                    track(artist="Two"),
                    track(title="Dup", artist="Same"),
                    track(title="Dup", artist="Same"),
                ]
            )
        )
        self.assertEqual(
            index.resolve(
                "Song", "Album", known_artist=None, known_genre=None
            )[2],
            "collision",
        )
        self.assertEqual(
            index.resolve(
                "Dup", "Album", known_artist=None, known_genre=None
            )[2],
            "matched",
        )
        self.assertEqual(index.stats["collisionKeys"], 1)
        self.assertEqual(index.stats["duplicateRows"], 1)

    def test_cloud_and_file_flags_are_independent(self) -> None:
        index = music_metadata.load(
            self.write_snapshot(
                [
                    track(title="Cloud", isCloud=True, hasLocalFile=False),
                    track(title="File", isCloud=False, hasLocalFile=True),
                    track(title="Both", isCloud=True, hasLocalFile=True),
                    track(title="Unknown", isCloud=None, hasLocalFile=None),
                ]
            )
        )
        self.assertEqual(index.stats["isCloudTrue"], 2)
        self.assertEqual(index.stats["isCloudFalse"], 1)
        self.assertEqual(index.stats["isCloudNull"], 1)
        self.assertEqual(index.stats["hasLocalFileTrue"], 2)
        self.assertEqual(index.stats["hasLocalFileFalse"], 1)
        self.assertEqual(index.stats["hasLocalFileNull"], 1)
        self.assertNotIn("ownership", index.stats)

    def test_schema_and_type_validation(self) -> None:
        for payload, version in (
            ([], 2),
            ([], True),
            ([track(title=None)], 1),
            ([track(title="   ")], 1),
            ([track(durationMs="12")], 1),
            ([track(durationMs=-1)], 1),
            ([track(isCloud="yes")], 1),
            ([{key: value for key, value in track().items() if key != "genre"}], 1),
        ):
            with self.subTest(payload=payload, version=version):
                path = self.write_snapshot(payload, version=version)
                with self.assertRaises(music_metadata.MusicMetadataError):
                    music_metadata.load(path)

    def test_missing_album_track_skipped(self) -> None:
        index = music_metadata.load(
            self.write_snapshot([track(album=None), track(title="Kept")])
        )
        self.assertEqual(index.stats["tracksLoaded"], 1)
        self.assertEqual(index.stats["skippedTracks"], 1)
        self.assertEqual(index.stats["uniqueKeys"], 1)

    def test_unreadable_and_invalid_json(self) -> None:
        with self.assertRaises(music_metadata.MusicMetadataError):
            music_metadata.load(self.root / "missing.json")
        bad = self.root / "bad.json"
        bad.write_text("{", encoding="utf-8")
        with self.assertRaises(music_metadata.MusicMetadataError):
            music_metadata.load(bad)


if __name__ == "__main__":
    unittest.main()
