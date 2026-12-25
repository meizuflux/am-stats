#!/usr/bin/env python3
"""Synthetic-fixture tests for analysis/local_recovery.py (no personal data)."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

_THIS_DIR = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_THIS_DIR))
from amstats.reports import local_recovery  # noqa: E402

FIELDS = [
    "Event Type",
    "Media Type",
    "Item Type",
    "Event Start Timestamp",
    "UTC Offset In Seconds",
    "Play Duration Milliseconds",
    "Media Duration In Milliseconds",
    "End Reason Type",
    "Song Name",
    "Album Name",
]

BASE_START = "2025-06-01T12:00:00Z"
BEFORE = "2025-01-01T00:00:00Z"
AFTER = "2025-07-01T00:00:00Z"
LAST_PLAYED_IN_WINDOW = "2025-06-01T12:00:30Z"

TRACKS = [
    {
        "Track Identifier": 1001,
        "Title": "Synthetic One",
        "Album": "Album A",
        "Artist": "Artist A",
        "Genre": "Rock",
        "Track Duration": 200000,
        "Date Added To Library": BEFORE,
        "Date Added To iCloud Music Library": "2025-01-01T00:05:00Z",
        "Last Played Date": LAST_PLAYED_IN_WINDOW,
        "Track Play Count": 5,
        "Playlist Only Track": False,
    },
    {
        "Track Identifier": 1002,
        "Title": "Synthetic Two",
        "Album": "Album B",
        "Artist": "",
        "Genre": "Jazz",
        "Track Duration": 210000,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:00:00Z",
        "Last Played Date": AFTER,
        "Track Play Count": 0,
    },
    {
        "Track Identifier": 1003,
        "Title": "Synthetic Three",
        "Album": "Album C",
        "Artist": "Artist C",
        "Genre": "Pop",
        "Track Duration": 220000,
        "Apple Music Track Identifier": 9003,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:00:00Z",
        "Last Played Date": LAST_PLAYED_IN_WINDOW,
        "Track Play Count": 3,
        "Playlist Only Track": False,
    },
    {
        "Track Identifier": 1004,
        "Title": "Synthetic Four",
        "Album": "Album D",
        "Artist": "Artist D",
        "Genre": "Electronic",
        "Track Duration": 230000,
        "Date Added To Library": AFTER,
        "Date Added To iCloud Music Library": AFTER,
        "Track Play Count": 1,
    },
    {
        "Track Identifier": 1005,
        "Title": "Synthetic Five",
        "Album": "Album E",
        "Artist": "Artist E",
        "Genre": "Dance",
        "Track Duration": 240000,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": AFTER,
        "Last Played Date": "2025-06-02T00:00:00Z",
        "Track Play Count": 2,
        "Playlist Only Track": False,
    },
    {
        "Track Identifier": 1006,
        "Title": "Synthetic Six",
        "Album": "Album F",
        "Artist": "Artist F",
        "Genre": "House",
        "Track Duration": 240001,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:01:00Z",
        "Last Played Date": "2025-05-01T00:00:00Z",
        "Track Play Count": 4,
        "Playlist Only Track": True,
    },
    {
        "Track Identifier": 1007,
        "Title": "Synthetic Seven",
        "Album": "Album G",
        "Artist": "Artist G",
        "Genre": "Ambient",
        "Track Duration": 250000,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:00:00Z",
        "Last Played Date": LAST_PLAYED_IN_WINDOW,
        "Track Play Count": 2,
        "Playlist Only Track": False,
    },
    {
        "Track Identifier": 1008,
        "Title": "Synthetic Eight",
        "Album": "Album H",
        "Artist": "Artist H",
        "Genre": "Folk",
        "Track Duration": 250000,
        "Purchased Track Identifier": 9008,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:00:00Z",
        "Last Played Date": LAST_PLAYED_IN_WINDOW,
        "Track Play Count": 2,
        "Playlist Only Track": False,
    },
    {
        "Track Identifier": 1009,
        "Title": "Synthetic Nine",
        "Album": "Album I",
        "Artist": "Artist I",
        "Genre": "",
        "Track Duration": 260000,
        "Date Added To Library": "2025-01-01T00:00:00Z",
        "Date Added To iCloud Music Library": "2025-01-01T00:00:00Z",
        "Track Play Count": 1,
    },
]

PLAYLISTS = [
    {"Title": "Private Playlist", "Playlist Item Identifiers": [1001, 1006]}
]

LIBRARY_ACTIVITY = [
    {
        "Transaction Type": "updateContainer",
        "Tracks": [
            {"Track Identifier": 1001},
            {"Track Identifier": 1001},
            {"Track Identifier": 1003},
            {"Track Identifier": 1004},
            {"Track Identifier": 1005},
            {"Track Identifier": 1006},
            {"Track Identifier": 1007},
            {"Track Identifier": 1008},
            {"Track Identifier": 1009},
        ],
    }
]


def make_row(**kwargs: str) -> dict[str, str]:
    base = {
        "Event Type": "PLAY_END",
        "Media Type": "AUDIO",
        "Item Type": "AGGREGATE_NON_CATALOG_PLAY_TIME",
        "Event Start Timestamp": BASE_START,
        "UTC Offset In Seconds": "0",
        "Play Duration Milliseconds": "100000",
        "Media Duration In Milliseconds": "200000",
        "End Reason Type": "NOT_APPLICABLE",
        "Song Name": "",
        "Album Name": "",
    }
    base.update(kwargs)
    return base


def build_rows() -> list[dict[str, str]]:
    return [
        # Row 0: non-PLAY_END consumes an ordinal.
        make_row(**{"Event Type": "PLAY_START"}),
        # Row 1: high-confidence corroborated T1.
        make_row(**{"Play Duration Milliseconds": "200000"}),
        # Row 2: T2, last-played later -> not used for earlier event.
        make_row(
            **{
                "Play Duration Milliseconds": "210000",
                "Media Duration In Milliseconds": "210000",
            }
        ),
        # Row 3: catalog-ID match stays candidate only.
        make_row(
            **{
                "Play Duration Milliseconds": "220000",
                "Media Duration In Milliseconds": "220000",
            }
        ),
        # Row 4: added after event -> contradicted.
        make_row(
            **{
                "Play Duration Milliseconds": "230000",
                "Media Duration In Milliseconds": "230000",
            }
        ),
        # Row 5: iCloud added after event -> contradicted.
        make_row(
            **{
                "Play Duration Milliseconds": "240000",
                "Media Duration In Milliseconds": "240000",
            }
        ),
        # Row 6: last played before event + differing addition dates.
        make_row(
            **{
                "Play Duration Milliseconds": "240001",
                "Media Duration In Milliseconds": "240001",
            }
        ),
        # Row 7: collision (two tracks share exact duration 250000).
        make_row(
            **{
                "Play Duration Milliseconds": "250000",
                "Media Duration In Milliseconds": "250000",
            }
        ),
        # Row 8: no exact duration match.
        make_row(
            **{
                "Play Duration Milliseconds": "255000",
                "Media Duration In Milliseconds": "999999",
            }
        ),
        # Row 9: invalid/missing media duration.
        make_row(
            **{
                "Play Duration Milliseconds": "260000",
                "Media Duration In Milliseconds": "",
            }
        ),
        # Row 10: missing event timestamp preserved, not high confidence.
        make_row(
            **{
                "Event Start Timestamp": "",
                "Play Duration Milliseconds": "265000",
                "Media Duration In Milliseconds": "260000",
            }
        ),
        # Row 11: non-target item type consumes an ordinal.
        make_row(
            **{
                "Item Type": "ITUNES_STORE_CONTENT",
                "Play Duration Milliseconds": "111111",
                "Media Duration In Milliseconds": "200000",
            }
        ),
        # Row 12: same T1 played later than snapshot Last Played Date.
        make_row(
            **{
                "Event Start Timestamp": "2025-06-01T13:00:00Z",
                "Play Duration Milliseconds": "200000",
            }
        ),
        # Row 13: non-AUDIO PLAY_END ignored.
        make_row(
            **{
                "Media Type": "VIDEO",
                "Play Duration Milliseconds": "222222",
            }
        ),
    ]


def write_export(root: Path, rows: list[dict[str, str]] | None = None) -> Path:
    activity = root / "Apple Music Activity"
    activity.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(activity / "Apple Music Library Tracks.json.zip", "w") as archive:
        archive.writestr("tracks.json", json.dumps(TRACKS))
    with zipfile.ZipFile(activity / "Apple Music Library Playlists.json.zip", "w") as archive:
        archive.writestr("playlists.json", json.dumps(PLAYLISTS))
    with zipfile.ZipFile(activity / "Apple Music Library Activity.json.zip", "w") as archive:
        archive.writestr("activity.json", json.dumps(LIBRARY_ACTIVITY))
    with open(activity / "Apple Music Play Activity.csv", "w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows if rows is not None else build_rows())
    return activity


class ResolverUnitTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        write_export(Path(self.tmp.name))
        self.bundle = local_recovery.load_inputs(Path(self.tmp.name))

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def entry(self, row: int) -> dict:
        return local_recovery.resolve_row(
            next(item for item in self.bundle.rows if item.row == row),
            self.bundle.index,
        )

    def test_index_and_target_selection(self) -> None:
        index = self.bundle.index
        self.assertEqual(index.total_tracks, 9)
        self.assertEqual(index.tracks_with_positive_duration, 9)
        self.assertEqual(index.distinct_durations, 8)
        self.assertEqual(index.colliding_durations, 1)
        self.assertEqual(len(index.by_duration[250000]), 2)
        self.assertEqual(len(index.by_duration[200000]), 1)
        self.assertEqual([row.row for row in self.bundle.rows], [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12])
        stats = self.bundle.stats
        self.assertEqual(stats["rows_scanned"], 14)
        self.assertEqual(stats["target_rows"], 11)
        self.assertEqual(stats["target_missing_event_timestamps"], 1)
        self.assertEqual(stats["target_missing_media_durations"], 1)
        self.assertEqual(stats["target_observed_song_or_album_present"], 0)
        self.assertEqual(stats["positive_audio_play_end_rows"], 12)
        self.assertEqual(
            stats["target_play_ms"],
            sum(row.play_duration_ms for row in self.bundle.rows),
        )
        t1 = next(track for track in index.tracks if track.duration_ms == 200000)
        self.assertTrue(t1.key.startswith("ltrk_"))
        self.assertNotIn("1001", t1.key)
        self.assertIsNotNone(t1.genre)
        self.assertEqual(t1.historical_activity_references, 2)
        self.assertTrue(t1.playlist_referenced)
        self.assertEqual(t1.track_play_count, 5)

    def test_high_confidence_and_observed_inferred_separation(self) -> None:
        entry = self.entry(1)
        self.assertEqual(entry["row"], 1)
        observed = entry["observed"]
        self.assertNotIn("artist", observed)
        self.assertNotIn("genre", observed)
        self.assertIsNone(observed["songName"])
        self.assertEqual(observed["mediaDurationMs"], 200000)
        self.assertEqual(observed["playDurationMs"], 200000)
        inferred = entry["inferred"]
        self.assertEqual(inferred["matchBucket"], "unique_no_catalog_id")
        self.assertEqual(inferred["confidenceTier"], "high_confidence_corroborated")
        self.assertTrue(inferred["highConfidence"])
        candidate = inferred["candidate"]
        self.assertEqual(candidate["artist"], "Artist A")
        self.assertEqual(candidate["genre"], "Rock")
        self.assertEqual(
            candidate["metadataProvenance"]["artist"], "library_tracks_snapshot"
        )
        self.assertIn("no_catalog_identifier_proxy", inferred["reasons"])
        self.assertIn("last_played_in_event_window", inferred["reasons"])
        self.assertIn("playlist_reference_present", inferred["reasons"])
        self.assertIn("playlist_only_flag_false", inferred["reasons"])
        self.assertIn("historical_activity_references_present", inferred["reasons"])
        self.assertIn("library_icloud_addition_dates_differ", inferred["reasons"])
        self.assertTrue(candidate["checks"]["libraryAddedBeforeEvent"])
        self.assertTrue(candidate["checks"]["icloudAddedBeforeEvent"])
        self.assertTrue(candidate["checks"]["lastPlayedCorroboratesEvent"])

    def test_last_played_after_event_does_not_leak_or_promote(self) -> None:
        entry = self.entry(2)
        inferred = entry["inferred"]
        self.assertEqual(inferred["matchBucket"], "unique_no_catalog_id")
        self.assertEqual(inferred["confidenceTier"], "candidate_uncorroborated")
        self.assertFalse(inferred["highConfidence"])
        self.assertIn("last_played_after_event_not_used", inferred["reasons"])
        self.assertIn("playlist_reference_absent", inferred["reasons"])
        self.assertIn("track_play_count_zero", inferred["reasons"])
        self.assertIn("historical_activity_references_none", inferred["reasons"])
        self.assertIn("candidate_artist_missing", inferred["reasons"])
        self.assertEqual(inferred["candidate"]["artist"], None)
        self.assertEqual(inferred["candidate"]["genre"], "Jazz")
        self.assertEqual(
            inferred["candidate"]["checks"]["lastPlayedStatus"], "after_event"
        )
        self.assertFalse(
            inferred["candidate"]["checks"]["lastPlayedCorroboratesEvent"]
        )

    def test_catalog_id_match_stays_candidate_only(self) -> None:
        inferred = self.entry(3)["inferred"]
        self.assertEqual(inferred["matchBucket"], "unique_catalog_id")
        self.assertEqual(inferred["confidenceTier"], "candidate_uncorroborated")
        self.assertFalse(inferred["highConfidence"])
        self.assertIn("catalog_identifier_present", inferred["reasons"])
        self.assertIn("last_played_in_event_window", inferred["reasons"])

    def test_timing_contradictions_and_missing_timestamps(self) -> None:
        added_after = self.entry(4)["inferred"]
        self.assertEqual(added_after["confidenceTier"], "candidate_contradicted")
        self.assertIn("event_before_library_addition", added_after["reasons"])
        self.assertIn("event_before_icloud_addition", added_after["reasons"])
        self.assertIn("missing_last_played_timestamp", added_after["reasons"])
        self.assertFalse(added_after["highConfidence"])

        icloud_after = self.entry(5)["inferred"]
        self.assertEqual(icloud_after["confidenceTier"], "candidate_contradicted")
        self.assertIn("event_before_icloud_addition", icloud_after["reasons"])
        self.assertNotIn("event_before_library_addition", icloud_after["reasons"])
        self.assertIn("last_played_after_event_not_used", icloud_after["reasons"])
        self.assertTrue(
            icloud_after["candidate"]["checks"]["libraryAddedBeforeEvent"]
        )
        self.assertFalse(
            icloud_after["candidate"]["checks"]["icloudAddedBeforeEvent"]
        )

        last_before = self.entry(6)["inferred"]
        self.assertEqual(last_before["confidenceTier"], "candidate_contradicted")
        self.assertIn("last_played_before_event", last_before["reasons"])
        self.assertIn("library_icloud_addition_dates_differ", last_before["reasons"])
        self.assertIn("playlist_reference_present", last_before["reasons"])
        self.assertIn("playlist_only_flag_true", last_before["reasons"])

        missing_ts = self.entry(10)["inferred"]
        self.assertEqual(missing_ts["matchBucket"], "unique_no_catalog_id")
        self.assertEqual(missing_ts["confidenceTier"], "candidate_uncorroborated")
        self.assertIn("missing_event_timestamp", missing_ts["reasons"])
        self.assertFalse(missing_ts["highConfidence"])
        self.assertIsNone(self.entry(10)["observed"]["startMs"])
        self.assertEqual(
            missing_ts["candidate"]["checks"]["lastPlayedStatus"],
            "unknown_event_timestamp",
        )
        self.assertIn("candidate_genre_missing", missing_ts["reasons"])
        self.assertEqual(missing_ts["candidate"]["genre"], None)

        later_t1 = self.entry(12)["inferred"]
        self.assertEqual(later_t1["confidenceTier"], "candidate_contradicted")
        self.assertIn("last_played_before_event", later_t1["reasons"])
        self.assertFalse(later_t1["highConfidence"])

    def test_collision_miss_invalid_preserved(self) -> None:
        collision = self.entry(7)["inferred"]
        self.assertEqual(collision["matchBucket"], "duration_collision")
        self.assertEqual(collision["confidenceTier"], "ambiguous_collision")
        self.assertFalse(collision["highConfidence"])
        self.assertEqual(collision["candidateCount"], 2)
        self.assertIsNone(collision["candidate"])
        self.assertEqual(len(collision["candidates"]), 2)
        # Even with a last-played corroborating one candidate, ambiguity stays.
        statuses = sorted(
            candidate["checks"]["lastPlayedStatus"]
            for candidate in collision["candidates"]
        )
        self.assertEqual(statuses, ["in_event_window", "in_event_window"])
        self.assertIn("duration_collision_multiple_tracks", collision["reasons"])

        miss = self.entry(8)["inferred"]
        self.assertEqual(miss["matchBucket"], "no_duration_match")
        self.assertEqual(miss["confidenceTier"], "no_match")
        self.assertEqual(miss["candidates"], [])
        self.assertIn("no_exact_track_duration_match", miss["reasons"])

        invalid = self.entry(9)["inferred"]
        self.assertEqual(invalid["matchBucket"], "invalid_media_duration")
        self.assertEqual(invalid["confidenceTier"], "no_match_invalid_media_duration")
        self.assertFalse(invalid["highConfidence"])
        self.assertIn("missing_or_invalid_media_duration", invalid["reasons"])


class AggregateAndControlsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        write_export(Path(self.tmp.name))
        self.bundle = local_recovery.load_inputs(Path(self.tmp.name))
        self.overlay, self.report, self.ranked = local_recovery.build_recovery(
            self.bundle
        )

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_overlay_row_keys_and_boundary(self) -> None:
        rows = self.overlay["rows"]
        self.assertEqual(len(rows), 11)
        self.assertEqual(sorted(rows, key=int), [str(i) for i in (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12)])
        for key, entry in rows.items():
            self.assertEqual(key, str(entry["row"]))
            self.assertEqual(set(entry.keys()), {"row", "observed", "inferred"})
            self.assertNotIn("artist", entry["observed"])
            self.assertNotIn("genre", entry["observed"])
            self.assertIn("reasons", entry["inferred"])
            self.assertIn("highConfidence", entry["inferred"])
            self.assertIn("candidate", entry["inferred"])

    def test_reconciliation_conservation_and_buckets(self) -> None:
        buckets = self.report["buckets"]
        self.assertEqual(buckets["unique_no_catalog_id"]["events"], 7)
        self.assertEqual(buckets["unique_catalog_id"]["events"], 1)
        self.assertEqual(buckets["duration_collision"]["events"], 1)
        self.assertEqual(buckets["no_duration_match"]["events"], 1)
        self.assertEqual(buckets["invalid_media_duration"]["events"], 1)
        tiers = self.report["tiers"]
        self.assertEqual(tiers["high_confidence_corroborated"]["events"], 1)
        self.assertEqual(tiers["high_confidence_corroborated"]["play_ms"], 200000)
        self.assertEqual(tiers["candidate_uncorroborated"]["events"], 3)
        self.assertEqual(tiers["candidate_contradicted"]["events"], 4)
        self.assertEqual(tiers["ambiguous_collision"]["events"], 1)
        self.assertEqual(tiers["no_match"]["events"], 1)
        self.assertEqual(tiers["no_match_invalid_media_duration"]["events"], 1)
        cons = self.report["reconciliation"]["durationConservation"]
        self.assertTrue(cons["conserved"])
        self.assertEqual(cons["eventsDelta"], 0)
        self.assertEqual(cons["playMsDelta"], 0)
        self.assertEqual(cons["targetEvents"], 11)
        expected_ms = sum(row.play_duration_ms for row in self.bundle.rows)
        self.assertEqual(cons["targetPlayMs"], expected_ms)
        self.assertEqual(cons["bucketPlayMsSum"], expected_ms)
        cov = self.report["coverage"]
        self.assertEqual(cov["uniqueExactDurationCandidates"]["events"], 8)
        self.assertEqual(cov["highConfidenceCoverage"]["events"], 1)
        self.assertEqual(cov["candidateOnlyTotal"]["events"], 7)
        self.assertEqual(cov["unresolvedNoCandidate"]["events"], 3)
        self.assertEqual(
            cov["candidateOnlyTotal"]["events"] + cov["highConfidenceCoverage"]["events"],
            8,
        )
        # Synthetic fixture intentionally does not equal real expected counts.
        self.assertFalse(self.report["reconciliation"]["targetSegments"]["matches"])
        self.assertEqual(
            self.report["reconciliation"]["buckets"]["unique_no_catalog_id"]["delta"],
            7 - 2073,
        )

    def test_provenance_and_context(self) -> None:
        prov = self.report["provenance"]
        self.assertEqual(prov["uniqueCandidateEvents"], 8)
        self.assertEqual(prov["artistPresent"]["events"], 7)
        self.assertEqual(prov["artistMissing"]["events"], 1)
        self.assertEqual(prov["genrePresent"]["events"], 7)
        self.assertEqual(prov["genreMissing"]["events"], 1)
        self.assertEqual(prov["highConfidenceArtistPresent"]["events"], 1)
        self.assertEqual(prov["highConfidenceGenrePresent"]["events"], 1)
        self.assertEqual(
            prov["observedTargetChecks"]["songNamePresent"]["events"], 0
        )
        context = self.report["context"]
        self.assertEqual(context["catalogIdentifierProxy"]["absent_proxy"]["events"], 7)
        self.assertEqual(context["catalogIdentifierProxy"]["present"]["events"], 1)
        self.assertEqual(context["libraryAdditionTiming"]["added_after_event"]["events"], 1)
        self.assertEqual(context["icloudAdditionTiming"]["added_after_event"]["events"], 2)
        self.assertEqual(context["lastPlayedStatus"]["in_event_window"]["events"], 2)
        self.assertEqual(context["lastPlayedStatus"]["after_event"]["events"], 2)
        self.assertEqual(context["lastPlayedStatus"]["before_event"]["events"], 2)
        self.assertEqual(context["lastPlayedStatus"]["missing"]["events"], 1)
        self.assertEqual(context["lastPlayedStatus"]["unknown_event_timestamp"]["events"], 1)
        self.assertEqual(context["playlistReference"]["present"]["events"], 3)
        self.assertEqual(context["playlistReference"]["absent"]["events"], 5)
        self.assertEqual(context["playlistOnlyFlag"]["true"]["events"], 1)
        self.assertEqual(context["playlistOnlyFlag"]["false"]["events"], 4)
        self.assertEqual(context["playlistOnlyFlag"]["missing"]["events"], 3)

    def test_false_match_controls_and_quantization(self) -> None:
        controls = self.report["falseMatchControls"]
        tol0 = controls["toleranceSensitivity"][0]
        self.assertEqual(tol0["toleranceMs"], 0)
        self.assertEqual(tol0["uniqueEvents"], 8)
        self.assertEqual(tol0["collisionEvents"], 1)
        self.assertEqual(tol0["missEvents"], 1)
        self.assertEqual(tol0["buckets"]["invalid"]["events"], 1)
        tol1 = next(
            item for item in controls["toleranceSensitivity"] if item["toleranceMs"] == 1
        )
        self.assertGreater(tol1["collisionEvents"], tol0["collisionEvents"])
        self.assertLess(tol1["uniqueEvents"], tol0["uniqueEvents"])
        shift1 = next(
            item for item in controls["shiftControls"] if item["shiftMs"] == 1
        )
        self.assertEqual(shift1["uniqueEvents"], 1)
        self.assertEqual(shift1["missEvents"], 9)
        q = controls["quantizationAudit"]
        self.assertEqual(q["libraryTracksWithPositiveDuration"], 9)
        self.assertEqual(q["libraryTracksDurationMultipleOf1000Ms"], 8)
        self.assertEqual(q["libraryTracksDurationMultipleOf10Ms"], 8)
        self.assertEqual(q["targetMediaDurationEvents"], 10)
        self.assertEqual(q["targetMediaDurationMultipleOf1000MsEvents"], 8)
        self.assertEqual(q["targetMediaDurationMultipleOf10MsEvents"], 8)
        self.assertEqual(q["targetMediaDurationMinMs"], 200000)
        self.assertEqual(q["targetMediaDurationMaxMs"], 999999)

    def test_ranked_tracks_aggregate_and_no_membership_override(self) -> None:
        ranked = {item["trackKey"]: item for item in self.ranked}
        t1_key = local_recovery.opaque_track_key(1001)
        t1 = ranked[t1_key]
        self.assertEqual(t1["uniqueCandidateEvents"], 2)
        self.assertEqual(t1["uniqueCandidatePlayMs"], 400000)
        self.assertEqual(t1["highConfidenceEvents"], 1)
        self.assertEqual(t1["highConfidencePlayMs"], 200000)
        self.assertEqual(t1["tiers"]["candidate_contradicted"], 1)
        # Collision candidates are tracked separately and not resolved.
        t7 = ranked[local_recovery.opaque_track_key(1007)]
        self.assertEqual(t7["uniqueCandidateEvents"], 0)
        self.assertEqual(t7["collisionCandidateEvents"], 1)
        # A playlist-referenced track is still contradicted when timing fails.
        t6 = ranked[local_recovery.opaque_track_key(1006)]
        self.assertEqual(t6["tiers"]["candidate_contradicted"], 1)
        self.assertEqual(self.report["rankedTrackCount"], len(self.ranked))

    def test_markdown_contains_no_private_labels(self) -> None:
        markdown = local_recovery.render_coverage_markdown(self.report)
        for forbidden in (
            "Synthetic One",
            "Artist A",
            "Album A",
            "1001",
            "ltrk_",
        ):
            self.assertNotIn(forbidden, markdown)
        ranked_md = local_recovery.render_ranked_tracks_markdown(self.ranked)
        self.assertIn("Synthetic One", ranked_md)
        self.assertIn("ltrk_", ranked_md)

    def test_cli_writes_atomic_private_outputs_aggregate_stdout(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "private"
            stdout = io.StringIO()
            with contextlib.redirect_stdout(stdout):
                code = local_recovery.main(
                    ["--input", str(Path(self.tmp.name)), "--output-dir", str(out)]
                )
            self.assertEqual(code, 0)
            printed = stdout.getvalue()
            self.assertIn("local_recovery: target_events=11", printed)
            self.assertIn("unique_no_catalog=7 unique_catalog=1 collisions=1 misses=1", printed)
            self.assertIn("high_confidence_events=1", printed)
            self.assertIn("conserved=True", printed)
            self.assertIn("reconciled=False", printed)
            for forbidden in (
                "Synthetic One",
                "Artist A",
                "Album A",
                "1001",
                "ltrk_",
                "Private Playlist",
            ):
                self.assertNotIn(forbidden, printed)
            overlay_path = out / "overlay.json"
            coverage_json = out / "coverage.json"
            coverage_md = out / "coverage.md"
            ranked_md = out / "ranked-tracks.md"
            for path in (overlay_path, coverage_json, coverage_md, ranked_md):
                self.assertTrue(path.is_file(), path)
            self.assertEqual(
                sorted(p.name for p in out.iterdir()),
                sorted(
                    [
                        "overlay.json",
                        "coverage.json",
                        "coverage.md",
                        "ranked-tracks.md",
                    ]
                ),
            )
            loaded = json.loads(overlay_path.read_text(encoding="utf-8"))
            self.assertEqual(loaded["schemaVersion"], 1)
            self.assertEqual(len(loaded["rows"]), 11)
            md = coverage_md.read_text(encoding="utf-8")
            self.assertIn("Reconciliation and conservation", md)
            self.assertNotIn("Artist A", md)

    def test_atomic_write_leaves_no_temp_file(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "nested" / "out.json"
            local_recovery.write_json_atomic(path, {"ok": True})
            self.assertEqual(json.loads(path.read_text(encoding="utf-8")), {"ok": True})
            self.assertEqual([p.name for p in path.parent.iterdir()], ["out.json"])

    def test_bad_input_fails_safely(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            stdout = io.StringIO()
            stderr = io.StringIO()
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                code = local_recovery.main(
                    [
                        "--input",
                        str(Path(directory) / "missing"),
                        "--output-dir",
                        str(Path(directory) / "out"),
                    ]
                )
            self.assertEqual(code, 2)
            self.assertEqual(stdout.getvalue(), "")
            self.assertIn("local_recovery: error:", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
