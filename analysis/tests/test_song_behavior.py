#!/usr/bin/env python3
"""Synthetic-fixture tests for v2 amstats.metrics.song_behavior (no private data)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import tempfile
import unittest
import zipfile
from pathlib import Path

import duckdb

from amstats.ingestion import library
from amstats.metrics import song_behavior
from amstats.reports import library_insights as lib
from amstats.storage import facts, songs


class SongBehaviorV2Tests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.db_path = self.root / "listening.duckdb"

    def _csv(self, name: str, rows: list[dict[str, str]], fieldnames: list[str] | None = None) -> None:
        path = self.root / name
        names = fieldnames or (list(rows[0].keys()) if rows else [])
        with path.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=names)
            writer.writeheader()
            writer.writerows(rows)

    def _zip(self, name: str, rows: list[dict[str, object]]) -> None:
        with zipfile.ZipFile(self.root / name, "w") as archive:
            archive.writestr("data.json", json.dumps(rows))

    def _build_db(
        self,
        *,
        tracks: list[dict[str, object]],
        imports: list[dict[str, object]],
        daily: list[dict[str, str]],
        activity: list[dict[str, str]],
        utc_end: bool = True,
    ) -> duckdb.DuckDBPyConnection:
        self._zip(library.TRACKS_ZIP, tracks)
        self._zip(lib.IMPORT_TRACKS_ZIP, imports)
        albums = list(dict.fromkeys(t["Album"] for t in tracks))
        self._zip(lib.ALBUMS_ZIP, [{"Title": a, "Album ID": i + 1} for i, a in enumerate(albums)])
        artists = list(dict.fromkeys(t["Artist"] for t in tracks))
        self._zip(lib.ARTISTS_ZIP, [{"Artist Name": a, "Artist Identifier": i + 1} for i, a in enumerate(artists)])
        self._csv(library.DAILY_TRACKS_CSV, daily)
        self._csv(
            library.PLAY_ACTIVITY_CSV,
            activity,
            fieldnames=[
                "Event Type", "Media Type", "Event Start Timestamp",
                "UTC Offset In Seconds", "Play Duration Milliseconds",
            ] if not activity else None,
        )
        if self.db_path.exists():
            self.db_path.unlink()
        db = duckdb.connect(str(self.db_path))
        self.addCleanup(db.close)
        facts.build(db, self.root, "syn-1", resolve=True, utc_end=utc_end)
        songs.install(db)
        return db

    def test_confirmed_recording_rolls_up_releases_and_uses_utc_end_hours(self) -> None:
        tracks = [
            {"Title": "Track A", "Album": "Album One", "Artist": "Alpha",
             "Album Artist": "Alpha", "Track Duration": 200000,
             "Apple Music Track Identifier": "100", "Track Identifier": "1"},
            {"Title": "Track A", "Album": "Album One (Deluxe)", "Artist": "Alpha",
             "Album Artist": "Alpha", "Track Duration": 200500,
             "Apple Music Track Identifier": "101", "Track Identifier": "2"},
            {"Title": "Standalone", "Album": "Solo", "Artist": "Beta",
             "Album Artist": "Beta", "Track Duration": 180000,
             "Apple Music Track Identifier": "200", "Track Identifier": "3"},
        ]
        imports = [
            {"Track Name": "Track A", "Track Artist Name": "Alpha",
             "Album Name": "Album One", "Track Duration": 200000,
             "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
             "Library State": "ADDED", "Matched IDs": ["100"], "Imported Library Track ID": "1"},
            {"Track Name": "Track A", "Track Artist Name": "Alpha",
             "Album Name": "Album One (Deluxe)", "Track Duration": 200500,
             "ISRC ID": "USABC2300001", "Match State": "MATCHED_BY_SERVICE",
             "Library State": "ADDED", "Matched IDs": ["101"], "Imported Library Track ID": "2"},
        ]
        daily = [
            {"Media type": "AUDIO", "Date Played": "20240102", "Hours": "0, 1",
             "Track Description": "Alpha - Track A", "Track Identifier": "100",
             "Play Count": "3", "Skip Count": "1", "Play Duration Milliseconds": "600000",
             "End Reason Type": "NATURAL_END_OF_TRACK"},
            {"Media type": "AUDIO", "Date Played": "20240103", "Hours": "0",
             "Track Description": "Alpha - Track A", "Track Identifier": "101",
             "Play Count": "2", "Skip Count": "0", "Play Duration Milliseconds": "400000",
             "End Reason Type": "NATURAL_END_OF_TRACK"},
            # Partial counter row (missing skips and reported_ms) must NOT be dropped and advances through.
            {"Media type": "AUDIO", "Date Played": "20240105", "Hours": "2",
             "Track Description": "Beta - Standalone", "Track Identifier": "200",
             "Play Count": "4", "Skip Count": "", "Play Duration Milliseconds": ""},
        ]
        activity = [
            {"Event Type": "PLAY_END", "Media Type": "AUDIO",
             "Event Start Timestamp": "2024-01-01T23:58:00Z",
             "Event End Timestamp": "2024-01-02T00:01:20Z",
             "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
             "Media Duration In Milliseconds": "200000", "End Reason Type": "NATURAL_END_OF_TRACK",
             "Song Name": "Track A", "Artist Name": "Alpha", "Album Name": "Album One"},
            {"Event Type": "PLAY_END", "Media Type": "AUDIO",
             "Event Start Timestamp": "2024-01-02T23:58:00Z",
             "Event End Timestamp": "2024-01-03T00:01:20Z",
             "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "100000",
             "Media Duration In Milliseconds": "200500", "End Reason Type": "TRACK_SKIPPED_BACKWARDS",
             "Song Name": "Track A", "Artist Name": "Alpha", "Album Name": "Album One (Deluxe)"},
        ]
        db = self._build_db(tracks=tracks, imports=imports, daily=daily, activity=activity)
        payload, stats = song_behavior.build_behavior_from_db(db)

        self.assertEqual(payload["schemaVersion"], 2)
        self.assertEqual(payload["hoursBasis"], "utc_end")
        self.assertEqual(payload["through"], "2024-01-05")
        self.assertIn("UTC end", payload["definitions"]["hours"])
        self.assertEqual(stats["partialRows"], 1)

        rec_id = db.execute("SELECT recording_id FROM tracks WHERE recording_id IS NOT NULL LIMIT 1").fetchone()[0]
        solo_id = db.execute("SELECT track_id FROM tracks WHERE title='Standalone'").fetchone()[0]
        by_id = {s["id"]: s for s in payload["songs"]}
        self.assertEqual(set(by_id), {f"recording:{rec_id}", f"track:{solo_id}"})

        grouped = by_id[f"recording:{rec_id}"]
        self.assertEqual(grouped["recording_id"], rec_id)
        self.assertIsNone(grouped["standalone_track_id"])
        self.assertEqual(grouped["summary"]["totalPlays"], 5)
        self.assertEqual(grouped["summary"]["totalSkips"], 1)
        self.assertEqual(grouped["summary"]["attempts"], 6)
        self.assertEqual(grouped["summary"]["repeatPlays"], 3)
        self.assertEqual(grouped["hours"], {"0": 2, "1": 1})
        self.assertEqual(grouped["summary"]["playActivity"]["segments"], 2)
        self.assertEqual(grouped["summary"]["playActivity"]["naturalEndSegments"], 1)
        self.assertEqual(grouped["summary"]["playActivity"]["skippedBackwardSegments"], 1)

        partial = by_id[f"track:{solo_id}"]
        self.assertIsNone(partial["recording_id"])
        self.assertEqual(partial["standalone_track_id"], solo_id)
        self.assertEqual(partial["summary"]["totalPlays"], 4)
        self.assertIsNone(partial["summary"]["totalSkips"])
        self.assertIsNone(partial["summary"]["attempts"])
        self.assertIsNone(partial["summary"]["skipRate"])
        self.assertIsNone(partial["summary"]["milliseconds"])
        self.assertEqual(partial["months"][0]["plays"], 4)
        self.assertIsNone(partial["months"][0]["skips"])
        self.assertIsNone(partial["months"][0]["milliseconds"])

    def test_mixed_paired_and_partial_rows_keep_attempts_and_most_skipped_consistent(self) -> None:
        tracks = [
            {"Title": "Mixed", "Album": "Solo", "Artist": "Delta",
             "Album Artist": "Delta", "Track Duration": 200000,
             "Apple Music Track Identifier": "400", "Track Identifier": "1"},
        ]
        daily = [
            {"Media type": "AUDIO", "Date Played": "20240101", "Hours": "1",
             "Track Description": "Delta - Mixed", "Track Identifier": "400",
             "Play Count": "10", "Skip Count": "5", "Play Duration Milliseconds": "2000000"},
            # Partial row with missing skips must not inflate attempts or mostSkipped.plays.
            {"Media type": "AUDIO", "Date Played": "20240102", "Hours": "2",
             "Track Description": "Delta - Mixed", "Track Identifier": "400",
             "Play Count": "4", "Skip Count": "", "Play Duration Milliseconds": ""},
        ]
        db = self._build_db(tracks=tracks, imports=[], daily=daily, activity=[])
        payload, _ = song_behavior.build_behavior_from_db(db)
        entry = payload["songs"][0]
        summary = entry["summary"]
        self.assertEqual(summary["totalPlays"], 14)
        self.assertEqual(summary["totalSkips"], 5)
        self.assertEqual(summary["attempts"], 15)
        self.assertAlmostEqual(summary["skipRate"], round(5 / 15, 6))
        self.assertEqual(payload["outliers"]["mostSkipped"], [{
            "id": entry["id"],
            "value": round(5 / 15, 6),
            "skipRate": round(5 / 15, 6),
            "skips": 5,
            "plays": 10,
            "attempts": 15,
        }])

    def test_activity_link_is_non_circular_without_daily_description_match(self) -> None:
        # Daily row has raw ID 200 with a DIFFERENT day than Play Activity (2024-01-10 vs 2024-01-02).
        # Under v1 circular (utc_day, title_key) -> artist_key matching, Play Activity would miss;
        # under v2, resolved v_activity links directly by track_id.
        tracks = [
            {"Title": "CrossDay", "Album": "Solo", "Artist": "Gamma",
             "Album Artist": "Gamma", "Track Duration": 200000,
             "Apple Music Track Identifier": "200", "Track Identifier": "1"},
        ]
        daily = [
            {"Media type": "AUDIO", "Date Played": "20240110", "Hours": "5",
             "Track Description": "Gamma - CrossDay", "Track Identifier": "200",
             "Play Count": "2", "Skip Count": "0", "Play Duration Milliseconds": "400000"},
        ]
        activity = [
            {"Event Type": "PLAY_END", "Media Type": "AUDIO",
             "Event Start Timestamp": "2024-01-01T23:55:00Z",
             "Event End Timestamp": "2024-01-02T00:00:00Z",
             "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
             "Media Duration In Milliseconds": "200000", "End Reason Type": "NATURAL_END_OF_TRACK",
             "Song Name": "CrossDay", "Artist Name": "Gamma", "Album Name": "Solo"},
        ]
        db = self._build_db(tracks=tracks, imports=[], daily=daily, activity=activity)
        payload, _ = song_behavior.build_behavior_from_db(db)
        self.assertEqual(len(payload["songs"]), 1)
        self.assertEqual(payload["songs"][0]["summary"]["playActivity"]["segments"], 1)
        self.assertEqual(payload["playActivity"]["matchedRows"], 1)

    def test_repeat_play_segments_counts_repeat_one_only(self) -> None:
        tracks = [
            {"Title": "Looped", "Album": "Solo", "Artist": "Delta",
             "Album Artist": "Delta", "Track Duration": 200000,
             "Apple Music Track Identifier": "400", "Track Identifier": "1"},
        ]
        daily = [
            {"Media type": "AUDIO", "Date Played": "20240102", "Hours": "1",
             "Track Description": "Delta - Looped", "Track Identifier": "400",
             "Play Count": "4", "Skip Count": "0", "Play Duration Milliseconds": "800000"},
        ]
        activity = [
            {"Event Type": "PLAY_END", "Media Type": "AUDIO",
             "Event Start Timestamp": "2024-01-02T00:55:00Z",
             "Event End Timestamp": "2024-01-02T01:00:00Z",
             "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "200000",
             "Media Duration In Milliseconds": "200000", "End Reason Type": "NATURAL_END_OF_TRACK",
             "Repeat Play": token,
             "Song Name": "Looped", "Artist Name": "Delta", "Album Name": "Solo"}
            for token in ("REPEAT_ONE", "REPEAT_ALL", "REPEAT_OFF", "REPEAT_UNKNOWN")
        ]
        db = self._build_db(tracks=tracks, imports=[], daily=daily, activity=activity)
        payload, _ = song_behavior.build_behavior_from_db(db)
        pa = payload["songs"][0]["summary"]["playActivity"]
        self.assertEqual(pa["segments"], 4)
        self.assertEqual(pa["repeatPlaySegments"], 1)

    def test_cli_reads_v2_db_and_prints_aggregate_only(self) -> None:
        tracks = [
            {"Title": "PrivateSong", "Album": "PrivateAlbum", "Artist": "PrivateArtist",
             "Album Artist": "PrivateArtist", "Track Duration": 180000,
             "Apple Music Track Identifier": "300", "Track Identifier": "1"},
        ]
        daily = [
            {"Media type": "AUDIO", "Date Played": "20240201", "Hours": "3",
             "Track Description": "PrivateArtist - PrivateSong", "Track Identifier": "300",
             "Play Count": "1", "Skip Count": "", "Play Duration Milliseconds": ""},
        ]
        activity = [
            {"Event Type": "PLAY_END", "Media Type": "AUDIO",
             "Event Start Timestamp": "2024-02-01T02:57:00Z",
             "Event End Timestamp": "2024-02-01T03:00:00Z",
             "UTC Offset In Seconds": "0", "Play Duration Milliseconds": "180000",
             "Media Duration In Milliseconds": "180000", "End Reason Type": "NATURAL_END_OF_TRACK",
             "Song Name": "PrivateSong", "Artist Name": "PrivateArtist", "Album Name": "PrivateAlbum"},
        ]
        db = self._build_db(tracks=tracks, imports=[], daily=daily, activity=activity)
        db.execute("CHECKPOINT")
        db.close()
        out = self.root / "out" / "song_behavior.json"
        stdout = io.StringIO()
        stderr = io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = song_behavior.main(["--database", str(self.db_path), "--output", str(out)])
        self.assertEqual(code, 0)
        self.assertEqual(stderr.getvalue(), "")
        for token in ("PrivateSong", "PrivateAlbum", "PrivateArtist", "300"):
            self.assertNotIn(token, stdout.getvalue())
        self.assertIn("song_behavior:", stdout.getvalue())
        payload = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(payload["schemaVersion"], 2)


if __name__ == "__main__":
    unittest.main()
