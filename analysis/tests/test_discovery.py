#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/discovery.py (no personal data)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import random
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.discovery import discovery  # noqa: E402
from amstats.ingestion import events  # noqa: E402
from amstats.discovery.ml_contract import Listen  # noqa: E402

PLAY_FIELDS = [
    "Event Type",
    "Media Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "End Reason Type",
    "Device Identifier",
    "Item Type",
    "Shuffle Play",
    "Auto Play",
    "Song Name",
    "Album Name",
]

LIBRARY_TRACKS = [
    {"Title": "Alpha", "Album": "First", "Artist": "Artist One", "Genre": "Rock"},
    {"Title": "Beta", "Album": "Second", "Artist": "Artist Two", "Genre": "Pop"},
    {"Title": "Gamma", "Album": "Third", "Artist": "", "Genre": "Folk"},
    {"Title": "Clash", "Album": "Same", "Artist": "Artist A", "Genre": "Rock"},
    {"Title": "Clash", "Album": "Same", "Artist": "Artist B", "Genre": "Jazz"},
]


def _write_zip(path: Path, payload: object) -> None:
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("data.json", json.dumps(payload))


def _play_row(day: int, hour: int, minute: int, song: str, album: str) -> dict[str, str]:
    return {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Event Start Timestamp": f"2025-01-{day:02d}T{hour:02d}:{minute:02d}:00Z",
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": "60000",
        "End Reason Type": "NATURAL_END_OF_TRACK",
        "Device Identifier": "synth-device",
        "Item Type": "CATALOG_TRACK",
        "Shuffle Play": "SHUFFLE_OFF",
        "Auto Play": "AUTO_OFF",
        "Song Name": song,
        "Album Name": album,
    }


def build_synthetic_export(root: Path) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True)
    _write_zip(activity / "Apple Music Library Tracks.json.zip", LIBRARY_TRACKS)
    _write_zip(activity / "Apple Music Library Playlists.json.zip", [])
    sessions = [
        [("Alpha", "First"), ("Beta", "Second")],
        [("Alpha", "First"), ("Beta", "Second")],
        [("Alpha", "First"), ("Gamma", "Third")],
        [("Beta", "Second"), ("Gamma", "Third")],
        [("Alpha", "First"), ("Beta", "Second"), ("Gamma", "Third")],
        [("Alpha", "First"), ("Clash", "Same"), ("Missing", "Unknown")],
        [("Clash", "Same"), ("Missing", "Unknown")],
    ]
    rows: list[dict[str, str]] = []
    for index, tracks in enumerate(sessions):
        hour = (index * 6) % 24
        day = 1 + (index * 6) // 24
        for offset, (song, album) in enumerate(tracks):
            rows.append(_play_row(day, hour, offset * 5, song, album))
    with (activity / "Apple Music Play Activity.csv").open(
        "w", encoding="utf-8", newline=""
    ) as handle:
        writer = csv.DictWriter(handle, fieldnames=PLAY_FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    with (activity / "Apple Music - Play History Daily Tracks.csv").open(
        "w", encoding="utf-8", newline=""
    ) as handle:
        writer = csv.writer(handle)
        writer.writerow(["Track Description", "Date Played", "Track Identifier"])
        writer.writerow(["Artist One - Alpha", "20250101", "catalog-alpha"])
    return activity


def _track_key(song: str, album: str) -> str:
    key = events.track_key(song, album)
    assert key is not None
    return key


class ResolveLabelsTest(unittest.TestCase):
    def test_unique_duplicate_and_collision_rules(self) -> None:
        rows = [
            {"Title": "Alpha", "Album": "First", "Artist": "Artist One"},
            {"Title": "Alpha", "Album": "First", "Artist": "Artist One"},
            {"Title": "Solo", "Album": "Blank", "Artist": "  "},
            {"Title": "Twin", "Album": "Same", "Artist": "Artist A"},
            {"Title": "Twin", "Album": "Same", "Artist": "Artist B"},
            {"Title": "BlankMix", "Album": "Same", "Artist": ""},
            {"Title": "BlankMix", "Album": "Same", "Artist": "Someone"},
            {"Title": "Cap", "Album": "Same", "Artist": "A"},
            {"Title": " cap ", "Album": "same", "Artist": "A"},
            {"Title": "NoAlbum", "Album": "", "Artist": "A"},
            {"Title": "CaseAlbum", "Album": "Record", "Artist": "A"},
            {"Title": "CaseAlbum", "Album": "record", "Artist": "A"},
        ]
        labels, stats = discovery.resolve_labels(rows)

        alpha = labels[_track_key("Alpha", "First")]
        self.assertEqual(
            (alpha.title, alpha.artist, alpha.album),
            ("Alpha", "Artist One", "First"),
        )
        solo = labels[_track_key("Solo", "Blank")]
        self.assertEqual((solo.title, solo.artist, solo.album), ("Solo", None, "Blank"))
        case_album = labels[_track_key("CaseAlbum", "Record")]
        self.assertEqual((case_album.title, case_album.artist), ("CaseAlbum", "A"))
        self.assertIsNone(case_album.album)
        self.assertNotIn(_track_key("Twin", "Same"), labels)
        self.assertNotIn(_track_key("BlankMix", "Same"), labels)
        self.assertNotIn(_track_key("Cap", "Same"), labels)
        self.assertEqual(stats["resolved_keys"], 3)
        self.assertEqual(stats["colliding_keys"], 3)
        self.assertEqual(stats["missing_title_or_album"], 1)


class SyntheticExportTest(unittest.TestCase):
    def test_end_to_end_contract_and_determinism(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            build_synthetic_export(root)
            out_one = root / "private" / "discovery-one.json"
            out_two = root / "private" / "discovery-two.json"
            _dest, summary = discovery.export_discovery(
                root, out_one, neighbors=3, dimensions=8, seed=11
            )
            discovery.export_discovery(
                root, out_two, neighbors=3, dimensions=8, seed=11
            )
            first_text = out_one.read_text(encoding="utf-8")
            self.assertEqual(first_text, out_two.read_text(encoding="utf-8"))
            payload = json.loads(first_text)

        self.assertEqual(payload["schemaVersion"], 1)
        tracks = payload["tracks"]
        self.assertEqual(
            [track["id"] for track in tracks],
            sorted(track["id"] for track in tracks),
        )
        included = {track["id"] for track in tracks}
        alpha_id = _track_key("Alpha", "First")
        beta_id = _track_key("Beta", "Second")
        gamma_id = _track_key("Gamma", "Third")
        self.assertEqual(included, {alpha_id, beta_id, gamma_id})
        self.assertNotIn(_track_key("Clash", "Same"), included)
        self.assertNotIn(_track_key("Missing", "Unknown"), included)

        by_id = {track["id"]: track for track in tracks}
        self.assertEqual(by_id[alpha_id]["title"], "Alpha")
        self.assertEqual(by_id[alpha_id]["artist"], "Artist One")
        self.assertEqual(by_id[alpha_id]["album"], "First")
        self.assertEqual(by_id[gamma_id]["title"], "Gamma")
        self.assertIsNone(by_id[gamma_id]["artist"])
        self.assertEqual(by_id[gamma_id]["album"], "Third")
        for track in tracks:
            self.assertEqual(
                set(track),
                {"id", "title", "artist", "album", "neighbors"},
            )
            seen = set()
            scores = []
            for neighbor in track["neighbors"]:
                self.assertEqual(set(neighbor), {"id", "score", "sharedSessions"})
                self.assertIn(neighbor["id"], included)
                self.assertNotEqual(neighbor["id"], track["id"])
                self.assertNotIn(neighbor["id"], seen)
                seen.add(neighbor["id"])
                self.assertGreater(neighbor["score"], 0.0)
                self.assertLessEqual(neighbor["score"], 1.0)
                scores.append(neighbor["score"])
            self.assertEqual(scores, sorted(scores, reverse=True))
        neighbor_ids = [
            neighbor["id"]
            for track in tracks
            for neighbor in track["neighbors"]
        ]
        self.assertIn(alpha_id, neighbor_ids)
        self.assertIn(beta_id, neighbor_ids)
        self.assertEqual(summary["included_tracks"], 3)
        self.assertEqual(summary["label_keys_colliding"], 1)
        self.assertEqual(summary["unresolved_vocabulary_tracks"], 2)
        self.assertEqual(
            summary["neighbor_links"],
            sum(len(track["neighbors"]) for track in tracks),
        )

    def test_same_title_artist_different_albums_stay_distinct(self) -> None:
        library_rows = [
            {"Title": "Alpha", "Album": "First", "Artist": "Artist One"},
            {"Title": "Off The Grid", "Album": "Donda", "Artist": "Kanye West"},
            {"Title": "Off The Grid", "Album": "Donda (Deluxe)", "Artist": "Kanye West"},
        ]
        sessions = [
            [("Alpha", "First"), ("Off The Grid", "Donda")],
            [("Alpha", "First"), ("Off The Grid", "Donda")],
            [("Alpha", "First"), ("Off The Grid", "Donda (Deluxe)")],
            [("Off The Grid", "Donda"), ("Off The Grid", "Donda (Deluxe)")],
            [("Alpha", "First"), ("Off The Grid", "Donda"), ("Off The Grid", "Donda (Deluxe)")],
            [("Off The Grid", "Donda"), ("Off The Grid", "Donda (Deluxe)")],
            [("Alpha", "First"), ("Off The Grid", "Donda")],
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            activity = root / "Apple Music Activity"
            activity.mkdir(parents=True)
            _write_zip(activity / "Apple Music Library Tracks.json.zip", library_rows)
            _write_zip(activity / "Apple Music Library Playlists.json.zip", [])
            rows: list[dict[str, str]] = []
            for index, tracks in enumerate(sessions):
                hour = (index * 6) % 24
                day = 1 + (index * 6) // 24
                for offset, (song, album) in enumerate(tracks):
                    rows.append(_play_row(day, hour, offset * 5, song, album))
            with (activity / "Apple Music Play Activity.csv").open(
                "w", encoding="utf-8", newline=""
            ) as handle:
                writer = csv.DictWriter(handle, fieldnames=PLAY_FIELDS)
                writer.writeheader()
                writer.writerows(rows)
            with (activity / "Apple Music - Play History Daily Tracks.csv").open(
                "w", encoding="utf-8", newline=""
            ) as handle:
                csv.writer(handle).writerow(["Track Description", "Date Played", "Track Identifier"])
            payload, summary = discovery.build_discovery(
                root, neighbors=2, dimensions=4, max_tracks=50, seed=3
            )
        tracks = payload["tracks"]
        standard_id = _track_key("Off The Grid", "Donda")
        deluxe_id = _track_key("Off The Grid", "Donda (Deluxe)")
        self.assertNotEqual(standard_id, deluxe_id)
        by_id = {track["id"]: track for track in tracks}
        self.assertEqual(set(by_id), {_track_key("Alpha", "First"), standard_id, deluxe_id})
        self.assertEqual(
            (by_id[standard_id]["title"], by_id[standard_id]["artist"], by_id[standard_id]["album"]),
            ("Off The Grid", "Kanye West", "Donda"),
        )
        self.assertEqual(
            (by_id[deluxe_id]["title"], by_id[deluxe_id]["artist"], by_id[deluxe_id]["album"]),
            ("Off The Grid", "Kanye West", "Donda (Deluxe)"),
        )
        self.assertEqual(summary["included_tracks"], 3)
        for track in tracks:
            self.assertIn(track["album"], {"First", "Donda", "Donda (Deluxe)"})
            for neighbor in track["neighbors"]:
                self.assertIn(neighbor["id"], by_id)
        self.assertIn(standard_id, {n["id"] for n in by_id[deluxe_id]["neighbors"]})

    def test_cli_prints_aggregate_counts_only(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            build_synthetic_export(root)
            output = root / "private" / "discovery.json"
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = discovery.main(
                    [
                        "--input",
                        str(root),
                        "--output",
                        str(output),
                        "--neighbors",
                        "2",
                        "--dimensions",
                        "4",
                        "--max-tracks",
                        "50",
                        "--seed",
                        "3",
                    ]
                )
            self.assertEqual(code, 0)
            self.assertEqual(stderr.getvalue(), "")
            printed = stdout.getvalue()
            self.assertIn("discovery:", printed)
            self.assertNotIn("Alpha", printed)
            self.assertNotIn("Artist One", printed)
            self.assertNotIn("trk_", printed)
            self.assertTrue(output.is_file())
            payload = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(payload["schemaVersion"], 1)

    def test_invalid_options_are_rejected_without_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            build_synthetic_export(root)
            output = root / "should-not-exist.json"
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = discovery.main(
                    ["--input", str(root), "--output", str(output), "--neighbors", "0"]
                )
            self.assertEqual(code, 1)
            self.assertFalse(output.exists())
            self.assertIn("neighbors", stderr.getvalue())


class SeededDeterminismTest(unittest.TestCase):
    def test_large_vocabulary_seeded_svd_is_deterministic(self) -> None:
        track_rows = [
            {"Title": f"Song {i:03d}", "Album": "Synthetic", "Artist": f"A{i % 7}"}
            for i in range(135)
        ]
        rng = random.Random(5)
        listens: list[Listen] = []
        for session in range(220):
            size = rng.randint(2, 4)
            for track in rng.sample(range(135), size):
                start = session * 3_600_000
                listens.append(
                    Listen(
                        track=_track_key(f"Song {track:03d}", "Synthetic"),
                        session=session + 1,
                        start_ms=start,
                        end_ms=start + 60_000,
                        duration_ms=60_000,
                        autoplay=False,
                        shuffle=False,
                    )
                )
        first, summary = discovery.build_payload(
            listens + listens,
            track_rows,
            neighbors=4,
            dimensions=8,
            max_tracks=200,
            seed=7,
        )
        second, _ = discovery.build_payload(
            listens + listens,
            track_rows,
            neighbors=4,
            dimensions=8,
            max_tracks=200,
            seed=7,
        )
        self.assertEqual(first, second)
        pairs = [
            (track["id"], link)
            for track in first["tracks"]
            for link in track["neighbors"]
        ]
        self.assertTrue(any(link["sharedSessions"] == 0 for _, link in pairs))
        self.assertTrue(any(link["sharedSessions"] > 0 for _, link in pairs))
        for key, link in pairs:
            self.assertEqual(
                link["sharedSessions"],
                len({x.session for x in listens if x.track == key}
                    & {x.session for x in listens if x.track == link["id"]}),
            )
        self.assertGreater(summary["vocabulary_tracks"], 128)
        self.assertEqual(summary["included_tracks"], summary["vocabulary_tracks"])
        self.assertEqual(len(first["tracks"]), summary["included_tracks"])

    def test_unfitted_export_rejected_safely(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(discovery.DiscoveryError):
                discovery.build_discovery(root)


if __name__ == "__main__":
    unittest.main()
